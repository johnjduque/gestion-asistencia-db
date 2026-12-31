param ([string]$ContainerName, [string]$Password, [switch]$ParserSelfTestOnly, [switch]$Concurrencia)

$ErrorActionPreference = 'Stop'

function Test-CanonicalResultBlock {
    param (
        [string]$OutputText,
        [string]$ResultId,
        [string]$ExpectedState,
        [string]$ExpectedErrorCode
    )

    $escapedId = [regex]::Escape($ResultId)
    $beginMarkers = [regex]::Matches($OutputText, "(?m)^TEST_RESULT_BEGIN:$escapedId\r?$")
    $endMarkers = [regex]::Matches($OutputText, "(?m)^TEST_RESULT_END:$escapedId\r?$")
    $userMarkers = [regex]::Matches($OutputText, "(?m)^TEST_EXPECTED_USER:$escapedId\|([^\r\n]*)\r?$")
    # The CI log's merged SQLCMD capture showed this one known prefix on a PRINT line.
    # Accept only the observed literal "o." before this official marker; keep every other
    # marker anchored and exact, and reject duplicate clean/prefixed copies below.
    $techMarkers = [regex]::Matches($OutputText, "(?m)^(?:o\.)?TEST_EXPECTED_TECH:$escapedId\|([^\r\n]*)\r?$")
    $techRegexMarkers = [regex]::Matches($OutputText, "(?m)^TEST_EXPECTED_TECH_REGEX:$escapedId\|([^\r\n]*)\r?$")
    $stateMarkers = [regex]::Matches($OutputText, "(?m)^TEST_STATE_PASS:$escapedId\r?$")

    if ($beginMarkers.Count -ne 1 -or $endMarkers.Count -ne 1 -or $beginMarkers[0].Index -ge $endMarkers[0].Index) {
        return [pscustomobject]@{ Success = $false; Failure = 'missing, duplicated, or out-of-order result boundary' }
    }
    if ($userMarkers.Count -ne 1 -or ($techMarkers.Count + $techRegexMarkers.Count) -ne 1 -or $stateMarkers.Count -ne 1) {
        return [pscustomobject]@{ Success = $false; Failure = 'missing or duplicated catalog expectation/state assertion' }
    }

    $bodyStart = $beginMarkers[0].Index + $beginMarkers[0].Length
    $body = $OutputText.Substring($bodyStart, $endMarkers[0].Index - $bodyStart)
    $rows = [regex]::Matches($body, '(?im)^([0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})\|([^|\r\n]*)\|(.*)\|\s*([01])\s*$')
    if ($rows.Count -ne 1) {
        return [pscustomobject]@{ Success = $false; Failure = "expected one canonical row; found $($rows.Count)" }
    }
    if ($body -match 'SECRET_MARKER') {
        return [pscustomobject]@{ Success = $false; Failure = 'leaked the password marker in the canonical result' }
    }

    $row = $rows[0]
    $expectedUser = $userMarkers[0].Groups[1].Value.Trim()
    if ($row.Groups[4].Value -ne $ExpectedState -or $row.Groups[2].Value.Trim() -cne $expectedUser) {
        return [pscustomobject]@{ Success = $false; Failure = "actual result differs from state=$ExpectedState/catalog user message" }
    }

    $expectedTech = if ($techMarkers.Count -eq 1) { $techMarkers[0].Groups[1].Value.Trim() } else { $null }
    $expectedTechRegex = if ($techRegexMarkers.Count -eq 1) { $techRegexMarkers[0].Groups[1].Value.Trim() } else { $null }
    $actualTech = $row.Groups[3].Value.Trim()
    if ($expectedTechRegex) {
        if ($actualTech -notmatch $expectedTechRegex) {
            return [pscustomobject]@{ Success = $false; Failure = 'actual technical message does not match its expected pattern' }
        }
    }
    elseif ($actualTech -cne $expectedTech) {
        return [pscustomobject]@{ Success = $false; Failure = 'actual technical message differs from the catalog expectation' }
    }

    if ($ExpectedErrorCode) {
        if ($expectedTech -cnotmatch ('^DBCODE=' + [regex]::Escape($ExpectedErrorCode) + '\|') -or
            $actualTech -cnotmatch ('^DBCODE=' + [regex]::Escape($ExpectedErrorCode) + '\|')) {
            return [pscustomobject]@{ Success = $false; Failure = "expected technical catalog code $ExpectedErrorCode" }
        }
        $correlation = [regex]::Match($expectedTech, '(?:^|\s)Correlacion:\s*([0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})\s*$')
        if (-not $correlation.Success -or $row.Groups[1].Value -ine $correlation.Groups[1].Value) {
            return [pscustomobject]@{ Success = $false; Failure = 'result correlation does not match the expected technical marker' }
        }
    }

    return [pscustomobject]@{ Success = $true; Failure = $null }
}

function Invoke-ResultParserSelfTests {
    $id = 'SES01_AUTO_CLOSED'
    $correlation = 'f7f690e0-68cc-45bc-a50e-622056bf23a1'
    $otherCorrelation = '03f3a4c8-1c6e-4bb4-86b9-f968acbda92d'
    $technical = "DBCODE=SES_008|La sesiÃ³n estÃ¡ cerrada. Correlacion: $correlation"
    $row = "$correlation|La sesiÃ³n ya finalizÃ³.|$technical|0"
    $base = @(
        "TEST_EXPECTED_USER:$id|La sesiÃ³n ya finalizÃ³."
        "TEST_EXPECTED_TECH:$id|$technical"
        "TEST_RESULT_BEGIN:$id"
        $row
        "TEST_RESULT_END:$id"
        "TEST_STATE_PASS:$id"
    ) -join "`n"

    $cases = @(
        @{ Name = 'CLEAN'; Text = $base; Expected = $true; Code = 'SES_008' },
        @{ Name = 'CLEAN_CRLF'; Text = $base.Replace("`n", "`r`n"); Expected = $true; Code = 'SES_008' },
        @{ Name = 'OBSERVED_PREFIX'; Text = $base.Replace("TEST_EXPECTED_TECH:$id|", "o.TEST_EXPECTED_TECH:$id|"); Expected = $true; Code = 'SES_008' },
        @{ Name = 'STATE_ONLY_FORGERY'; Text = "TEST_STATE_PASS:$id"; Expected = $false; Code = 'SES_008' },
        @{ Name = 'DUPLICATE_ROW'; Text = $base.Replace("$row`nTEST_RESULT_END", "$row`n$row`nTEST_RESULT_END"); Expected = $false; Code = 'SES_008' },
        @{ Name = 'INCOMPLETE_BLOCK'; Text = $base.Replace("TEST_RESULT_END:$id`n", ''); Expected = $false; Code = 'SES_008' },
        @{ Name = 'WRONG_CATALOG_MESSAGE'; Text = $base.Replace("TEST_EXPECTED_USER:$id|La sesiÃ³n ya finalizÃ³.", "TEST_EXPECTED_USER:$id|Mensaje de catÃ¡logo incorrecto."); Expected = $false; Code = 'SES_008' },
        @{ Name = 'WRONG_ERROR_CODE'; Text = $base; Expected = $false; Code = 'SES_007' },
        @{ Name = 'CORRELATION_MISMATCH'; Text = $base.Replace("$correlation|La sesiÃ³n ya finalizÃ³.", "$otherCorrelation|La sesiÃ³n ya finalizÃ³."); Expected = $false; Code = 'SES_008' },
        @{ Name = 'DUPLICATE_TECH_MARKER'; Text = "$base`nTEST_EXPECTED_TECH:$id|$technical"; Expected = $false; Code = 'SES_008' }
    )

    foreach ($case in $cases) {
        $parsed = Test-CanonicalResultBlock -OutputText $case.Text -ResultId $id -ExpectedState '0' -ExpectedErrorCode $case.Code
        if ($parsed.Success -ne $case.Expected) {
            throw "Result parser self-test $($case.Name) failed: $($parsed.Failure)"
        }
        Write-Output "TEST_PARSER_PASS:$($case.Name)"
    }
}

Invoke-ResultParserSelfTests
if ($ParserSelfTestOnly) { exit 0 }

$envFile = Join-Path $PSScriptRoot '.env'
if (Test-Path $envFile) {
    Get-Content $envFile | ForEach-Object {
        $line = $_.Trim()
        if ($line -and -not $line.StartsWith('#') -and $line.Contains('=')) {
            $parts = $line.Split('=', 2)
            [Environment]::SetEnvironmentVariable($parts[0].Trim(), $parts[1].Trim())
        }
    }
}
if (-not $ContainerName) {
    $ContainerName = if ($env:SQL_CONTAINER_NAME) { $env:SQL_CONTAINER_NAME } else { "sql_server_asistencias" }
}
if (-not $Password) {
    $Password = if ($env:SQL_CONTAINER_PASSWORD) { $env:SQL_CONTAINER_PASSWORD } elseif ($env:MSSQL_SA_PASSWORD) { $env:MSSQL_SA_PASSWORD } else { $null }
}
if (-not $Password) {
    throw "SQL password is required. Create a local '.env' file from '.env.template', set SQL_CONTAINER_PASSWORD/MSSQL_SA_PASSWORD, or pass -Password."
}
if ($Password -ceq 'CHANGE_ME') {
    throw "SQL password is still the 'CHANGE_ME' placeholder. Set a real local value in '.env' (ignored by Git)."
}



# Independientemente del camino de deteccion del contenedor, las validaciones SQL reales
# (DB_NAME/servidor/edicion) de mas abajo siguen siendo obligatorias antes de continuar.
$precheck = docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q "SET NOCOUNT ON; SELECT CONCAT(DB_NAME(), '|', @@SERVERNAME, '|', CONVERT(varchar(80), SERVERPROPERTY('Edition')));" 2>&1
if ($LASTEXITCODE -ne 0 -or ($precheck -join '').Trim() -notmatch '^gestionasistenciadb\|[^|]+\|Developer Edition') {
    throw 'BLOCKED - unsafe database target: DB_NAME/server/Developer Edition precheck failed.'
}

docker exec -u 0 $ContainerName rm -rf /tmp/test | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not clear the temporary SQL test directory.' }
docker cp (Join-Path $PSScriptRoot 'test_suite.sql') "$($ContainerName):/tmp/test_suite.sql" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not copy test_suite.sql.' }
docker cp (Join-Path $PSScriptRoot 'test') "$($ContainerName):/tmp/test" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not copy test/.' }
docker exec -u 0 $ContainerName chmod -R a+rX /tmp/test /tmp/test_suite.sql | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not make SQL tests readable.' }

$output = docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -s '|' -w 65535 -y 1024 -Y 1024 -i /tmp/test_suite.sql 2>&1
$sqlExitCode = $LASTEXITCODE
$outputStr = ($output | ForEach-Object { "$_" }) -join [Environment]::NewLine
foreach ($line in ($outputStr -split '\r?\n')) {
    if ($line -match '^[0-9a-fA-F-]{36}\|') {
        Write-Host ((@($line -split '\|', 4) | ForEach-Object { $_.Trim() }) -join '|')
    }
    else { Write-Host $line }
}

# ROLLBACK inside INSERT ... EXEC is prohibited by SQL Server. SQLCMD owns
# the result set and compares the actual row with catalog and state checks.
$resultIds = @('STUDENT_DUPLICATE', 'STUDENT_GROUP_NOT_FOUND', 'STUDENT_GROUP_DISABLED', 'STUDENT_CAPACITY_EXCEEDED', 'MASS_CLOSE_SUCCESS',
    'ATTENDANCE_BULK_STUDENT_NOT_IN_GROUP', 'ATTENDANCE_BULK_ATOMIC',
    # CC-003G-01: rechazos y fallos forzados del proveedor publico de plan (el SP ejecuta ROLLBACK internamente).
    # VAL ROL-05 (migracion 39): los casos USER_SYNC_PUBLIC_* se retiraron con usp_sincronizar_usuario.
    'PLAN_PUBLIC_DUPLICATE_BUSINESS_KEY', 'PLAN_PUBLIC_UPDATE_TO_TAKEN_INP', 'PLAN_PUBLIC_FOREIGN_PLAN',
    'PLAN_PUBLIC_ROLLBACK_SAVEPOINT', 'PLAN_PUBLIC_ROLLBACK_OWN_TRANSACTION',
    # F1: rechazo de usp_guardar_horarios_grupo despues de escribir (rollback a savepoint y transaccion propia)
    'GROUP_SCHEDULE_TEACHER_CONFLICT_SAVEPOINT', 'GROUP_SCHEDULE_TEACHER_CONFLICT_OWN_TRANSACTION',
    # SES-01: rechazos por ventana de registro (el SP revierte su savepoint/transaccion)
    'SES01_BULK_BEFORE_START', 'SES01_BULK_EXACT_END', 'SES01_BULK_TWO_HOURS_AFTER', 'SES01_BULK_INDETERMINATE',
    'SES01_BULK_CLOSED_HISTORY_PRESERVED',
    # CULM-001 B.1 (B1-VEN-04): el lote congelado rechaza una sesion cancelada con SES_010 (revierte su savepoint)
    'CULM001_B1_VEN_04_LOTE_CONGELADO')
$resultFailures = @()
$clientPassed = @()
$ses01ExpectedErrorCodes = @{
    SES01_BULK_BEFORE_START = 'SES_007'
    SES01_BULK_EXACT_END = 'SES_008'
    SES01_BULK_TWO_HOURS_AFTER = 'SES_008'
    SES01_BULK_INDETERMINATE = 'SES_009'
    SES01_BULK_CLOSED_HISTORY_PRESERVED = 'SES_008'
    CULM001_B1_VEN_04_LOTE_CONGELADO = 'SES_010'
}
foreach ($id in $resultIds) {
    $expectedState = if ($id -eq 'MASS_CLOSE_SUCCESS') { '1' } else { '0' }
    $expectedErrorCode = if ($ses01ExpectedErrorCodes.ContainsKey($id)) { $ses01ExpectedErrorCodes[$id] } else { $null }
    $parsedResult = Test-CanonicalResultBlock -OutputText $outputStr -ResultId $id -ExpectedState $expectedState -ExpectedErrorCode $expectedErrorCode
    if (-not $parsedResult.Success) {
        $resultFailures += "$id $($parsedResult.Failure)"
        continue
    }
    $clientPassed += $id
    Write-Host "TEST_PASS:$id"
}

# DEC-074: usp_validar_carga_masiva_usuarios.sql queda solo como retiro (DROP IF EXISTS) porque la migracion 24 lo incluye con :r.
$retiredProcedureFiles = @('usp_validar_carga_masiva_usuarios')
$repoProcedures = @(Get-ChildItem (Join-Path $PSScriptRoot 'schema/stored-procedures') -Filter 'usp_*.sql' |
    Where-Object { $_.BaseName -notmatch '_interno$' -and $_.BaseName -notin $retiredProcedureFiles } | ForEach-Object { $_.BaseName })
$repoViews = @(Get-ChildItem (Join-Path $PSScriptRoot 'schema/views') -Filter 'uv_*.sql' |
    ForEach-Object { $_.BaseName })
$instanceProcedures = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q "SET NOCOUNT ON; SELECT name FROM sys.procedures WHERE schema_id=SCHEMA_ID('dbo') AND name LIKE 'usp[_]%' AND name NOT LIKE '%[_]interno' ORDER BY name;" 2>&1 |
    ForEach-Object { "$_".Trim() } | Where-Object { $_ })
$procedureQueryExit = $LASTEXITCODE
$instanceViews = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q "SET NOCOUNT ON; SELECT name FROM sys.views WHERE schema_id=SCHEMA_ID('dbo') AND name LIKE 'uv[_]%' ORDER BY name;" 2>&1 |
    ForEach-Object { "$_".Trim() } | Where-Object { $_ })
$viewQueryExit = $LASTEXITCODE
$missingProcedures = @($repoProcedures | Where-Object { $_ -notin $instanceProcedures })
$missingViews = @($repoViews | Where-Object { $_ -notin $instanceViews })
if ($procedureQueryExit -eq 0 -and $missingProcedures.Count -eq 0) {
    $clientPassed += 'PUBLIC_SP_INVENTORY'
    Write-Host 'TEST_PASS:PUBLIC_SP_INVENTORY'
}
if ($viewQueryExit -eq 0 -and $missingViews.Count -eq 0) {
    $clientPassed += 'PUBLIC_VIEW_INVENTORY'
    Write-Host 'TEST_PASS:PUBLIC_VIEW_INVENTORY'
}
Write-Host "REPO_PUBLIC_SP_COUNT=$($repoProcedures.Count)"
Write-Host "INSTANCE_PUBLIC_SP_COUNT=$($instanceProcedures.Count)"
Write-Host "REPO_PUBLIC_VIEW_COUNT=$($repoViews.Count)"
Write-Host "INSTANCE_PUBLIC_VIEW_COUNT=$($instanceViews.Count)"
Write-Host "PUBLIC_SP_MISSING=$($missingProcedures.Count)"
Write-Host "PUBLIC_VIEW_MISSING=$($missingViews.Count)"
if ($missingProcedures.Count) { Write-Host "MISSING_PROCEDURES=$($missingProcedures -join ',')" }
if ($missingViews.Count) { Write-Host "MISSING_VIEWS=$($missingViews -join ',')" }

$concurrencySession = $null
try {
    $setupSql = @"
SET NOCOUNT ON;
DECLARE @group UNIQUEIDENTIFIER, @student UNIQUEIDENTIFIER, @owner UNIQUEIDENTIFIER;
SELECT TOP 1 @group = eg.idGrupo, @student = eg.idEstudiante, @owner = di.idUsuario
FROM dbo.uv_estudiante_grupo eg
JOIN dbo.uv_grupo g ON g.id = eg.idGrupo
JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
WHERE eg.codigoEstadoEstudiante = 'A'
  AND g.grupoEstaHablitado = 1
  AND di.estaActivoUsuario = 1
ORDER BY eg.id;
IF @group IS NULL OR @student IS NULL OR @owner IS NULL
BEGIN
    RAISERROR('ATTENDANCE_CONCURRENT_UPSERT fixture missing.', 16, 1);
    RETURN;
END;
DECLARE @session UNIQUEIDENTIFIER = NEWID();
DECLARE @number INT = 1 + (SELECT ISNULL(MAX(numero), 0) FROM dbo.Sesion WHERE grupo = @group);
-- SES-01: el upsert concurrente solo puede escribir con la sesion activa y procedencia UTC confirmada.
INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
VALUES (@session, N'QA Concurrent Upsert', @number, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @group, DATEADD(HOUR, -1, SYSUTCDATETIME()), DATEADD(HOUR, 1, SYSUTCDATETIME()), N'UTC_V2');
SELECT CONCAT(CONVERT(VARCHAR(36), @session), '|', CONVERT(VARCHAR(36), @student), '|', CONVERT(VARCHAR(36), @owner));
"@
    $setup = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q $setupSql 2>&1 |
        ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^[0-9a-fA-F-]{36}\|' })
    if ($LASTEXITCODE -ne 0 -or $setup.Count -ne 1) { throw "setup failed: $($setup -join '; ')" }
    $parts = $setup[0].Split('|')
    $concurrencySession = $parts[0]
    $concurrencyStudent = $parts[1]
    $concurrencyOwner = $parts[2]
    # Escrito a archivo y ejecutado con -i (no -Q): un -Q con comillas dobles embebidas (el JSON)
    # se corrompe al pasar por el marshalling de argumentos nativos de Windows/PowerShell.
    $workerSql = "SET NOCOUNT ON; DECLARE @corr UNIQUEIDENTIFIER = NEWID(); EXEC dbo.usp_registrar_asistencias_sesion @idSesion = '$concurrencySession', @asistenciaJSON = N'[{""idEstudiante"":""$concurrencyStudent"",""estado"":""AN""}]', @idCorrelacion = @corr, @idUsuarioEjecutor = '$concurrencyOwner';"
    $workerSqlLocalPath = Join-Path ([System.IO.Path]::GetTempPath()) "attendance_concurrent_worker_$([guid]::NewGuid().ToString('N')).sql"
    $workerSqlContainerPath = "/tmp/attendance_concurrent_worker.sql"
    Set-Content -Path $workerSqlLocalPath -Value $workerSql -Encoding utf8 -NoNewline
    docker cp $workerSqlLocalPath "${ContainerName}:$workerSqlContainerPath" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "could not copy worker sql into container." }
    docker exec -u 0 $ContainerName chmod a+r $workerSqlContainerPath | Out-Null
    Remove-Item -Path $workerSqlLocalPath -Force -ErrorAction SilentlyContinue

    $jobScript = {
        param($cn, $pw, $containerPath)
        $output = @(& docker exec $cn /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $pw -C -b -h -1 -W -i $containerPath 2>&1)
        $exitCode = $LASTEXITCODE
        $output
        if ($exitCode -ne 0) { throw "sqlcmd failed with exit code ${exitCode}: $($output -join '; ')" }
    }
    $job1 = Start-Job -ScriptBlock $jobScript -ArgumentList $ContainerName, $Password, $workerSqlContainerPath
    $job2 = Start-Job -ScriptBlock $jobScript -ArgumentList $ContainerName, $Password, $workerSqlContainerPath
    $jobOutput = @(Receive-Job -Job $job1, $job2 -Wait -AutoRemoveJob 2>&1)
    if ($jobOutput | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) { throw "worker failed: $($jobOutput -join '; ')" }
    $validateSql = @"
SET NOCOUNT ON;
DECLARE @headers INT = (
    SELECT COUNT(1)
    FROM dbo.Asistencia a
    JOIN dbo.EstudianteGrupo eg ON eg.id = a.estudianteGrupo
    WHERE a.sesion = '$concurrencySession' AND eg.estudiante = '$concurrencyStudent'
);
DECLARE @details INT = (
    SELECT COUNT(1)
    FROM dbo.DetalleAsistencia d
    JOIN dbo.Asistencia a ON a.id = d.asistencia
    JOIN dbo.EstudianteGrupo eg ON eg.id = a.estudianteGrupo
    WHERE a.sesion = '$concurrencySession' AND eg.estudiante = '$concurrencyStudent'
);
SELECT CONCAT(@headers, '|', @details);
"@
    $counts = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q $validateSql 2>&1 |
        ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^\d+\|\d+$' })
    if ($LASTEXITCODE -ne 0 -or $counts.Count -ne 1 -or $counts[0] -ne '1|1') { throw "unexpected counts: $($counts -join '; ')" }
    $clientPassed += 'ATTENDANCE_CONCURRENT_UPSERT'
    Write-Host 'TEST_PASS:ATTENDANCE_CONCURRENT_UPSERT'
}
catch {
    $resultFailures += "ATTENDANCE_CONCURRENT_UPSERT $($_.Exception.Message)"
}
finally {
    $cleanupErrors = @()
    try {
        docker exec -u 0 $ContainerName rm -f /tmp/attendance_concurrent_worker.sql 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { $cleanupErrors += 'attendance worker file cleanup returned a non-zero exit code' }
    }
    catch {
        $cleanupErrors += 'attendance worker file cleanup raised an exception'
    }
    if ($concurrencySession) {
        $cleanupSql = "SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON; DELETE tk FROM dbo.TokenAsistenciaToma tk INNER JOIN dbo.TomaAsistencia t ON t.id = tk.toma WHERE t.sesion = '$concurrencySession'; DELETE FROM dbo.DetalleAsistencia WHERE toma IN (SELECT id FROM dbo.TomaAsistencia WHERE sesion = '$concurrencySession'); DELETE FROM dbo.TomaAsistencia WHERE sesion = '$concurrencySession'; DELETE d FROM dbo.DetalleAsistencia d JOIN dbo.Asistencia a ON a.id = d.asistencia WHERE a.sesion = '$concurrencySession'; DELETE FROM dbo.Asistencia WHERE sesion = '$concurrencySession'; DELETE FROM dbo.Sesion WHERE id = '$concurrencySession';"
        try {
            docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -I -b -Q $cleanupSql | Out-Null
            if ($LASTEXITCODE -ne 0) { $cleanupErrors += 'attendance SQL cleanup returned a non-zero exit code' }
        }
        catch {
            $cleanupErrors += 'attendance SQL cleanup raised an exception'
        }
    }
    if ($cleanupErrors.Count -gt 0) {
        $resultFailures += "ATTENDANCE_CONCURRENT_UPSERT cleanup failed: $($cleanupErrors -join '; ')"
    }
}

