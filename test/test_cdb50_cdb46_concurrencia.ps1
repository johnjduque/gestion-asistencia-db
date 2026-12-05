param (
    [string]$ContainerName = 'sql_server_asistencias',
    [string]$Password = $env:MSSQL_SA_PASSWORD,
    [int]$Rondas = 4
)

# DEUDA-001 P1 / TD-067 (CULM-001 C.1, CONTRACT §2.13.1): concurrencia REAL con dos sesiones sqlcmd simultaneas (dos procesos
# `docker exec`, cada uno una conexion distinta, arrancadas contra un instante UTC comun) para
#   C-DB-50  motor de alertas (usp_evaluar_alertas_inasistencia_grupo) ejecutado en paralelo sobre el MISMO grupo: no duplica alertas
#            (una por matricula y tipo), crea una sola revision y su unico historial CREAR; la suma de alertasCreadas de ambas
#            sesiones es igual a las filas realmente creadas; ninguna sesion falla con deadlock (1205) ni con 2601/2627.
#   C-DB-46  dos resolutores de la misma revision de cancelacion (usp_resolver_revision_cancelacion: APROBAR contra RECHAZAR, el mismo
#            coordinador competente desde dos sesiones): solo uno gana (estadoResultado = 1 y sinCambios = 0); el otro recibe un
#            rechazo controlado (RCN_004), sin deadlock; el estado final de la revision y de la matricula es el del ganador y el
#            historial tiene exactamente una fila de resolucion.
# Patron de test_lb004d_concurrency.ps1 (fixture con marcador propio CONFIRMADO, cuatro rondas, limpieza SIEMPRE en `finally` acotada a
# los ids del marcador), pero con sqlcmd en el contenedor en lugar de System.Data.SqlClient. La concurrencia exige datos confirmados:
# el fixture usa una matricula activa de la semilla con coordinador competente, agrega 25 sesiones propias (9 faltas = 36 %) y
# restaura la matricula, la marca de agua del grupo y borra todo lo creado. Salida: TEST_PASS:<ID> por caso y TEST FAILED: <ID> <motivo>.
$ErrorActionPreference = 'Stop'
if (-not $Password) {
    $envFile = Join-Path (Split-Path -Parent $PSScriptRoot) '.env'
    if (Test-Path $envFile) { Get-Content $envFile | ForEach-Object { if ($_ -match '^\s*SQL_CONTAINER_PASSWORD=(.*)$') { $Password = $matches[1].Trim() } } }
}
if (-not $Password) { throw 'SQL password is required for test_cdb50_cdb46_concurrencia.ps1.' }

$tag = [guid]::NewGuid().ToString('N').Substring(0, 12)
$remoteDir = "/tmp/cdb50_$tag"
$failures = @()
$sqlcmd = '/opt/mssql-tools18/bin/sqlcmd'

function Invoke-SqlFile([string]$Name, [string]$Text) {
    $local = Join-Path ([System.IO.Path]::GetTempPath()) "$Name-$tag.sql"
    [System.IO.File]::WriteAllText($local, $Text, (New-Object System.Text.UTF8Encoding($false)))
    $null = & docker cp $local "${ContainerName}:$remoteDir/$Name.sql" 2>&1
    $null = & docker exec -u 0 $ContainerName chmod a+r "$remoteDir/$Name.sql" 2>&1
    Remove-Item $local -Force -ErrorAction SilentlyContinue
    $out = @(& docker exec $ContainerName $sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -I -b -h -1 -W -w 65535 -i "$remoteDir/$Name.sql" 2>&1 | ForEach-Object { "$_".Trim() })
    return , @{ Exit = $LASTEXITCODE; Lines = $out }
}

# Un trabajador: espera el instante comun y ejecuta una llamada; imprime RES|estado|sinCambios|mensaje o ERR|numero|mensaje.
function New-WorkerSql([string]$startUtc, [string]$call, [string]$cols) {
@"
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON;
DECLARE @inicio DATETIME2(3) = '$startUtc';
WHILE SYSUTCDATETIME() < @inicio WAITFOR DELAY '00:00:00.003';
CREATE TABLE #w ($cols);
BEGIN TRY
    INSERT INTO #w EXEC $call;
    SELECT CONCAT('RES|', estadoResultado, '|', ISNULL(CONVERT(VARCHAR(10), x1), ''), '|', LEFT(mensajeTecnicoResultado, 200)) FROM #w;
END TRY
BEGIN CATCH
    SELECT CONCAT('ERR|', ERROR_NUMBER(), '|', LEFT(ERROR_MESSAGE(), 200));
END CATCH;
"@
}

