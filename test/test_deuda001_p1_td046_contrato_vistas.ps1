# DEUDA-001 P1 / TD-046: el contrato DB_BASELINE_CONTRACT.md debe documentar, con sus columnas reales y en su orden, las vistas
# base de identidad `uv_usuario` y `uv_estudiante_identidad` (las usan docenas de SP y vistas). Prueba de archivos: no requiere
# contenedor. Las columnas se derivan del SELECT de schema/views/<vista>.sql (fuente real), no de una lista escrita aqui.
# Formato exigido en el contrato (igual al de las demas proyecciones): una linea "`uv_x`:" seguida de viñetas "- `columna`".
param ()
$ErrorActionPreference = 'Stop'
$dbRoot = Split-Path -Parent $PSScriptRoot
$contractPath = Join-Path $dbRoot 'docs/contracts/DB_BASELINE_CONTRACT.md'
$failures = @()

function Get-ViewColumns([string]$viewName) {
    $sql = Get-Content -Raw -Encoding UTF8 (Join-Path $dbRoot "schema/views/$viewName.sql")
    $sql = [regex]::Replace($sql, '(?s)/\*.*?\*/', ' ')
    $sql = [regex]::Replace($sql, '--[^\r\n]*', ' ')
    $m = [regex]::Match($sql, '(?is)\bAS\s+SELECT\s+(?<lista>.*?)\bFROM\b')
    if (-not $m.Success) { throw "No se pudo leer el SELECT de $viewName" }
    $items = @(); $depth = 0; $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $m.Groups['lista'].Value.ToCharArray()) {
        if ($ch -eq '(') { $depth++ } elseif ($ch -eq ')') { $depth-- }
        if ($ch -eq ',' -and $depth -eq 0) { $items += $sb.ToString(); [void]$sb.Clear() } else { [void]$sb.Append($ch) }
    }
    $items += $sb.ToString()
    $cols = @()
    foreach ($raw in $items) {
        $it = ($raw -replace '\s+', ' ').Trim()
        if ($it -match '^(?:\[?(\w+)\]?)\s*=') { $cols += $Matches[1] }
        elseif ($it -match '(?i)\sAS\s+\[?(\w+)\]?$') { $cols += $Matches[1] }
        elseif ($it -match '(?:^|\.)\[?(\w+)\]?$') { $cols += $Matches[1] }
        else { throw "Columna no interpretable en ${viewName}: '$it'" }
    }
    return , $cols
}

function Get-DocumentedColumns([string[]]$lines, [string]$viewName) {
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -ceq ('`' + $viewName + '`:')) { $start = $i; break } }
    if ($start -lt 0) { return $null }
    $cols = @()
    for ($j = $start + 1; $j -lt $lines.Count; $j++) {
        $l = $lines[$j].Trim()
        if ($l -eq '' -and $cols.Count -eq 0) { continue }
        if ($l -match '^- `([^`]+)`') { $cols += $Matches[1] } else { break }
    }
    return , $cols
}

$lines = @(Get-Content -Encoding UTF8 $contractPath)
$n = 0
foreach ($view in @('uv_usuario', 'uv_estudiante_identidad')) {
    $n++
    $id = 'DEUDA001_P1_TD046_{0:00}' -f $n
    $real = Get-ViewColumns $view
    $doc = Get-DocumentedColumns $lines $view
    if ($null -eq $doc) { $failures += "$id el contrato no documenta la vista $view (se espera una linea '``$view``:' con sus columnas)"; continue }
    if (($doc -join ',') -cne ($real -join ',')) {
        $failures += "$id columnas de $view en el contrato [$($doc -join ', ')] difieren de la vista real [$($real -join ', ')]"
        continue
    }
    Write-Host "TEST_PASS:$id"
}
if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Host "TEST FAILED: $_" }
    exit 1
}