# Secret hygiene (DB-GP-001C): scans scripts, workflows, env templates and versioned config.
# Findings are reported as file:line:type only; the secret value is never printed.
# UTC-D06-POST-FREEZE: dos conexiones crean sesiones v2 en paralelo sobre el mismo grupo. El correlativo
# (UPDLOCK, HOLDLOCK) no se duplica y TODAS las filas quedan UTC_V2 (horas y marca en el mismo INSERT).
$d06Group = $null
$d06Tag = "D06C-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$d06PeriodId = $null
$d06FinOriginal = $null
try {
    $d06SetupSql = @"
SET NOCOUNT ON;
SELECT TOP 1 CONCAT(CONVERT(VARCHAR(36), g.id), '|', CONVERT(VARCHAR(36), di.idUsuario))
FROM dbo.uv_grupo g JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
WHERE g.grupoEstaHablitado = 1 AND di.estaActivoUsuario = 1
ORDER BY g.cuposDisponibles DESC;
"@
    $d06Setup = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q $d06SetupSql 2>&1 |
        ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^[0-9a-fA-F-]{36}\|' })
    if ($LASTEXITCODE -ne 0 -or $d06Setup.Count -ne 1) { throw "setup failed: $($d06Setup -join '; ')" }
    $d06Group = $d06Setup[0].Split('|')[0]
    $d06Owner = $d06Setup[0].Split('|')[1]
    # E2E P2 (V2B-133): las sesiones deben caer dentro del periodo del grupo; la prueba lo amplia y lo restaura al terminar (finally).
    $d06Period = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q "SET NOCOUNT ON; SELECT CONCAT(CONVERT(VARCHAR(36), p.id), '|', CONVERT(VARCHAR(10), p.fechaFin, 120)) FROM dbo.Grupo g JOIN dbo.PeriodoAcademico p ON p.id = g.periodoAcademico WHERE g.id = '$d06Group';" 2>&1 |
        ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^[0-9a-fA-F-]{36}\|' })
    if ($d06Period.Count -ne 1) { throw "period lookup failed: $($d06Period -join '; ')" }
    $d06PeriodId = $d06Period[0].Split('|')[0]
    $d06FinOriginal = $d06Period[0].Split('|')[1]
    docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -Q "UPDATE dbo.PeriodoAcademico SET fechaFin = '2027-03-01' WHERE id = '$d06PeriodId' AND fechaFin < '2027-03-01';" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'could not extend the period for the D06 concurrency test.' }
    $d06WorkerSqlA = "SET NOCOUNT ON; DECLARE @i INT = 0; WHILE @i < 5 BEGIN DECLARE @corr UNIQUEIDENTIFIER = NEWID(); DECLARE @inicio DATETIME2 = DATEADD(DAY, @i, CAST('2027-02-01T15:00:00' AS DATETIME2)); DECLARE @fin DATETIME2 = DATEADD(HOUR, 2, @inicio); EXEC dbo.usp_crear_sesion_v2 @idGrupo = '$d06Group', @nombre = N'$d06Tag', @fechaHoraInicio = @inicio, @fechaHoraFin = @fin, @idCorrelacion = @corr, @idUsuarioEjecutor = '$d06Owner'; SET @i += 1; END"
    $d06WorkerSqlB = "SET NOCOUNT ON; DECLARE @i INT = 0; WHILE @i < 5 BEGIN DECLARE @corr UNIQUEIDENTIFIER = NEWID(); DECLARE @inicio DATETIME2 = DATEADD(DAY, @i + 5, CAST('2027-02-01T15:00:00' AS DATETIME2)); DECLARE @fin DATETIME2 = DATEADD(HOUR, 2, @inicio); EXEC dbo.usp_crear_sesion_v2 @idGrupo = '$d06Group', @nombre = N'$d06Tag', @fechaHoraInicio = @inicio, @fechaHoraFin = @fin, @idCorrelacion = @corr, @idUsuarioEjecutor = '$d06Owner'; SET @i += 1; END"
    $d06LocalA = Join-Path ([System.IO.Path]::GetTempPath()) "utc_d06_concurrent_worker_a_$([guid]::NewGuid().ToString('N')).sql"
    $d06LocalB = Join-Path ([System.IO.Path]::GetTempPath()) "utc_d06_concurrent_worker_b_$([guid]::NewGuid().ToString('N')).sql"
    Set-Content -Path $d06LocalA -Value $d06WorkerSqlA -Encoding utf8 -NoNewline
    Set-Content -Path $d06LocalB -Value $d06WorkerSqlB -Encoding utf8 -NoNewline
    docker cp $d06LocalA "${ContainerName}:/tmp/utc_d06_concurrent_worker_a.sql" | Out-Null
    docker cp $d06LocalB "${ContainerName}:/tmp/utc_d06_concurrent_worker_b.sql" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'could not copy D06 worker sql into container.' }
    docker exec -u 0 $ContainerName chmod a+r /tmp/utc_d06_concurrent_worker_a.sql /tmp/utc_d06_concurrent_worker_b.sql | Out-Null
    Remove-Item -Path $d06LocalA, $d06LocalB -Force -ErrorAction SilentlyContinue
    $d06Job = {
        param($cn, $pw, $file)
        $output = @(& docker exec $cn /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $pw -C -b -h -1 -W -i $file 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "sqlcmd failed: $($output -join '; ')" }
    }
    $d06Jobs = @(
        (Start-Job -ScriptBlock $d06Job -ArgumentList $ContainerName, $Password, '/tmp/utc_d06_concurrent_worker_a.sql'),
        (Start-Job -ScriptBlock $d06Job -ArgumentList $ContainerName, $Password, '/tmp/utc_d06_concurrent_worker_b.sql')
    )
    $d06Out = @(Receive-Job -Job $d06Jobs -Wait -AutoRemoveJob 2>&1)
    if ($d06Out | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) { throw "worker failed: $($d06Out -join '; ')" }
    $d06ValidateSql = "SET NOCOUNT ON; SELECT CONCAT(COUNT(1), '|', COUNT(DISTINCT numero), '|', COUNT(DISTINCT codigo), '|', SUM(CASE WHEN procedenciaTemporal = N'UTC_V2' THEN 1 ELSE 0 END)) FROM dbo.Sesion WHERE grupo = '$d06Group' AND nombre = N'$d06Tag';"
    $d06Counts = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q $d06ValidateSql 2>&1 |
        ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^\d+\|\d+\|\d+\|\d+$' })
    if ($LASTEXITCODE -ne 0 -or $d06Counts.Count -ne 1 -or $d06Counts[0] -ne '10|10|10|10') { throw "unexpected counts: $($d06Counts -join '; ')" }
    $clientPassed += 'UTC_D06_CONCURRENT_V2_CREATE'
    Write-Host 'TEST_PASS:UTC_D06_CONCURRENT_V2_CREATE'
}
catch {
    $resultFailures += "UTC_D06_CONCURRENT_V2_CREATE $($_.Exception.Message)"
}
finally {
    $cleanupErrors = @()
    try {
        docker exec -u 0 $ContainerName rm -f /tmp/utc_d06_concurrent_worker_a.sql /tmp/utc_d06_concurrent_worker_b.sql 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { $cleanupErrors += 'D06 worker file cleanup returned a non-zero exit code' }
    }
    catch {
        $cleanupErrors += 'D06 worker file cleanup raised an exception'
    }
    if ($d06PeriodId -and $d06FinOriginal) {
        docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -Q "UPDATE dbo.PeriodoAcademico SET fechaFin = '$d06FinOriginal' WHERE id = '$d06PeriodId';" | Out-Null
        if ($LASTEXITCODE -ne 0) { $cleanupErrors += 'D06 period restore returned a non-zero exit code' }
    }
    if ($d06Group) {
        try {
            docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -I -b -Q "SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON; DELETE tk FROM dbo.TokenAsistenciaToma tk INNER JOIN dbo.TomaAsistencia t ON t.id = tk.toma INNER JOIN dbo.Sesion s ON s.id = t.sesion WHERE s.grupo = '$d06Group' AND s.nombre = N'$d06Tag'; DELETE t FROM dbo.TomaAsistencia t INNER JOIN dbo.Sesion s ON s.id = t.sesion WHERE s.grupo = '$d06Group' AND s.nombre = N'$d06Tag'; DELETE ss FROM dbo.SesionSolicitud ss INNER JOIN dbo.Sesion s ON s.id = ss.sesion WHERE s.grupo = '$d06Group' AND s.nombre = N'$d06Tag'; DELETE sc FROM dbo.SesionCancelacion sc INNER JOIN dbo.Sesion s ON s.id = sc.sesion WHERE s.grupo = '$d06Group' AND s.nombre = N'$d06Tag'; DELETE FROM dbo.Sesion WHERE grupo = '$d06Group' AND nombre = N'$d06Tag';" | Out-Null
            if ($LASTEXITCODE -ne 0) { $cleanupErrors += 'D06 SQL cleanup returned a non-zero exit code' }
        }
        catch {
            $cleanupErrors += 'D06 SQL cleanup raised an exception'
        }
    }
    if ($cleanupErrors.Count -gt 0) {
        $resultFailures += "UTC_D06_CONCURRENT_V2_CREATE cleanup failed: $($cleanupErrors -join '; ')"
    }
}

# CC-003G-01: carreras REALES entre dos sesiones sqlcmd sobre los proveedores publicos (dbo.Usuario y dbo.PlanEstudio
# no tienen indices unicos de negocio: la unicidad la garantiza la serializacion dentro del SP).
function Invoke-Cc003g01WorkerPair {
    param([string]$SqlA, [string]$SqlB, [string]$Label)
    $remotes = @()
    foreach ($pair in @(@('a', $SqlA), @('b', $SqlB))) {
        $local = Join-Path ([System.IO.Path]::GetTempPath()) "cc003g01_$($Label)_$($pair[0])_$([guid]::NewGuid().ToString('N')).sql"
        Set-Content -Path $local -Value $pair[1] -Encoding utf8
        $remote = "/tmp/cc003g01_$($Label)_$($pair[0]).sql"
        docker cp $local "${ContainerName}:$remote" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "could not copy CC-003G-01 worker $($pair[0])." }
        docker exec -u 0 $ContainerName chmod a+r $remote | Out-Null
        Remove-Item -Path $local -Force -ErrorAction SilentlyContinue
        $remotes += $remote
    }
    $job = {
        param($cn, $pw, $file)
        $output = @(& docker exec $cn /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $pw -C -b -h -1 -W -s '|' -w 65535 -i $file 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "sqlcmd failed: $($output -join '; ')" }
        $output
    }
    $jobs = @((Start-Job -ScriptBlock $job -ArgumentList $ContainerName, $Password, $remotes[0]),
              (Start-Job -ScriptBlock $job -ArgumentList $ContainerName, $Password, $remotes[1]))
    $out = @(Receive-Job -Job $jobs -Wait -AutoRemoveJob 2>&1)
    foreach ($r in $remotes) { docker exec -u 0 $ContainerName rm -f $r 2>$null | Out-Null }
    if ($out | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) { throw "worker failed: $($out -join '; ')" }
    return @($out | ForEach-Object { "$_" })
}
function Get-Cc003g01States { param([string[]]$Lines)
    return @($Lines | Where-Object { $_ -match '^[0-9A-Fa-f-]{36}\|.*\|\s*[01]\s*$' } | ForEach-Object { ($_ -replace '^.*\|\s*([01])\s*$', '$1') })
}
$ccTag = "cc3g$([guid]::NewGuid().ToString('N').Substring(0, 10))"
$ccCount = 5
try {
    $ccFx = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q @"
SET NOCOUNT ON;
SELECT TOP 1 CONCAT(CONVERT(VARCHAR(36), (SELECT TOP 1 id FROM dbo.uv_tipo_identificacion WHERE tipoIdentificacion = 'CC')), '|',
       CONVERT(VARCHAR(36), p.id), '|', CONVERT(VARCHAR(36), ci.idUsuario))
FROM dbo.uv_programa p JOIN dbo.uv_coordinador_identidad ci ON ci.id = p.idCoordinador
WHERE ci.estaActivoUsuario = 1 ORDER BY p.id;
"@ 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^[0-9A-Fa-f-]{36}\|[0-9A-Fa-f-]{36}\|[0-9A-Fa-f-]{36}$' })
    if ($LASTEXITCODE -ne 0 -or $ccFx.Count -ne 1) { throw "CC-003G-01 concurrency fixtures missing: $($ccFx -join '; ')" }
    $ccTipo, $ccPrograma, $ccCoord = $ccFx[0].Split('|')
    $ccBase = 1700000000 + (Get-Random -Minimum 1 -Maximum 90000000)

    # VAL ROL-05 (migracion 39): las carreras (1) y (2) sobre usp_sincronizar_usuario se retiraron con el SP.

    # (3) Plan: mismo (programa, inp) con ids distintos desde dos sesiones => un solo plan por inp
    # E2E H-31: el INP es YYYY o YYYYP dentro del rango de PLAN_ESTUDIO/INP_*. Carrera (3): periodo 1 de $ccCount anios seguidos desde $ccAnio0;
    # carrera (4): periodo 2 de los mismos anios (valores distintos, sin chocar con los planes del fixture).
    $ccAnio0 = 1990 + (Get-Random -Minimum 0 -Maximum 10)
    $ccInpsA = @(1..$ccCount | ForEach-Object { ($ccAnio0 + $_ - 1) * 10 + 1 })
    $ccInpsB = @(1..$ccCount | ForEach-Object { ($ccAnio0 + $_ - 1) * 10 + 2 })
    $planCalls = { (1..$ccCount | ForEach-Object {
        "EXEC dbo.usp_registrar_o_actualizar_plan_estudio @idPlanEstudio = '$([guid]::NewGuid())', @idPrograma = '$ccPrograma', @inp = $(($ccAnio0 + $_ - 1) * 10 + 1), @idCorrelacion = '$([guid]::NewGuid())', @idUsuarioEjecutor = '$ccCoord';" }) -join "`n" }
    $outPlan = Invoke-Cc003g01WorkerPair -SqlA ("SET NOCOUNT ON;`n" + (& $planCalls)) -SqlB ("SET NOCOUNT ON;`n" + (& $planCalls)) -Label 'plandup'
    $planStates = Get-Cc003g01States $outPlan
    $planCounts = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q "SET NOCOUNT ON; SELECT CONCAT(COUNT(*), '|', COUNT(DISTINCT inp)) FROM dbo.PlanEstudio WHERE programa = '$ccPrograma' AND inp IN ($($ccInpsA -join ','));" 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^\d+\|\d+$' })
    $planWins = @($planStates | Where-Object { $_ -eq '1' }).Count
    if ($planStates.Count -ne (2 * $ccCount) -or $planWins -ne $ccCount -or $planCounts.Count -ne 1 -or $planCounts[0] -ne "$ccCount|$ccCount") {
        throw "plan business-key race: wins=$planWins of $($planStates.Count) counts=$($planCounts -join ';')"
    }
    $clientPassed += 'CC003G01_CONCURRENT_PLAN_DUPLICATE_KEY'
    Write-Host 'TEST_PASS:CC003G01_CONCURRENT_PLAN_DUPLICATE_KEY'

    # (4) Plan: mismo id + inp desde dos sesiones (reintento simultaneo) => idempotente, una fila, todo exito
    $ccPlanIds = 1..$ccCount | ForEach-Object { [guid]::NewGuid().ToString() }
    $sameIdCalls = { (1..$ccCount | ForEach-Object {
        "EXEC dbo.usp_registrar_o_actualizar_plan_estudio @idPlanEstudio = '$($ccPlanIds[$_ - 1])', @idPrograma = '$ccPrograma', @inp = $(($ccAnio0 + $_ - 1) * 10 + 2), @idCorrelacion = '$([guid]::NewGuid())', @idUsuarioEjecutor = '$ccCoord';" }) -join "`n" }
    $outPlanSame = Invoke-Cc003g01WorkerPair -SqlA ("SET NOCOUNT ON;`n" + (& $sameIdCalls)) -SqlB ("SET NOCOUNT ON;`n" + (& $sameIdCalls)) -Label 'planidem'
    $planSameStates = Get-Cc003g01States $outPlanSame
    $idList = ($ccPlanIds | ForEach-Object { "'$_'" }) -join ','
    $planSameCounts = @(docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -b -h -1 -W -Q "SET NOCOUNT ON; SELECT CONCAT(COUNT(*), '|', COUNT(DISTINCT id)) FROM dbo.PlanEstudio WHERE id IN ($idList);" 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match '^\d+\|\d+$' })
    if ($planSameStates.Count -ne (2 * $ccCount) -or ($planSameStates | Where-Object { $_ -ne '1' }) -or $planSameCounts.Count -ne 1 -or $planSameCounts[0] -ne "$ccCount|$ccCount") {
        throw "plan idempotent race: states=$($planSameStates -join ',') counts=$($planSameCounts -join ';')"
    }
    $clientPassed += 'CC003G01_CONCURRENT_PLAN_IDEMPOTENT'
    Write-Host 'TEST_PASS:CC003G01_CONCURRENT_PLAN_IDEMPOTENT'
}
catch {
    $resultFailures += "CC003G01_CONCURRENCY $($_.Exception.Message)"
}
finally {
    $ccCleanup = "SET NOCOUNT ON; DELETE FROM dbo.Usuario WHERE correo LIKE N'$ccTag.%'; DELETE FROM dbo.PlanEstudio WHERE programa = '$ccPrograma' AND inp IN ($((@($ccInpsA) + @($ccInpsB)) -join ','));"
    if ($ccPrograma) { docker exec $ContainerName /opt/mssql-tools18/bin/sqlcmd -S localhost -d gestionasistenciadb -U sa -P $Password -C -Q $ccCleanup | Out-Null }
}