function Invoke-Pair([string]$callA, [string]$callB, [string]$cols) {
    $start = [DateTime]::UtcNow.AddSeconds(7).ToString('yyyy-MM-ddTHH:mm:ss.fff')
    $sqlA = New-WorkerSql $start $callA $cols
    $sqlB = New-WorkerSql $start $callB $cols
    $jobs = @()
    $n = 0
    foreach ($sql in @($sqlA, $sqlB)) {
        $n++
        $local = Join-Path ([System.IO.Path]::GetTempPath()) "worker$n-$tag.sql"
        [System.IO.File]::WriteAllText($local, $sql, (New-Object System.Text.UTF8Encoding($false)))
        $null = & docker cp $local "${ContainerName}:$remoteDir/worker$n.sql" 2>&1
        $null = & docker exec -u 0 $ContainerName chmod a+r "$remoteDir/worker$n.sql" 2>&1
        Remove-Item $local -Force -ErrorAction SilentlyContinue
        $jobs += Start-Job -ScriptBlock {
            param($cn, $pw, $file, $sqlcmd)
            $raw = @(& docker exec $cn $sqlcmd -S localhost -d gestionasistenciadb -U sa -P $pw -C -I -h -1 -W -w 65535 -i $file 2>&1 | ForEach-Object { "$_".Trim() })
            $lineas = @($raw | Where-Object { $_ -match '^(RES|ERR)\|' })
            # un trabajador sin RES ni ERR (conexion caida, sqlcmd abortado) se informa como ERR para que la prueba no lo ignore
            if ($lineas.Count -eq 0) { "ERR|0|trabajador sin resultado: $(($raw | Select-Object -First 3) -join ' / ')" } else { $lineas }
        } -ArgumentList $ContainerName, $Password, "$remoteDir/worker$n.sql", $sqlcmd
    }
    $res = @($jobs | Wait-Job | Receive-Job)
    $jobs | Remove-Job -Force
    if ($env:TD067_DEBUG) { $res | ForEach-Object { Write-Host "DEBUG $_" } }
    return , $res
}

$setup = @"
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON;
DECLARE @tag NVARCHAR(32) = N'$tag';
DECLARE @eg UNIQUEIDENTIFIER, @grupo UNIQUEIDENTIFIER, @docente UNIQUEIDENTIFIER, @userDoc UNIQUEIDENTIFIER, @userCoord UNIQUEIDENTIFIER;
SELECT TOP 1 @eg = eg.id, @grupo = eg.grupo
FROM dbo.EstudianteGrupo eg INNER JOIN dbo.uv_estado_estudiante_grupo e ON e.id = eg.estado
WHERE e.codigo = N'A' AND EXISTS (SELECT 1 FROM dbo.ufn_revision_cancelacion_resolutores(eg.id, NULL))
  AND NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion r WHERE r.estudianteGrupo = eg.id)
  AND NOT EXISTS (SELECT 1 FROM dbo.AlertaInasistencia a WHERE a.estudianteGrupo = eg.id)
ORDER BY eg.id;
SELECT @docente = g.docente FROM dbo.Grupo g WHERE g.id = @grupo;
SELECT @userDoc = usuario FROM dbo.Docente WHERE id = @docente;
SELECT TOP 1 @userCoord = idUsuario FROM dbo.ufn_revision_cancelacion_resolutores(@eg, @userDoc) ORDER BY idUsuario;
DECLARE @modo UNIQUEIDENTIFIER = (SELECT id FROM dbo.ModoTomaAsistencia WHERE usaCodigoQr = 0);
DECLARE @estCerrada UNIQUEIDENTIFIER = (SELECT id FROM dbo.EstadoTomaAsistencia WHERE estaAbierta = 0);
DECLARE @rzAN UNIQUEIDENTIFIER = (SELECT id FROM dbo.RazonCausa WHERE codigo = N'AN');
DECLARE @rzSJC UNIQUEIDENTIFIER = (SELECT id FROM dbo.RazonCausa WHERE codigo = N'SJC');
IF @eg IS NULL OR @grupo IS NULL OR @userDoc IS NULL OR @userCoord IS NULL OR @modo IS NULL OR @estCerrada IS NULL OR @rzAN IS NULL OR @rzSJC IS NULL
BEGIN SELECT 'FIX|FALTA|fixture de la semilla incompleto'; RETURN; END
DECLARE @estadoOriginal UNIQUEIDENTIFIER = (SELECT estado FROM dbo.EstudianteGrupo WHERE id = @eg);
DECLARE @tenia INT = (SELECT COUNT(*) FROM dbo.EvaluacionAlertaGrupo WHERE grupo = @grupo);
DECLARE @base INT = (SELECT ISNULL(MAX(numero), 0) FROM dbo.Sesion WHERE grupo = @grupo);
CREATE TABLE #s (n INT PRIMARY KEY, idSesion UNIQUEIDENTIFIER, idToma UNIQUEIDENTIFIER);
INSERT #s SELECT TOP (25) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)), NEWID(), NEWID() FROM sys.all_objects;
INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
SELECT s.idSesion, CONCAT(N'DEUDA001-CONC ', @tag, N' ', s.n), @base + s.n, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @grupo,
       DATEADD(HOUR, -1, DATEADD(DAY, -(60 - s.n), SYSUTCDATETIME())), DATEADD(DAY, -(60 - s.n), SYSUTCDATETIME()), N'UTC_V2' FROM #s s;
INSERT dbo.TomaAsistencia (id, sesion, numero, modo, estado, esImplicita, docenteApertura, fechaAperturaUtc, fechaCierreUtc, idCorrelacionApertura)
SELECT s.idToma, s.idSesion, 1, @modo, @estCerrada, 0, @docente, CAST(se.fechaHoraInicio AS DATETIME2(0)), CAST(se.fechaHoraFin AS DATETIME2(0)), NEWID()
FROM #s s INNER JOIN dbo.Sesion se ON se.id = s.idSesion;
INSERT dbo.Asistencia (id, estudianteGrupo, sesion) SELECT NEWID(), @eg, s.idSesion FROM #s s;
INSERT dbo.DetalleAsistencia (id, codigo, asistencia, asistio, razonCausa, fechaHoraInicio, fechaHoraFin, toma, registradoPorEstudiante, fechaRegistroUtc)
SELECT NEWID(), NEXT VALUE FOR dbo.seq_detalle_asistencia_codigo, a.id, IIF(s.n <= 9, 0, 1), IIF(s.n <= 9, @rzSJC, @rzAN), se.fechaHoraInicio, se.fechaHoraFin, s.idToma, 0, SYSUTCDATETIME()
FROM dbo.Asistencia a INNER JOIN #s s ON s.idSesion = a.sesion INNER JOIN dbo.Sesion se ON se.id = s.idSesion WHERE a.estudianteGrupo = @eg;
SELECT CONCAT('FIX|OK|', @eg, '|', @grupo, '|', @userDoc, '|', @userCoord, '|', @estadoOriginal, '|', @tenia);
"@