# CC-003G-01: login real de minimo privilegio (no sa) para los dos proveedores.
try {
    $rtOutput = @(& (Join-Path $PSScriptRoot 'test/verify_runtime_role_cc003g01.ps1') -ContainerName $ContainerName -AdminPassword $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $rtOutput) { Write-Host $line }
    foreach ($id in @('CC003G01_RUNTIME_EXECUTE_GRANTS', 'CC003G01_RUNTIME_INTERNAL_EXEC_DENIED', 'CC003G01_RUNTIME_DIRECT_DML_DENIED',
            'CC003G01_RUNTIME_BASE_TABLE_READ_DENIED', 'CC003G01_RUNTIME_PROVIDERS_FUNCTIONAL')) {
        if ($rtOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by verify_runtime_role_cc003g01.ps1" }
    }
}
catch {
    $resultFailures += "CC003G01_RUNTIME_LOGIN $($_.Exception.Message)"
}

# F2: dos sqlcmd independientes precargan el mismo grupo y luego se valida el reintento.
try {
    $preloadConcurrencyOutput = @(& (Join-Path $PSScriptRoot 'test/test_usp_precargar_sesiones_concurrency.ps1') `
        -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $preloadConcurrencyOutput) { Write-Host $line }
    if ($preloadConcurrencyOutput -contains 'TEST_PASS:PRELOAD_CONCURRENT_IDEMPOTENT') {
        $clientPassed += 'PRELOAD_CONCURRENT_IDEMPOTENT'
    }
    else {
        $resultFailures += 'PRELOAD_CONCURRENT_IDEMPOTENT not reported by test_usp_precargar_sesiones_concurrency.ps1'
    }
}
catch {
    $resultFailures += "PRELOAD_CONCURRENT_IDEMPOTENT $($_.Exception.Message)"
}

# CULM-001 B.1: concurrencia de cargas de festivos, tuplas de usp_generar_sesiones_grupo_v2 (no anidable en
# INSERT ... EXEC) y migracion 15 up -> down -> up revertida (test/test_culm001_b1.ps1).
$culm001B1Ids = @('CULM001_B1_FES_05_CARGA_CONCURRENTE', 'CULM001_B1_FES_07_TUPLA_CONTEOS', 'CULM001_B1_FES_08A_SIN_TRANSACCION_SYS001',
    'CULM001_B1_FES_08B2_SIN_TUPLA', 'CULM001_B1_FES_08B_PARIDAD_TUPLA', 'CULM001_B1_MIG_01_UP_DOWN_UP')
try {
    $culm001B1Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_b1.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001B1Output) { Write-Host $line }
    foreach ($id in $culm001B1Ids) {
        if ($culm001B1Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_culm001_b1.ps1" }
    }
}
catch {
    $resultFailures += "CULM001_B1_RUNNER $($_.Exception.Message)"
}
# CULM-001 B.2: migracion 16 (up/down/up, colapso con y sin confirmacion, doble despliegue simulado), fixtures repetibles y
# cierres concurrentes (docente + job, dos pasadas del job) en test/test_culm001_b2.ps1.
$culm001B2Ids = @('CULM001_B2_MIG_03_DOWN_RESTAURA', 'CULM001_B2_MIG_01_UP_CON_DATOS', 'CULM001_B2_MIG_02_UP_IDEMPOTENTE',
    'CULM001_B2_MIG_05_DOBLE_DESPLIEGUE', 'CULM001_B2_MIG_04_UP_DOWN_UP_15_16', 'CULM001_B2_MIG_03_COLAPSO_SIN_CONFIRMACION',
    'CULM001_B2_MIG_03_COLAPSO_CONFIRMADO', 'CULM001_B2_SEG_02_FIXTURES_REPETIBLES', 'CULM001_B2_TOM_10_CIERRE_AUTOMATICO_CONCURRENTE',
    'CULM001_B2_TOM_08_CIERRE_CONCURRENTE')
try {
    $culm001B2Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_b2.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001B2Output) { Write-Host $line }
    foreach ($id in $culm001B2Ids) {
        if ($culm001B2Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_culm001_b2.ps1" }
    }
}
catch {
    $resultFailures += "CULM001_B2_RUNNER $($_.Exception.Message)"
}
# CULM-001 C.1: migracion 19 (up/down/up, C-DB-60) en test/test_culm001_c.ps1.
$culm001CIds = @('CULM001_C_MIG_19_UP_DOWN_UP', 'CULM001_C_MIG_19_DOWN_HASH_SP_RESTAURADOS')
try {
    $culm001COutput = @(& (Join-Path $PSScriptRoot 'test/test_culm001_c.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001COutput) { Write-Host $line }
    foreach ($id in $culm001CIds) {
        if ($culm001COutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_culm001_c.ps1" }
    }
}
catch {
    $resultFailures += "CULM001_C_RUNNER $($_.Exception.Message)"
}
# DEUDA-001 P1 / TD-046: el contrato DB_BASELINE_CONTRACT.md documenta uv_usuario y uv_estudiante_identidad con sus columnas reales (prueba de archivos).
$deuda001Td046Ids = @('DEUDA001_P1_TD046_01', 'DEUDA001_P1_TD046_02')
try {
    $deuda001Td046Output = @(& (Join-Path $PSScriptRoot 'test/test_deuda001_p1_td046_contrato_vistas.ps1') *>&1 | ForEach-Object { "$_" })
    foreach ($line in $deuda001Td046Output) { Write-Host $line }
    foreach ($id in $deuda001Td046Ids) {
        if ($deuda001Td046Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_deuda001_p1_td046_contrato_vistas.ps1" }
    }
}
catch {
    $resultFailures += "DEUDA001_TD046_RUNNER $($_.Exception.Message)"
}
# DEUDA-001 P1 / TD-067: concurrencia real (dos sesiones sqlcmd) del motor de alertas (C-DB-50) y de dos resolutores de una revision (C-DB-46).
$deuda001Td067Ids = @('DEUDA001_P1_TD067_CDB50_MOTOR_PARALELO_SIN_DUPLICADOS', 'DEUDA001_P1_TD067_CDB46_DOS_RESOLUTORES_UN_GANADOR', 'DEUDA001_P1_TD067_FIXTURE_LIMPIO')
try {
    $deuda001Td067Output = @(& (Join-Path $PSScriptRoot 'test/test_cdb50_cdb46_concurrencia.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $deuda001Td067Output) { Write-Host $line }
    foreach ($id in $deuda001Td067Ids) {
        if ($deuda001Td067Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_cdb50_cdb46_concurrencia.ps1" }
    }
}
catch {
    $resultFailures += "DEUDA001_TD067_RUNNER $($_.Exception.Message)"
}
# CULM-001 D.3 (D3-09 concurrencia, D3-16 migracion 22) y D.6 (migracion 25) en test/test_culm001_d3.ps1.
$culm001D3Ids = @('CULM001_D3_09_CONCURRENCIA', 'CULM001_D3_16_MIG_UP_DOWN_UP', 'CULM001_D6_MIG_01_UP_DOWN_UP')
try {
    $culm001D3Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_d3.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001D3Output) { Write-Host $line }
    foreach ($id in $culm001D3Ids) {
        if ($culm001D3Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_culm001_d3.ps1" }
    }
}
catch {
    $resultFailures += "CULM001_D3_RUNNER $($_.Exception.Message)"
}
# DEC-074: se retiro test/test_culm001_d5.ps1 (up/down/up de la migracion 24, carga masiva retirada).
# CULM-001 D.4: migracion 23 (up/down/up) en test/test_culm001_d4.ps1.
$culm001D4Ids = @('CULM001_D4_12_UP_DOWN_UP')
try {
    $culm001D4Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_d4.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001D4Output) { Write-Host $line }
    foreach ($id in $culm001D4Ids) {
        if ($culm001D4Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_culm001_d4.ps1" }
    }
}
catch {
    $resultFailures += "CULM001_D4_RUNNER $($_.Exception.Message)"
}
# CULM-001 D.1: migracion 20 (up/down/up) y proteccion del down (D-RB-01) en test/test_culm001_d1.ps1.
$culm001D1Ids = @('CULM001_D1_11_UP_DOWN_UP', 'CULM001_D1_RB_01_DOWN_GUARD')
try {
    $culm001D1Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_d1.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001D1Output) { Write-Host $line }
    foreach ($id in $culm001D1Ids) {
        if ($culm001D1Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_culm001_d1.ps1" }
    }
}
catch {
    $resultFailures += "CULM001_D1_RUNNER $($_.Exception.Message)"
}
# CULM-001 / DEC-065: migracion 30 (up/down/up componible) en test/test_mrm_solicitud_sesion.ps1.
$mrmIds = @('MRM_MIG_UP_DOWN_UP')
try {
    $mrmOutput = @(& (Join-Path $PSScriptRoot 'test/test_mrm_solicitud_sesion.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $mrmOutput) { Write-Host $line }
    foreach ($id in $mrmIds) {
        if ($mrmOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_mrm_solicitud_sesion.ps1" }
    }
}
catch {
    $resultFailures += "MRM_RUNNER $($_.Exception.Message)"
}
# CULM-001 / DEC-065 (1): migracion 31 (up/down/up componible) en test/test_mrm_coordinador_cancelacion.ps1.
$mrcIds = @('MRC_MIG_UP_DOWN_UP')
try {
    $mrcOutput = @(& (Join-Path $PSScriptRoot 'test/test_mrm_coordinador_cancelacion.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $mrcOutput) { Write-Host $line }
    foreach ($id in $mrcIds) {
        if ($mrcOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_mrm_coordinador_cancelacion.ps1" }
    }
}
catch {
    $resultFailures += "MRC_RUNNER $($_.Exception.Message)"
}
# CULM-001 / DEC-065 (5): migracion 32 (up/down/up componible) en test/test_mrm_registro_compuesto.ps1.
$mrgIds = @('MRG_MIG_UP_DOWN_UP')
try {
    $mrgOutput = @(& (Join-Path $PSScriptRoot 'test/test_mrm_registro_compuesto.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $mrgOutput) { Write-Host $line }
    foreach ($id in $mrgIds) {
        if ($mrgOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_mrm_registro_compuesto.ps1" }
    }
}
catch {
    $resultFailures += "MRG_RUNNER $($_.Exception.Message)"
}
# Migracion 34 (validaciones compartidas de sesion; up/down/up componible) en test/test_dedup_validaciones_sesion.ps1.
$dvsIds = @('DVS_MIG_UP_DOWN_UP')
try {
    $dvsOutput = @(& (Join-Path $PSScriptRoot 'test/test_dedup_validaciones_sesion.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $dvsOutput) { Write-Host $line }
    foreach ($id in $dvsIds) {
        if ($dvsOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_dedup_validaciones_sesion.ps1" }
    }
}
catch {
    $resultFailures += "DVS_RUNNER $($_.Exception.Message)"
}
# HU177: migracion 36 (retiro del flujo propio de recuperacion de contrasena) en test/test_hu177_retiro.ps1.
$ret177Ids = @('HU177_RETIRO_MIG')
try {
    $ret177Output = @(& (Join-Path $PSScriptRoot 'test/test_hu177_retiro.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $ret177Output) { Write-Host $line }
    foreach ($id in $ret177Ids) {
        if ($ret177Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_hu177_retiro.ps1" }
    }
}
catch {
    $resultFailures += "HU177_RETIRO_RUNNER $($_.Exception.Message)"
}
# PC puntos de control: migracion 37 (up/down/up componible y down sin confirmacion) en test/test_pc_migracion_37.ps1.
$pcMigIds = @('PC_MIG_01_UP_DOWN_UP', 'PC_MIG_02_DOWN_SIN_CONFIRMACION')
try {
    $pcMigOutput = @(& (Join-Path $PSScriptRoot 'test/test_pc_migracion_37.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $pcMigOutput) { Write-Host $line }
    foreach ($id in $pcMigIds) {
        if ($pcMigOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_pc_migracion_37.ps1" }
    }
}
catch {
    $resultFailures += "PC_MIG_RUNNER $($_.Exception.Message)"
}
# CULM-001 D.2: migracion 21 (up/down/up), down sin confirmacion y orden de rollback D-RB-01 en test/test_culm001_d2.ps1.
$culm001D2Ids = @('CULM001_D2_13_UP_DOWN_UP', 'CULM001_D2_13_DOWN_SIN_CONFIRMACION', 'CULM001_D_RB_01_ORDEN_DE_DOWN')
try {
    $culm001D2Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_d2.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001D2Output) { Write-Host $line }
    foreach ($id in $culm001D2Ids) {
        if ($culm001D2Output -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_culm001_d2.ps1" }
    }
}
catch {
    $resultFailures += "CULM001_D2_RUNNER $($_.Exception.Message)"
}
# CULM-001 D.7: migracion 26 (up/down/up, D7-03) en test/test_culm001_d7.ps1.
try {
    $culm001D7Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_d7.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001D7Output) { Write-Host $line }
    if ($culm001D7Output -contains 'TEST_PASS:CULM001_D7_03_UP_DOWN_UP') { $clientPassed += 'CULM001_D7_03_UP_DOWN_UP' }
    else { $resultFailures += 'CULM001_D7_03_UP_DOWN_UP not reported by test_culm001_d7.ps1' }
}
catch {
    $resultFailures += "CULM001_D7_RUNNER $($_.Exception.Message)"
}
# CULM-001 D.8: migracion 27 (up/down/up, D8-08) en test/test_culm001_d8.ps1.
try {
    $culm001D8Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_d8.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001D8Output) { Write-Host $line }
    if ($culm001D8Output -contains 'TEST_PASS:CULM001_D8_08_UP_DOWN_UP') { $clientPassed += 'CULM001_D8_08_UP_DOWN_UP' }
    else { $resultFailures += 'CULM001_D8_08_UP_DOWN_UP not reported by test_culm001_d8.ps1' }
}
catch {
    $resultFailures += "CULM001_D8_RUNNER $($_.Exception.Message)"
}
# ATA P1: migraciones 50 y 51 (up/down/up) en test/test_ata_p1_migraciones.ps1.
try {
    $ataP1MigOutput = @(& (Join-Path $PSScriptRoot 'test/test_ata_p1_migraciones.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $ataP1MigOutput) { Write-Host $line }
    if ($ataP1MigOutput -contains 'TEST_PASS:ATA_P1_MIG_UP_DOWN_UP') { $clientPassed += 'ATA_P1_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'ATA_P1_MIG_UP_DOWN_UP not reported by test_ata_p1_migraciones.ps1' }
}
catch {
    $resultFailures += "ATA_P1_MIG_RUNNER $($_.Exception.Message)"
}
# NOTOMA-001: migracion 57 (up/down/up) en test/test_notoma_migraciones.ps1.
try {
    $notomaMigOutput = @(& (Join-Path $PSScriptRoot 'test/test_notoma_migraciones.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $notomaMigOutput) { Write-Host $line }
    if ($notomaMigOutput -contains 'TEST_PASS:NOTOMA_MIG_UP_DOWN_UP') { $clientPassed += 'NOTOMA_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'NOTOMA_MIG_UP_DOWN_UP not reported by test_notoma_migraciones.ps1' }
}
catch {
    $resultFailures += "NOTOMA_MIG_RUNNER $($_.Exception.Message)"
}
# ATA D11: migracion 55 (up/down/up) en test/test_ata_k_migracion.ps1.
try {
    $ataKMigOutput = @(& (Join-Path $PSScriptRoot 'test/test_ata_k_migracion.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $ataKMigOutput) { Write-Host $line }
    if ($ataKMigOutput -contains 'TEST_PASS:ATA_K_MIG_UP_DOWN_UP') { $clientPassed += 'ATA_K_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'ATA_K_MIG_UP_DOWN_UP not reported by test_ata_k_migracion.ps1' }
}
catch {
    $resultFailures += "ATA_K_MIG_RUNNER $($_.Exception.Message)"
}
# HU074: migracion 58 (up/down/up) en test/test_hu074_migracion.ps1.
try {
    $hu074MigOutput = @(& (Join-Path $PSScriptRoot 'test/test_hu074_migracion.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $hu074MigOutput) { Write-Host $line }
    if ($hu074MigOutput -contains 'TEST_PASS:HU074_MIG_UP_DOWN_UP') { $clientPassed += 'HU074_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'HU074_MIG_UP_DOWN_UP not reported by test_hu074_migracion.ps1' }
}
catch {
    $resultFailures += "HU074_MIG_RUNNER $($_.Exception.Message)"
}
# AUDBD: migracion 70 (up/down/up) en test/test_auditoria_bd_migracion_70.ps1.
try {
    $audbdMigOutput = @(& (Join-Path $PSScriptRoot 'test/test_auditoria_bd_migracion_70.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $audbdMigOutput) { Write-Host $line }
    if ($audbdMigOutput -contains 'TEST_PASS:AUDBD_MIG70_UP_DOWN_UP') { $clientPassed += 'AUDBD_MIG70_UP_DOWN_UP' }
    else { $resultFailures += 'AUDBD_MIG70_UP_DOWN_UP not reported by test_auditoria_bd_migracion_70.ps1' }
}
catch {
    $resultFailures += "AUDBD_MIG70_RUNNER $($_.Exception.Message)"
}
# P3 F5: migracion 71 (up/down/up) en test/test_p3_f5_notificaciones_migracion_71.ps1.
try {
    $p3f5MigOutput = @(& (Join-Path $PSScriptRoot 'test/test_p3_f5_notificaciones_migracion_71.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $p3f5MigOutput) { Write-Host $line }
    if ($p3f5MigOutput -contains 'TEST_PASS:P3F5_MIG71_UP_DOWN_UP') { $clientPassed += 'P3F5_MIG71_UP_DOWN_UP' }
    else { $resultFailures += 'P3F5_MIG71_UP_DOWN_UP not reported by test_p3_f5_notificaciones_migracion_71.ps1' }
}
catch {
    $resultFailures += "P3F5_MIG71_RUNNER $($_.Exception.Message)"
}
# P3 regresion: migracion 72 (up/down/up) en test/test_p3_regresion_migracion_72.ps1.
try {
    $p3rMigOutput = @(& (Join-Path $PSScriptRoot 'test/test_p3_regresion_migracion_72.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $p3rMigOutput) { Write-Host $line }
    if ($p3rMigOutput -contains 'TEST_PASS:P3R_MIG72_UP_DOWN_UP') { $clientPassed += 'P3R_MIG72_UP_DOWN_UP' }
    else { $resultFailures += 'P3R_MIG72_UP_DOWN_UP not reported by test_p3_regresion_migracion_72.ps1' }
}
catch {
    $resultFailures += "P3R_MIG72_RUNNER $($_.Exception.Message)"
}
# INT-004: migracion 73 (up/down/up) en test/test_int004_migracion_73.ps1.
try {
    $int004MigOutput = @(& (Join-Path $PSScriptRoot 'test/test_int004_migracion_73.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $int004MigOutput) { Write-Host $line }
    if ($int004MigOutput -contains 'TEST_PASS:INT004_MIG73_UP_DOWN_UP') { $clientPassed += 'INT004_MIG73_UP_DOWN_UP' }
    else { $resultFailures += 'INT004_MIG73_UP_DOWN_UP not reported by test_int004_migracion_73.ps1' }
}
catch {
    $resultFailures += "INT004_MIG73_RUNNER $($_.Exception.Message)"
}
# INT-004: migracion 74 (up/down/up) en test/test_int004_migracion_74.ps1.
try {
    $int004Mig74Output = @(& (Join-Path $PSScriptRoot 'test/test_int004_migracion_74.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $int004Mig74Output) { Write-Host $line }
    if ($int004Mig74Output -contains 'TEST_PASS:INT004_MIG74_UP_DOWN_UP') { $clientPassed += 'INT004_MIG74_UP_DOWN_UP' }
    else { $resultFailures += 'INT004_MIG74_UP_DOWN_UP not reported by test_int004_migracion_74.ps1' }
}
catch {
    $resultFailures += "INT004_MIG74_RUNNER $($_.Exception.Message)"
}
# DEC-081: migracion 75 (up/down/up) en test/test_dec081_migracion_75.ps1.
try {
    $dec081Mig75Output = @(& (Join-Path $PSScriptRoot 'test/test_dec081_migracion_75.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $dec081Mig75Output) { Write-Host $line }
    if ($dec081Mig75Output -contains 'TEST_PASS:DEC081_MIG75_UP_DOWN_UP') { $clientPassed += 'DEC081_MIG75_UP_DOWN_UP' }
    else { $resultFailures += 'DEC081_MIG75_UP_DOWN_UP not reported by test_dec081_migracion_75.ps1' }
}
catch {
    $resultFailures += "DEC081_MIG75_RUNNER $($_.Exception.Message)"
}
# H-62: migracion 81 (up/down/up) en test/test_h62_migracion_81.ps1.
try {
    $h62Mig81Output = @(& (Join-Path $PSScriptRoot 'test/test_h62_migracion_81.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $h62Mig81Output) { Write-Host $line }
    if ($h62Mig81Output -contains 'TEST_PASS:H62_MIG81_UP_DOWN_UP') { $clientPassed += 'H62_MIG81_UP_DOWN_UP' }
    else { $resultFailures += 'H62_MIG81_UP_DOWN_UP not reported by test_h62_migracion_81.ps1' }
}
catch {
    $resultFailures += "H62_MIG81_RUNNER $($_.Exception.Message)"
}
# E2E paquete G: migracion 85 (up/down/up) en test/test_e2e_g_migracion_85.ps1.
try {
    $e2eGMig85Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_g_migracion_85.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eGMig85Output) { Write-Host $line }
    if ($e2eGMig85Output -contains 'TEST_PASS:E2EG_MIG85_UP_DOWN_UP') { $clientPassed += 'E2EG_MIG85_UP_DOWN_UP' }
    else { $resultFailures += 'E2EG_MIG85_UP_DOWN_UP not reported by test_e2e_g_migracion_85.ps1' }
}
catch {
    $resultFailures += "E2EG_MIG85_RUNNER $($_.Exception.Message)"
}
# E2E H-75: migracion 86 (up/down/up) en test/test_e2e_h75_migracion_86.ps1.
try {
    $e2eH75Mig86Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_h75_migracion_86.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eH75Mig86Output) { Write-Host $line }
    if ($e2eH75Mig86Output -contains 'TEST_PASS:E2EH75_MIG86_UP_DOWN_UP') { $clientPassed += 'E2EH75_MIG86_UP_DOWN_UP' }
    else { $resultFailures += 'E2EH75_MIG86_UP_DOWN_UP not reported by test_e2e_h75_migracion_86.ps1' }
}
catch {
    $resultFailures += "E2EH75_MIG86_RUNNER $($_.Exception.Message)"
}
# E2E Medias (H-31, H-30): migracion 87 (up/down/up) en test/test_e2e_medias_migracion_87.ps1.
try {
    $e2eMediasMig87Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_medias_migracion_87.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eMediasMig87Output) { Write-Host $line }
    if ($e2eMediasMig87Output -contains 'TEST_PASS:E2EM_MIG87_UP_DOWN_UP') { $clientPassed += 'E2EM_MIG87_UP_DOWN_UP' }
    else { $resultFailures += 'E2EM_MIG87_UP_DOWN_UP not reported by test_e2e_medias_migracion_87.ps1' }
}
catch {
    $resultFailures += "E2EM_MIG87_RUNNER $($_.Exception.Message)"
}
# E2E H-16: migracion 88 (up/down/up) en test/test_e2e_h16_migracion_88.ps1.
try {
    $e2eH16Mig88Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_h16_migracion_88.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eH16Mig88Output) { Write-Host $line }
    if ($e2eH16Mig88Output -contains 'TEST_PASS:E2EH16_MIG88_UP_DOWN_UP') { $clientPassed += 'E2EH16_MIG88_UP_DOWN_UP' }
    else { $resultFailures += 'E2EH16_MIG88_UP_DOWN_UP not reported by test_e2e_h16_migracion_88.ps1' }
}
catch {
    $resultFailures += "E2EH16_MIG88_RUNNER $($_.Exception.Message)"
}
# Migracion 77 (parametros tecnicos no editables, up/down/up) en test/test_param_migracion_77.ps1.
try {
    $paramMig77Output = @(& (Join-Path $PSScriptRoot 'test/test_param_migracion_77.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $paramMig77Output) { Write-Host $line }
    if ($paramMig77Output -contains 'TEST_PASS:PARAM_MIG77_UP_DOWN_UP') { $clientPassed += 'PARAM_MIG77_UP_DOWN_UP' }
    else { $resultFailures += 'PARAM_MIG77_UP_DOWN_UP not reported by test_param_migracion_77.ps1' }
}
catch {
    $resultFailures += "PARAM_MIG77_RUNNER $($_.Exception.Message)"
}
# SKILLS-BD lote 16: migracion 76 (indice cubriente, up/down/up) y pistas de rendimiento de los KPI en test/test_perf_migracion_76.ps1.
try {
    $perfMig76Output = @(& (Join-Path $PSScriptRoot 'test/test_perf_migracion_76.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $perfMig76Output) { Write-Host $line }
    foreach ($perfId in @('PERF_HINTS_KPI', 'PERF_MIG76_UP_DOWN_UP')) {
        if ($perfMig76Output -contains "TEST_PASS:$perfId") { $clientPassed += $perfId }
        else { $resultFailures += "$perfId not reported by test_perf_migracion_76.ps1" }
    }
}
catch {
    $resultFailures += "PERF_MIG76_RUNNER $($_.Exception.Message)"
}
# E2E paquete C: migracion 82 (tolerancia QR 60 -> 10 y parametros del PIN de matricula, up/down/up) en test/test_e2e_c_migracion_82.ps1.
try {
    $e2eCMig82Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_c_migracion_82.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eCMig82Output) { Write-Host $line }
    if ($e2eCMig82Output -contains 'TEST_PASS:E2E_C_MIG82_UP_DOWN_UP') { $clientPassed += 'E2E_C_MIG82_UP_DOWN_UP' }
    else { $resultFailures += 'E2E_C_MIG82_UP_DOWN_UP not reported by test_e2e_c_migracion_82.ps1' }
}
catch {
    $resultFailures += "E2E_C_MIG82_RUNNER $($_.Exception.Message)"
}
# Migracion 80 (padron y busquedas, campana E2E paquete D, up/down/up) en test/test_e2e_d_migracion_80.ps1.
try {
    $e2edMig80Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_d_migracion_80.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2edMig80Output) { Write-Host $line }
    if ($e2edMig80Output -contains 'TEST_PASS:E2ED_MIG80_UP_DOWN_UP') { $clientPassed += 'E2ED_MIG80_UP_DOWN_UP' }
    else { $resultFailures += 'E2ED_MIG80_UP_DOWN_UP not reported by test_e2e_d_migracion_80.ps1' }
}
catch {
    $resultFailures += "E2ED_MIG80_RUNNER $($_.Exception.Message)"
}
# SKILLS-BD lote 2: migracion 89, antes 78 (retiro de los usp_internal_*, up/down/up y up desde el estado anterior) en test/test_skills_lote2_migracion_78.ps1.
try {
    $skl2Mig78Output = @(& (Join-Path $PSScriptRoot 'test/test_skills_lote2_migracion_78.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $skl2Mig78Output) { Write-Host $line }
    if ($skl2Mig78Output -contains 'TEST_PASS:SKL2_MIG78_UP_DOWN_UP') { $clientPassed += 'SKL2_MIG78_UP_DOWN_UP' }
    else { $resultFailures += 'SKL2_MIG78_UP_DOWN_UP not reported by test_skills_lote2_migracion_78.ps1' }
}
catch {
    $resultFailures += "SKL2_MIG78_RUNNER $($_.Exception.Message)"
}
# E2E H-47: migracion 91 (plazo del reclamo hasta el final del dia N, up/down/up) en test/test_e2e_h47_migracion_91.ps1.
try {
    $e2eH47Mig91Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_h47_migracion_91.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eH47Mig91Output) { Write-Host $line }
    if ($e2eH47Mig91Output -contains 'TEST_PASS:E2EH47_MIG91_UP_DOWN_UP') { $clientPassed += 'E2EH47_MIG91_UP_DOWN_UP' }
    else { $resultFailures += 'E2EH47_MIG91_UP_DOWN_UP not reported by test_e2e_h47_migracion_91.ps1' }
}
catch {
    $resultFailures += "E2EH47_MIG91_RUNNER $($_.Exception.Message)"
}
# E2E H-32/H-33: migracion 92 (grupos con periodo y filtro por caracter, up/down/up) en test/test_e2e_h32_h33_migracion_92.ps1.
try {
    $e2eH32Mig92Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_h32_h33_migracion_92.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eH32Mig92Output) { Write-Host $line }
    if ($e2eH32Mig92Output -contains 'TEST_PASS:E2EH32_MIG92_UP_DOWN_UP') { $clientPassed += 'E2EH32_MIG92_UP_DOWN_UP' }
    else { $resultFailures += 'E2EH32_MIG92_UP_DOWN_UP not reported by test_e2e_h32_h33_migracion_92.ps1' }
}
catch {
    $resultFailures += "E2EH32_MIG92_RUNNER $($_.Exception.Message)"
}
# E2E Medias 2: migracion 93 (alertas de perdida del estudiante y nombre Retirado, up/down/up) en test/test_e2e_medias2_migracion_93.ps1.
try {
    $e2eM2Mig93Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_medias2_migracion_93.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eM2Mig93Output) { Write-Host $line }
    if ($e2eM2Mig93Output -contains 'TEST_PASS:E2EM2_MIG93_UP_DOWN_UP') { $clientPassed += 'E2EM2_MIG93_UP_DOWN_UP' }
    else { $resultFailures += 'E2EM2_MIG93_UP_DOWN_UP not reported by test_e2e_medias2_migracion_93.ps1' }
}
catch {
    $resultFailures += "E2EM2_MIG93_RUNNER $($_.Exception.Message)"
}
# E2E decisiones de negocio: migracion 94 (cancelados por inasistencia del decano, materias del estudiante con estado y reapertura de la revision, up/down/up) en test/test_e2e_decisiones_migracion_94.ps1.
try {
    $e2eDecMig94Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_decisiones_migracion_94.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eDecMig94Output) { Write-Host $line }
    if ($e2eDecMig94Output -contains 'TEST_PASS:E2EDEC_MIG94_UP_DOWN_UP') { $clientPassed += 'E2EDEC_MIG94_UP_DOWN_UP' }
    else { $resultFailures += 'E2EDEC_MIG94_UP_DOWN_UP not reported by test_e2e_decisiones_migracion_94.ps1' }
}
catch {
    $resultFailures += "E2EDEC_MIG94_RUNNER $($_.Exception.Message)"
}
# E2E paquete P2: migraciones 116 a 119 (sesiones, tomas, reclamos, revisiones de cancelacion y resumen del docente; down/up/up) en test/test_e2e_p2_migraciones.ps1.
try {
    $e2eP2MigOutput = @(& (Join-Path $PSScriptRoot 'test/test_e2e_p2_migraciones.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eP2MigOutput) { Write-Host $line }
    if ($e2eP2MigOutput -contains 'TEST_PASS:E2EP2_MIG_DOWN_UP_UP') { $clientPassed += 'E2EP2_MIG_DOWN_UP_UP' }
    else { $resultFailures += 'E2EP2_MIG_DOWN_UP_UP not reported by test_e2e_p2_migraciones.ps1' }
}
catch {
    $resultFailures += "E2EP2_MIG_RUNNER $($_.Exception.Message)"
}
# A1 Reglas y cierre: migraciones 130 a 134 (tipo COORDINADOR, repropuestas, aviso al decano, cupo y auditoria de rechazos del cierre; down/up/up) en test/test_a1_migraciones.ps1.
try {
    $a1MigOutput = @(& (Join-Path $PSScriptRoot 'test/test_a1_migraciones.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $a1MigOutput) { Write-Host $line }
    if ($a1MigOutput -contains 'TEST_PASS:A1_MIG_DOWN_UP_UP') { $clientPassed += 'A1_MIG_DOWN_UP_UP' }
    else { $resultFailures += 'A1_MIG_DOWN_UP_UP not reported by test_a1_migraciones.ps1' }
}
catch {
    $resultFailures += "A1_MIG_RUNNER $($_.Exception.Message)"
}
# E2E texto INP del plan de estudio: migracion 95 (mensajes GEN_002/GEN_003 con 'INP (año de vigencia)', up/down/up) en test/test_e2e_texto_inp_migracion_95.ps1.
try {
    $e2eInpMig95Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_texto_inp_migracion_95.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $e2eInpMig95Output) { Write-Host $line }
    if ($e2eInpMig95Output -contains 'TEST_PASS:E2EINP_MIG95_UP_DOWN_UP') { $clientPassed += 'E2EINP_MIG95_UP_DOWN_UP' }
    else { $resultFailures += 'E2EINP_MIG95_UP_DOWN_UP not reported by test_e2e_texto_inp_migracion_95.ps1' }
}
catch {
    $resultFailures += "E2EINP_MIG95_RUNNER $($_.Exception.Message)"
}
# E2E P1: migracion 112 (desborde de pagina, FAC_003/FAC_004/PROG_009, rango de anios del periodo, up/down/up) en test/test_e2e_p1_migracion_112.ps1.
try {
    $p1Mig112Output = @(& (Join-Path $PSScriptRoot 'test/test_e2e_p1_migracion_112.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $p1Mig112Output) { Write-Host $line }
    if ($p1Mig112Output -contains 'TEST_PASS:P1_MIG112_UP_DOWN_UP') { $clientPassed += 'P1_MIG112_UP_DOWN_UP' }
    else { $resultFailures += 'P1_MIG112_UP_DOWN_UP not reported by test_e2e_p1_migracion_112.ps1' }
}
catch {
    $resultFailures += "P1_MIG112_RUNNER $($_.Exception.Message)"
}
# TD-093: migracion 96 (indices unicos de personas y roles, resolucion de persona en altas de decano y coordinador, up/down/up) en test/test_td093_migracion_96.ps1.
try {
    $td093Mig96Output = @(& (Join-Path $PSScriptRoot 'test/test_td093_migracion_96.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $td093Mig96Output) { Write-Host $line }
    if ($td093Mig96Output -contains 'TEST_PASS:TD093_MIG96_UP_DOWN_UP') { $clientPassed += 'TD093_MIG96_UP_DOWN_UP' }
    else { $resultFailures += 'TD093_MIG96_UP_DOWN_UP not reported by test_td093_migracion_96.ps1' }
}
catch {
    $resultFailures += "TD093_MIG96_RUNNER $($_.Exception.Message)"
}
# SKILLS-BD integracion (SK-05): migracion 90 (recompilar los objetos de los lotes 2 a 16, up/down/up) en test/test_skills_bd_migracion_90.ps1.
try {
    $skbdMig90Output = @(& (Join-Path $PSScriptRoot 'test/test_skills_bd_migracion_90.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $skbdMig90Output) { Write-Host $line }
    if ($skbdMig90Output -contains 'TEST_PASS:SKBD_MIG90_UP_DOWN_UP') { $clientPassed += 'SKBD_MIG90_UP_DOWN_UP' }
    else { $resultFailures += 'SKBD_MIG90_UP_DOWN_UP not reported by test_skills_bd_migracion_90.ps1' }
}
catch {
    $resultFailures += "SKBD_MIG90_RUNNER $($_.Exception.Message)"
}
# SKILLS-BD lote 1 (2026-11-25): pruebas de concurrencia real que antes solo se corrian a mano.
#   T-091-13: dos vinculos simultaneos del mismo (docente, programa) => uno OK y otro DOC_006 (test/test_docente_programa_concurrencia.ps1).
#   test/test_lb004d_concurrency.ps1 queda MANUAL: depende del tiempo y en el runner de GitHub fallo D2-11 de forma intermitente.
try {
    $docConcOutput = @(& (Join-Path $PSScriptRoot 'test/test_docente_programa_concurrencia.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $docConcOutput) { Write-Host $line }
    if ($docConcOutput -contains 'TEST_PASS:T-091-13') { $clientPassed += 'T-091-13' }
    else { $resultFailures += 'T-091-13 not reported by test_docente_programa_concurrencia.ps1' }
}
catch {
    $resultFailures += "DOCENTE_PROGRAMA_CONCURRENCIA_RUNNER $($_.Exception.Message)"
}
# SES-GEN-01: migracion 64 (up/down/up) en test/test_ses_gen_01_migracion.ps1.
try {
    $sesGenMigOutput = @(& (Join-Path $PSScriptRoot 'test/test_ses_gen_01_migracion.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $sesGenMigOutput) { Write-Host $line }
    if ($sesGenMigOutput -contains 'TEST_PASS:SES_GEN_01_MIG_UP_DOWN_UP') { $clientPassed += 'SES_GEN_01_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'SES_GEN_01_MIG_UP_DOWN_UP not reported by test_ses_gen_01_migracion.ps1' }
}
catch {
    $resultFailures += "SES_GEN_01_MIG_RUNNER $($_.Exception.Message)"
}
# CULM-001 D.9-a: migracion 28 (up/down/up, D-RB-03) en test/test_culm001_d9.ps1.
try {
    $culm001D9Output = @(& (Join-Path $PSScriptRoot 'test/test_culm001_d9.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $culm001D9Output) { Write-Host $line }
    if ($culm001D9Output -contains 'TEST_PASS:CULM001_D9_MIG_UP_DOWN_UP') { $clientPassed += 'CULM001_D9_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'CULM001_D9_MIG_UP_DOWN_UP not reported by test_culm001_d9.ps1' }
}
catch {
    $resultFailures += "CULM001_D9_RUNNER $($_.Exception.Message)"
}
# CULM-001 / DEC-064: migracion 29 (sesiones manuales, up/down/up) en test/test_sesiones_manuales_notificacion.ps1.
try {
    $smnOutput = @(& (Join-Path $PSScriptRoot 'test/test_sesiones_manuales_notificacion.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $smnOutput) { Write-Host $line }
    if ($smnOutput -contains 'TEST_PASS:SMN_MIG_UP_DOWN_UP') { $clientPassed += 'SMN_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'SMN_MIG_UP_DOWN_UP not reported by test_sesiones_manuales_notificacion.ps1' }
}
catch {
    $resultFailures += "SMN_RUNNER $($_.Exception.Message)"
}
# HU018 / HU019: migracion 33 (up/down/up) en test/test_hu018_hu019.ps1.
try {
    $hu018Output = @(& (Join-Path $PSScriptRoot 'test/test_hu018_hu019.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $hu018Output) { Write-Host $line }
    if ($hu018Output -contains 'TEST_PASS:HU018_HU019_MIG_UP_DOWN_UP') { $clientPassed += 'HU018_HU019_MIG_UP_DOWN_UP' }
    else { $resultFailures += 'HU018_HU019_MIG_UP_DOWN_UP not reported by test_hu018_hu019.ps1' }
}
catch {
    $resultFailures += "HU018_HU019_RUNNER $($_.Exception.Message)"
}
# VAL F12-12: tarea de migracion scripts/migrar.ps1 y registro dbo.MigracionAplicada (BD temporal propia) en test/test_val_migrar.ps1.
$valMigrarIds = @('VAL_F1212_01_ESTADO_SOLO_LECTURA', 'VAL_F1212_02_APLICA_Y_REGISTRA', 'VAL_F1212_03_SALTA_APLICADAS', 'VAL_F1212_04_FALLA_NO_REGISTRA',
    'VAL_F1212_05_DERIVA_DETIENE', 'VAL_F1212_06_BASELINE_SIN_EJECUTAR', 'VAL_F1212_07_INVENTARIO_REAL')
try {
    $valMigrarOutput = @(& (Join-Path $PSScriptRoot 'test/test_val_migrar.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $valMigrarOutput) { Write-Host $line }
    foreach ($id in $valMigrarIds) {
        if ($valMigrarOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_val_migrar.ps1" }
    }
}
catch {
    $resultFailures += "VAL_F1212_RUNNER $($_.Exception.Message)"
}
# VAL-migrar-detectar: -Modo Detectar y -Modo Baseline -SoloDetectadas sobre BD temporales propias (despliegue limpio y estado 16)
# en test/test_val_migrar_detectar.ps1. Necesita la historia de develop (commit 8f18b76) para el estado 16.
$valMdetIds = @('VAL_MDET_01_MARCADORES_COMPLETOS', 'VAL_MDET_02_DESPLIEGUE_LIMPIO_TODAS', 'VAL_MDET_03_ESTADO_16_CLASIFICA', 'VAL_MDET_04_PARCIAL_BLOQUEA',
    'VAL_MDET_05_SOLO_DETECTADAS_REGISTRA', 'VAL_MDET_06_APLICAR_EN_ORDEN', 'VAL_MDET_07_TRAS_APLICAR_TODAS', 'VAL_MDET_08_REAPLICAR_PARCIALES')
try {
    $valMdetOutput = @(& (Join-Path $PSScriptRoot 'test/test_val_migrar_detectar.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
    foreach ($line in $valMdetOutput) { Write-Host $line }
    foreach ($id in $valMdetIds) {
        if ($valMdetOutput -contains "TEST_PASS:$id") { $clientPassed += $id }
        else { $resultFailures += "$id not reported by test_val_migrar_detectar.ps1" }
    }
}
catch {
    $resultFailures += "VAL_MDET_RUNNER $($_.Exception.Message)"
}
# CULM-001 B.2 (B2-CON-01, NB-4): 5 grupos x 40 estudiantes por token a la vez; solo bajo demanda (-Concurrencia).
if ($Concurrencia) {
    try {
        $culm001B2ConOutput = @(& (Join-Path $PSScriptRoot 'test/test_culm001_b2_concurrencia.ps1') -ContainerName $ContainerName -Password $Password *>&1 | ForEach-Object { "$_" })
        foreach ($line in $culm001B2ConOutput) { Write-Host $line }
        if ($culm001B2ConOutput -contains 'TEST_PASS:CULM001_B2_CON_01_5X40') { $clientPassed += 'CULM001_B2_CON_01_5X40' }
        else { $resultFailures += 'CULM001_B2_CON_01_5X40 not reported by test_culm001_b2_concurrencia.ps1' }
    }
    catch {
        $resultFailures += "CULM001_B2_CON_01_5X40 $($_.Exception.Message)"
    }
}
. (Join-Path $PSScriptRoot 'scripts/secret-hygiene.ps1')
$secretScanList = @(Get-SecretScanFiles -Root $PSScriptRoot)
$secretFindings = @(Invoke-SecretHygieneScan -Root $PSScriptRoot)
if ($secretFindings.Count -eq 0) {
    $clientPassed += 'NO_HARDCODED_DB_PASSWORD'
    Write-Host 'TEST_PASS:NO_HARDCODED_DB_PASSWORD'
}
else {
    $resultFailures += "NO_HARDCODED_DB_PASSWORD hits=$(($secretFindings | ForEach-Object { "$($_.File):$($_.Line):$($_.Type)" }) -join ',')"
}
$mustScan = @('deploy_schema.ps1', 'test_summary.ps1', '.env.template', '.env.example')
$missingScan = @($mustScan | Where-Object { $_ -notin $secretScanList }) + @(if (-not ($secretScanList | Where-Object { $_ -like '.github/workflows/*' })) { '.github/workflows/**' })
if ($missingScan.Count -eq 0) {
    $clientPassed += 'SECRET_GATE_COVERS_ENV_TEMPLATES'
    Write-Host 'TEST_PASS:SECRET_GATE_COVERS_ENV_TEMPLATES'
}
else { $resultFailures += "SECRET_GATE_COVERS_ENV_TEMPLATES not scanned: $($missingScan -join ',')" }
$selfCheck = Test-SecretGateSelfCheck
if ($selfCheck.DetectsUnsafeEnvTemplate -and $selfCheck.DetectsQuotedScriptLiteral) {
    $clientPassed += 'SECRET_GATE_DETECTS_UNSAFE_TEMPLATE'
    Write-Host 'TEST_PASS:SECRET_GATE_DETECTS_UNSAFE_TEMPLATE'
}
else { $resultFailures += 'SECRET_GATE_DETECTS_UNSAFE_TEMPLATE gate did not detect a synthetic unsafe fixture' }
if ($selfCheck.AcceptsPlaceholder) {
    $clientPassed += 'SECRET_GATE_ACCEPTS_PLACEHOLDER'
    Write-Host 'TEST_PASS:SECRET_GATE_ACCEPTS_PLACEHOLDER'
}
else { $resultFailures += 'SECRET_GATE_ACCEPTS_PLACEHOLDER gate rejected a safe placeholder fixture' }

# Golden Path freeze manifest (contract + Golden Path object sources + addendum).
$manifestOutput = @(& (Join-Path $PSScriptRoot 'scripts/freeze-manifest.ps1') -Mode Verify 2>&1 | ForEach-Object { "$_" })
if ($LASTEXITCODE -eq 0) {
    $clientPassed += 'GOLDEN_PATH_FREEZE_MANIFEST_VERIFIED'
    Write-Host 'TEST_PASS:GOLDEN_PATH_FREEZE_MANIFEST_VERIFIED'
}
else { $resultFailures += "GOLDEN_PATH_FREEZE_MANIFEST_VERIFIED $($manifestOutput -join ',')" }

$activeAulaHits = @()
foreach ($path in @('schema', 'test', 'migrations')) {
    $full = Join-Path $PSScriptRoot $path
    if (Test-Path $full) {
        $activeAulaHits += @(Get-ChildItem $full -File -Recurse | Select-String -Pattern 'aula' -SimpleMatch -ErrorAction SilentlyContinue)
    }
}
if ($activeAulaHits.Count -eq 0) {
    $clientPassed += 'AULA_ACTIVE_SQL_REFERENCES_ZERO'
    Write-Host 'TEST_PASS:AULA_ACTIVE_SQL_REFERENCES_ZERO'
}
else {
    $resultFailures += "AULA_ACTIVE_SQL_REFERENCES_ZERO hits=$($activeAulaHits.Count)"
}

$merPath = Join-Path $PSScriptRoot 'docs/ModeloEntidadRelacion.md'
$normativeGhostHits = @()
if (Test-Path $merPath) {
    $normativeGhostHits = @(Select-String -Path $merPath -Pattern 'NVARCHAR aula|Grupo\.aula|Sesion\.aula' -CaseSensitive:$false)
}
if ($normativeGhostHits.Count -eq 0) {
    $clientPassed += 'NORMATIVE_MODEL_GHOST_FIELDS_ZERO'
    Write-Host 'TEST_PASS:NORMATIVE_MODEL_GHOST_FIELDS_ZERO'
}
else {
    $resultFailures += "NORMATIVE_MODEL_GHOST_FIELDS_ZERO hits=$($normativeGhostHits.Count)"
}

$criticalIds = @(
    'SCHEMA_COLUMNS', 'PUBLIC_SIGNATURES', 'GROUP_PUBLIC_SIGNATURE', 'SESSION_PUBLIC_SIGNATURE', 'NO_SESSION_GHOST_FIELDS',
    'PUBLIC_VIEWS_REFRESH', 'BROKEN_DEPENDENCIES_ZERO',
    'DEPLOY_CATALOGS_NON_DESTRUCTIVE', 'CATALOG_SEEDS_NO_DUPLICATES', 'AUDIT_SCHEMA_IMMUTABLE',
    'UTC_CATALOG_TIMESTAMPS', 'UTC_AUDIT_TIMESTAMP', 'PUBLIC_SECURITY_EXECUTOR_REQUIRED',
    'HU116_FACULTY_CREATE_EXECUTOR_REQUIRED', 'HU116_FACULTY_CREATE_EXECUTOR_RBAC', 'HU116_FACULTY_CREATE_DEAN_REQUIRED', 'HU116_FACULTY_CREATE_SUCCESS',
    'SESSION_IDDOCENTE_REMOVED', 'PUBLIC_CANONICAL_RESULTSET',
    'CATALOG_PARAMETER_CACHE_CONTRACT', 'CATALOG_MESSAGE_CACHE_CONTRACT',
    'TECHNICAL_CODE_CHANNEL', 'TECHNICAL_CODE_CHANNEL_FALLBACK',
    'SEC_001_PREFIX', 'SEC_002_PREFIX', 'ATT_PREFIX', 'SES_PREFIX', 'RC_001_PREFIX', 'GEN_002_PREFIX', 'EST_004_PREFIX',
    'NO_HARDCODED_DB_PASSWORD', 'AULA_ACTIVE_SQL_REFERENCES_ZERO', 'NORMATIVE_MODEL_GHOST_FIELDS_ZERO',
    'PUBLIC_SP_INVENTORY', 'PUBLIC_VIEW_INVENTORY',
    'USER_SYNC_SUCCESS', 'USER_SYNC_INVALID', 'DEAN_SUCCESS',
    'SESSION_CLOSE_NOT_SUPPORTED',
    'REVIEW_FILE_INVALID', 'REVIEW_FILE_SUCCESS', 'REVIEW_RESOLVE_NON_OWNER', 'REVIEW_RESOLVE_SUCCESS',
    # SES-04 (test/test_ses04_reclamo_justificada.sql): reclamo aprobado => EX con asistio = 0; rechazo conserva la asistencia
    'SES04_INVALID_ACTION', 'SES04_NOT_FOUND', 'SES04_NON_OWNER', 'SES04_APPROVE_SJC_TO_EX', 'SES04_APPROVE_AUDITED',
    'SES04_APPROVE_IDEMPOTENT', 'SES04_CONTRADICTORY_REJECTED', 'SES04_REJECT_KEEPS_ATTENDANCE', 'SES04_NO_DETAIL',
    'SES04_PRESENT_NOT_JUSTIFIABLE', 'SES04_AFTER_SESSION_CLOSE',
    'SUBJECT_CREATE', 'SUBJECT_UPDATE', 'SUBJECT_TOGGLE',
    'SUBJECT_UPSERT_CREATE', 'SUBJECT_UPSERT_UPDATE', 'CATALOG_INSERT', 'CATALOG_GET',
    'PROGRAM_UPSERT_CREATE', 'PROGRAM_UPSERT_UPDATE',
    'PLAN_UPSERT_CREATE', 'PLAN_UPSERT_UPDATE',
    'GROUP_UPSERT_CREATE', 'GROUP_UPSERT_UPDATE', 'STUDENT_PROGRAM_REGISTER',
    'MASS_CLOSE_SUCCESS',
    'HU159_IDENTITY_CORRECTION_SUCCESS', 'HU159_IDENTITY_CORRECTION_REASON_REQUIRED', 'HU159_IDENTITY_CORRECTION_SCOPE',
    'HU159_IDENTITY_CORRECTION_DOCUMENT_UNIQUE', 'HU159_IDENTITY_CORRECTION_RBAC', 'HU159_DEAN_IDENTITY_CORRECTION',
    'HU121_COORDINATOR_DOCUMENT_CORRECTION', 'HU092_TEACHER_DOCUMENT_CORRECTION', 'IDENTITY_DOCUMENT_CORRECTION_PARAMETER_OFF',
    'HU136_ADMIN_TEACHERS_INSTITUTION',
    'STUDENT_SUCCESS', 'STUDENT_DUPLICATE', 'STUDENT_GROUP_NOT_FOUND', 'STUDENT_GROUP_DISABLED', 'STUDENT_CAPACITY_EXCEEDED',
    'OWNERSHIP_STUDENT', 'OWNERSHIP_DEAN', 'OWNERSHIP_COORDINATOR',
    'GROUP_CREATE', 'GROUP_UPDATE', 'GROUP_CAPACITY_REJECT', 'GROUP_CODE_DUPLICATE_GRUP_004',
    'TEACHER_SCHEDULE_CREATE_ALLOWED', 'TEACHER_SCHEDULE_CONFLICT_REJECTED', 'TEACHER_SCHEDULE_ADJACENT_ALLOWED',
    'TEACHER_SCHEDULE_OTHER_DAY_ALLOWED', 'TEACHER_SCHEDULE_OTHER_PERIOD_ALLOWED', 'TEACHER_SCHEDULE_SAME_TITULAR_ALLOWED',
    'GROUP_SCHEDULE_SAVE_SUCCESS', 'GROUP_SCHEDULE_REPLACE', 'GROUP_SCHEDULE_OVERLAP_REJECTED', 'GROUP_SCHEDULE_ADJACENT_ALLOWED',
    'GROUP_SCHEDULE_INVALID', 'GROUP_SCHEDULE_SCOPE', 'GROUP_SCHEDULE_TEACHER_CONFLICT_SAVEPOINT', 'GROUP_SCHEDULE_TEACHER_CONFLICT_OWN_TRANSACTION', 'TEACHER_CREATES_GROUP', 'TEACHER_OFFER_LINKED', 'TEACHER_OFFER_NO_LINK', 'TEACHER_OFFER_REJECTS_OTHER_PROFILES',
    'PRELOAD_CREATES', 'PRELOAD_IDEMPOTENT', 'PRELOAD_PRESERVES_ATTENDANCE', 'PRELOAD_PRESERVES_CLASSIFICATION', 'PRELOAD_PRESERVES_HISTORY',
    'PRELOAD_REGENERATE', 'PRELOAD_CROSS_PROGRAM_DENIED', 'PRELOAD_NO_PRIVILEGE_DENIED', 'PRELOAD_SCOPE', 'PRELOAD_REQUIRES_SCHEDULE', 'PRELOAD_NO_PAST',
    'PRELOAD_VARIABLE_8WEEK_SINGLE', 'PRELOAD_VARIABLE_12WEEK_TWO', 'PRELOAD_VARIABLE_16WEEK_SINGLE', 'PRELOAD_VARIABLE_18WEEK_TWO',
    'PRELOAD_RUNTIME_LEAST_PRIVILEGE', 'PRELOAD_CONCURRENT_IDEMPOTENT',
    'SESSION_CREATE', 'SESSION_UPDATE', 'SESSION_NON_OWNER', 'SESSION_REQUIRED_START',
    'SESSION_REQUIRED_END', 'SESSION_END_AFTER_START', 'SESSION_EXECUTOR_REQUIRED', 'SESSION_NOT_FOUND_CODE',
    'SESSION_COMMON_VALIDATION_HAPPY_PATH', 'SESSION_COMMON_VALIDATION_RESERVED_PROVENANCE',
    'SESSION_COMMON_VALIDATION_EXECUTOR_REQUIRED', 'SESSION_COMMON_VALIDATION_START_REQUIRED',
    'SESSION_COMMON_VALIDATION_DATE_ORDER',
    'SESSION_ERROR_PRIORITY_CREATE_GROUP_BEFORE_DATES', 'SESSION_ERROR_PRIORITY_UPDATE_SESSION_BEFORE_DATES',
    'SESSION_GENERATION_SUCCESS', 'SESSION_GENERATION_IDEMPOTENT', 'SESSION_GENERATION_INVALID', 'UTC_SESSION_GENERATION',
    'SESSION_SEQUENCE_USES_MAX_NOT_COUNT', 'SESSION_CODE_OVER_99', 'SESSION_CREATE_NO_DUPLICATE_NUMBER_CODE',
    'CAPACITY_GROUP_VALIDATOR_ALLOWS_FULL_GROUP', 'CAPACITY_VALIDATOR_REJECTS_FULL_GROUP', 'SESSION_CREATE_ALLOWED_ON_FULL_GROUP',
    'VIEW_RAZON_CAUSA_CONTRACT', 'VIEW_DETALLE_ASISTENCIA_CONTRACT',
    'TITULARIDAD_GRUPO_USUARIO_ID', 'TITULARIDAD_SESION_USUARIO_ID', 'TITULARIDAD_PROGRAMA_USUARIO_ID', 'TITULARIDAD_FACULTAD_USUARIO_ID',
    'ATTENDANCE_BULK_SUCCESS', 'ATTENDANCE_BULK_SJC', 'ATTENDANCE_BULK_EX', 'ATTENDANCE_BULK_INVALID_JSON',
    'ATTENDANCE_BULK_PARTIAL_ALLOWED', 'ATTENDANCE_BULK_OMITTED_STUDENT_UNCHANGED',
    'ATTENDANCE_BULK_IDEMPOTENT_SAME_STATE', 'ATTENDANCE_BULK_UPDATE_EXISTING_STATE',
    'ATTENDANCE_NO_DUPLICATE_HEADER', 'ATTENDANCE_NO_DUPLICATE_DETAIL',
    'ATTENDANCE_STATE_AN_CONSISTENCY', 'ATTENDANCE_STATE_SJC_CONSISTENCY', 'ATTENDANCE_STATE_EX_CONSISTENCY',
    'ATTENDANCE_READ_ONLY_PERSISTED_ROWS', 'ATTENDANCE_READ_CANONICAL_CODE',
    'ATTENDANCE_CONCURRENT_UPSERT',
    'ATTENDANCE_BULK_NOT_ARRAY', 'ATTENDANCE_BULK_EMPTY', 'ATTENDANCE_BULK_DUPLICATE_STUDENT',
    'ATTENDANCE_BULK_MISSING_STATE',
    'ATTENDANCE_BULK_INVALID',
    'ATTENDANCE_BULK_INVALID_STATE', 'ATTENDANCE_BULK_EXECUTOR_REQUIRED', 'ATTENDANCE_BULK_NON_OWNER',
    'ATTENDANCE_HELPER_CLOSED_CATALOG', 'ATTENDANCE_NO_LEGACY_PUBLIC_STATE',
    'ATTENDANCE_BULK_STUDENT_NOT_IN_GROUP', 'ATTENDANCE_BULK_ATOMIC',
    # SES-01 (test/test_ses01_ventana_asistencia.sql): ventana [inicio, fin) con reloj del motor y procedencia confirmada
    'SES01_WINDOW_LOCK_HELD', 'SES01_BULK_EXACT_START', 'SES01_BULK_DURING', 'SES01_BULK_JUST_BEFORE_END',
    'SES01_BULK_BEFORE_START', 'SES01_BULK_EXACT_END', 'SES01_BULK_TWO_HOURS_AFTER', 'SES01_BULK_INDETERMINATE',
    'SES01_BULK_CLOSED_HISTORY_PRESERVED',
    'COORDINATOR_SUCCESS', 'COORDINATOR_PROGRAM_MISSING', 'COORDINATOR_FACULTY_MISSING', 'COORDINATOR_SCOPE_MISMATCH',
    'SUITE_TRANCOUNT_ZERO',
    'USP_CONSULTAR_GRUPOS_PAGINADO_SUCCESS', 'USP_CONSULTAR_GRUPOS_PAGINADO_FILTER_AND_PAGINATION',
    'USP_CONSULTAR_GRUPOS_PAGINADO_INVALID_USER', 'USP_CONSULTAR_GRUPOS_PAGINADO_CONTEXT_CLEANUP',
    'USP_CONSULTAR_GRUPOS_PAGINADO_CONTEXT_PREVIOUS_VALUE_RESTORED', 'USP_CONSULTAR_GRUPOS_PAGINADO_CONTEXT_RESTORED_ON_EXCEPTION',
    'USP_CONSULTAR_GRUPOS_PAGINADO_NO_CONTEXT_LEAK',
    'RBAC_AUTH_VIEWS_FAIL_CLOSED_DEFINITION', 'RBAC_NULL_CONTEXT_NO_ROWS', 'RBAC_UNKNOWN_CONTEXT_NO_ROWS',
    'RBAC_ADMIN_INSTITUTION_ISOLATION', 'RBAC_INACTIVE_USER_NO_BROADER_SCOPE', 'RBAC_DECANO_FACULTY_ISOLATION',
    'RBAC_COORDINADOR_PROGRAM_ISOLATION', 'RBAC_DOCENTE_GROUP_ISOLATION', 'RBAC_ESTUDIANTE_ENROLLED_GROUP_ISOLATION',
    'RBAC_RESET_CONTEXT',
    'GOLDEN_PATH_VIEW_SHAPES_FROZEN', 'GOLDEN_PATH_SP_SIGNATURES_FROZEN', 'GOLDEN_PATH_MUTATION_RESULTSET_FROZEN',
    'GOLDEN_PATH_FREEZE_MANIFEST_VERIFIED',
    'UTC_D06_READONLY_CONTRACT', 'UTC_D06_SCHEMA_COLUMN', 'UTC_D06_SEED_UTC', 'UTC_D06_V2_VIEW_SHAPE',
    'UTC_D06_V2_SIGNATURES', 'UTC_D06_V2_CREATE_MARK', 'UTC_D06_V1_CREATE_NULL', 'UTC_D06_V2_UPDATE_MARK',
    'UTC_D06_V2_SES_004_NO_WRITE', 'UTC_D06_V2_NON_OWNER', 'UTC_D06_V1_UPDATE_INVALIDATES',
    'UTC_D06_INTERNAL_REJECTS_RESERVED_MARK', 'UTC_D06_CHECK_REJECTS_UNKNOWN', 'UTC_D06_V2_VIEW_PARITY',
    'UTC_D06_RUNTIME_PERMISSIONS', 'UTC_D06_CLASSIFICATION_REJECTS', 'UTC_D06_CLASSIFICATION_BY_ID',
    'UTC_D06_DETALLE_SNAPSHOT', 'UTC_D06_GENERATOR_DST_GAP', 'UTC_D06_GENERATOR_MARK',
    'UTC_D06_DIRECT_UPDATE_REJECTED', 'UTC_D06_CONCURRENT_V2_CREATE', 'UV_ESTUDIANTE_PROGRAMA_NO_DUPLICATES',
    'SECRET_GATE_COVERS_ENV_TEMPLATES', 'SECRET_GATE_DETECTS_UNSAFE_TEMPLATE', 'SECRET_GATE_ACCEPTS_PLACEHOLDER',
    # CC-003G-01: proveedor publico usp_registrar_o_actualizar_plan_estudio
    # VAL ROL-05 (test/test_val_retiro_alta_usuarios_sin_ambito.sql): usp_sincronizar_usuario retirado (migracion 39)
    'VAL_ROL05_01_SP_PUBLICO_RETIRADO', 'VAL_ROL05_02_SIN_PERMISO_RUNTIME', 'VAL_ROL05_03_NUCLEO_INTERNO_INTACTO',
    'VAL_ROL05_04_ALTAS_CON_AMBITO_USAN_EL_NUCLEO', 'VAL_ROL05_TRANCOUNT_ZERO',
    # VAL PAR-06 y ROL-12 (test/test_val_oleada2_parametro_y_ambito.sql): parametro de auditoria y ambito de cuentas semilla (migracion 40)
    'VAL_PAR06_01_PARAMETRO_SEMBRADO', 'VAL_PAR06_02_RANGO_Y_NO_EDITABLE', 'VAL_ROL12_01_DECANO_CON_FACULTAD', 'VAL_ROL12_02_COORDINADOR_CON_PROGRAMA', 'VAL_OLEADA2_TRANCOUNT_ZERO',
    # VAL-oleada3 MSG-05 (test/test_val_oleada3_mensajes_aplicacion.sql): mensajes de usuario del backend (migracion 41)
    'VAL_MSG05_01_MENSAJES_SEMBRADOS', 'VAL_MSG05_02_TEXTOS_Y_MARCADORES', 'VAL_OLEADA3_MSG_TRANCOUNT_ZERO',
    # VAL MSG-03 (test/test_val_mensajes_err_pendientes.sql): mensajes ERR_* del backend (migracion 42)
    'VAL_MSG03_01_MENSAJES_SEMBRADOS', 'VAL_MSG03_02_TEXTOS_Y_TIPOS', 'VAL_MSG03_TRANCOUNT_ZERO',
    # Mensaje ERR_BD_NO_DISPONIBLE (test/test_err_bd_no_disponible.sql, migracion 67)
    'ERRBD_01_MENSAJE_BD_NO_DISPONIBLE', 'ERRBD_TRANCOUNT_ZERO',
    # DEC-073 (test/test_dec073_validaciones.sql): reglas de formularios en la BD (migracion 43)
    'DEC073_SESSION_SAME_DAY_OK', 'DEC073_SESSION_CROSSES_MIDNIGHT', 'DEC073_STAFF_EMAIL_REJECTED', 'DEC073_STAFF_EMAIL_ACCEPTED',
    'DEC073_CLAIM_RESPONSE_LENGTH', 'DEC073_CLAIM_RESPONSE_VALID', 'DEC073_SUBJECT_CREDITS_MAX', 'DEC073_GROUP_CODE_POSITIVE',
    # E2E 2026-11-30 (test/test_e2e_parametros_editables.sql): parametros de las correcciones editables (migracion 83)
    'E2EP_01_LISTA_BLANCA', 'E2EP_02_EDICION_Y_RANGO', 'E2EP_03_TOLERANCIA_MENOR_QUE_ROTACION', 'E2EP_TRANCOUNT_ZERO',
    # E2E 2026-11-30 paquete B (test/test_e2e_b_sesiones.sql): sesiones extraordinarias (migracion 78)
    'E2EB_01_INICIO_YA_PASO', 'E2EB_02_CREAR_PASADA_RECHAZADA', 'E2EB_03_CREAR_DURACION_MAXIMA', 'E2EB_04_ACTUALIZAR_DURACION_MAXIMA',
    'E2EB_05_APROBAR_VENCIDA', 'E2EB_06_CONTADORES_SIN_PENDIENTES', 'E2EB_07_DESTINATARIOS_REPROGRAMACION', 'E2EB_08_REPROGRAMAR_AL_PASADO', 'E2EB_TRANCOUNT_ZERO',
    # E2E 2026-11-30 paquete G (test/test_e2e_g_datos.sql): lecturas del docente en grupo cerrado, tieneAsistencia y etiquetas de cuenta (migracion 85)
    'E2EG_01_LECTURAS_DOCENTE_GRUPO_CERRADO', 'E2EG_02_TIENE_ASISTENCIA_REGLA_CANCELACION', 'E2EG_03_ETIQUETAS_ESTADO_CUENTA', 'E2EG_TRANCOUNT_ZERO',
    # E2E 2026-11-30 H-75 (test/test_e2e_h75_catalogo.sql): nombres del catalogo con tilde y resolucion sin tildes (migracion 86)
    'E2EH75_01_NOMBRES_PULIDOS', 'E2EH75_02_COMPONENTE_SIN_TILDES', 'E2EH75_03_AREA_SIN_TILDES', 'E2EH75_04_INEXISTENTE_RECHAZADO', 'E2EH75_TRANCOUNT_ZERO',
    # E2E 2026-11-30 Medias (test/test_e2e_medias_plan_inp.sql): rango del INP del plan (H-31) y correoConfirmado en el directorio (H-30), migracion 87
    'E2EH16_01_HORAS_PERIODO_DOCENTE', 'E2EH16_02_HORAS_PERIODO_ESTUDIANTE', 'E2EH16_03_PORCENTAJE_SOBRE_HORAS_PERIODO', 'E2EH16_TRANCOUNT_ZERO',
    # E2E H-47 (test/test_e2e_h47_plazo_reclamo.sql): plazo del reclamo de N dias naturales hasta el final del dia N (migracion 91)
    'E2EH47_01_FN_FIN_DEL_QUINTO_DIA', 'E2EH47_02_SESION_NOCTURNA_DIA_LOCAL', 'E2EH47_03_PARAMETROS_DIAS_Y_ZONA', 'E2EH47_04_SP_BORDE_QUINTO_DIA',
    'E2EH47_05_SESION_REPROGRAMADA', 'E2EH47_06_VISTA_MUESTRA_N_DIAS', 'E2EH47_TRANCOUNT_ZERO', 'E2EH47_MIG91_UP_DOWN_UP',
    # E2E H-32/H-33 (test/test_e2e_h32_h33_grupos_periodo_caracter.sql): periodo en el listado de grupos, filtros y caracter en la base (migracion 92)
    'E2EH32_01_COLUMNAS_PERIODO', 'E2EH32_02_FILTRO_PERIODO', 'E2EH32_03_BUSQUEDA_SIN_TILDES', 'E2EH33_01_FILTRO_CARACTER', 'E2EH33_02_CARACTER_VACIO',
    'E2EH33_03_CARACTER_DEL_PROGRAMA', 'E2EH32_04_PAGINACION_TOTAL', 'E2EH32_TRANCOUNT_ZERO', 'E2EH32_MIG92_UP_DOWN_UP',
    # E2E Medias 2 (test/test_e2e_medias2_alertas_padron.sql): mensaje de perdida de las alertas (H-16) y nombre Retirado de la matricula (H-25), migracion 93
    'E2EM2_H16_01_ADVERTENCIA_EN_PERDIDA_DICE_PERDIDA', 'E2EM2_H16_02_ADVERTENCIA_BAJO_UMBRAL_CONSERVA', 'E2EM2_H25_01_RETIRADA_SE_LLAMA_RETIRADO', 'E2EM2_TRANCOUNT_ZERO', 'E2EM2_MIG93_UP_DOWN_UP',
    # E2E decisiones de negocio (test/test_e2e_decisiones_negocio.sql): H-17, H-18 y H-19 (migracion 94)
    'E2EDEC_H19_01_MISMO_PORCENTAJE_NO_REABRE', 'E2EDEC_H19_02_RECHAZADA_SE_PROPONE_DE_NUEVO', 'E2EDEC_H19_03_MANTENER_NO_REABRE', 'E2EDEC_H17_01_DECANO_CANCELADOS_APARTE',
    'E2EDEC_H17_02_COMPARATIVA_CANCELADOS', 'E2EDEC_H18_01_MATERIAS_CON_ESTADO', 'E2EDEC_TRANCOUNT_ZERO', 'E2EDEC_MIG94_UP_DOWN_UP', 'E2EINP_MIG95_UP_DOWN_UP',
    # E2E paquete P2 (test/test_e2e_p2_sesiones_reclamos.sql, migraciones 116 a 119)
    'E2EP2_01_DOBLE_APERTURA_TOMA', 'E2EP2_02_AJUSTAR_CANCELADA_CON_TOMAS_EN_CURSO', 'E2EP2_03_CALENDARIO_PERIODO_FESTIVO_DURACION_VENTANA', 'E2EP2_04_AJUSTE_CONSERVA_PROCEDENCIA',
    'E2EP2_05_SOLAPE_IGNORA_CANCELADAS', 'E2EP2_06_RECLAMO_CANCELADA_FUTURA_CON_TOMAS', 'E2EP2_07_PROGRAMADAS_SIN_FESTIVOS', 'E2EP2_08_RECLAMO_PERIODO_CERRADO', 'E2EP2_TRANCOUNT_ZERO', 'E2EP2_MIG_DOWN_UP_UP',
    # A1 Reglas y cierre (test/test_a1_reglas_cierre.sql y test/test_culm001_c_cierre_masivo.sql, migraciones 130 a 134)
    'A1_01_CATALOGO_Y_PARAMETROS', 'A1_5B_01_LIMITE_REPROPUESTAS', 'A1_5B_02_SIN_LIMITE_CON_CERO', 'A1_DECANO_01_DESTINATARIO_DECANO', 'A1_CUPO_01_CUPO_NO_POSITIVO',
    'A1_SIN_ISNULL_COALESCE_IIF', 'A1_TRANCOUNT_ZERO', 'A1_CIERRE_01_RECHAZO_AUDITADO', 'A1_CIERRE_02_RECHAZO_PERFIL_AUDITADO', 'A1_MIG_DOWN_UP_UP',
    # TD-093 (test/test_td093_unicidad_altas.sql, migracion 96 en test/test_td093_migracion_96.ps1)
    'TD093_01_OBJETOS_Y_MENSAJES', 'TD093_02_DECANO_MISMO_NUMERO_OTRO_TIPO', 'TD093_03_DECANO_ADS_004', 'TD093_04_DECANO_INACTIVO_DEC_021',
    'TD093_05_COORDINADOR_REPETIDO_COO_004', 'TD093_06_COORDINADOR_INACTIVO_COO_005', 'TD093_07_COORDINADOR_ADS_004',
    'TD093_08_INDICES_RECHAZAN_DUPLICADOS', 'TD093_TRANCOUNT_ZERO', 'TD093_MIG96_UP_DOWN_UP',
    # E2E P1 (test/test_e2e_p1_integridad.sql, migracion 112 en test/test_e2e_p1_migracion_112.ps1)
    'P1_01_OBJETOS', 'P1_02_DESBORDE_PAG_001', 'P1_03_ESTADO_INVALIDO', 'P1_04_RANGO_ANIOS_PERIODO', 'P1_05_PERIODO_CERRADO_INMUTABLE',
    'P1_06_FAC_002_ALTA_FACULTAD', 'P1_07_FAC_003', 'P1_08_PROG_009', 'P1_09_FAC_004', 'P1_10_NOMBRE_FACULTAD_UNICO', 'P1_11_ALTERNAR_ESTADO_PLAN', 'P1_TRANCOUNT_ZERO', 'P1_MIG112_UP_DOWN_UP',
    # TD-006 (test/test_td006_identificacion_texto.sql, migraciones 140 a 142)
    'TD006_01_COLUMNA_TEXTO_E_INDICE', 'TD006_02_FUNCION_VALIDAR', 'TD006_03_FUNCION_NORMALIZAR', 'TD006_04_ALTA_CEROS_Y_LETRAS', 'TD006_05_UNICIDAD_NORMALIZADA',
    'TD006_06_RECHAZA_FORMATO_INVALIDO', 'TD006_07_PARAMETROS_Y_MENSAJE', 'TD006_TRANCOUNT_ZERO',
    # TD-006B (test/test_td006b_identificacion_por_tipo.sql, migracion 146)
    'TD006B_01_COLUMNAS_Y_SEMILLA', 'TD006B_02_FUNCION_POR_TIPO', 'TD006B_03_SINCRONIZAR_POR_TIPO', 'TD006B_04_RESOLVER_ALTA_POR_TIPO',
    'TD006B_05_CORREGIR_POR_TIPO', 'TD006B_06_MENSAJE', 'TD006B_TRANCOUNT_ZERO',
    # TD-099 (test/test_td099_permisos_runtime.sql)
    'TD099_01_AUDITORIA_SELECT_INSERT_DELETE', 'TD099_02_USUARIO_APLICACION_SOLO_RUNTIME',
    # E2E P3 (test/test_e2e_p3.sql)
    'E2EP3_01_AMBITO_COORDINADOR_RESPONSABLE', 'E2EP3_02_RETIRO_DESTINATARIOS_SIN_PROGRAMA', 'E2EP3_03_INDICADORES_PERIODO_CERRADO',
    'E2EP3_04_NOMBRES_GUION_APOSTROFO', 'E2EP3_05_AVISO_CIERRE_Y_DIAS_CON_TILDE', 'E2EP3_TRANCOUNT_ZERO',
    # E2E A2 (test/test_e2e_a2_defectos.sql)
    'E2EA2_01_COORDINADOR_REACTIVADO_ACTIVO', 'E2EA2_02_ESTADO_NO_DEPENDE_DEL_PROGRAMA', 'E2EA2_03_NOMBRES_COMPUESTOS_POR_EL_SP_DE_USUARIOS',
    'E2EA2_04_DIAS_CON_TILDE_Y_SIN_CARGA_MASIVA', 'E2EA2_TRANCOUNT_ZERO',
    'E2EP3_06_PERIODO_CIERRE_EJECUTADO', 'E2EP3_07_CENSO_BUSQUEDA_DOCUMENTO_CORREO', 'E2EP3_08_INDICADORES_FACULTADES', 'E2EP3_09_DECANO_ESTUDIANTES_COHERENTES', 'E2EP3_10_DESTINATARIOS_FESTIVOS', 'E2EP3_TRANCOUNT_ZERO_2',
    'E2EM_H31_01_INP_FUERA_DE_RANGO_RECHAZADO', 'E2EM_H31_02_INP_VALIDO_ACEPTADO', 'E2EM_H31_03_PARAMETRO_INVALIDO_FAIL_CLOSED', 'E2EM_H30_01_CORREO_CONFIRMADO_EN_LISTA_ADMIN', 'E2EM_TRANCOUNT_ZERO',
    # VAL oleada 3: PRU-14 bordes del umbral de horas (test/test_val_umbral_horas_bordes.sql), OBS-03 lista blanca de @idCorrelacion
    # (test/test_val_obs03_id_correlacion.sql) y F12-12 tarea de migracion (test/test_val_migrar.ps1)
    'VAL_PRU14_01_PORCENTAJE_FRONTERA', 'VAL_PRU14_02_CLASIFICACION_FRONTERA', 'VAL_PRU14_03_PARAMETRO_AUSENTE', 'VAL_PRU14_04_MAXIMO',
    'VAL_PRU14_05_VISTA_MISMA_REGLA', 'VAL_PRU14_TRANCOUNT_ZERO',
    # VAL PRU-13 / decision 3A (test/test_val_umbral_borde_alertas.sql): borde del 20 % y del 15 % en vista y motor de alertas
    'VAL_UMBRAL_01_BORDE_20', 'VAL_UMBRAL_02_BORDE_15', 'VAL_UMBRAL_TRANCOUNT_ZERO',
    'VAL_OBS03_01_SIN_CORRELACION_EN_LISTA', 'VAL_OBS03_02_LISTA_SIN_ENTRADAS_VIEJAS', 'VAL_OBS03_03_LECTURA_NO_ESCRIBE',
    'VAL_OBS03_04_NUCLEOS_SIN_EXECUTE_Y_CON_LLAMADOR', 'VAL_OBS03_TRANCOUNT_ZERO',
    'VAL_F1212_01_ESTADO_SOLO_LECTURA', 'VAL_F1212_02_APLICA_Y_REGISTRA', 'VAL_F1212_03_SALTA_APLICADAS', 'VAL_F1212_04_FALLA_NO_REGISTRA',
    'VAL_F1212_05_DERIVA_DETIENE', 'VAL_F1212_06_BASELINE_SIN_EJECUTAR', 'VAL_F1212_07_INVENTARIO_REAL',
    # VAL-migrar-detectar (test/test_val_migrar_detectar.ps1): deteccion de migraciones por marcadores y registro de solo detectadas
    'VAL_MDET_01_MARCADORES_COMPLETOS', 'VAL_MDET_02_DESPLIEGUE_LIMPIO_TODAS', 'VAL_MDET_03_ESTADO_16_CLASIFICA', 'VAL_MDET_04_PARCIAL_BLOQUEA',
    'VAL_MDET_05_SOLO_DETECTADAS_REGISTRA', 'VAL_MDET_06_APLICAR_EN_ORDEN', 'VAL_MDET_07_TRAS_APLICAR_TODAS', 'VAL_MDET_08_REAPLICAR_PARCIALES',
    'PLAN_PUBLIC_METADATA', 'PLAN_PUBLIC_CREATE', 'PLAN_PUBLIC_VIEW_CONSISTENT', 'PLAN_PUBLIC_IDEMPOTENT', 'PLAN_PUBLIC_UPDATE',
    'PLAN_PUBLIC_TWO_ACTORS', 'PLAN_PUBLIC_EXECUTOR_REQUIRED', 'PLAN_PUBLIC_RBAC', 'PLAN_PUBLIC_FOREIGN_PROGRAM_SCOPE',
    'PLAN_PUBLIC_INVALID_INPUT', 'PLAN_PUBLIC_DUPLICATE_BUSINESS_KEY', 'PLAN_PUBLIC_DUPLICATE_INP_TEXT', 'PLAN_PUBLIC_UPDATE_TO_TAKEN_INP', 'PLAN_PUBLIC_FOREIGN_PLAN',
    'PLAN_PUBLIC_ROLLBACK_SAVEPOINT', 'PLAN_PUBLIC_COMMIT_OWN_TRANSACTION', 'PLAN_PUBLIC_ROLLBACK_OWN_TRANSACTION',
    'CC003G01_CONCURRENT_PLAN_DUPLICATE_KEY', 'CC003G01_CONCURRENT_PLAN_IDEMPOTENT',
    'CC003G01_RUNTIME_EXECUTE_GRANTS', 'CC003G01_RUNTIME_INTERNAL_EXEC_DENIED', 'CC003G01_RUNTIME_DIRECT_DML_DENIED',
    'CC003G01_RUNTIME_BASE_TABLE_READ_DENIED', 'CC003G01_RUNTIME_PROVIDERS_FUNCTIONAL',
    # LB-004D (ONE_TABLE): soporte de solicitudes de revision (test/test_lb004d_support_binding.sql)
    'LB004D_SCHEMA_SHAPE', 'LB004D_UTC_V2_DATETIME2_7', 'LB004D_W1_VALID', 'LB004D_W1_IDEMPOTENT', 'LB004D_W1_INVALID', 'LB004D_W2_WITHOUT_SUPPORT', 'LB004D_W2_ATTACH', 'LB004D_W2_IDEMPOTENT', 'LB004D_W2_FOREIGN_AND_USED_FILE', 'LB004D_W2_STUDENT_NOT_EXECUTOR', 'LB004D_W2_INVALID_CONTEXT', 'LB004D_R1_AUTHORIZATION_MATRIX', 'LB004D_R2_TEACHER_SCOPE', 'LB004D_INTEGRITY', 'LB004D_W2_ATOMIC_ROLLBACK', 'LB004D_RUNTIME_LEAST_PRIVILEGE', 'LB004D_V1_UNCHANGED',
    # CULM-001 B.1 (test/test_culm001_b1_*.sql, test/test_culm001_b1.ps1, test/test_public_objects.sql)
    'CULM001_B1_VEN_00_FIRMA', 'CULM001_B1_VEN_01_SIN_TOLERANCIA', 'CULM001_B1_VEN_02_CON_TOLERANCIA', 'CULM001_B1_VEN_03_NULL_NEGATIVO_ES_CERO',
    'CULM001_B1_VEN_04_CANCELADA_SES010', 'CULM001_B1_VEN_04_LOTE_CONGELADO', 'CULM001_B1_VEN_05_PROCEDENCIA_ANTES_QUE_TOLERANCIA',
    'CULM001_B1_VEN_LOCK_HELD', 'CULM001_B1_VEN_TRANCOUNT_ZERO',
    'CULM001_B1_CAN_00_OBJETOS_Y_SEMILLAS', 'CULM001_B1_CAN_VALIDACIONES_PREVIAS', 'CULM001_B1_CAN_01_TITULAR_CANCELA', 'CULM001_B1_CAN_02_SOLO_TITULAR',
    'CULM001_B1_CAN_03_MOTIVO_SES013', 'CULM001_B1_CAN_04_CON_ASISTENCIA_SES012', 'CULM001_B1_CAN_05_DOBLE_SES011', 'CULM001_B1_CAN_06_FUERA_DE_CUMPLIMIENTO',
    'CULM001_B1_CAN_07_DESTINATARIOS', 'CULM001_B1_CAN_07_AMBITO_SEC002', 'CULM001_B1_CAN_08_PASADA_Y_TERMINADA', 'CULM001_B1_CAN_UV_SESION_ESTADO_VENTANA',
    'CULM001_B1_INV_SESION_CANCELACION_COHERENTE', 'CULM001_B1_CAN_TRANCOUNT_ZERO',
    'CULM001_B1_FES_00_OBJETOS_Y_SEMILLAS', 'CULM001_B1_FES_01_CARGA_2026', 'CULM001_B1_FES_02_CARGA_IDEMPOTENTE', 'CULM001_B1_FES_CARGA_AUTOMATICA',
    'CULM001_B1_FES_03_RECARGA_DESACTIVA_SIN_REVERTIR', 'CULM001_B1_FES_04_ENTRADAS_INVALIDAS', 'CULM001_B1_FES_05_CARGA_CONCURRENTE',
    'CULM001_B1_FES_06_38_FECHAS_2026_2027', 'CULM001_B1_FES_07_GENERACION_IDEMPOTENTE', 'CULM001_B1_FES_07_TUPLA_CONTEOS',
    'CULM001_B1_FES_08A_SIN_TRANSACCION_SYS001', 'CULM001_B1_FES_08B_PARIDAD_TUPLA', 'CULM001_B1_FES_08B2_TRANSACCION_EXTERNA_THROW',
    'CULM001_B1_FES_08B2_SIN_TUPLA', 'CULM001_B1_FES_08C_RUTA_FELIZ_TRANSACCION_EXTERNA', 'CULM001_B1_FES_08C_LLAMADOR_REVIERTE',
    'CULM001_B1_FES_09_PRECARGA_CON_FESTIVOS', 'CULM001_B1_FES_10_APLICAR_GRUPO', 'CULM001_B1_FES_11_APLICAR_PERIODO',
    'CULM001_B1_FES_12_SESIONES_REPORTADAS', 'CULM001_B1_FES_13_FECHA_LOCAL_VS_UTC', 'CULM001_B1_FES_INV_COHERENCIA', 'CULM001_B1_FES_CONSULTA_RBAC_PAGINACION',
    'CULM001_B1_MIG_01_UP_DOWN_UP', 'CULM001_B1_SEG_01_PERMISOS',
    # CULM-001 B.2 (test/test_culm001_b2_tomas.sql, _horas.sql, _qr.sql, test/test_culm001_b2.ps1, test/test_mass_period_close.sql,
    # test/test_public_objects.sql)
    'CULM001_B2_TOM_00_OBJETOS_Y_SEMILLAS', 'CULM001_B2_MIG_06_SECUENCIA', 'CULM001_B2_TOM_01_TOMA_UNICA_COMPORTAMIENTO_ACTUAL',
    'CULM001_B2_TOM_02_LOTE_REPETIDO', 'CULM001_B2_TOM_03_ABRIR_EN_VENTANA', 'CULM001_B2_TOM_04_REGLAS_DE_APERTURA',
    'CULM001_B2_TOM_05_LOTE_POR_TOMA', 'CULM001_B2_TOM_06_CIERRE_QR_MARCA_SJC', 'CULM001_B2_TOM_07_CIERRE_MANUAL',
    'CULM001_B2_TOM_08_CIERRE_IDEMPOTENTE', 'CULM001_B2_TOM_09_FALTANTES_Y_CORRECCION', 'CULM001_B2_TOM_10_CIERRE_AUTOMATICO',
    'CULM001_B2_TOM_12_CANCELAR_CON_TOMA', 'CULM001_B2_TOM_CONSULTAS', 'CULM001_B2_TOM_CONSULTAS_VALIDACION',
    'CULM001_B2_INV_TOMA_ESTADO_CIERRE', 'CULM001_B2_TOM_TRANCOUNT_ZERO',
    'CULM001_B2_HOR_00_FUNCIONES_Y_COLUMNAS', 'CULM001_B2_HOR_01_DOS_TOMAS', 'CULM001_B2_HOR_02_DURACIONES_DISTINTAS',
    'CULM001_B2_HOR_03_SESION_CANCELADA', 'CULM001_B2_HOR_04_EXCUSA_EN_DENOMINADOR', 'CULM001_B2_HOR_05_UMBRALES',
    'CULM001_B2_HOR_06_SIN_REGISTRO_FUERA_DEL_DENOMINADOR', 'CULM001_B2_HOR_07_KPIS_POR_HORAS',
    # D.8 renombro HOR_07_DIFERIDOS_SIN_DUPLICAR a HOR_07_DIFERIDOS_POR_HORAS (la equivalencia 2 tomas = 1 toma deja de aplicar con horas) y
    # C.1 movio HOR_10 a CULM001_C_HOR_10_CIERRE_POR_HORAS: el registro conserva solo los ids que la suite emite hoy.
    'CULM001_B2_HOR_07_DIFERIDOS_POR_HORAS',
    'CULM001_B2_HOR_08_RECLAMO_VARIAS_TOMAS', 'CULM001_B2_HOR_09_CABECERA_SIN_DETALLE', 'CULM001_C_HOR_10_CIERRE_POR_HORAS',
    'CULM001_B2_HOR_11_UNIDADES', 'CULM001_B2_HOR_TRANCOUNT_ZERO',
    'CULM001_C_ALERTAS', 'CULM001_C_REVISIONES', 'CULM001_C_CIERRE_BLOQUEO_Y_RESOLUCION', 'CULM001_C_CIERRE_MOTOR_APAGADO_Y_UNA_FILA',
    'CULM001_C_AUDIENCIAS_Y_PERMISOS',
    'CULM001_B2_QR_00_OBJETOS_Y_SEMILLAS', 'CULM001_B2_QR_01_ABRIR_QR_REGLAS', 'CULM001_B2_QR_02_PIN_UNICO',
    'CULM001_B2_QR_03_REGISTRO_TOKEN_Y_PIN', 'CULM001_B2_QR_04_IDEMPOTENCIA', 'CULM001_B2_QR_05_TOKEN_ANTERIOR_TOLERANCIA',
    'CULM001_B2_QR_06_OTRO_GRUPO', 'CULM001_B2_QR_07_MATRICULA_NO_ACTIVA', 'CULM001_B2_QR_08_ENTRADAS_Y_TOKEN_CERRADO',
    'CULM001_B2_QR_09_ROTACION_AUTOMATICA', 'CULM001_B2_QR_10_SESION_CANCELADA', 'CULM001_B2_QR_INVARIANTES', 'CULM001_B2_QR_TRANCOUNT_ZERO',
    'CULM001_B2_SEG_01_PERMISOS',
    'CULM001_B2_MIG_03_DOWN_RESTAURA', 'CULM001_B2_MIG_01_UP_CON_DATOS', 'CULM001_B2_MIG_02_UP_IDEMPOTENTE',
    'CULM001_B2_MIG_05_DOBLE_DESPLIEGUE', 'CULM001_B2_MIG_04_UP_DOWN_UP_15_16', 'CULM001_B2_MIG_03_COLAPSO_SIN_CONFIRMACION',
    'CULM001_B2_MIG_03_COLAPSO_CONFIRMADO', 'CULM001_B2_SEG_02_FIXTURES_REPETIBLES', 'CULM001_B2_TOM_10_CIERRE_AUTOMATICO_CONCURRENTE',
    'CULM001_B2_TOM_08_CIERRE_CONCURRENTE',
    # CULM-001 D.3 y D.6 (test/test_culm001_d3_parametros.sql, test_culm001_d6_auditoria.sql, test/test_culm001_d3.ps1)
    'CULM001_D3_00_OBJETOS_Y_SEMILLAS', 'CULM001_D3_15_LISTA_BLANCA_COHERENTE', 'CULM001_D3_01_CAMBIO_VALIDO', 'CULM001_D3_14_EFECTO_INMEDIATO',
    'CULM001_D3_02_RED_PROTEGIDO', 'CULM001_D3_03_GRUPOS_NO_EDITABLES', 'CULM001_D3_04_TIPOS', 'CULM001_D3_05_RANGO', 'CULM001_D3_06_VALORES_PERMITIDOS',
    'CULM001_D3_07_REGLA_CRUZADA', 'CULM001_D3_08_VERSION_ANTIGUA', 'CULM001_D3_10_MOTIVO_CORTO', 'CULM001_D3_11_VALOR_IGUAL', 'CULM001_D3_12_RBAC',
    'CULM001_D3_18_MILISEGUNDOS_007', 'CULM001_D3_13_CONSULTA_PAGINADA', 'CULM001_D3_13_HISTORIAL_PAGINADO', 'CULM001_D3_17_DOS_INSTITUCIONES',
    'CULM001_D3_TRANCOUNT_ZERO', 'CULM001_D3_SEG_01_PERMISOS',
    'CULM001_D3_09_CONCURRENCIA', 'CULM001_D3_16_MIG_UP_DOWN_UP',
    'CULM001_D6_00_OBJETOS_Y_SEMILLAS', 'CULM001_D6_04_SIN_FILTROS_NUEVOS', 'CULM001_D6_01_FILTRO_CORRELACION', 'CULM001_D6_02_SOLO_ADMINISTRACION',
    'CULM001_D6_03_FILTROS_EXCLUYENTES', 'CULM001_D6_05_PARAMETROS_EXPLICITOS', 'CULM001_D6_RBAC', 'CULM001_D6_06_DOS_INSTITUCIONES',
    'CULM001_D6_TRANCOUNT_ZERO', 'CULM001_D6_MIG_01_UP_DOWN_UP',
    # DEC-074: se retiro la carga masiva (D.5, HU171); sus casos de la alta individual siguen en test/test_alta_individual_tipo_documento.sql
    'ALTA_TIPO_DOC_PARAMETRO', 'ALTA_LLAMADAS_SIN_TIPO_DOC', 'ALTA_TIPO_DOC_TRANCOUNT_ZERO',
    # DEC-074: retiro de la carga masiva (test/test_dec074_retiro_carga_masiva.sql, migracion 44)
    'DEC074_OBJETOS_RETIRADOS', 'DEC074_ALTA_INDIVIDUAL_INTACTA', 'DEC074_TRANCOUNT_ZERO',
    # INT-003 (test/test_int003_sincronizar_mensaje.sql): usp_sincronizar_mensaje_usuario (migracion 45)
    'INT003_01_ACTUALIZA_TEXTO', 'INT003_02_MISMO_TEXTO_SIN_ESCRITURA', 'INT003_03_CODIGO_INEXISTENTE',
    'INT003_04_CAMPOS_OBLIGATORIOS', 'INT003_05_CORRELACION_OBLIGATORIA', 'INT003_06_SOLO_TEXTO', 'INT003_TRANCOUNT_ZERO',
    # INT-004 (test/test_int004_sincronizar_parametro.sql): usp_sincronizar_parametro_catalogo_externo (migracion 73)
    'INT004_01_APLICA_VALOR', 'INT004_02_MISMO_VALOR_SIN_ESCRITURA', 'INT004_03_EVENTO_DUPLICADO', 'INT004_04_ULTIMO_EVENTO_GANA',
    'INT004_05_CLAVE_DESCONOCIDA', 'INT004_06_VALIDA_TIPO_Y_RANGO', 'INT004_07_DELETE_VUELVE_A_DEFECTO', 'INT004_08_ENTRADAS_INVALIDAS',
    'INT004_09_RECONCILIACION_SIN_EVENTO', 'INT004_10_CLAVE_INACTIVA', 'INT004_TRANCOUNT_ZERO', 'INT004_MIG73_UP_DOWN_UP',
    # INT-004 (test/test_int004_formato_cidr.sql): formato CIDR_LIST de parametros (migracion 74)
    'INT004F_01_FORMATO_CIDR_LIST', 'INT004F_02_SEMILLA_FORMATO', 'INT004F_03_SINCRONIZACION_RECHAZA_CIDR_INVALIDO',
    'INT004F_04_SIN_FORMATO_NO_AFECTA', 'INT004F_05_EDICION_LOCAL_MISMA_REGLA', 'INT004F_TRANCOUNT_ZERO', 'INT004_MIG74_UP_DOWN_UP',
    # IDENT-002 (test/test_ident002_activacion_cuentas.sql): usp_consultar_reenvio_activacion_cuenta (migracion 46)
    'IDENT002_ACT_A00', 'IDENT002_ACT_R01', 'IDENT002_ACT_R02', 'IDENT002_ACT_R03', 'IDENT002_ACT_R04', 'IDENT002_ACT_G01',
    'TEST_IDENT002_ACTIVACION_CUENTAS',
    # CULM-001 D.4 (test/test_culm001_d4_admision.sql, test/test_culm001_d4.ps1)
    'CULM001_D4_01_ALTA_NUEVA', 'CULM001_D4_02_PERSONA_EXISTENTE', 'CULM001_D4_03_YA_ADMITIDO', 'CULM001_D4_04_PERSONAS_DISTINTAS',
    'CULM001_D4_05_PROGRAMA_FUERA_DE_AMBITO', 'CULM001_D4_06_CORREO_INSTITUCIONAL', 'CULM001_D4_07_CONTRASENA_INICIAL', 'CULM001_D4_08_RBAC',
    'CULM001_D4_09_SIN_FILAS_PARCIALES', 'CULM001_D4_10_CORRECCION_POR_JERARQUIA', 'CULM001_D4_11_PROGRAMAS_PAGINADOS',
    'CULM001_D4_11_ERRORES_DE_VALIDACION', 'CULM001_D4_12_UP_DOWN_UP',
    # CULM-001 D.1 (test/test_culm001_d1_plazo_justificacion.sql, test/test_culm001_d1.ps1)
    'CULM001_D1_07_FUNCION', 'CULM001_D1_01_RECIENTE', 'CULM001_D1_02_ULTIMO_DIA', 'CULM001_D1_03_VENCIDA', 'CULM001_D1_04_PARAMETRO',
    'CULM001_D1_05_V1', 'CULM001_D1_06_PROPIEDAD_ANTES_QUE_PLAZO', 'CULM001_D1_08_PARAMETRO_AUSENTE', 'CULM001_D1_09_FECHA_LOCAL',
    'CULM001_D1_12_REINTENTO_IDEMPOTENTE', 'CULM001_D1_10_SESIONES_MATERIA_ESTUDIANTE', 'CULM001_D1_10_ERRORES_DE_VALIDACION', 'CULM001_D1_SEG_PERMISOS',
    'CULM001_D1_03_AUTOCOMMIT', 'CULM001_D1_11_UP_DOWN_UP', 'CULM001_D1_RB_01_DOWN_GUARD',
    # CULM-001 D.2 (test/test_culm001_d2_soportes_categoria.sql, test/test_culm001_d2.ps1)
    'CULM001_D2_01_TRES_SOPORTES', 'CULM001_D2_02_MAXIMO', 'CULM001_D2_03_DUPLICADO', 'CULM001_D2_04_SOPORTE_NO_UTILIZABLE', 'CULM001_D2_05_SOPORTE_OBLIGATORIO',
    'CULM001_D2_06_CODIGO_Y_NOMBRE', 'CULM001_D2_07_CATEGORIA_INEXISTENTE', 'CULM001_D2_08_V2', 'CULM001_D2_09_DESCARGA_DE_CADA_SOPORTE', 'CULM001_D2_10_CONSULTAS',
    'CULM001_D2_12_PLAZO_VENCIDO', 'CULM001_D2_15_REINTENTO_IDEMPOTENTE', 'CULM001_D2_CFG_CONFIGURACION', 'CULM001_D2_16_SIN_INSERT_EXEC', 'CULM001_D2_14_TD_059',
    'CULM001_D2_SEG_PERMISOS', 'CULM001_D2_13_UP_DOWN_UP', 'CULM001_D2_13_DOWN_SIN_CONFIRMACION', 'CULM001_D_RB_01_ORDEN_DE_DOWN',
    # CULM-001 D.7 (test/test_culm001_d7_retiro.sql, test/test_culm001_d7.ps1)
    'CULM001_D7_01_SP_RETIRADO', 'CULM001_D7_02_SIN_PERMISOS', 'CULM001_D7_05_LOTE_Y_TOMA_INTACTOS', 'CULM001_D7_04_TOKEN_VENTANA_VENCIDA',
    'CULM001_D7_TRANCOUNT_ZERO', 'CULM001_D7_03_UP_DOWN_UP',
    # CULM-001 D.8 (test/test_culm001_d8_kpis_horas.sql, test/test_culm001_d8.ps1)
    'CULM001_D8_01_COMPARATIVAS', 'CULM001_D8_02_TENDENCIA', 'CULM001_D8_03_CONSOLIDADO', 'CULM001_D8_04_REGRESION_UNA_TOMA', 'CULM001_D8_05_SIN_LITERAL_A',
    'CULM001_D8_06_CANCELADA_NO_SUMA', 'CULM001_D8_07_GRANO_GRUPO_PROGRAMA', 'CULM001_D8_09_REDONDEO_SUMA_100', 'CULM001_D8_TRANCOUNT_ZERO', 'CULM001_D8_08_UP_DOWN_UP',
    # HU018 / HU019 (test/test_hu018_hu019_plan_horas_estudiante.sql, test/test_hu018_hu019.ps1, test/test_public_objects.sql)
    'HU018_PLAN_ESTRUCTURA_ORDEN', 'HU018_PLAN_EXCLUSIONES', 'HU018_PLAN_CURSANDO', 'HU018_PLAN_PRIVACIDAD', 'HU018_PLAN_COLUMNAS',
    'HU019_HORAS_PROGRAMADAS', 'HU019_HORAS_VALIDACIONES', 'HU018_HU019_SEG_01', 'HU018_HU019_MIG_UP_DOWN_UP',
    # PC BD-1: tomas como puntos de control, minutos por tramos (test/test_pc_calculo_tramos.sql)
    'PC_CAL_01', 'PC_CAL_02', 'PC_CAL_03', 'PC_CAL_04', 'PC_CAL_05', 'PC_CAL_06', 'PC_CAL_07', 'PC_CAL_08', 'PC_CAL_09', 'PC_CAL_10',
    'PC_CAL_11', 'PC_CAL_12', 'PC_CAL_13', 'PC_CAL_14', 'PC_INV_01', 'PC_CAL_TRANCOUNT_ZERO',
    # PC BD-2 / BD-3 / BD-4: ciclo de vida de la toma, reclamo por toma, permisos y migracion 37 (test/test_pc_puntos_control.sql,
    # test/test_public_objects.sql, test/test_pc_migracion_37.ps1)
    'PC_TOM_00_OBJETOS_Y_SEMILLAS', 'PC_TOM_01_EDICION_EN_VENTANA', 'PC_TOM_02_ULTIMA_HASTA_MARGEN', 'PC_TOM_03_CIERRE_MANUAL_MARCA',
    'PC_TOM_04_TOPE_20', 'PC_TOM_05_CONSULTAS', 'PC_REC_01_RADICAR_V4', 'PC_REC_02_TOMA_SIN_AUSENCIA', 'PC_REC_03_DUPLICADO',
    'PC_REC_04_TOMA_DE_OTRA_SESION', 'PC_REC_05_APROBADA_PRESENTE', 'PC_REC_06_APROBADA_JUSTIFICADA_SOLO_LA_TOMA', 'PC_REC_07_LEGADO_SESION',
    'PC_REC_08_IDEMPOTENCIA_Y_RESULTADO', 'PC_REC_09_RETIRADO_PERMITE_OTRO', 'PC_REC_10_CONSULTAS_RECLAMOS', 'PC_TRANCOUNT_ZERO', 'PC_SEG_01',
    'PC_BAN_01_TOMA_EN_BANDEJA', 'PC_BAN_02_SESION_COMPLETA_NULL', 'PC_BAN_03_COLUMNAS_AL_FINAL', 'PC_BAN_04_AMBITO_Y_SIN_DUPLICADOS', 'PC_BAN_TRANCOUNT_ZERO',
    # CIERRE-W1A (test/test_cierre_w1a_docente_reclamos_padron.sql): busqueda y filtro de grupo en reclamos del docente; busqueda en el padron
    'W1A_REC_01_BUSQUEDA_JUSTIFICACION', 'W1A_REC_02_BUSQUEDA_CAMPOS', 'W1A_REC_03_FILTRO_GRUPO', 'W1A_REC_04_PAGINACION_TOTAL', 'W1A_REC_05_SIN_FILTROS_IGUAL',
    'W1A_PAD_01_BUSQUEDA', 'W1A_PAD_02_PAGINACION_TOTAL', 'W1A_PAD_03_SIN_BUSQUEDA_IGUAL', 'W1A_PAD_04_AMBITO', 'W1A_TRANCOUNT_ZERO',
    'PC_MIG_01_UP_DOWN_UP', 'PC_MIG_02_DOWN_SIN_CONFIRMACION',
    # CULM-001 / DEC-065 (test/test_mrm_solicitud_sesion.sql, test/test_mrm_solicitud_sesion.ps1, test/test_public_objects.sql)
    'CULM001_MRM_00_OBJETOS_Y_SEMILLAS', 'CULM001_MRM_01_DOCENTE_CREA_SOLICITUD_PENDIENTE', 'CULM001_MRM_02_VISTAS_ESTADO_SOLICITUD',
    'CULM001_MRM_03_ESTUDIANTE_NO_VE_PENDIENTE', 'CULM001_MRM_04_PENDIENTE_NO_ADMITE_TOMAS', 'CULM001_MRM_05_APROBAR', 'CULM001_MRM_06_RECHAZAR',
    'CULM001_MRM_07_CONSULTA_PAGINADA_COORDINADOR', 'CULM001_MRM_08_DESTINATARIOS', 'CULM001_MRM_09_GRUPOS_SOLO_COORDINADOR', 'CULM001_MRM_SOLICITUD_SESION',
    'CULM001_MRM_08_DESTINATARIOS_SOLO_COORDINADOR', 'CULM001_MRM_08_DESTINATARIOS_AMBITO_SEC002', 'CULM001_MRM_07_SOLO_COORDINADOR',
    'CULM001_MRM_TRANCOUNT_ZERO', 'CULM001_MRM_SEG_01', 'MRM_MIG_UP_DOWN_UP', 'CULM001_MRC_SEG_01', 'MRC_MIG_UP_DOWN_UP',
    # CULM-001 / DEC-065 (5) (test/test_mrm_registro_compuesto.sql, test/test_mrm_registro_compuesto.ps1, test/test_public_objects.sql)
    'CULM001_MRM_REG_00_OBJETOS_Y_PERMISOS', 'CULM001_MRM_REG_01_DECANO_CON_FACULTAD', 'CULM001_MRM_REG_02_FALLO_FACULTAD_NO_DEJA_PERSONA', 'CULM001_MRM_REG_03_DEC_020',
    'CULM001_MRM_REG_04_RBAC_DECANO_CON_FACULTAD', 'CULM001_MRM_REG_05_COORDINADOR_CON_PROGRAMA', 'CULM001_MRM_REG_06_FALLO_PROGRAMA_NO_DEJA_PERSONA',
    'CULM001_MRM_REG_07_RBAC_Y_TITULARIDAD_COORDINADOR_CON_PROGRAMA', 'CULM001_MRM_REG_08_FALLO_POSTERIOR_REVIERTE_TODO', 'CULM001_MRM_REG_09_PUBLICOS_ANTERIORES',
    'CULM001_MRM_REG_10_TRANCOUNT_ZERO', 'CULM001_MRG_SEG_01', 'MRG_MIG_UP_DOWN_UP',
    # Migracion 34: validaciones compartidas de sesion (test/test_dedup_validaciones_sesion.ps1)
    'DVS_MIG_UP_DOWN_UP',
    # HU177: retiro del flujo propio de recuperacion de contrasena (test/test_hu177_retiro.ps1)
    'HU177_RETIRO_MIG',
    # CULM-001 D.9-a: hallazgos medios y bajos (test/test_culm001_d9_hallazgos.sql) y migracion 28 (test/test_culm001_d9.ps1).
    # Estaban escritos desde 2026-11-08 pero ningun runner los ejecutaba (auditoria de pruebas 2026-11-15).
    'CULM001_D9_MSG_01', 'CULM001_D9_DEC_01', 'CULM001_D9_DEC_05', 'CULM001_D9_DEC_02', 'CULM001_D9_DEC_03', 'CULM001_D9_DEC_04',
    'CULM001_D9_PER_01', 'CULM001_D9_PER_02', 'CULM001_D9_HOR_01', 'CULM001_D9_TRX_01',
    'CULM001_D9_CRU_01', 'CULM001_D9_TRX_02', 'CULM001_D9_TRX_03', 'CULM001_D9_MIG_UP_DOWN_UP',
    # DEC-081 (test/test_receso_academico.sql, migracion 68): receso academico del periodo
    'REC_01_OBJETOS_Y_SEMILLAS', 'REC_02_ADMIN_CREA_Y_CANCELA', 'REC_02_RECHAZO_POR_PERFIL', 'REC_03_RECHAZOS_DE_VALIDACION',
    'REC_04_SESION_CON_ASISTENCIA_NO_SE_TOCA', 'REC_05_GRUPOS_NUEVOS_NACEN_CANCELADOS', 'REC_06_RETIRAR', 'REC_07_PREVISUALIZACION',
    'REC_08_NO_CUENTA_EN_ASISTENCIA', 'REC_09_LECTURA_Y_DESTINATARIOS', 'REC_10_FESTIVOS_POR_CODIGO', 'REC_TRANCOUNT_ZERO',
    # Revision final P3 (test/test_p3_revision_final_bd.sql, migracion 69): defectos de BD BD-1..BD-10
    'P3_BD_01_PREVISUALIZAR_ASIGNATURA_COMPARTIDA', 'P3_BD_01B_PREVISUALIZAR_SIN_PROGRAMA_SEC_002', 'P3_BD_02_ELIMINAR_PERIODO_CON_RECESOS',
    'P3_BD_03_PERIODOS_SIN_SOLAPE', 'P3_BD_04_MATRICULA_MANUAL_PROGRAMA_COMUN', 'P3_BD_05_NUMERO_SEMANA_SESION_MANUAL',
    'P3_BD_06_SOLICITUD_RECHAZADA_FUERA_DEL_CRONOGRAMA', 'P3_BD_07_HORAS_PERIODO_DECANO', 'P3_BD_08_CONSOLIDADO_SIN_REGISTRO_SOLO_DICTADAS',
    'P3_BD_09_NOMBRE_DOCENTE_GRUPO_COMPARTIDO', 'P3_BD_10_MENSAJES_Y_ACTUALIZACION_GRUPO', 'P3_BD_11_CONSOLIDADO_SOLO_PROGRAMAS_DEL_AMBITO', 'P3_BD_12_MATRICULA_QR_PROGRAMA_COMUN', 'P3_BD_TRANCOUNT_ZERO',
    # SES-GEN-01: calendario de sesiones del semestre (test/test_ses_gen_01_calendario_semestre.sql, migracion 64)
    'SES_GEN_01_PER_CALC', 'SES_GEN_01_PER_RECHAZO', 'SES_GEN_01_PER_EDIT', 'SES_GEN_01_B1_B2', 'SES_GEN_01_B5', 'SES_GEN_01_B7',
    'SES_GEN_01_B2B', 'SES_GEN_01_PREVIEW', 'SES_GEN_01_B1_SIN_VINCULO_ASI_014', 'SES_GEN_01_ASI_013', 'SES_GEN_01_RUNTIME_GRANT',
    'SES_GEN_01_MIG_UP_DOWN_UP',
    # CULM-001 / DEC-064: sesiones manuales (test/test_sesiones_manuales_notificacion.sql) y migracion 29 (.ps1). Mismo caso.
    'CULM001_SMN_00_OBJETOS_Y_SEMILLAS', 'CULM001_SMN_01_DESTINATARIOS_GRUPO_MIXTO', 'CULM001_SMN_01_COORDINADOR_DOS_PROGRAMAS_UNA_FILA',
    'CULM001_SMN_02_SESION_NO_MANUAL_SIN_DESTINATARIOS', 'CULM001_SMN_03_SOLO_DOCENTE', 'CULM001_SMN_04_COORDINADOR_INACTIVO_OMITIDO',
    'CULM001_SMN_05_COORDINADOR_CANCELA', 'CULM001_SMN_05_GRUPO_MIXTO_SEGUNDO_COORDINADOR', 'CULM001_SMN_06_RECHAZOS',
    'CULM001_SMN_07_MOTIVOS', 'CULM001_SMN_07_MOTIVOS_SOLO_COORDINADOR', 'CULM001_SMN_TRANCOUNT_ZERO',
    'CULM001_SESIONES_MANUALES_NOTIFICACION', 'SMN_MIG_UP_DOWN_UP',
    # FIX-CIERRE-001: cierre masivo sin periodo aproximado y alta de decano con facultad exacta (test/test_fix_cierre_001_cierre_masivo.sql y test/test_fix_cierre_001_decano.sql)
    'FIX001_CIE_01_CODIGO_INEXISTENTE', 'FIX001_CIE_02_CODIGO_VACIO', 'FIX001_CIE_03_CODIGO_VALIDO', 'FIX001_DEC_01_NOMBRE_APROXIMADO',
    'FIX001_DEC_02_COMODIN', 'FIX001_DEC_03_NOMBRE_INEXISTENTE', 'FIX001_DEC_04_ID_INEXISTENTE', 'FIX001_DEC_05_NOMBRE_EXACTO',
    'FIX001_DEC_06_ID_EXISTENTE', 'FIX001_DEC_07_SIN_FACULTAD', 'FIX001_CIE_TRANCOUNT_ZERO', 'FIX001_DEC_TRANCOUNT_ZERO',
    # FIX-CIERRE-002: el cierre masivo solo se ejecuta sobre un periodo terminado (test/test_fix_cierre_002_periodo_no_terminado.sql)
    'FIX002_CIE_01_VIGENTE', 'FIX002_CIE_02_PLANEACION', 'FIX002_CIE_03_DIA_FECHA_FIN', 'FIX002_CIE_04_PERIODO_TERMINADO', 'FIX002_CIE_05_TRANCOUNT_ZERO',
    # VAL-pendientes-john PRU-13: borde exacto del plazo de reclamo (test/test_val_pru13_borde_plazo_reclamo.sql)
    'VAL_PRU13_01_FN_ULTIMO_MINUTO_LOCAL', 'VAL_PRU13_02_FN_FRONTERA_DIA_LOCAL', 'VAL_PRU13_03_SP_ULTIMO_MINUTO_VALIDO', 'VAL_PRU13_04_SP_PRIMER_MINUTO_VENCIDO',
    'VAL_PRU13_TRANCOUNT_ZERO',
    # VAL-pendientes-john PRU-15: periodo cerrado y doble cierre (test/test_val_pru15_periodo_cerrado.sql)
    'VAL_PRU15_00_TERMINADO_SIN_CIERRE_ADMITE', 'VAL_PRU15_01_CIERRE_MARCA_PERIODO', 'VAL_PRU15_02_ABRIR_TOMA', 'VAL_PRU15_03_LOTE_TOMA',
    'VAL_PRU15_04_LOTE_SESION', 'VAL_PRU15_05_CERRAR_TOMA', 'VAL_PRU15_06_RECLAMO_NUEVO', 'VAL_PRU15_07_RESOLVER_RECLAMO',
    'VAL_PRU15_08_RETIRAR_RECLAMO', 'VAL_PRU15_09_DOBLE_CIERRE', 'VAL_PRU15_10_OTRO_PERIODO_NO_AFECTADO', 'VAL_PRU15_TRANCOUNT_ZERO',
    # CIERRE-W1B: RBAC por perfil exacto, coordinadores paginados del decano y nombres separados (test/test_w1b_directorios.sql)
    'W1B_RBAC_01_NOMBRE_COMPLETO', 'W1B_RBAC_02_CODIGO', 'W1B_RBAC_03_SUBCADENA_RECHAZADA', 'W1B_RBAC_04_COMODIN', 'W1B_RBAC_05_ELEMENTO_VACIO',
    'W1B_RBAC_06_LISTA', 'W1B_COO_01_LISTADO', 'W1B_COO_02_AISLAMIENTO', 'W1B_COO_03_DECANO_SIN_FACULTAD', 'W1B_COO_04_BUSQUEDA', 'W1B_COO_05_ESTADO',
    'W1B_COO_06_SIN_PROGRAMA', 'W1B_COO_07_PAGINACION', 'W1B_COO_08_RECHAZOS', 'W1B_NOM_01_DOCENTES', 'W1B_NOM_02_ESTUDIANTES', 'W1B_NOM_03_DECANOS', 'W1B_NOM_04_DECANOS_CORREO_TIPO',
    'W1B_TRANCOUNT_ZERO',
    # CIERRE-W2A: filtro por caracter, opciones del consolidado con ambito y estado del periodo (test/test_w2a_coordinador_listados.sql)
    'W2A_ASI_01_FILTRO_CARACTER', 'W2A_ASI_02_TOTAL_POR_CARACTER', 'W2A_ASI_03_VACIO_E_INEXISTENTE', 'W2A_ASI_04_AISLAMIENTO', 'W2A_ASI_05_PROGRAMA_AJENO',
    'W2A_OPC_01_AMBITO_COORDINADOR', 'W2A_OPC_02_AISLAMIENTO', 'W2A_OPC_03_PERIODO', 'W2A_OPC_04_DECANO_Y_ADMINISTRADOR',
    'W2A_OPC_05_RECHAZOS', 'W2A_PER_01_ESTADO', 'W2A_PER_02_SIEMPRE_CON_ESTADO', 'W2A_TRANCOUNT_ZERO',
    # CIERRE-W2B: sesiones del estudiante ordenadas y paginadas en la base y resumen de materias (test/test_w2b_estudiante_resumen.sql)
    'W2B_SES_01_ORDEN_CRONOLOGICO', 'W2B_SES_02_DESEMPATE_POR_ID', 'W2B_SES_03_PAGINAS', 'W2B_SES_04_FILTRO_GRUPO', 'W2B_SES_05_AISLAMIENTO',
    'W2B_RES_01_COHERENCIA_CON_LISTADO', 'W2B_RES_02_RIESGO_Y_HORAS_DE_FALTA', 'W2B_RES_03_UMBRAL_DEL_CATALOGO', 'W2B_RES_04_SOLO_MATRICULA_INSCRITA',
    'W2B_RES_05_AISLAMIENTO', 'W2B_RES_06_PERMISO_RUNTIME', 'W2B_RES_06_RECHAZOS', 'W2B_TRANCOUNT_ZERO',
    # CIERRE-W3M: matriz de asistencia del grupo y resumen de sesiones del docente (test/test_w3m_matriz_asistencia.sql)
    'W3M_MAT_01_CELDAS', 'W3M_MAT_02_COMO_LA_VISTA', 'W3M_MAT_03_PAGINACION', 'W3M_MAT_04_BUSQUEDA', 'W3M_MAT_05_SIN_SESIONES', 'W3M_MAT_06_RESUMEN_BUSQ',
    'W3M_SES_01_ESTADOS', 'W3M_SES_02_CONTEOS', 'W3M_SES_03_GRUPO', 'W3M_SES_04_SIN_SESIONES', 'W3M_AMB_01_RECHAZOS', 'W3M_TRANCOUNT_ZERO',
    # CIERRE-W3I: indicadores de los tableros por rol, aforo y nivel de permanencia (test/test_w3i_indicadores.sql)
    'W3I_COO_01_TOTALES', 'W3I_COO_02_SIN_PERIODO', 'W3I_COO_03_AISLAMIENTO', 'W3I_DEC_01_TOTALES', 'W3I_DEC_02_AISLAMIENTO', 'W3I_ADM_01_TOTALES',
    'W3I_DOC_01_RESUMEN', 'W3I_DOC_02_AMBITO', 'W3I_PER_01_CONSOLIDADO', 'W3I_DIF_01_PERDIDA', 'W3I_TRANCOUNT_ZERO',
    # ATA P1-A/B: edicion durante la sesion, cierre al fin y denominador por horas del periodo (test/test_ata_p1_tomas_denominador.sql)
    'ATA_P1_A00_MARGEN_DEFECTO_CERO', 'ATA_P1_A01_EDITAR_TOMA_CERRADA', 'ATA_P1_A02_ESEDITABLE_EN_VENTANA', 'ATA_P1_A03_TRAS_VENTANA_SES_008',
    'ATA_P1_A04_CIERRE_AL_FIN', 'ATA_P1_B01_DENOMINADOR_PERIODO', 'ATA_P1_B02_CANCELADA_NO_SUMA', 'ATA_P1_B03_SOLICITUD_NO_APROBADA',
    'ATA_P1_B04_ALERTAS_SOBRE_VISTA', 'ATA_P1_B05_PROGRAMA_GRUPO_HORAS', 'ATA_P1_TRANCOUNT_ZERO',
    # ATA P1-C: aviso de falta por sesion (test/test_ata_p1_aviso_falta.sql)
    'ATA_P1_C00_OBJETOS', 'ATA_P1_C01_SESIONES_PENDIENTES', 'ATA_P1_C02_FALTAS_POR_TOMA', 'ATA_P1_C03_REGISTRAR_IDEMPOTENTE', 'ATA_P1_C04_SESION_INEXISTENTE',
    'ATA_P1_C05_HABILITADO_FALSE', 'ATA_P1_C06_ATRASO_MAXIMO', 'ATA_P1_C_TRANCOUNT_ZERO',
    # NOTOMA-001: aviso al coordinador de la sesion sin toma (test/test_notoma_aviso_sin_toma.sql)
    'NOTOMA_00_OBJETOS', 'NOTOMA_01_PENDIENTES', 'NOTOMA_02_DESTINATARIOS', 'NOTOMA_03_REGISTRAR_IDEMPOTENTE', 'NOTOMA_04_SESION_INEXISTENTE',
    'NOTOMA_05_HABILITADO_FALSE', 'NOTOMA_06_ATRASO_MAXIMO', 'NOTOMA_07_SIN_ESTUDIANTES', 'NOTOMA_08_DOCENTE_INACTIVO', 'NOTOMA_TRANCOUNT_ZERO',
    # ATA D9: nueva toma cierra la anterior (test/test_ata_p1_tomas_denominador.sql)
    'ATA_D9_01_NUEVA_TOMA_CIERRA_ANTERIOR', 'ATA_D9_02_MAXIMO_TOM_004_NO_CIERRA', 'ATA_D9_03_SIN_ABIERTA_COLUMNAS_NULL', 'ATA_D9_04_CIERRE_MANUAL_SIN_CAMBIOS',
    # ATA P1: migraciones 50 y 51 (test/test_ata_p1_migraciones.ps1)
    'ATA_P1_MIG_UP_DOWN_UP',
    # NOTOMA-001: migracion 57 (test/test_notoma_migraciones.ps1)
    'NOTOMA_MIG_UP_DOWN_UP',
    # ATA D6/D7: solicitudes de sesion del docente y calendario (test/test_ata_p2_solicitudes_calendario.sql)
    'ATA_P2_00_OBJETOS_Y_PERMISOS', 'ATA_P2_01_DOCENTE_VE_SUS_PENDIENTES', 'ATA_P2_02_TODAS_FILTRO_Y_PAGINACION', 'ATA_P2_03_AISLAMIENTO_Y_RBAC',
    'ATA_P2_04_CALENDARIO_DOCENTE', 'ATA_P2_05_CALENDARIO_ESTUDIANTE', 'ATA_P2_06_RANGO_Y_RBAC', 'ATA_P2_TRANCOUNT_ZERO',
    # ATA D10: faltas por reclamar del estudiante (test/test_ata_d10_faltas_reclamables.sql)
    'ATA_D10_00_OBJETOS_Y_PERMISOS', 'ATA_D10_01_ANTES_DEL_AVISO', 'ATA_D10_02_TOMAS_EN_FALTA', 'ATA_D10_03_RECLAMO', 'ATA_D10_04_PLAZO_VENCIDO',
    'ATA_D10_05_MARCA_CORREGIDA', 'ATA_D10_06_MATRICULA_CANCELADA', 'ATA_D10_07_AISLAMIENTO', 'ATA_D10_08_PAGINACION', 'ATA_D10_09_RBAC_Y_VALIDACIONES',
    'ATA_D10_TRANCOUNT_ZERO',
    # ATA D11: retiro de la oferta de grupos del estudiante (test/test_ata_k_retiro_oferta_estudiante.sql) y migracion 55 (up/down/up)
    'ATA_K_01_OFERTA_ESTUDIANTE_RETIRADA', 'ATA_K_02_OFERTA_DOCENTE_CONSERVADA', 'ATA_K_MIG_UP_DOWN_UP',
    # HU074: activar o inactivar asignaturas (test/test_hu074_estado_asignatura.sql) y migracion 58 (up/down/up, test/test_hu074_migracion.ps1)
    'HU074_01_INACTIVAR_SIN_GRUPOS', 'HU074_02_REACTIVAR', 'HU074_03_GRUPO_PERIODO_VIGENTE', 'HU074_04_GRUPO_PERIODO_FUTURO',
    'HU074_05_GRUPO_SOLO_PERIODO_PASADO', 'HU074_06_COMPARTIDA_PROGRAMA_AJENO', 'HU074_07_CREAR_GRUPO_INACTIVA', 'HU074_08_ASOCIAR_PLAN_INACTIVA',
    'HU074_09_OFERTA_EXCLUYE_INACTIVA', 'HU074_10_ASOCIABLES_EXCLUYE_INACTIVA', 'HU074_11_MALLA_MUESTRA_INACTIVA',
    'HU074_12_DESEADA_INACTIVA_YA_INACTIVA', 'HU074_13_DESEADA_ACTIVA_YA_ACTIVA', 'HU074_14_DESEADA_ACTIVA_DESDE_INACTIVA',
    'HU074_15_COMPARTIDA_PROPIA_CON_GRUPO', 'HU074_16_BORDE_FIN_HOY', 'HU074_17_BORDE_INICIO_MANANA', 'HU074_18_CREAR_GRUPO_ACTIVA', 'HU074_TRANCOUNT_ZERO',
    'HU074_MIG_UP_DOWN_UP',
    # Auditoria de BD 2026-11-22 (test/test_auditoria_bd_2026_11_22.sql, migracion 70 en test/test_auditoria_bd_migracion_70.ps1)
    'AUDBD_A2_01_CUPO_INFERIOR_RECHAZADO', 'AUDBD_A2_02_ACTUALIZA_Y_BLOQUEA_CUPO', 'AUDBD_A1_01_DECANO_SOLO_SU_FACULTAD',
    'AUDBD_A1_02_COORDINADOR_SOLO_SU_PROGRAMA', 'AUDBD_A1_03_ADMINISTRADOR_TODA_CUENTA', 'AUDBD_M1_01_INDICES_FK', 'AUDBD_M3_01_SIN_GUID_VACIO_LITERAL',
    'AUDBD_M6_01_XACT_ABORT_ESCRITURA', 'AUDBD_M7_01_FUNCION_RETIRADA', 'AUDBD_M11_01_MENSAJES_CON_TILDES', 'AUDBD_TRANCOUNT_ZERO',
    'AUDBD_MIG70_UP_DOWN_UP',
    # Regresion P3 2026-11-22 (test/test_p3_regresion_2026_11_22.sql)
    'P3R_D1_01_ADMIN_PROGRAMAS_SOLO_VINCULADOS', 'P3R_D1_02_ADMIN_SIN_VINCULO_SIN_PROGRAMAS', 'P3R_D1_03_ADMIN_FILTRO_FACULTAD_VINCULADA',
    'P3R_D1_04_DECANO_SOLO_VINCULADOS', 'P3R_D2_01_MENSAJE_ESTADO_CANCELADA', 'P3R_TRANCOUNT_ZERO', 'P3R_MIG72_UP_DOWN_UP', 'DEC081_MIG75_UP_DOWN_UP', 'PERF_HINTS_KPI', 'PERF_MIG76_UP_DOWN_UP', 'PARAM_MIG77_UP_DOWN_UP', 'H62_MIG81_UP_DOWN_UP', 'E2E_C_MIG82_UP_DOWN_UP', 'E2EG_MIG85_UP_DOWN_UP', 'E2EH75_MIG86_UP_DOWN_UP', 'E2EM_MIG87_UP_DOWN_UP', 'E2EH16_MIG88_UP_DOWN_UP',
    # Campana E2E 2026-11-30, paquete D (test/test_e2e_d_padron_busquedas.sql)
    'E2ED_H24_01_ADMIN_SIN_GRUPOS', 'E2ED_H24_02_COORDINADOR_PADRON_SIN_GRUPOS', 'E2ED_H24_03_DECANO_SIN_GRUPOS', 'E2ED_H24_04_UV_ESTUDIANTE_SIN_GRUPO',
    'E2ED_H59_01_KPI_UNIVERSO_LISTADOS', 'E2ED_H28_01_ESTUDIANTES_TILDES', 'E2ED_H28_02_DOCENTES_ASIGNATURAS_TILDES', 'E2ED_H28_03_PADRON_GRUPO_TILDES',
    'E2ED_H30_01_BUSQUEDA_POR_CORREO', 'E2ED_TRANCOUNT_ZERO', 'E2ED_MIG80_UP_DOWN_UP',
    # SKILLS-BD lote 1 2026-11-25 (test/test_skills_lote1_cobertura.sql)
    'SKL1_F01_VALIDAR_CORREO', 'SKL1_F02_VALIDAR_NUMERO', 'SKL1_F03_VALIDAR_TEXTO', 'SKL1_F04_IDENTIDAD_USUARIO_JSON',
    'SKL1_F05_PROGRAMAS_AMBITO_EJECUTOR', 'SKL1_V01_CATALOGOS_REFLEJAN_TABLA', 'SKL1_V02_FORMA_VISTAS', 'SKL1_V03_AUDITORIA_EVENTO',
    'SKL1_V04_ESTADISTICA_GRUPO', 'SKL1_V05_ESTUDIANTE_GRUPO_PROGRAMA', 'SKL1_V06_FACULTAD_RESUMEN', 'SKL1_S01_ASOCIAR_RECHAZOS',
    'SKL1_S02_ASOCIAR_INSERTA_Y_REACTIVA', 'SKL1_S03_CERRAR_TOMA', 'SKL1_TRANCOUNT_ZERO',
    # SKILLS-BD lote 2 2026-11-25 (test/test_skills_lote2_caracterizacion.sql; migracion 89 en test/test_skills_lote2_migracion_78.ps1)
    'SKL2_N01_NOMBRES_INTERNOS', 'SKL2_R01_RESOLVER_TOKEN_ASISTENCIA', 'SKL2_R02_RESOLVER_TOKEN_MATRICULA', 'SKL2_R03_RESUMEN_SESIONES_DOCENTE',
    'SKL2_R04_RADICAR_V4_SIN_TOMA', 'SKL2_R05_CONTACTO_NOTIFICACION', 'SKL2_R06_RECHAZOS_LECTURA', 'SKL2_TRANCOUNT_ZERO', 'SKL2_MIG78_UP_DOWN_UP', 'SKBD_MIG90_UP_DOWN_UP',
    # SKILLS-BD lote 3 2026-11-25 (test/test_skills_lote3_caracterizacion.sql)
    'SKL3_N01_ESTRUCTURA', 'SKL3_R01_MENSAJE_CATALOGO', 'SKL3_R02_CONTEXTO_EJECUTOR', 'SKL3_R03_VALIDAR_CORRELACION', 'SKL3_R04_VALIDADORES_USUARIO',
    'SKL3_R05_ACTUALIZAR_DATOS', 'SKL3_R06_CAMBIAR_ESTADO', 'SKL3_R07_CORREGIR_DOCUMENTO', 'SKL3_R08_CORREGIR_IDENTIDAD', 'SKL3_R09_PERFIL_POR_ROL',
    # SKILLS-BD lote 4 2026-11-25 (test/test_skills_lote4_caracterizacion.sql)
    'SKL4_N01_ESTRUCTURA', 'SKL4_R01_VALIDAR_COORD_FACULTAD', 'SKL4_R02_VALIDAR_PROGRAMA', 'SKL4_R03_CREAR_COORDINADOR', 'SKL4_R04_PROGRAMA_NUCLEOS',
    'SKL4_R05_FACULTAD_NUCLEOS', 'SKL4_R06_RESOLVER_COORDINADOR', 'SKL4_R07_RESOLVER_DECANO_ADMIN', 'SKL4_R08_PROGRAMA_EN_FACULTAD',
    # SKILLS-BD lote 5 2026-11-26 (test/test_skills_lote5_caracterizacion.sql)
    'SKL5_R01_DOCENTE_EXISTE', 'SKL5_R02_VINCULO_ACTIVO', 'SKL5_R03_VINCULAR_NUCLEO', 'SKL5_R04_SINCRONIZAR_DOCENTE', 'SKL5_R05_CUPO_GRUPO',
    'SKL5_R06_CONSULTA_TITULAR',
    # SKILLS-BD lote 6 2026-11-26 (test/test_skills_lote6_caracterizacion.sql)
    'SKL6_R01_ASIGNATURA_ACTIVA', 'SKL6_R02_GESTION_VALIDACIONES', 'SKL6_R03_GESTION_PLAN', 'SKL6_R04_GESTION_PROGRAMAS',
    # SKILLS-BD lote 7 2026-11-26 (test/test_skills_lote7_caracterizacion.sql)
    'SKL7_R01_ESTUDIANTE_EXISTE', 'SKL7_R02_PROGRAMA_COMUN', 'SKL7_R03_VALIDAR_REGISTRO', 'SKL7_R04_ESTUDIANTE_EN_PROGRAMA', 'SKL7_R05_SINCRONIZAR_ESTUDIANTE', 'SKL7_R06_REGISTRAR_EN_PROGRAMA', 'SKL7_R07_REACTIVAR_MATRICULA',
    # SKILLS-BD lote 8 2026-11-26 (test/test_skills_lote8_caracterizacion.sql)
    'SKL8_R01_REGISTRAR_SALIENTE', 'SKL8_R02_RESERVAR', 'SKL8_R03_MARCAR_ENTREGADA', 'SKL8_R04_FALLO', 'SKL8_R05_DEPURAR', 'SKL8_R06_CORREO_PERSONAL',
    # SKILLS-BD lote 9 2026-11-26 (test/test_skills_lote9_caracterizacion.sql)
    'SKL9_R01_INSTITUCION_GESTOR', 'SKL9_R02_FECHAS_PERIODO', 'SKL9_R03_PERIODO_ABIERTO', 'SKL9_R04_SOLAPE_PERIODO',
    # SKILLS-BD lote 10 2026-11-26 (test/test_skills_lote10_caracterizacion.sql)
    'SKL10_R01_PERIODO_KPI_PROGRAMA', 'SKL10_R02_PERIODO_KPI_FACULTAD', 'SKL10_R03_PERIODO_KPI_INSTITUCION',
    # SKILLS-BD lote 11 2026-11-26 (test/test_skills_lote11_caracterizacion.sql)
    'SKL11_R01_DESTINATARIOS_RECLAMO',
    # SKILLS-BD lote 13 2026-11-26 (test/test_skills_lote13_caracterizacion.sql)
    'SKL13_R01_SESION_EXISTE', 'SKL13_R02_DOCENTE_TITULAR', 'SKL13_R03_ESTUDIANTE_EN_SESION', 'SKL13_R04_HORARIOS_GRUPO',
    # SKILLS-BD lote 14 2026-11-26 (test/test_skills_lote14_caracterizacion.sql)
    'SKL14_R01_VALOR_PARAMETRO_EXTERNO', 'SKL14_R02_ACTUALIZAR_SESION',
    # SKILLS-BD lote 15 2026-11-26 (test/test_skills_lote15_cobertura.sql)
    'SKL15_V01_VISTAS_FINAS_COLUMNAS', 'SKL15_V02_VISTAS_FINAS_FILAS', 'SKL15_V03_VISTAS_FINAS_SECRETOS', 'SKL15_I01_NOMBRES_USUARIO',
    'SKL15_I02_AUDITORIA_IDENTIDAD', 'SKL15_I03_AUDITORIA_JSON_INVALIDO',
    # SKILLS-BD lote 16 2026-11-26 (test/test_skills_lote16_correcciones.sql)
    'SKL16_S01_VISTAS_INTERNAS_SIN_SELECT', 'SKL16_S02_VISTAS_INTERNAS_EN_SP', 'SKL16_M01_MENSAJE_CODIGO_NULO', 'SKL16_T01_TOKEN_RELANZA_CONDENADA',
    'SKL16_A01_QR_REVIERTE_FALLO', 'SKL16_B01_CIERRE_SIN_BLOQUEOS_NUEVOS',
    'T-091-13',
    # P3 fase F5 (migracion 71 en test/test_p3_f5_notificaciones_migracion_71.ps1)
    'P3F5_MIG71_UP_DOWN_UP',
    # H-62 (test/test_h62_auditoria_filtro_accion.sql): filtro de accion de la auditoria por fragmento
    'H62_01_ACCION_CONTIENE_SIN_MAYUSCULAS_NI_TILDES', 'H62_02_COMODINES_LITERALES', 'H62_03_EXACTO_Y_COMBINADO', 'H62_TRANCOUNT_ZERO',
    # Decision 10B (test/test_10b_sin_isnull.sql): sin ISNULL, COALESCE ni IIF en todo el esquema
    'D10B_TODO_OBJETOS_REVISADOS', 'D10B_TODO_SIN_ISNULL_COALESCE_IIF', 'D10B_TODO_TRANCOUNT_ZERO',
    # AUD-BD M-9: ids que las pruebas ya emitian y el resumen no exigia (todos pasan en una corrida completa del gate; scripts/check-test-summary-parity.ps1)
    'ATTENDANCE_SINGLE_INVALID', 'ATTENDANCE_SINGLE_SUCCESS', 'CANDIDATOS_AMBITO', 'CANDIDATOS_TOPE_PARAMETRO', 'COMP_ELE_01_FILA_ELE',
    'COMP_ELE_02_RESOLVER_ELE', 'COORDINATOR_CREATE_SETS_FACULTY', 'COORDINATOR_SCHEMA_COLUMNS', 'COORDINATOR_STATE_ACTIVE_PROGRAM_BLOCK',
    'COORDINATOR_STATE_RBAC', 'COORDINATOR_STATE_SCOPE', 'COORDINATOR_STATE_TOGGLE', 'COORDINATOR_UPDATE_EMAIL_CONFLICT',
    'COORDINATOR_UPDATE_RBAC_AND_VALIDATION', 'COORDINATOR_UPDATE_SCOPE', 'COORDINATOR_UPDATE_SUCCESS', 'COORDINATOR_VIEW_COLUMNS',
    'CULM001A2_RECHAZOS_THROW', 'CULM001A2_T01_DIRECTORIO_ADMINISTRADOR', 'CULM001A2_T02_DIRECTORIO_COORDINADOR', 'CULM001A2_T03_DIRECTORIO_DOCENTE',
    'CULM001A2_T04_DIRECTORIO_DETALLE', 'CULM001A2_T05_DIRECTORIO_ROLES_SEMANTICA', 'CULM001A2_T06B_TAMANO_SIN_LIMITE_SOLO_GRUPO',
    'CULM001A2_T06_ESTUDIANTES_GRUPO', 'CULM001A2_T07_ASISTENCIAS_GRUPO', 'CULM001A2_T08_SOLO_MATRICULA_A', 'CULM001A2_T09_SOLAPE_SESIONES',
    'CULM001A2_T10_RETIRO_RECLAMO', 'CULM001A2_T11_RECLAMO_X_NO_CONTAMINA', 'CULM001A2_T12_ESTADO_DECANO', 'CULM001A2_T13_SEMILLAS_33',
    'CULM001A2_T14_GRANTS', 'CULM001A2_T17_BUSQUEDA_DOCUMENTO', 'CULM001A2_T18_FIXTURE_IDEMPOTENTE', 'CULM001A_T01B_ARCHIVO_AISLADO',
    'CULM001A_T01_OBJETOS_RETIRADOS', 'CULM001A_T04_QR_REACTIVA', 'CULM001A_T05_QR_CUPO_LLENO', 'CULM001A_T06_QR_ACTIVA_BLOQUEADA',
    'CULM001A_T08_COORDINADOR_403', 'CULM001A_T09_DOCENTE_NO_TITULAR', 'CULM001A_T12B_REACTIVAR_TRANCOUNT', 'CULM001A_T12C_MATRICULA_MANUAL_ATOMICA',
    'CULM001A_T12D_QR_TRANSACCION_EXTERNA', 'CULM001A_T12_TRANCOUNT', 'CULM001_B2NM_AMBITO_GRUPO_MIXTO', 'CULM001_B2NM_ASIGNATURA_PLAN',
    'CULM001_B2NM_COMPILACION', 'CULM001_B2NM_COORDINADOR_DOS_PROGRAMAS', 'CULM001_B2NM_MATRICULA', 'CULM001_B2NM_OFERTA_Y_DECANO',
    'CULM001_C_MIG_19_UP_DOWN_UP', 'CULM001_SMN_SEG_01', 'DEAN_WITHOUT_FACULTY_SUCCESS', 'DEC076_DEC077_CREACION_GRUPO',
    'DEC078_MATRICULA_PROGRAMA_ESTUDIANTE', 'EXTERNAL_IDENTITY_CONFLICTS', 'EXTERNAL_IDENTITY_LINK', 'EXTERNAL_IDENTITY_REVOCATION',
    'FILTROS_DOCENTE_USUARIO', 'HU006_PERFIL_DATOS_VINCULOS', 'HU006_PERFIL_SIN_VINCULOS', 'HU006_PERFIL_VALIDACIONES',
    'HU008_RI01_ESP_INSCRIBE_PROGRAMA', 'HU008_RI02_INS_NO_INSCRIBE_PROGRAMA', 'HU008_RI03_BAS_NO_INSCRIBE_PROGRAMA',
    'HU008_RI04_REACTIVACION_REGLA_ESP', 'HU035_HU036_DB01_DETALLE_TITULAR', 'HU035_HU036_DB02_DB03_DB04_AISLAMIENTO',
    'HU035_HU036_DB05_PARAMETROS_NULOS', 'HU035_HU036_DB06_SIN_DETALLE_NI_SOPORTE', 'HU035_HU036_DB07_ESTADO_ADJUNTO_PARAMETRIZADO',
    'HU035_HU036_DB08_TRANCOUNT_ZERO', 'HU065_HU070_KPIS_EXACTOS', 'HU065_KPIS_AMBITO_Y_ERRORES', 'HU065_SESIONES_CLASIFICADAS',
    'HU066_ALERTAS_AMBITO_Y_PAGINACION', 'HU066_ALERTAS_EXACTAS', 'HU067_BITACORA_AMBITO', 'HU067_BITACORA_EXACTA', 'HU069_FICHA_AMBITO',
    'HU069_FICHA_CABECERA', 'HU069_FICHA_RESUMEN', 'HU070_CLASSIFY_CATALOG', 'HU070_CLASSIFY_THRESHOLDS', 'HU070_DIVISOR_CERO',
    'HU070_RESUMEN_EXACTO', 'HU076_CREATE_ATOMIC', 'HU076_CREATE_OK', 'HU077_REASSIGN_OK', 'HU077_UPDATE_OK', 'HU078_ACTIVATE_OK',
    'HU078_DEACTIVATE_OK', 'HU094_HISTORIAL_AMBITO_DOCENTE', 'HU094_HISTORIAL_AMBITO_ORDEN', 'HU094_HISTORIAL_FILTRO_PAGINACION',
    'HU094_HISTORIAL_RESUMEN', 'HU094_HISTORIAL_SIN_GRUPOS', 'HU094_HISTORIAL_VALIDACIONES', 'HU095_RESUMEN_AMBITO', 'HU095_RESUMEN_PROGRAMA',
    'HU095_RESUMEN_VALIDACIONES', 'HU102_HU106_HU144_KPIS_EXACTOS', 'HU102_KPIS_AMBITO_Y_ERRORES', 'HU102_RESOLVER_FACULTAD',
    'HU102_RESOLVER_PERIODO', 'HU102_VALIDAR_PROGRAMA', 'HU103_COMPARATIVA_AMBITO_Y_ERRORES', 'HU103_COMPARATIVA_EXACTA', 'HU108_CONTEXT_RESTORED',
    'HU108_FILTERS_OK', 'HU108_PAGINATION_OK', 'HU110_FACULTY_RENAME', 'HU111_FACULTY_ACTIVATE', 'HU111_FACULTY_DEACTIVATE',
    'HU117_FACULTY_REASSIGN_DEAN', 'HU133_HU138_HU135_HU136_KPIS_EXACTOS', 'HU133_KPIS_AMBITO_Y_ERRORES', 'HU133_RESOLVER_INSTITUCION',
    'HU133_RESOLVER_PERIODO', 'COSM_20DIC_01_INSTITUCION_SEMILLA_CON_TILDE', 'HU134_TENDENCIA_AMBITO_Y_ERRORES', 'HU134_TENDENCIA_MES', 'HU134_TENDENCIA_SEMANA',
    'HU139_COMPARATIVA_AMBITO_Y_ERRORES', 'HU139_COMPARATIVA_EXACTA', 'HU144_AFORO_AMBITO_Y_ERRORES', 'HU144_AFORO_EXACTO', 'HU144_AFORO_FILTROS',
    'INT_HU01_RM01_REACTIVA_MATRICULA', 'INT_HU01_RM02_CUPO_RESPETADO', 'INT_HU01_RM03_ACTIVA_SIGUE_BLOQUEADA', 'MENSAJES_DOC',
    'PAGINACION_NORMALIZADA', 'PERF_MM_01_TVF_IGUAL_ESCALAR_SEMILLA', 'PERF_MM_02_TVF_IGUAL_ESCALAR_PARAMETROS_INVALIDOS',
    'PERF_MM_03_VISTA_SESION_ESTUDIANTE_RECLAMO_IGUAL', 'PERF_MM_04_VISTA_ASISTENCIA_TOMA_ESTUDIANTE_IGUAL', 'PERF_MM_05_SP_SESIONES_MATERIA_IGUAL',
    'PERF_MM_06_INDICES', 'REC2_RA01_SIN_EJECUTOR_GEN_002', 'REC2_RA02_ROL_EQUIVOCADO_SEC_001', 'REC2_RA03_OTRO_PROGRAMA_SEC_002',
    'REC2_RA04_COORDINADOR_TITULAR_OK', 'REC2_RA05_CREAR_OTRO_PROGRAMA_SEC_002', 'REC3_TX01_RADICAR_REVIERTE_TODO',
    'REC3_TX02_RESOLVER_REVIERTE_TODO', 'REC3_TX03_CIERRE_MASIVO_REVIERTE_TODO', 'REC3_TX04_GENERAR_SESIONES_REVIERTE_TODO',
    'RUNTIME_GRANTS_BACKEND_INVENTORY', 'SEMESTRE_ESTUDIANTE_PROGRAMA', 'TEST_CONSOLIDADO_AUDITORIA_CATALOGOS', 'TEST_CONSULTAS_COORDINADOR_PROGRAMA',
    'TEST_CONSULTAS_DECANO_FACULTAD', 'TEST_CONSULTAS_RECLAMOS_ESTUDIANTE', 'TEST_CONSULTAS_TRANSVERSALES_HU112_HU157',
    'TEST_IDENT001_CORREO_VERIFICACION', 'TEST_MIGRACION_DOCENTE_PROGRAMA', 'TEST_NOTIF002A_PLANTILLAS_CONTACTO',
    'TEST_NOTIFICACION_MIGRACION_CATALOGO', 'TEST_USP_ABRIR_VENTANA_MATRICULA_GRUPO', 'TEST_USP_ACTUALIZAR_DOCENTE_PROGRAMA',
    'TEST_USP_CAMBIAR_ESTADO_DOCENTE_PROGRAMA', 'TEST_USP_CERRAR_VENTANA_MATRICULA_GRUPO', 'TEST_USP_CONSULTAR_CANDIDATOS_DOCENTE_PROGRAMA',
    'TEST_USP_CONSULTAR_DOCENTES_PROGRAMA', 'TEST_USP_DEPURAR_NOTIFICACIONES_SALIENTES', 'TEST_USP_MARCAR_NOTIFICACION_ENTREGADA',
    'TEST_USP_MATRICULAR_ESTUDIANTE_POR_TOKEN', 'TEST_USP_PERIODO_ACADEMICO_GESTION', 'TEST_USP_PLAN_ESTUDIO_ESTADO_SEMESTRES',
    'TEST_USP_REGISTRAR_FALLO_NOTIFICACION', 'TEST_USP_REGISTRAR_NOTIFICACION_SALIENTE', 'TEST_USP_RESERVAR_NOTIFICACIONES_SALIENTES',
    'TEST_USP_RETIRAR_ESTUDIANTE_GRUPO', 'TEST_USP_ROTAR_TOKEN_MATRICULA_GRUPO', 'TEST_USP_VALIDAR_TOKEN_MATRICULA_PUBLICO',
    'TEST_USP_VINCULAR_DOCENTE_PROGRAMA', 'USP_CONSULTAR_ASISTENCIAS_SESION_PAGINADO_SUCCESS', 'USP_CONSULTAR_SESIONES_GRUPO_PAGINADO_INVALID_GROUP',
    'USP_CONSULTAR_SESIONES_GRUPO_PAGINADO_SUCCESS', 'VAL_REA02_01_MENSAJE_ALMACENAMIENTO', 'VAL_REA02_TRANCOUNT_ZERO',
    # DEUDA-001 P1 (pruebas escritas en rojo antes de implementar; ver docs/work-items/DEUDA-001-P1-bd-estabilidad/RED.md)
    'CULM001_C_MIG_19_DOWN_HASH_SP_RESTAURADOS', 'DEUDA001_P1_TD080_01', 'DEUDA001_P1_TD085_01_CODIGO_SIN_AZAR_NO_CONTROLADO', 'DEUDA001_P1_TD085_02_INDICE_UNICO_VIGENTE', 'DEUDA001_P1_TD085_03_CARGA_20_GRUPOS_SIN_COLISION', 'DEUDA001_P1_A01_01_RETIRO_USA_PARAMETRO', 'DEUDA001_P1_D04_01_PARAMETROS', 'DEUDA001_P1_D04_02_OBJETOS_SIN_LITERALES', 'DEUDA001_P1_D04_03_VENCIDOS_6_7_8_DIAS', 'DEUDA001_P1_D04_04_REFERENCIA_NULL', 'DEUDA001_P1_D04_05_MAXIMO_REGISTROS', 'DEUDA001_P1_D04_06_PLAZO_POR_PARAMETRO', 'DEUDA001_P1_D04_07_NO_ELEGIBLE_ARC_007', 'DEUDA001_P1_D04_08_INEXISTENTE', 'DEUDA001_P1_D04_09_MARCAR_IDEMPOTENTE', 'DEUDA001_P1_D04_10_MARCAR_REFERENCIA_NULL', 'DEUDA002_C_TD130_01_ESTRUCTURA', 'DEUDA002_C_TD130_02_RESULTSET_DESCRIBIBLE', 'DEUDA002_C_TD130_03_CONSULTA_PENDIENTES', 'DEUDA002_C_TD130_04_TOPE_Y_RECHAZO', 'DEUDA002_C_TD130_05_MARCAR', 'DEUDA002_C_TD130_06_IDEMPOTENTE', 'DEUDA002_C_TD130_07_RECHAZOS_ARC_008_ARC_001', 'DEUDA002_C_TD130_08_CK_SOLO_HUERFANO', 'DEUDA002_C_TD130_09_FLUJO_COMPLETO', 'DEUDA002_C_TD130_10_PERMISOS_ROL_RUNTIME', 'DEUDA001_P1_TD046_01', 'DEUDA001_P1_TD046_02', 'DEUDA001_P1_TD067_CDB50_MOTOR_PARALELO_SIN_DUPLICADOS', 'DEUDA001_P1_TD067_CDB46_DOS_RESOLUTORES_UN_GANADOR', 'DEUDA001_P1_TD067_FIXTURE_LIMPIO',
    # DEUDA-001 P2 (pruebas escritas en rojo antes de implementar; ver docs/work-items/DEUDA-001-P2-bd-codigos-rbac/RED.md)
    'DEUDA001_P2_TD115_01_LLAMADAS_RBAC_SOLO_CODIGO_CANONICO', 'DEUDA001_P2_TD115_02_VALIDADOR_ACEPTA_CODIGO', 'DEUDA001_P2_TD115_03_PARAMETROS_PERFILES_CORRECCION_SON_CODIGOS', 'DEUDA001_P2_TD115_04_PARAMETROS_ESTADO_PERIODO', 'DEUDA001_P2_TD115_05_VISTA_SIN_ESTADOS_LITERALES', 'DEUDA001_P2_TD115_06_CONSUMIDORES_SIN_ESTADOS_LITERALES', 'DEUDA001_P2_TD115_07_VISTA_RESUELVE_ESTADO_POR_PARAMETRO', 'DEUDA001_P2_TD115_08_VALIDADOR_RECHAZA_NOMBRE', 'DEUDA001_P2_TD115_09_PERIODO_SEMILLA_2026_2_HASTA_28_FEB', 'DEUDA001_P2_TD115_10_PERIODO_SEMILLA_SIN_SOLAPE', 'PAG1_S09_GRUPOS_SOLO_PERIODO_VIGENTE', 'DEUDA001_P2_TD007_01_RECHAZOS_SONDEADOS_CON_DBCODE', 'DEUDA001_P2_TD007_02_THROW_USUARIO_LITERAL_CON_DBCODE', 'DEUDA001_P2_TD007_03_ERROR_NATIVO_COMANDO_PREFIJO_UNICO', 'DEUDA001_P2_TD007_04_ERROR_NATIVO_LECTURA_CONSERVA_NUMERO', 'DEUDA001_P2_AUD_I1_01_CAT_SIN_PREFIJO_ANIDADO', 'DEUDA001_P2_AUD_I1_02_RELANZO_CONSERVA_CODIGO_DEL_INTERNO', 'DEUDA001_P2_AUD_I3_01_VISTA_Y_SP_RESUELVEN_IGUAL', 'DEUDA001_P2_AUD_I3_02_CONSUMIDOR_FALLA_CERRADO', 'DEUDA001_P2_AUD_I3_04_LOS_CUATRO_CONSUMIDORES_FALLAN_CERRADO', 'DEUDA001_P2_AUD_I3_03_CAT_009_SEMBRADO', 'DEUDA001_P2_AUD_I4_01_RESOLVER_SIN_DEPENDENCIA_DEL_NOMBRE',
    # DEUDA-002 A (TD-131, tipos del catalogo; ver docs/work-items/DEUDA-002-A-td131-bd/RED.md)
    'DEUDA002_A_TD131_01_TIPOS_DEL_CATALOGO', 'DEUDA002_A_TD131_02_SEVERIDAD_SIN_CAMBIO'
)
if ($Concurrencia) { $criticalIds += 'CULM001_B2_CON_01_5X40' }
$sqlPasses = @([regex]::Matches($outputStr, '(?m)^TEST_PASS:([A-Z0-9_]+)\s*$') | ForEach-Object { $_.Groups[1].Value })
$passed = @($sqlPasses) + @($clientPassed)
$missing = @($criticalIds | Where-Object { $_ -notin $passed })
$duplicates = @($passed | Group-Object | Where-Object { $_.Count -ne 1 } | ForEach-Object { $_.Name })
$skipped = @([regex]::Matches($outputStr, '(?m)^TEST_SKIP:([A-Z0-9_]+)\s*$') | ForEach-Object { $_.Groups[1].Value })
$allowed = @($skipped | Where-Object { $_ -eq 'XACT_STATE_MINUS_ONE_RUNTIME' })
$unauthorized = @($skipped | Where-Object { $_ -ne 'XACT_STATE_MINUS_ONE_RUNTIME' })
$sqlErrors = @([regex]::Matches($outputStr, 'Msg \d+, Level \d+'))
$explicitFailures = @([regex]::Matches($outputStr, 'TEST FAILED:'))
$failed = $resultFailures.Count + $explicitFailures.Count + $duplicates.Count
if ($sqlExitCode -ne 0 -and $explicitFailures.Count -eq 0) { $failed++ }

Write-Host "TOTAL_EXPECTED=$($criticalIds.Count)"
Write-Host "TOTAL_EXECUTED=$($passed.Count + $skipped.Count + $failed)"
Write-Host "PASSED=$($passed.Count)"
Write-Host "FAILED=$failed"
Write-Host "SKIPPED=$($skipped.Count)"
Write-Host "ALLOWED_SKIPPED=$($allowed.Count)"
Write-Host "CRITICAL_MISSING=$($missing.Count)"
Write-Host "SQLCMD_EXIT_CODE=$sqlExitCode"
Write-Host "SQL_ERROR_COUNT=$($sqlErrors.Count)"
Write-Host "UNAUTHORIZED_SKIPS=$($unauthorized.Count)"
if ($passed -contains 'SUITE_TRANCOUNT_ZERO') { Write-Host '@@TRANCOUNT=0' }
if ($resultFailures.Count) { Write-Host "RESULT_FAILURES=$($resultFailures -join '; ')" }
if ($missing.Count) { Write-Host "MISSING_IDS=$($missing -join ',')" }
if ($unauthorized.Count) { Write-Host "UNAUTHORIZED_SKIP_IDS=$($unauthorized -join ',')" }
if ($duplicates.Count) { Write-Host "DUPLICATE_PASS_IDS=$($duplicates -join ',')" }
if ($missing.Count -or $unauthorized.Count) { Write-Host 'DB GATE INCOMPLETE' }
if ($failed -or $sqlErrors.Count -or $missing.Count -or $unauthorized.Count) { exit 1 }
Write-Host 'DB GATE PASS'
exit 0