$teardown = @"
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON;
DECLARE @tag NVARCHAR(32) = N'$tag';
DECLARE @eg UNIQUEIDENTIFIER = '__EG__', @grupo UNIQUEIDENTIFIER = '__GRUPO__', @estadoOriginal UNIQUEIDENTIFIER = '__ESTADO__', @tenia INT = __TENIA__;
DECLARE @cuenta INT = 0;
CREATE TABLE #revs (id UNIQUEIDENTIFIER PRIMARY KEY);
INSERT #revs SELECT id FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @eg;
DECLARE @alertas TABLE (id UNIQUEIDENTIFIER PRIMARY KEY);
INSERT @alertas SELECT id FROM dbo.AlertaInasistencia WHERE estudianteGrupo = @eg;
DELETE FROM dbo.AuditoriaEvento WHERE resourceId IN (SELECT CONVERT(NVARCHAR(36), id) FROM #revs) OR resourceId IN (SELECT CONVERT(NVARCHAR(36), id) FROM @alertas) OR resourceId = CONVERT(NVARCHAR(36), @eg);
DELETE FROM dbo.RevisionCancelacionHistorial WHERE revision IN (SELECT id FROM #revs);
DELETE FROM dbo.RevisionCancelacion WHERE id IN (SELECT id FROM #revs);
DELETE FROM dbo.AlertaInasistencia WHERE id IN (SELECT id FROM @alertas);
UPDATE dbo.EstudianteGrupo SET estado = @estadoOriginal WHERE id = @eg;
IF @tenia = 0 DELETE FROM dbo.EvaluacionAlertaGrupo WHERE grupo = @grupo;
CREATE TABLE #ses (id UNIQUEIDENTIFIER PRIMARY KEY);
INSERT #ses SELECT id FROM dbo.Sesion WHERE grupo = @grupo AND nombre LIKE CONCAT(N'DEUDA001-CONC ', @tag, N' %');
DELETE d FROM dbo.DetalleAsistencia d INNER JOIN dbo.Asistencia a ON a.id = d.asistencia WHERE a.sesion IN (SELECT id FROM #ses);
DELETE FROM dbo.Asistencia WHERE sesion IN (SELECT id FROM #ses);
DELETE FROM dbo.TomaAsistencia WHERE sesion IN (SELECT id FROM #ses);
DELETE FROM dbo.Sesion WHERE id IN (SELECT id FROM #ses);
SELECT CONCAT('LEFT|', (SELECT COUNT(*) FROM dbo.Sesion WHERE nombre LIKE CONCAT(N'DEUDA001-CONC ', @tag, N' %')), '|', (SELECT COUNT(*) FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @eg),
       '|', (SELECT COUNT(*) FROM dbo.AlertaInasistencia WHERE estudianteGrupo = @eg), '|', (SELECT COUNT(*) FROM dbo.EstudianteGrupo WHERE id = @eg AND estado = @estadoOriginal));
"@

$fix = $null
try {
    $null = & docker exec -u 0 $ContainerName mkdir -p $remoteDir 2>&1
    $r = Invoke-SqlFile 'setup' $setup
    $fixLine = @($r.Lines | Where-Object { $_ -like 'FIX|*' })
    if ($r.Exit -ne 0 -or $fixLine.Count -ne 1 -or $fixLine[0] -notlike 'FIX|OK|*') { throw "fixture no disponible: $($r.Lines -join ' / ')" }
    $p = $fixLine[0].Split('|')
    $fix = @{ Eg = $p[2]; Grupo = $p[3]; UserDoc = $p[4]; UserCoord = $p[5]; Estado = $p[6]; Tenia = $p[7] }

    $reset = @"
SET NOCOUNT ON;
DECLARE @eg UNIQUEIDENTIFIER = '$($fix.Eg)', @estadoOriginal UNIQUEIDENTIFIER = '$($fix.Estado)';
DELETE FROM dbo.RevisionCancelacionHistorial WHERE revision IN (SELECT id FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @eg);
DELETE FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @eg;
DELETE FROM dbo.AlertaInasistencia WHERE estudianteGrupo = @eg;
UPDATE dbo.EstudianteGrupo SET estado = @estadoOriginal WHERE id = @eg;
"@
    # x1 = alertasCreadas (motor) / sinCambios (resolutor): la columna que el trabajador proyecta como tercer campo de RES
    $cols50 = 'idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT, x1 INT, alertasSuperadas INT, alertasReactivadas INT, revisionesCreadas INT, novedadesJSON NVARCHAR(MAX)'
    $cols46 = 'idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT, idRevision UNIQUEIDENTIFIER, codigoEstadoAnterior NVARCHAR(20), codigoEstadoNuevo NVARCHAR(20), codigoDecision NVARCHAR(20), x1 BIT, cambioMatricula BIT, idGrupo UNIQUEIDENTIFIER, idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, idPrograma UNIQUEIDENTIFIER, codigoPerfilResolucion NVARCHAR(20), porcentajeActual DECIMAL(5,2), tipoPlantillaNotificacion VARCHAR(60)'

    for ($ronda = 1; $ronda -le $Rondas; $ronda++) {
        $null = Invoke-SqlFile 'reset' $reset
        # ---------------- C-DB-50: dos motores en paralelo sobre el mismo grupo
        $call = "dbo.usp_evaluar_alertas_inasistencia_grupo @idGrupo = '$($fix.Grupo)', @idCorrelacion = '$([guid]::NewGuid())', @idEstudianteGrupo = NULL"
        $callB = "dbo.usp_evaluar_alertas_inasistencia_grupo @idGrupo = '$($fix.Grupo)', @idCorrelacion = '$([guid]::NewGuid())', @idEstudianteGrupo = NULL"
        $res = Invoke-Pair $call $callB $cols50
        $errores = @($res | Where-Object { $_ -like 'ERR|*' })
        $ok = @($res | Where-Object { $_ -like 'RES|1|*' })
        $creadas = 0; foreach ($l in $ok) { $creadas += [int]($l.Split('|')[2]) }
        $q = Invoke-SqlFile 'verif50' @"
SET NOCOUNT ON;
DECLARE @eg UNIQUEIDENTIFIER = '$($fix.Eg)';
SELECT CONCAT('V|', (SELECT COUNT(*) FROM dbo.AlertaInasistencia WHERE estudianteGrupo = @eg),
  '|', (SELECT COUNT(*) FROM (SELECT tipo FROM dbo.AlertaInasistencia WHERE estudianteGrupo = @eg GROUP BY tipo HAVING COUNT(*) > 1) d),
  '|', (SELECT COUNT(*) FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @eg),
  '|', (SELECT COUNT(*) FROM dbo.RevisionCancelacionHistorial h INNER JOIN dbo.RevisionCancelacion r ON r.id = h.revision WHERE r.estudianteGrupo = @eg AND h.codigoEvento = N'CREAR'));
"@
        $v = @($q.Lines | Where-Object { $_ -like 'V|*' })
        if ($v.Count -ne 1) { $failures += "C-DB-50 ronda $ronda sin verificacion: $($q.Lines -join ' / ')"; continue }
        $pv = $v[0].Split('|'); $nAlertas = [int]$pv[1]; $dup = [int]$pv[2]; $nRev = [int]$pv[3]; $nCrear = [int]$pv[4]
        if ($errores.Count -gt 0 -or $ok.Count -ne 2 -or $dup -ne 0 -or $nAlertas -lt 1 -or $nRev -ne 1 -or $nCrear -ne 1 -or $creadas -ne $nAlertas) {
            $failures += "C-DB-50 ronda ${ronda}: errores=$($errores -join ';') exitos=$($ok.Count) alertas=$nAlertas duplicadas=$dup revisiones=$nRev historialCrear=$nCrear alertasCreadasInformadas=$creadas (esperado 0 errores, 2 exitos, sin duplicadas, 1 revision, 1 CREAR, informadas = filas)"
            continue
        }

        # ---------------- C-DB-46: el docente propone y dos resolutores deciden a la vez
        $prop = Invoke-SqlFile 'proponer' @"
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON;
CREATE TABLE #d (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT, idRevision UNIQUEIDENTIFIER, codigoEstadoAnterior NVARCHAR(20), codigoEstadoNuevo NVARCHAR(20), codigoDecision NVARCHAR(20), sinCambios BIT, idGrupo UNIQUEIDENTIFIER, idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, porcentajeActual DECIMAL(5,2), tipoPlantillaNotificacion VARCHAR(60), codigoPerfilResolutor NVARCHAR(20), esEscalamiento BIT);
DECLARE @rev UNIQUEIDENTIFIER = (SELECT id FROM dbo.RevisionCancelacion WHERE estudianteGrupo = '$($fix.Eg)');
INSERT INTO #d EXEC dbo.usp_decidir_revision_cancelacion @idRevision = @rev, @codigoDecision = N'PROPONER', @motivo = N'Propuesta de prueba de concurrencia', @idCorrelacion = '$([guid]::NewGuid())', @idUsuarioEjecutor = '$($fix.UserDoc)';
SELECT CONCAT('P|', estadoResultado, '|', ISNULL(codigoEstadoNuevo, ''), '|', CONVERT(VARCHAR(36), @rev)) FROM #d;
"@
        $pl = @($prop.Lines | Where-Object { $_ -like 'P|*' })
        if ($pl.Count -ne 1 -or $pl[0] -notlike 'P|1|PROPUESTA|*') { $failures += "C-DB-46 ronda ${ronda}: no se pudo dejar la revision en PROPUESTA: $($prop.Lines -join ' / ')"; continue }
        $rev = $pl[0].Split('|')[3]
        $cA = "dbo.usp_resolver_revision_cancelacion @idRevision = '$rev', @codigoDecision = N'APROBAR', @motivo = N'Aprobacion concurrente de prueba', @idCorrelacion = '$([guid]::NewGuid())', @idUsuarioEjecutor = '$($fix.UserCoord)'"
        $cB = "dbo.usp_resolver_revision_cancelacion @idRevision = '$rev', @codigoDecision = N'RECHAZAR', @motivo = N'Rechazo concurrente de prueba', @idCorrelacion = '$([guid]::NewGuid())', @idUsuarioEjecutor = '$($fix.UserCoord)'"
        $res = Invoke-Pair $cA $cB $cols46
        $errores = @($res | Where-Object { $_ -like 'ERR|*' })
        $gana = @($res | Where-Object { $_ -like 'RES|1|0|*' })       # estadoResultado = 1 y sinCambios = 0
        $rechazo = @($res | Where-Object { $_ -like 'RES|0|*RCN_004*' })
        $q = Invoke-SqlFile 'verif46' @"
SET NOCOUNT ON;
SELECT CONCAT('V|', (SELECT es.codigo FROM dbo.RevisionCancelacion r INNER JOIN dbo.uv_estado_revision_cancelacion es ON es.id = r.estado WHERE r.id = '$rev'),
  '|', (SELECT COUNT(*) FROM dbo.RevisionCancelacionHistorial h WHERE h.revision = '$rev' AND h.codigoEvento IN (N'APROBAR', N'RECHAZAR')),
  '|', (SELECT ee.codigo FROM dbo.EstudianteGrupo eg INNER JOIN dbo.uv_estado_estudiante_grupo ee ON ee.id = eg.estado WHERE eg.id = '$($fix.Eg)'));
"@
        $v = @($q.Lines | Where-Object { $_ -like 'V|*' })
        if ($v.Count -ne 1) { $failures += "C-DB-46 ronda $ronda sin verificacion: $($q.Lines -join ' / ')"; continue }
        $pv = $v[0].Split('|'); $estadoFinal = $pv[1]; $nRes = [int]$pv[2]; $matricula = $pv[3]
        $coherente = (($estadoFinal -eq 'APROBADA' -and $matricula -eq 'CI') -or ($estadoFinal -eq 'RECHAZADA' -and $matricula -eq 'A'))
        if ($errores.Count -gt 0 -or $gana.Count -ne 1 -or $rechazo.Count -ne 1 -or $nRes -ne 1 -or -not $coherente) {
            $failures += "C-DB-46 ronda ${ronda}: errores=$($errores -join ';') ganadoras=$($gana.Count) rechazos_RCN_004=$($rechazo.Count) historialResolucion=$nRes estado=$estadoFinal matricula=$matricula (esperado 0 errores, 1, 1, 1 y estado coherente con la matricula)"
        }
    }
}
catch { $failures += "FIXTURE $($_.Exception.Message)" }
finally {
    if ($fix) {
        $t = $teardown.Replace('__EG__', $fix.Eg).Replace('__GRUPO__', $fix.Grupo).Replace('__ESTADO__', $fix.Estado).Replace('__TENIA__', $fix.Tenia)
        $r = Invoke-SqlFile 'teardown' $t
        $left = @($r.Lines | Where-Object { $_ -like 'LEFT|*' })
        if ($left.Count -ne 1 -or $left[0] -ne 'LEFT|0|0|0|1') { $failures += "Limpieza incompleta: $($r.Lines -join ' / ')" }
    }
    $null = & docker exec -u 0 $ContainerName rm -rf $remoteDir 2>&1
}

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Output "TEST FAILED: DEUDA001_P1_TD067 $_" }
    exit 1
}
Write-Output "TEST_PASS:DEUDA001_P1_TD067_CDB50_MOTOR_PARALELO_SIN_DUPLICADOS"
Write-Output "TEST_PASS:DEUDA001_P1_TD067_CDB46_DOS_RESOLUTORES_UN_GANADOR"
Write-Output "TEST_PASS:DEUDA001_P1_TD067_FIXTURE_LIMPIO"
