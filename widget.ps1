#requires -Version 7
<#
  Uso de Claude - widget flotante para Windows.

  Muestra cuánto queda de los límites del plan (sesión de 5 h, semanal y por modelo).
  Lee el inicio de sesión que guarda Claude Code en ~/.claude/.credentials.json y consulta
  el mismo endpoint que usa el comando /usage. El token solo se envía a Anthropic.

  Uso:
    pwsh -STA -File widget.ps1          widget normal
    pwsh -STA -File widget.ps1 -Demo    datos de ejemplo, sin tocar la red ni las credenciales
#>
param(
    [switch]$Demo,
    # Solo para pruebas: guarda una imagen del widget (normal y compacto) y sale.
    [string]$Captura,
    # Crea un acceso directo al widget (con el ícono) en la ruta indicada y sale.
    [string]$CrearAccesoEn
)

Set-StrictMode -Off
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
Add-Type -AssemblyName System.Net.Http

# ---------------------------------------------------------------- constantes
$AppDir     = $PSScriptRoot
$ConfigPath = Join-Path $AppDir 'config.json'
$LogPath    = Join-Path $AppDir 'widget.log'
$RawPath    = Join-Path $AppDir 'ultima-respuesta.json'
$IconPath   = Join-Path $AppDir 'icono.ico'
$ClaudeDir  = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
$CredPath   = Join-Path $ClaudeDir '.credentials.json'

# Los mismos valores que usa Claude Code (sacados del CLI instalado).
$UsageUrl = 'https://api.anthropic.com/api/oauth/usage'
$TokenUrl = 'https://platform.claude.com/v1/oauth/token'
$ClientId = '9d1c250a-e61b-44d9-88ed-5944d1962f5e'
$OAuthBeta = 'oauth-2025-04-20'

$Es = [cultureinfo]'es-AR'
$Inv = [cultureinfo]::InvariantCulture

# ---------------------------------------------------------------- utilidades
function Write-Log([string]$msg) {
    try { Add-Content -Path $LogPath -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $msg) -Encoding utf8 } catch { }
}
try { if ((Test-Path $LogPath) -and (Get-Item $LogPath).Length -gt 300KB) { Remove-Item $LogPath -Force } } catch { }

$Config = [ordered]@{
    izquierda        = $null
    arriba           = $null
    compacto         = $false
    mostrarRestante  = $true
    decimales        = $true
    sondaSegundos    = 30
    siempreVisible   = $true
    intervaloSegundos = 180
    opacidad         = 0.96
}
if (Test-Path $ConfigPath) {
    try {
        $saved = Get-Content $ConfigPath -Raw | ConvertFrom-Json
        foreach ($k in @($Config.Keys)) { if ($null -ne $saved.$k) { $Config[$k] = $saved.$k } }
    } catch { Write-Log "config.json ilegible: $($_.Exception.Message)" }
}
function Save-Config {
    if ($Captura) { return }
    try { $Config | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding utf8 } catch { Write-Log "no pude guardar config: $($_.Exception.Message)" }
}

# Acceso directo con nuestro ícono. conhost --headless evita que aparezca una consola al arrancar.
function New-WidgetShortcut([string]$linkPath) {
    $sh = New-Object -ComObject WScript.Shell
    $lnk = $sh.CreateShortcut($linkPath)
    $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $lnk.Arguments = "--headless `"$((Get-Process -Id $PID).Path)`" -NoProfile -STA -File `"$PSCommandPath`""
    $lnk.WorkingDirectory = $AppDir
    $lnk.Description = 'Widget de uso de Claude'
    if (Test-Path $IconPath) { $lnk.IconLocation = "$IconPath,0" }
    $lnk.Save()
}
if ($CrearAccesoEn) { New-WidgetShortcut $CrearAccesoEn; exit 0 }

# Una sola instancia (la demo usa otro nombre para poder convivir con el widget real).
if (-not $Captura) {
    $createdNew = $false
    $mutexName = if ($Demo) { 'Local\UsoClaudeWidgetDemo' } else { 'Local\UsoClaudeWidget' }
    $script:Mutex = [System.Threading.Mutex]::new($true, $mutexName, [ref]$createdNew)
    if (-not $createdNew) { exit 0 }
}

# ---------------------------------------------------------------- credenciales
function Read-Creds {
    if (-not (Test-Path $CredPath)) { return $null }
    try { return (Get-Content $CredPath -Raw | ConvertFrom-Json).claudeAiOauth }
    catch { Write-Log "credenciales ilegibles: $($_.Exception.Message)"; return $null }
}

function Set-Prop($obj, [string]$name, $value) {
    if ($obj.PSObject.Properties[$name]) { $obj.$name = $value }
    else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}

# Guarda el token renovado en el mismo archivo, sin tocar el resto de los campos.
function Save-RefreshedCreds($tok) {
    $j = Get-Content $CredPath -Raw | ConvertFrom-Json
    $o = $j.claudeAiOauth
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    Set-Prop $o 'accessToken' ([string]$tok.access_token)
    if ($tok.refresh_token) { Set-Prop $o 'refreshToken' ([string]$tok.refresh_token) }
    if ($tok.expires_in) { Set-Prop $o 'expiresAt' ([int64]($now + [int64]$tok.expires_in * 1000)) }
    if ($tok.refresh_token_expires_in) { Set-Prop $o 'refreshTokenExpiresAt' ([int64]($now + [int64]$tok.refresh_token_expires_in * 1000)) }
    $tmp = "$CredPath.widget-tmp"
    $j | ConvertTo-Json -Depth 20 | Set-Content -Path $tmp -Encoding utf8NoBOM -NoNewline
    Move-Item -Path $tmp -Destination $CredPath -Force
}

# ---------------------------------------------------------------- datos
function ConvertTo-Dto($v) {
    if ($null -eq $v) { return $null }
    try {
        if ($v -is [DateTimeOffset]) { return $v }
        if ($v -is [datetime]) {
            if ($v.Kind -eq [DateTimeKind]::Unspecified) { $v = [datetime]::SpecifyKind($v, [DateTimeKind]::Utc) }
            return [DateTimeOffset]$v
        }
        if ($v -is [string]) {
            $n = 0.0
            if ([double]::TryParse($v, [Globalization.NumberStyles]::Float, $Inv, [ref]$n)) { $v = $n }
            else { return [DateTimeOffset]::Parse($v, $Inv, [Globalization.DateTimeStyles]::AssumeUniversal) }
        }
        $d = [double]$v
        if ($d -gt 1e11) { return [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$d) }
        return [DateTimeOffset]::FromUnixTimeSeconds([int64]$d)
    } catch { return $null }
}

function Get-Field($o, [string[]]$names) {
    if ($null -eq $o -or $o -isnot [pscustomobject]) { return $null }
    foreach ($n in $names) {
        $p = $o.PSObject.Properties[$n]
        if ($p -and $null -ne $p.Value) { return $p.Value }
    }
    return $null
}

$KnownLabels = @{
    five_hour            = @('Sesión (5 h)', '5 h')
    seven_day            = @('Semanal · todos los modelos', 'Sem')
    seven_day_oauth_apps = @('Semanal · apps conectadas', 'Apps')
}

function Get-Labels([string]$key) {
    if ($KnownLabels.ContainsKey($key)) { return $KnownLabels[$key] }
    $words = ($key -replace '^(seven_day|weekly)_', '') -split '[_\s]+' | Where-Object { $_ } |
        ForEach-Object { $_.Substring(0, 1).ToUpper() + $_.Substring(1) }
    $name = $words -join ' '
    if ($key -match '^(seven_day|weekly)_') { return @("Semanal · $name", $name) }
    return @($name, $name)
}

# Convierte la respuesta del endpoint en la lista de ventanas a mostrar.
# Además de las claves conocidas acepta cualquier otra con "utilization", y la lista "limits".
function ConvertTo-Windows($obj) {
    $list = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $obj) { return $list }

    $utilNames  = 'utilization', 'used_percentage', 'percent_used', 'percentUsed'
    $resetNames = 'resets_at', 'resetsAt', 'reset_at'

    # Formato actual: la lista "limits" trae todo lo que muestra la página de uso,
    # incluidos los límites por modelo (kind = weekly_scoped, con el modelo en scope).
    $limits = $obj.PSObject.Properties['limits']
    if ($limits -and $limits.Value -is [System.Collections.IEnumerable] -and $limits.Value -isnot [string]) {
        foreach ($it in $limits.Value) {
            $u = Get-Field $it (@('percent') + $utilNames)
            if ($null -eq $u) { continue }
            $kind = [string](Get-Field $it @('kind', 'type', 'key', 'name'))
            $scope = Get-Field $it @('scope')
            $scopeName = $null
            $scopeModel = $null
            foreach ($part in 'model', 'surface') {
                if ($scopeName) { break }
                $v = Get-Field $scope @($part)
                if ($v -is [string]) { $scopeName = $v }
                elseif ($v) { $scopeName = [string](Get-Field $v @('display_name', 'name', 'id')) }
                if ($scopeName -and $part -eq 'model') { $scopeModel = $scopeName }
            }
            $precise = Get-Field $it @('percent_precise', 'utilization_precise')
            if ($null -eq $precise) { $precise = $u }
            # un límite por superficie (no por modelo) no se puede estimar con los tokens locales
            $estimable = (-not $scopeName) -or [bool]$scopeModel
            if ($kind -eq 'session' -and -not $scopeName) { $key = 'five_hour'; $lab = $KnownLabels['five_hour'] }
            elseif ($kind -eq 'weekly_all' -and -not $scopeName) { $key = 'seven_day'; $lab = $KnownLabels['seven_day'] }
            elseif ($scopeName) {
                $prefix = if ((Get-Field $it @('group')) -eq 'session' -or $kind -like 'session*') { 'Sesión' } else { 'Semanal' }
                $key = "${kind}:$scopeName"; $lab = @("$prefix · $scopeName", $scopeName)
            }
            else { $key = $kind; $lab = Get-Labels $kind }
            $list.Add([pscustomobject]@{ Key = $key; Label = $lab[0]; Short = $lab[1]; Used = [double]$u; Precise = [double]$precise; Model = $scopeModel; Estimable = $estimable; ResetsAt = ConvertTo-Dto (Get-Field $it $resetNames) })
        }
    }

    # Formato anterior (claves five_hour, seven_day, ...): solo si "limits" no trajo nada.
    $legacy = if ($list.Count -eq 0) { $obj.PSObject.Properties } else { @() }
    foreach ($p in $legacy) {
        if ($p.Name -in 'limits', 'extra_usage') { continue }
        $u = Get-Field $p.Value $utilNames
        if ($null -eq $u) { continue }
        $reset = Get-Field $p.Value $resetNames
        # límites por modelo que no se usaron en esta ventana: no aportan nada
        if ($p.Name -notin 'five_hour', 'seven_day' -and [double]$u -eq 0 -and $null -eq $reset) { continue }
        $lab = Get-Labels $p.Name
        $precise = Get-Field $p.Value @('utilization_precise', 'percent_precise')
        if ($null -eq $precise) { $precise = $u }
        $model = if ($p.Name -match '^seven_day_(opus|sonnet|haiku|fable|mythos)$') { $Matches[1] } else { $null }
        $estimable = ($p.Name -in 'five_hour', 'seven_day') -or [bool]$model
        $list.Add([pscustomobject]@{ Key = $p.Name; Label = $lab[0]; Short = $lab[1]; Used = [double]$u; Precise = [double]$precise; Model = $model; Estimable = $estimable; ResetsAt = ConvertTo-Dto (Get-Field $p.Value $resetNames) })
    }

    $extra =$obj.PSObject.Properties['extra_usage']
    if ($extra -and (Get-Field $extra.Value @('is_enabled', 'enabled')) -eq $true) {
        $u = Get-Field $extra.Value $utilNames
        if ($null -ne $u) {
            $list.Add([pscustomobject]@{ Key = 'extra_usage'; Label = 'Créditos de uso extra'; Short = 'Extra'; Used = [double]$u; Precise = [double]$u; Model = $null; Estimable = $false; ResetsAt = ConvertTo-Dto (Get-Field $extra.Value $resetNames) })
        }
    }

    $rank = { param($k) switch ($k) { 'five_hour' { 0 } 'seven_day' { 1 } 'extra_usage' { 3 } default { 2 } } }
    $sorted = [System.Collections.Generic.List[object]]::new()
    foreach ($r in 0..3) { foreach ($w in $list) { if ((& $rank $w.Key) -eq $r) { $sorted.Add($w) } } }
    return $sorted
}

# ---------------------------------------------------------------- estimación local
# Anthropic solo deja consultar el uso real cada tanto. Entre una consulta y la siguiente el
# widget lo calcula: Claude Code anota en ~/.claude/projects los tokens de cada respuesta, y
# cuánto sube cada límite por esos tokens se aprende solo, comparando consultas reales seguidas.
# Cada consulta real corrige el valor, así que el error nunca se acumula.
$ProjectsDir = Join-Path $ClaudeDir 'projects'
$CalibPath   = Join-Path $AppDir 'calibracion.json'
#
# El número de Anthropic llega atrasado: medido, una respuesta tarda entre 2 y 5 minutos en verse
# reflejada (igual en el servicio de uso que en la sonda). Por eso la estimación suma lo hecho
# en esta PC que todavía no figura, y solo se calibra con consultas "asentadas" (sin actividad
# local en los minutos previos).
$TailBytes          = 2MB    # de un archivo recién visto solo se lee el final
$RetentionMinutes   = 90     # cuánto se recuerdan los mensajes ya contados
$MaxCalibGapMinutes = 60     # dos consultas más separadas que esto no sirven para calibrar
$LagSeconds         = 200    # atraso típico del número de Anthropic
$MaxLagSeconds      = 360    # atraso máximo observado, con margen
$SettleSeconds      = 390    # sin actividad local durante este tiempo, el número ya está al día

$script:Tails = @{}                 # archivo -> posición ya leída
$script:Msgs = @{}                  # id de mensaje -> @{ X = costo; Model; Ts }
$script:ActiveFiles = @()
$script:LastScan = [datetime]::MinValue
$script:LastLocalCheck = [datetime]::MinValue
$script:LastLocalActivity = $null
$script:Anchor = $null              # última consulta real: @{ Time; Windows }
$script:CalibBase = $null           # última consulta real asentada (base para calibrar)
$script:Calib = @{}                 # límite -> @{ sumU; sumX; n }  (puntos de uso por unidad de costo)
if (Test-Path $CalibPath) {
    try {
        $savedCalib = Get-Content $CalibPath -Raw | ConvertFrom-Json
        foreach ($p in $savedCalib.PSObject.Properties) {
            $script:Calib[$p.Name] = @{ sumU = [double]$p.Value.sumU; sumX = [double]$p.Value.sumX; n = [int]$p.Value.n }
        }
    } catch { Write-Log "calibracion.json ilegible: $($_.Exception.Message)" }
}
function Save-Calib {
    if ($Captura -or $Demo) { return }
    try { $script:Calib | ConvertTo-Json | Set-Content -Path $CalibPath -Encoding utf8 } catch { }
}

# Peso de un mensaje en "dólares de API". Importa la proporción entre tipos de token y entre
# modelos; la escala la corrige la calibración. Las lecturas de caché no pesan: comparando con
# consultas reales, prácticamente no mueven los límites.
function Get-MessageCost([string]$model, $u) {
    $price = if ($model -match 'fable|mythos') { 10 } elseif ($model -match 'opus') { 5 } elseif ($model -match 'sonnet') { 3 } elseif ($model -match 'haiku') { 1 } else { 5 }
    $c1 = [double]$u.cache_creation.ephemeral_1h_input_tokens
    $c5 = [double]$u.cache_creation.ephemeral_5m_input_tokens
    if (($c1 + $c5) -eq 0) { $c5 = [double]$u.cache_creation_input_tokens }
    return ([double]$u.input_tokens + 5 * [double]$u.output_tokens + 2 * $c1 + 1.25 * $c5) * $price / 1e6
}

# Devuelve las líneas completas agregadas a un archivo desde la última lectura.
function Read-NewLines([string]$path) {
    $lines = [System.Collections.Generic.List[string]]::new()
    try {
        $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
        $fs = [System.IO.FileStream]::new($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    } catch { return $lines }
    try {
        $len = $fs.Length
        $skipFirst = $false
        if (-not $script:Tails.ContainsKey($path)) {
            $script:Tails[$path] = [int64][math]::Max(0, $len - $TailBytes)
            $skipFirst = ($script:Tails[$path] -gt 0)      # se empieza en medio de una línea
        }
        $pos = [int64]$script:Tails[$path]
        if ($len -lt $pos) { $pos = 0 }                    # el archivo se reescribió
        if ($len -le $pos) { return $lines }
        $count = [int][math]::Min($len - $pos, 64MB)
        $buf = [byte[]]::new($count)
        [void]$fs.Seek($pos, [System.IO.SeekOrigin]::Begin)
        $read = 0
        while ($read -lt $count) {
            $n = $fs.Read($buf, $read, $count - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        if ($read -le 0) { return $lines }
        $lastNl = [Array]::LastIndexOf($buf, [byte]10, $read - 1)
        if ($lastNl -lt 0) { return $lines }               # todavía no hay una línea completa
        $script:Tails[$path] = $pos + $lastNl + 1
        $parts = [Text.Encoding]::UTF8.GetString($buf, 0, $lastNl + 1).Split("`n")
        $start = if ($skipFirst) { 1 } else { 0 }
        for ($i = $start; $i -lt $parts.Length; $i++) { if ($parts[$i].Length -gt 2) { $lines.Add($parts[$i]) } }
    } finally { $fs.Dispose() }
    return $lines
}

# Lee lo nuevo de las conversaciones activas. Devuelve $true si aparecieron tokens nuevos.
function Update-LocalUsage {
    if (-not (Test-Path $ProjectsDir)) { return $false }
    $now = [datetime]::Now
    if (($now - $script:LastScan).TotalSeconds -ge 20) {
        $script:LastScan = $now
        $cut = $now.AddMinutes(-10)
        try {
            $script:ActiveFiles = @([System.IO.Directory]::EnumerateFiles($ProjectsDir, '*.jsonl', [System.IO.SearchOption]::AllDirectories) |
                Where-Object { [System.IO.File]::GetLastWriteTime($_) -ge $cut })
        } catch { }
        $oldest = [DateTimeOffset]::Now.AddMinutes(-$RetentionMinutes)
        foreach ($id in @($script:Msgs.Keys)) { if ($script:Msgs[$id].Ts -lt $oldest) { $script:Msgs.Remove($id) } }
    }

    $changed = $false
    $oldest = [DateTimeOffset]::Now.AddMinutes(-$RetentionMinutes)
    foreach ($path in $script:ActiveFiles) {
        foreach ($line in @(Read-NewLines $path)) {
            if (-not $line -or $line.IndexOf('"usage"') -lt 0 -or $line.IndexOf('"assistant"') -lt 0) { continue }
            try { $o = $line | ConvertFrom-Json } catch { continue }
            if ($o.type -ne 'assistant') { continue }
            $m = $o.message
            if (-not $m -or -not $m.id -or -not $m.usage) { continue }
            $ts = ConvertTo-Dto $o.timestamp
            if (-not $ts) { $ts = [DateTimeOffset]::Now }
            if ($ts -lt $oldest) { continue }
            $x = Get-MessageCost ([string]$m.model) $m.usage
            $prev = $script:Msgs[[string]$m.id]
            if (-not $prev -or $prev.X -ne $x) { $changed = $true }
            # una respuesta se anota varias veces mientras llega: vale la última
            $script:Msgs[[string]$m.id] = @{ X = $x; Model = [string]$m.model; Ts = $ts }
        }
    }
    if ($changed) { $script:LastLocalActivity = $now }
    return $changed
}

# Costo local entre dos momentos, opcionalmente solo de un modelo.
function Get-LocalCost($from, $to, [string]$model) {
    $sum = 0.0
    foreach ($v in $script:Msgs.Values) {
        if ($v.Ts -le $from) { continue }
        if ($null -ne $to -and $v.Ts -gt $to) { continue }
        if ($model -and $v.Model -notlike "*$model*") { continue }
        $sum += $v.X
    }
    return $sum
}

# Con cada consulta real se ajusta cuántos puntos sube cada límite por unidad de costo local.
function Update-Calibration($prev, $wins, [DateTimeOffset]$now) {
    if (-not $prev -or ($now - $prev.Time).TotalMinutes -gt $MaxCalibGapMinutes) { return }
    $changed = $false
    foreach ($w in $wins) {
        if (-not $w.Estimable -or $null -eq $w.Precise -or -not $w.ResetsAt) { continue }
        $p = $prev.Windows | Where-Object { $_.Key -eq $w.Key } | Select-Object -First 1
        if (-not $p -or $null -eq $p.Precise -or -not $p.ResetsAt) { continue }
        if ([math]::Abs(($w.ResetsAt - $p.ResetsAt).TotalMinutes) -gt 5) { continue }    # la ventana se reinició
        $dU = [double]$w.Precise - [double]$p.Precise
        $dX = Get-LocalCost $prev.Time $now $w.Model
        if ($dU -lt 0 -or $dX -lt 0.02) { continue }
        $c = $script:Calib[$w.Key]
        if (-not $c) { $c = @{ sumU = 0.0; sumX = 0.0; n = 0 } }
        if ($c.n -ge 3 -and $c.sumX -gt 0) {
            # si subió mucho más de lo que explican los tokens locales, fue uso hecho en otro
            # lado (Cowork, chat, otro equipo): ese tramo no sirve para calibrar
            $expected = ($c.sumU / $c.sumX) * $dX
            if (($dU - $expected) -gt [math]::Max(0.3, 2 * $expected)) { continue }
        }
        $c.sumU = 0.9 * $c.sumU + $dU
        $c.sumX = 0.9 * $c.sumX + $dX
        $c.n = [int]$c.n + 1
        $script:Calib[$w.Key] = $c
        $changed = $true
    }
    if ($changed) { Save-Calib }
}

$script:Est = @{}                   # límite -> @{ Value; Time; ResetsAt }: mejor estimación del uso real

# Puntos que sube un límite por unidad de costo local (0 si todavía no se aprendió).
function Get-Rate($w) {
    $c = $script:Calib[$w.Key]
    if ($w.Estimable -and $c -and $c.sumX -ge 0.3) { return [double]($c.sumU / $c.sumX) }
    return 0.0
}

# Incorpora una lectura del contador de Anthropic hecha a la hora $t: una consulta de uso (valor
# exacto, $lo = $hi) o una sonda (valor redondeado: el contador está entre $lo y $hi).
# La estimación anterior se lleva hasta $t sumando lo hecho en esta PC, y solo se corrige si
# queda fuera de lo que la lectura permite:
#   - nunca por debajo del contador (el contador va atrasado, nunca adelantado);
#   - nunca por encima del contador más lo local de los últimos minutos (lo único de esta PC
#     que al contador le puede faltar).
# Devuelve cuánto hubo que corregir: si es mucho, hubo uso en otro lado o la estimación se pasó.
function Update-Estimate($w, [double]$lo, [double]$hi, $resetsAt, [DateTimeOffset]$t) {
    $k = Get-Rate $w
    $prev = $script:Est[$w.Key]
    # una lectura que todavía habla de una ventana vencida (o de ninguna) no pisa a la que ya
    # sabemos que está en curso: es el contador atrasado, no una novedad
    if ($prev -and $prev.ResetsAt -and $prev.ResetsAt -gt $t -and (-not $resetsAt -or $resetsAt -lt $t)) { return 0.0 }
    $same = [bool]($prev -and $prev.ResetsAt -and $resetsAt -and ([math]::Abs(($prev.ResetsAt - $resetsAt).TotalMinutes) -lt 10))
    # lo hecho antes de que empezara la sesión de 5 h no cuenta para ella
    $start = if ($w.Key -eq 'five_hour' -and $resetsAt) { $resetsAt.AddHours(-5) } else { [DateTimeOffset]::MinValue }
    $typical = $t.AddSeconds(-$LagSeconds); if ($typical -lt $start) { $typical = $start }
    $oldest = $t.AddSeconds(-$MaxLagSeconds); if ($oldest -lt $start) { $oldest = $start }
    if ($same) { $e = [double]$prev.Value + $k * (Get-LocalCost $prev.Time $t $w.Model) }
    else { $e = ($lo + $hi) / 2 + $k * (Get-LocalCost $typical $t $w.Model) }
    $max = $hi + $k * (Get-LocalCost $oldest $t $w.Model)
    $value = [math]::Min([math]::Max($e, $lo), $max)
    # la hora exacta de reinicio la da la consulta de uso; la sonda la trae redondeada
    $r = if ($same -and $lo -ne $hi) { $prev.ResetsAt } else { $resetsAt }
    $script:Est[$w.Key] = @{ Value = $value; Time = $t; ResetsAt = $r }
    return ($value - $e)
}

# Valor a mostrar: la estimación de la última lectura más lo hecho en esta PC desde entonces.
function Get-Estimate($w) {
    $official = if ($null -ne $w.Precise) { [double]$w.Precise } else { [double]$w.Used }
    $s = $script:Est[$w.Key]
    if (-not $s) { return [pscustomobject]@{ Value = [math]::Min(100.0, $official); Extra = 0.0; ResetsAt = $w.ResetsAt } }
    $base = [double]$s.Value; $since = $s.Time; $resets = $s.ResetsAt
    if ($resets -and $resets -lt [DateTimeOffset]::Now) {
        # la ventana ya se reinició: arranca de cero y solo cuenta lo hecho después
        $base = 0.0; $official = 0.0
        if ($resets -gt $since) { $since = $resets }
    }
    $value = [math]::Max(0.0, [math]::Min(100.0, $base + (Get-Rate $w) * (Get-LocalCost $since $null $w.Model)))
    # Extra: cuánto se aparta lo mostrado del último dato exacto de Anthropic
    return [pscustomobject]@{ Value = $value; Extra = [math]::Abs($value - $official); ResetsAt = $resets }
}

# ---------------------------------------------------------------- sonda (uso de toda la cuenta)
# Lo usado en otros equipos, en el celular o en el chat solo lo sabe Anthropic, y su servicio de
# uso no se deja consultar seguido. Pero cada respuesta de Claude trae el estado de los límites
# de toda la cuenta, y el Claude Code oficial lo informa en su modo no interactivo. La sonda es
# eso: cada tanto el widget le pide a Claude Code una respuesta de una palabra al modelo más
# liviano y lee el estado que viene con ella (sesión de 5 h y semanal, redondeados al entero).
# Es un pedido normal, así que no se bloquea por frecuencia, y gasta una fracción ínfima del plan.
# Solo se sondea con una sesión de 5 h en curso: así el widget nunca inicia una por su cuenta.
$ProbeDir = Join-Path ([System.IO.Path]::GetTempPath()) 'uso-claude-sonda'
$ProbeArgs = @('-p', 'ok', '--model', 'haiku', '--output-format', 'stream-json', '--verbose',
    '--no-session-persistence', '--tools', '', '--strict-mcp-config', '--setting-sources', 'project',
    '--system-prompt', 'Reply with just: ok')
$script:Probe = $null               # sonda en curso: @{ Proc; Out; Err; Started }
$script:ProbeExe = $null
$script:ProbeExeChecked = $false
$script:ProbeFails = 0
$script:NextProbe = [datetime]::Now.AddSeconds(10)
$script:WantReal = $false           # la sonda vio un cambio: conviene pedir el dato exacto
$script:ProbeCount = 0              # sondas respondidas desde que se abrió el widget, y su costo
$script:ProbeCost = 0.0             # en dólares equivalentes, según informa Claude Code
$script:LastProbeAt = $null         # última sonda que respondió, y qué trajo
$script:LastProbeText = ''
$script:LastRealAt = $null          # última consulta exacta que respondió

function Get-ProbeSeconds { $s = [double]$Config.sondaSegundos; if ($s -le 0) { 0 } else { [math]::Max(20, $s) } }

# El ejecutable real de Claude Code (no el lanzador .cmd de npm, que no admite bien los argumentos).
function Find-ClaudeExe {
    $candidates = @()
    foreach ($cmd in @(Get-Command claude -All -CommandType Application -ErrorAction SilentlyContinue)) {
        if ($cmd.Source -like '*.exe') { $candidates += $cmd.Source }
        else { $candidates += Join-Path (Split-Path $cmd.Source) 'node_modules\@anthropic-ai\claude-code\bin\claude.exe' }
    }
    $candidates += Join-Path $env:USERPROFILE '.local\bin\claude.exe'
    $candidates += Join-Path $env:APPDATA 'npm\node_modules\@anthropic-ai\claude-code\bin\claude.exe'
    foreach ($p in $candidates) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}

function Start-Probe {
    if ($script:Probe) { return }
    if (-not $script:ProbeExeChecked) {
        $script:ProbeExeChecked = $true
        $script:ProbeExe = Find-ClaudeExe
        if (-not $script:ProbeExe) { Write-Log 'sonda: no encontré el programa de Claude Code; sigo solo con la consulta normal' }
    }
    if (-not $script:ProbeExe) { return }
    try {
        if (-not (Test-Path $ProbeDir)) { [void](New-Item -ItemType Directory -Force -Path $ProbeDir) }
        $psi = [System.Diagnostics.ProcessStartInfo]::new($script:ProbeExe)
        foreach ($a in $ProbeArgs) { $psi.ArgumentList.Add($a) }
        $psi.WorkingDirectory = $ProbeDir       # carpeta vacía: no carga ajustes, ganchos ni proyectos
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        # Entorno limpio: sin variables de otra sesión de Claude y sin claves de API, para que
        # use el inicio de sesión del plan (el mismo que mide el widget) y nunca una clave paga.
        foreach ($name in @($psi.Environment.Keys)) {
            if (($name -match '^CLAUDE' -and $name -notin 'CLAUDE_CONFIG_DIR', 'CLAUDE_CODE_GIT_BASH_PATH') -or
                $name -in 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN') { [void]$psi.Environment.Remove($name) }
        }
        # Sin pedidos accesorios al arrancar (telemetría, lista de conectores, novedades): la
        # sonda hace un solo pedido, tarda la mitad y no suma tráfico que Anthropic pueda limitar.
        $psi.Environment['CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC'] = '1'
        $psi.Environment['ENABLE_CLAUDEAI_MCP_SERVERS'] = 'false'
        $p = [System.Diagnostics.Process]::Start($psi)
        $p.StandardInput.Close()
        $script:Probe = @{ Proc = $p; Out = $p.StandardOutput.ReadToEndAsync(); Err = $p.StandardError.ReadToEndAsync(); Started = [datetime]::Now }
    } catch {
        $script:ProbeFails++
        Write-Log "sonda: $($_.Exception.Message)"
    }
}

function Stop-Probe {
    $pr = $script:Probe
    $script:Probe = $null
    if ($pr) { try { if (-not $pr.Proc.HasExited) { $pr.Proc.Kill($true) } } catch { }; try { $pr.Proc.Dispose() } catch { } }
}

# Extrae de la salida de Claude Code el estado de los límites.
function Read-ProbeOutput([string]$text) {
    $info = $null
    foreach ($line in ($text -split "`n")) {
        if ($line.IndexOf('"rate_limit_event"') -lt 0) { continue }
        try { $o = $line | ConvertFrom-Json; if ($o.rate_limit_info.unifiedWindows) { $info = $o.rate_limit_info } } catch { }
    }
    return $info
}

# Lo que costó la sonda, según el propio Claude Code.
function Read-ProbeCost([string]$text) {
    foreach ($line in ($text -split "`n")) {
        if ($line.IndexOf('"total_cost_usd"') -lt 0) { continue }
        try { $o = $line | ConvertFrom-Json; if ($o.type -eq 'result' -and $null -ne $o.total_cost_usd) { return [double]$o.total_cost_usd } } catch { }
    }
    return 0.0
}

function Set-ProbeData($info) {
    $pw = if ($info) { $info.unifiedWindows } else { $null }
    if (-not $pw) {
        $script:ProbeFails++
        if ($script:ProbeFails -eq 3) { Write-Log 'sonda: tres intentos seguidos sin dato; reintento cada 10 minutos' }
        return
    }
    $script:ProbeFails = 0
    $now = [DateTimeOffset]::Now
    $any = $false
    $seen = @()
    foreach ($key in 'five_hour', 'seven_day') {
        $p = $pw.$key
        if (-not $p -or $null -eq $p.utilization) { continue }
        # viene redondeado al entero más cercano: el contador real está a medio punto de ahí
        $pct = [math]::Round(100 * [double]$p.utilization, 2)
        $seen += "$(if ($key -eq 'five_hour') { 'sesión' } else { 'semanal' }) $pct %"
        $w = @($script:Windows | Where-Object { $_.Key -eq $key })[0]
        if (-not $w) { continue }
        $resets = if ($p.resetsAt) { [DateTimeOffset]::FromUnixTimeSeconds([long]$p.resetsAt) } else { $null }
        $shift = Update-Estimate $w ($pct - 0.6) ($pct + 0.6) $resets $now
        if ([math]::Abs($shift) -ge 0.25) { $script:WantReal = $true }
        $any = $true
    }
    $script:LastProbeAt = [datetime]::Now
    $script:LastProbeText = $seen -join ' · '
    if ($any) {
        $script:LastOk = [datetime]::Now
        Update-View
    }
}

# Se llama en cada tic: recoge la sonda en curso cuando termina.
function Invoke-ProbePump {
    $pr = $script:Probe
    if (-not $pr) { return }
    if (-not $pr.Proc.HasExited) {
        if (([datetime]::Now - $pr.Started).TotalSeconds -gt 45) { Stop-Probe; Set-ProbeData $null }
        return
    }
    if (-not $pr.Out.IsCompleted) { return }
    $script:Probe = $null
    $text = ''
    try { $text = [string]$pr.Out.Result } catch { }
    try { $pr.Proc.Dispose() } catch { }
    $info = Read-ProbeOutput $text
    if ($info) { $script:ProbeCount++; $script:ProbeCost += Read-ProbeCost $text }
    Set-ProbeData $info
}

# ¿Hay una sesión de 5 h en curso? Si no, no se sondea: el pedido de la sonda la iniciaría.
function Test-SessionActive {
    $five = @($script:Windows | Where-Object { $_.Key -eq 'five_hour' })[0]
    if (-not $five) { return $false }
    $now = [DateTimeOffset]::Now
    $resets = (Get-Estimate $five).ResetsAt
    if ($resets -and $resets -gt $now) { return $true }
    # la anterior venció, pero ya se usó Claude Code en esta PC: la nueva la iniciaste vos
    $since = $now.AddSeconds(-300)
    if ($resets -and $resets -gt $since) { $since = $resets }
    return ((Get-LocalCost $since $null $null) -gt 0)
}

# Números de ejemplo. $extra simula uso adicional (lo usa la captura para el README).
function Get-DemoData([double]$extra = 0) {
    $now = [DateTimeOffset]::UtcNow
    $week = $now.AddHours(58).ToString('o')
    $fable = [pscustomobject]@{ model = [pscustomobject]@{ id = $null; display_name = 'Fable' }; surface = $null }
    $limit = {
        param([string]$kind, [string]$group, [double]$precise, [string]$resets, $scope)
        [pscustomobject]@{ kind = $kind; group = $group; percent = [int][math]::Ceiling($precise); percent_precise = [math]::Round($precise, 1); resets_at = $resets; scope = $scope }
    }
    [pscustomobject]@{
        limits      = @(
            (& $limit 'session' 'session' (24.6 + $extra) $now.AddMinutes(97).ToString('o') $null)
            (& $limit 'weekly_all' 'weekly' (67.8 + 0.05 * $extra) $week $null)
            (& $limit 'weekly_scoped' 'weekly' (90.4 + 0.07 * $extra) $week $fable)
        )
        extra_usage = [pscustomobject]@{ is_enabled = $false }
    }
}

# ---------------------------------------------------------------- ventana
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Uso de Claude" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ShowInTaskbar="False" SizeToContent="WidthAndHeight" ResizeMode="NoResize"
        UseLayoutRounding="True" SnapsToDevicePixels="True" FontFamily="Segoe UI Variable Text, Segoe UI"
        ToolTipService.InitialShowDelay="900">
  <Grid x:Name="Shell" Margin="8">
    <Border CornerRadius="12" Background="#FF1B1C20">
      <Border.Effect><DropShadowEffect BlurRadius="12" ShadowDepth="2" Opacity="0.4"/></Border.Effect>
    </Border>
    <Border x:Name="Card" CornerRadius="12" Background="#FF1B1C20" BorderBrush="#38FFFFFF" BorderThickness="1" Padding="14,10,14,12"
            ToolTip="Arrastrar para mover · doble clic: modo compacto · clic derecho: opciones · ≈ valor calculado en vivo, se ajusta con cada lectura de Anthropic">
      <StackPanel x:Name="Root">
        <DockPanel x:Name="Header" Margin="0,0,0,1">
          <TextBlock x:Name="Updated" DockPanel.Dock="Right" Foreground="#80FFFFFF" FontSize="10.5" VerticalAlignment="Center"/>
          <StackPanel Orientation="Horizontal">
            <Ellipse x:Name="Dot" Width="7" Height="7" Fill="#D97757" Margin="0,1,6,0" VerticalAlignment="Center"/>
            <TextBlock Text="Uso de Claude" Foreground="#D9FFFFFF" FontSize="11.5" FontWeight="SemiBold"/>
          </StackPanel>
        </DockPanel>
        <StackPanel x:Name="Rows"/>
        <TextBlock x:Name="Status" Foreground="#F0B84A" FontSize="11" TextWrapping="Wrap" MaxWidth="236" Visibility="Collapsed" Margin="0,7,0,0"/>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@
$window  = [System.Windows.Markup.XamlReader]::Parse($xaml)
$rootEl  = $window.FindName('Root')
$header  = $window.FindName('Header')
$rowsEl  = $window.FindName('Rows')
$status  = $window.FindName('Status')
$updated = $window.FindName('Updated')
$dot     = $window.FindName('Dot')
$shell   = $window.FindName('Shell')

$window.Topmost = [bool]$Config.siempreVisible
$window.Opacity = [math]::Min(1.0, [math]::Max(0.3, [double]$Config.opacidad))

$Ns = 'xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"'
function Esc([string]$s) { [System.Security.SecurityElement]::Escape($s) }
function New-Element([string]$fragment) { [System.Windows.Markup.XamlReader]::Parse($fragment) }

function Get-Color([double]$used) {
    if ($used -ge 85) { return '#F2695C' }
    if ($used -ge 60) { return '#F0B84A' }
    return '#5BD38B'
}

function Format-Reset($dto) {
    if (-not $dto) { return 'Sin reinicio programado' }
    $span = $dto - [DateTimeOffset]::Now
    if ($span.TotalSeconds -le 0) { return 'Reiniciando…' }
    if ($span.TotalDays -ge 1) { $in = '{0} d {1} h' -f [int][math]::Floor($span.TotalDays), $span.Hours }
    elseif ($span.TotalHours -ge 1) { $in = '{0} h {1} min' -f [int][math]::Floor($span.TotalHours), $span.Minutes }
    elseif ($span.TotalMinutes -ge 1) { $in = '{0} min' -f [int][math]::Ceiling($span.TotalMinutes) }
    else { $in = 'menos de 1 min' }
    $local = $dto.ToLocalTime()
    $clock = if ($local.Date -eq [datetime]::Today) { $local.ToString('HH:mm') } else { $local.ToString('ddd HH:mm', $Es) }
    return "Se reinicia en $in · $clock"
}

function Update-View {
    $script:LastRender = [datetime]::Now
    $compact = [bool]$Config.compacto
    $rowsEl.Children.Clear()
    $header.Visibility = if ($compact) { 'Collapsed' } else { 'Visible' }
    $rowsEl.Orientation = if ($compact) { 'Horizontal' } else { 'Vertical' }
    $rootEl.MinWidth = if ($compact) { 0 } else { 236 }
    $updated.Text = if ($script:LastOk) { 'act. ' + $script:LastOk.ToString('HH:mm') } else { '' }

    $wins = $script:Windows
    if (-not $wins -or $wins.Count -eq 0) {
        $msg = if ($script:Problem) { 'Sin datos' } else { 'Cargando…' }
        [void]$rowsEl.Children.Add((New-Element "<TextBlock $Ns Text=`"$(Esc $msg)`" Foreground=`"#99FFFFFF`" FontSize=`"12`" Margin=`"0,5,0,0`"/>"))
        return
    }

    $i = 0
    foreach ($w in $wins) {
        $est = Get-Estimate $w
        $used = [math]::Min(100.0, [math]::Max(0.0, [double]$est.Value))
        $approx = ($est.Extra -ge 0.05)          # incluye una parte estimada desde la última consulta
        $mark = if ($approx) { '≈ ' } else { '' }
        $color = Get-Color $used
        if ($Config.decimales -and -not $compact) {
            $shown = if ($Config.mostrarRestante) { 100 - $used } else { $used }
            $num = $shown.ToString('0.0', $Es)
        } else {
            # sin decimales se redondea hacia arriba, igual que la página de uso de Claude
            $usedInt = if ($approx) { [math]::Min(100, [math]::Ceiling($used - 0.0001)) } else { [math]::Round([double]$w.Used) }
            $num = [string][int]$(if ($Config.mostrarRestante) { 100 - $usedInt } else { $usedInt })
        }
        if ($compact) {
            $left = if ($i -eq 0) { 0 } else { 12 }
            $frag = @"
<StackPanel $Ns Orientation="Horizontal" Margin="$left,0,0,0">
  <TextBlock Text="$(Esc $w.Short)" Foreground="#99FFFFFF" FontSize="11.5" VerticalAlignment="Center" Margin="0,0,5,0"/>
  <TextBlock Text="$mark$num %" Foreground="$color" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
</StackPanel>
"@
        } else {
            $fill = [int][math]::Round($used)
            if ($used -gt 0 -and $fill -lt 2) { $fill = 2 }
            $word = if ($Config.mostrarRestante) { 'libre' } else { 'usado' }
            $frag = @"
<StackPanel $Ns Margin="0,8,0,0">
  <DockPanel>
    <TextBlock DockPanel.Dock="Right" VerticalAlignment="Bottom"><Run Text="$mark" FontSize="12" Foreground="#99FFFFFF"/><Run Text="$num" FontSize="15" FontWeight="SemiBold" Foreground="$color"/><Run Text=" % $word" FontSize="10.5" Foreground="#99FFFFFF"/></TextBlock>
    <TextBlock Text="$(Esc $w.Label)" Foreground="#E6FFFFFF" FontSize="12" VerticalAlignment="Bottom" Margin="0,0,10,1"/>
  </DockPanel>
  <Border Height="6" CornerRadius="3" Background="#26FFFFFF" Margin="0,4,0,3">
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="$fill*"/><ColumnDefinition Width="$(100 - $fill)*"/></Grid.ColumnDefinitions>
      <Border Grid.Column="0" CornerRadius="3" Background="$color"/>
    </Grid>
  </Border>
  <TextBlock Text="$(Esc (Format-Reset $est.ResetsAt))" Foreground="#80FFFFFF" FontSize="10.5"/>
</StackPanel>
"@
        }
        [void]$rowsEl.Children.Add((New-Element $frag))
        $i++
    }
}

function Set-Problem([string]$text) {
    $script:Problem = $text
    $status.Text = $text
    $status.Visibility = 'Visible'
    $dot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#F0B84A')
    Update-View
}
function Clear-Problem {
    $script:Problem = $null
    $status.Visibility = 'Collapsed'
    $dot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#D97757')
}
function Set-LoginNeeded {
    Set-Problem 'Falta iniciar sesión en Claude Code. Clic derecho → «Iniciar sesión…», o en una terminal: claude auth login'
}
function Set-Data($obj) {
    $wins = ConvertTo-Windows $obj
    $now = [DateTimeOffset]::Now
    if (-not $Demo) {
        try {
            [void](Update-LocalUsage)
            # consulta asentada: no hubo actividad local reciente, así que el número está al día
            # y sirve para ajustar la estimación contra la consulta asentada anterior
            if ((Get-LocalCost $now.AddSeconds(-$SettleSeconds) $now $null) -eq 0) {
                Update-Calibration $script:CalibBase $wins $now
                $script:CalibBase = @{ Time = $now; Windows = $wins }
            }
        } catch { Write-Log "calibración: $($_.Exception.Message)" }
    }
    # el dato exacto entra a la estimación de cada límite
    foreach ($w in $wins) {
        $v = if ($null -ne $w.Precise) { [double]$w.Precise } else { [double]$w.Used }
        [void](Update-Estimate $w $v $v $w.ResetsAt $now)
    }
    foreach ($key in @($script:Est.Keys)) { if (-not ($wins | Where-Object { $_.Key -eq $key })) { $script:Est.Remove($key) } }
    $script:WantReal = $false
    $script:Anchor = @{ Time = $now; Windows = $wins }
    $script:Windows = $wins
    $script:LastOk = [datetime]::Now
    if (-not $Demo) { $script:LastRealAt = $script:LastOk }
    $script:BlockedWait = 0
    Clear-Problem
    if ($Demo) {
        $status.Text = 'MODO DEMO: números de ejemplo, no es tu uso real.'
        $status.Visibility = 'Visible'
    }
    Update-View
}

# ---------------------------------------------------------------- red (sin bloquear la ventana)
$Http = [System.Net.Http.HttpClient]::new()
$Http.Timeout = [TimeSpan]::FromSeconds(25)
$script:Pending = $null
$script:BlockedWait = 0      # segundos de espera tras el último "demasiadas consultas" (0 = sin freno)
$script:NextUpdate = [datetime]::MinValue
$script:LastAttempt = [datetime]::MinValue
$script:LastRender = [datetime]::Now

# Anthropic limita cuántas veces se puede consultar el uso: a una consulta cada 30 s corta a los
# ~10 minutos y deja de responder por un buen rato. Por eso el mínimo es de 2 minutos.
$MinIntervalSeconds = 120
function Get-IntervalSeconds { [math]::Max($MinIntervalSeconds, [double]$Config.intervaloSegundos) }

function Start-Fetch([string]$token, [bool]$retried) {
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $UsageUrl)
    $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
    [void]$req.Headers.TryAddWithoutValidation('anthropic-beta', $OAuthBeta)
    [void]$req.Headers.TryAddWithoutValidation('User-Agent', 'uso-claude-widget/1.0')
    $script:Pending = @{ Kind = 'fetch'; Task = $Http.SendAsync($req); Retried = $retried; Token = $token }
}

function Start-Refresh($creds) {
    $payload = [ordered]@{ grant_type = 'refresh_token'; refresh_token = [string]$creds.refreshToken; client_id = $ClientId }
    $scopes = @($creds.scopes) -join ' '
    if ($scopes) { $payload.scope = $scopes }
    $content = [System.Net.Http.StringContent]::new(($payload | ConvertTo-Json -Compress), [Text.Encoding]::UTF8, 'application/json')
    $script:Pending = @{ Kind = 'refresh'; Task = $Http.PostAsync($TokenUrl, $content) }
}

function Start-Update {
    if ($script:Pending) { return }
    $script:LastAttempt = [datetime]::Now
    $script:NextUpdate = [datetime]::Now.AddSeconds((Get-IntervalSeconds))
    if ($Demo) { Set-Data (Get-DemoData); return }

    $c = Read-Creds
    if (-not $c -or -not $c.accessToken) { Set-LoginNeeded; return }
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if ($c.expiresAt -and ([int64]$c.expiresAt - $nowMs) -lt 60000) {
        if ($c.refreshToken) { Start-Refresh $c } else { Set-LoginNeeded }
    } else {
        Start-Fetch ([string]$c.accessToken) $false
    }
}

function Invoke-Pump {
    $p = $script:Pending
    if (-not $p -or -not $p.Task.IsCompleted) { return }
    $script:Pending = $null

    if ($p.Task.IsFaulted -or $p.Task.IsCanceled) {
        $msg = if ($p.Task.Exception) { $p.Task.Exception.GetBaseException().Message } else { 'tiempo de espera agotado' }
        Write-Log "$($p.Kind): $msg"
        Set-Problem 'Sin conexión con Anthropic. Reintento en breve.'
        return
    }

    $resp = $p.Task.Result
    $code = [int]$resp.StatusCode
    $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    $retryAfter = $resp.Headers.RetryAfter
    $resp.Dispose()

    if ($p.Kind -eq 'refresh') {
        if ($code -eq 200) {
            try {
                $tok = $body | ConvertFrom-Json
                Save-RefreshedCreds $tok
                Start-Fetch ([string]$tok.access_token) $true
            } catch {
                Write-Log "renovación: no pude guardar el token: $($_.Exception.Message)"
                Set-Problem 'No pude guardar la sesión renovada. Mirá widget.log.'
            }
        } else {
            Write-Log "renovación rechazada: HTTP $code"
            Set-LoginNeeded
        }
        return
    }

    switch ($code) {
        200 {
            try {
                $obj = $body | ConvertFrom-Json
                try { Set-Content -Path $RawPath -Value $body -Encoding utf8 } catch { }
                Set-Data $obj
            } catch {
                Write-Log "respuesta inesperada: $($_.Exception.Message)"
                Set-Problem 'Anthropic respondió algo que no entiendo. Mirá widget.log.'
            }
        }
        { $_ -in 401, 403 } {
            $c = Read-Creds
            if (-not $p.Retried -and $c -and $c.accessToken -and [string]$c.accessToken -ne $p.Token) {
                Start-Fetch ([string]$c.accessToken) $true      # el CLI renovó el token mientras tanto
            } elseif (-not $p.Retried -and $c -and $c.refreshToken) {
                Start-Refresh $c
            } else {
                Write-Log "uso: HTTP $code"
                Set-LoginNeeded
            }
        }
        429 {
            # Insistir mientras dura el freno solo lo alarga: espero 5, 10 y hasta 15 minutos,
            # o lo que indique Anthropic si pide más.
            $script:BlockedWait = [math]::Min([math]::Max(300, $script:BlockedWait * 2), 900)
            $wait = $script:BlockedWait
            $asked = $null
            # (PowerShell ya entrega Delta y Date sin el envoltorio Nullable: no llevan .Value)
            if ($retryAfter -and $null -ne $retryAfter.Delta) { $asked = $retryAfter.Delta.TotalSeconds }
            elseif ($retryAfter -and $null -ne $retryAfter.Date) { $asked = ($retryAfter.Date - [DateTimeOffset]::Now).TotalSeconds }
            if ($asked -and $asked -gt $wait) { $wait = [math]::Min($asked, 3600) }
            $script:NextUpdate = [datetime]::Now.AddSeconds($wait)
            Write-Log "uso: HTTP 429 (Retry-After: $(if ($null -ne $asked) { "$([int]$asked) s" } else { 'no vino' })), espero $([int]$wait) s"
            Set-Problem "Anthropic limitó las consultas. Reintento a las $($script:NextUpdate.ToString('HH:mm'))."
        }
        default {
            Write-Log "uso: HTTP $code"
            Set-Problem "Error al consultar el uso (HTTP $code). Reintento en breve."
        }
    }
}

$timer = [System.Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromMilliseconds(250)
$timer.Add_Tick({
    try {
        Invoke-Pump
        $now = [datetime]::Now
        if (-not $script:Pending) {
            $due = $now -ge $script:NextUpdate
            if (-not $due -and $script:Windows -and $script:BlockedWait -eq 0 -and ($now - $script:LastAttempt).TotalSeconds -ge $MinIntervalSeconds) {
                # una ventana acaba de reiniciarse: pido los números nuevos
                $passed = $script:Windows | Where-Object { $_.ResetsAt -and $_.ResetsAt -lt [DateTimeOffset]::Now }
                if ($passed) { $due = $true }
            }
            if ($due) { Start-Update }
        }
        if (-not $Demo -and ($now - $script:LastLocalCheck).TotalSeconds -ge 5) {
            $script:LastLocalCheck = $now
            if (Update-LocalUsage) { Update-View }
            # Claude terminó de responder y pasó el atraso de Anthropic: pido el dato real, que
            # ahora sí incluye todo, para confirmar la estimación y recalibrar. Siempre
            # respetando el mínimo entre consultas.
            if (-not $script:Pending -and $script:BlockedWait -eq 0 -and $script:Anchor -and $script:LastLocalActivity -and
                $script:LastLocalActivity -gt $script:Anchor.Time.LocalDateTime.AddSeconds(-$SettleSeconds) -and
                ($now - $script:LastLocalActivity).TotalSeconds -ge ($SettleSeconds + 5) -and
                ($now - $script:LastAttempt).TotalSeconds -ge $MinIntervalSeconds) {
                Start-Update
            }
            # la sonda vio que el uso se movió por algo hecho en otro lado (o que la estimación
            # se pasó): pido el dato exacto, también respetando el mínimo entre consultas
            if ($script:WantReal -and -not $script:Pending -and $script:BlockedWait -eq 0 -and
                ($now - $script:LastAttempt).TotalSeconds -ge $MinIntervalSeconds) {
                $script:WantReal = $false
                Start-Update
            }
        }
        if (-not $Demo) {
            Invoke-ProbePump
            $every = Get-ProbeSeconds
            if ($every -gt 0 -and -not $script:Probe -and $now -ge $script:NextProbe) {
                $script:NextProbe = $now.AddSeconds($(if ($script:ProbeFails -ge 3) { 600 } else { $every }))
                if (Test-SessionActive) { Start-Probe }
            }
        }
        if (($now - $script:LastRender).TotalSeconds -ge 20) { Update-View }
    } catch { Write-Log "tick: $($_.Exception.Message)" }
})

# ---------------------------------------------------------------- acerca de
$AppVersion = '1.1'
$RepoUrl = 'https://github.com/guntherjoaquin-debug/uso-claude-widget'
$script:AboutWin = $null

$AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Acerca de Uso de Claude" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ShowInTaskbar="False" Width="640" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen" UseLayoutRounding="True" SnapsToDevicePixels="True"
        FontFamily="Segoe UI Variable Text, Segoe UI">
  <Window.Resources>
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="8"/>
      <Setter Property="MinWidth" Value="8"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Track x:Name="PART_Track" IsDirectionReversed="True">
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb">
                      <Border CornerRadius="4" Background="#4DFFFFFF"/>
                    </ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#E6FFFFFF"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Face" CornerRadius="6" Background="#1FFFFFFF" BorderBrush="#33FFFFFF" BorderThickness="1" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Face" Property="Background" Value="#3AFFFFFF"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid x:Name="Shell" Margin="10">
    <Border CornerRadius="12" Background="#FF1B1C20">
      <Border.Effect><DropShadowEffect BlurRadius="16" ShadowDepth="3" Opacity="0.45"/></Border.Effect>
    </Border>
    <Border CornerRadius="12" Background="#FF1B1C20" BorderBrush="#38FFFFFF" BorderThickness="1">
      <DockPanel>
        <Border x:Name="Bar" DockPanel.Dock="Top" Background="Transparent" Padding="20,16,14,4">
          <DockPanel>
            <Button x:Name="CloseX" DockPanel.Dock="Right" Content="✕" Padding="8,3" VerticalAlignment="Top" ToolTip="Cerrar"/>
            <StackPanel>
              <StackPanel Orientation="Horizontal">
                <Ellipse Width="9" Height="9" Fill="#D97757" Margin="0,2,8,0" VerticalAlignment="Center"/>
                <TextBlock Text="Uso de Claude" Foreground="#F2FFFFFF" FontSize="16" FontWeight="SemiBold"/>
                <TextBlock x:Name="Version" Foreground="#80FFFFFF" FontSize="11.5" VerticalAlignment="Bottom" Margin="9,0,0,2"/>
              </StackPanel>
              <TextBlock Text="Muestra cuánto usaste de los límites de tu plan de Claude. Proyecto personal, no oficial: no es de Anthropic."
                         TextWrapping="Wrap" Foreground="#99FFFFFF" FontSize="11.5" Margin="0,5,10,0"/>
            </StackPanel>
          </DockPanel>
        </Border>
        <Border DockPanel.Dock="Bottom" Padding="20,10,20,16">
          <DockPanel LastChildFill="False">
            <Button x:Name="Repo" DockPanel.Dock="Left" Content="Ver el proyecto en GitHub"/>
            <Button x:Name="Ok" DockPanel.Dock="Right" Content="Cerrar" IsDefault="True" IsCancel="True"/>
            <TextBlock DockPanel.Dock="Right" Text="Licencia MIT · sin garantía" Foreground="#66FFFFFF" FontSize="10.5" VerticalAlignment="Center" Margin="0,0,12,0"/>
          </DockPanel>
        </Border>
        <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="20,0,12,0" Margin="0,0,6,0">
          <StackPanel x:Name="Body" Margin="0,0,10,0"/>
        </ScrollViewer>
      </DockPanel>
    </Border>
  </Grid>
</Window>
'@

function Format-Every([double]$seconds) {
    if ($seconds -le 0) { return 'desactivada' }
    if ($seconds -lt 60) { return "cada $([int]$seconds) s" }
    return "cada $(($seconds / 60).ToString('0.#', $Es)) min"
}
function Add-AboutHeading($body, [string]$text) {
    [void]$body.Children.Add((New-Element "<TextBlock $Ns Text=`"$(Esc $text)`" Foreground=`"#D97757`" FontSize=`"12.5`" FontWeight=`"SemiBold`" Margin=`"0,13,0,5`"/>"))
}
# Párrafo, con un comienzo opcional resaltado.
function Add-AboutItem($body, [string]$lead, [string]$text) {
    $leadRun = if ($lead) { "<Run Text=`"$(Esc $lead) `" FontWeight=`"SemiBold`" Foreground=`"#F2FFFFFF`"/>" } else { '' }
    [void]$body.Children.Add((New-Element "<TextBlock $Ns TextWrapping=`"Wrap`" Foreground=`"#C8FFFFFF`" FontSize=`"12`" Margin=`"0,0,0,5`">$leadRun<Run Text=`"$(Esc $text)`"/></TextBlock>"))
}
function Add-AboutBullet($body, [string]$text) {
    [void]$body.Children.Add((New-Element "<DockPanel $Ns Margin=`"0,0,0,4`"><TextBlock DockPanel.Dock=`"Left`" Text=`"•`" Foreground=`"#80FFFFFF`" FontSize=`"12`" Margin=`"1,0,7,0`"/><TextBlock Text=`"$(Esc $text)`" TextWrapping=`"Wrap`" Foreground=`"#C8FFFFFF`" FontSize=`"12`"/></DockPanel>"))
}
# Renglón de dato: qué es a la izquierda, el valor a la derecha.
function Add-AboutFact($body, [string]$label, [string]$value) {
    [void]$body.Children.Add((New-Element "<DockPanel $Ns Margin=`"0,0,0,4`"><TextBlock DockPanel.Dock=`"Right`" Text=`"$(Esc $value)`" Foreground=`"#F2FFFFFF`" FontSize=`"12`" FontWeight=`"SemiBold`" Margin=`"14,0,0,0`"/><TextBlock Text=`"$(Esc $label)`" Foreground=`"#C8FFFFFF`" FontSize=`"12`" TextWrapping=`"Wrap`"/></DockPanel>"))
}

function New-AboutWindow {
    $win = [System.Windows.Markup.XamlReader]::Parse($AboutXaml)
    $win.FindName('Version').Text = "versión $AppVersion"
    $body = $win.FindName('Body')

    $probeLead = "Sonda de toda la cuenta, $(Format-Every (Get-ProbeSeconds))."
    $probeText = 'Le pide a Claude Code una respuesta de una palabra y lee el estado de los límites que viene con ella. Incluye lo gastado en otros equipos, en el celular y en el chat, redondeado al entero.'
    if ($script:ProbeExeChecked -and -not $script:ProbeExe) { $probeText += ' En este equipo no está funcionando: no encontré Claude Code.' }

    Add-AboutHeading $body 'De dónde salen los números'
    Add-AboutItem $body "Consulta de uso, $(Format-Every (Get-IntervalSeconds))." 'Trae el valor exacto de todos los límites. Anthropic la bloquea si se la hace muy seguido; por eso no baja de 2 minutos.'
    Add-AboutItem $body $probeLead $probeText
    Add-AboutItem $body 'Cálculo local, cada 5 s.' 'Lee los tokens que Claude Code anota en esta PC y suma lo que Anthropic todavía no contó. Cuánto pesa cada token lo aprende solo, comparando consultas.'
    Add-AboutItem $body '' '«≈» marca un valor calculado. Cada lectura de Anthropic lo ajusta, así que el error no se acumula.'

    Add-AboutHeading $body 'Qué tan al día está'
    Add-AboutFact $body 'Lo que hacés con Claude Code en esta PC' 'al instante'
    Add-AboutFact $body 'Otros equipos, celular y chat' '2 a 5 minutos después'
    Add-AboutItem $body '' 'Ese atraso es del contador de Anthropic, y la página de uso oficial lo tiene igual. Por eso el widget puede ir unos minutos por delante de esa página.'

    # gasto de las sondas hechas desde que se abrió el widget, con lo aprendido de esta cuenta
    $count = [int]$script:ProbeCount
    $spent = if ($count -eq 1) { '1 sonda' } else { "$count sondas" }
    $five = @($script:Windows | Where-Object { $_.Key -eq 'five_hour' })[0]
    $k5 = if ($five) { Get-Rate $five } else { 0.0 }
    if ($count -gt 0 -and $k5 -gt 0) {
        $pct = [double]$script:ProbeCost * $k5
        $spent += ' · ≈ ' + $(if ($pct -lt 0.0001) { 'menos de 0,0001' } else { $pct.ToString('0.####', $Es) }) + ' % de la sesión'
    }
    Add-AboutHeading $body 'Cuánto gasta la sonda'
    Add-AboutItem $body '' 'Cada sonda es un pedido real y mínimo al modelo Haiku: unos 600 tokens leídos de caché y 4 de salida. Solo se hace con una sesión de 5 horas en curso, así el widget nunca inicia una por su cuenta.'
    Add-AboutFact $body 'Una sesión de 5 h entera de sondas' '≈ 0,01 % de esa sesión'
    Add-AboutFact $body 'Una semana entera, día y noche' '≈ 0,05 % del semanal'
    Add-AboutFact $body 'Desde que abriste el widget' $spent
    Add-AboutItem $body '' 'Los dos primeros valores son una referencia calculada en un plan Team (diciembre de 2026), con una sonda cada 30 segundos. No se pueden medir directo: Anthropic informa el uso de a décimas de punto.'

    $learned = @($script:Calib.Values | Where-Object { $_.sumX -ge 0.3 }).Count
    Add-AboutHeading $body 'En este momento'
    Add-AboutFact $body 'Última consulta exacta' $(if ($script:LastRealAt) { $script:LastRealAt.ToString('HH:mm:ss') } else { 'todavía ninguna' })
    Add-AboutFact $body 'Última sonda' $(if ($script:LastProbeAt) { $script:LastProbeAt.ToString('HH:mm:ss') + $(if ($script:LastProbeText) { " · $($script:LastProbeText)" }) } else { 'todavía ninguna' })
    Add-AboutFact $body 'Cálculo local' $(if ($learned -eq 0) { 'todavía aprendiendo' } elseif ($learned -eq 1) { 'aprendido para 1 límite' } else { "aprendido para $learned límites" })

    Add-AboutHeading $body 'Datos curiosos'
    Add-AboutBullet $body 'La página de uso de Claude redondea hacia arriba (42,2 % se muestra como 43 %); la sonda, al entero más cercano.'
    Add-AboutBullet $body 'Consultando el servicio de uso cada 30 segundos, Anthropic lo bloqueó a los 10 minutos y tardó más de 8 en volver.'
    Add-AboutBullet $body 'Una sonda tarda entre 1 y 3 segundos.'
    Add-AboutBullet $body 'Según el cálculo, una sola respuesta larga de Claude gasta lo mismo que unas 100 sesiones enteras de sondas.'

    Add-AboutHeading $body 'Privacidad'
    Add-AboutBullet $body 'El inicio de sesión solo se envía a Anthropic.'
    Add-AboutBullet $body 'Los archivos de Claude Code se leen en tu equipo; nada de ellos sale de él.'
    Add-AboutBullet $body 'La sonda usa el Claude Code oficial, sin cargar tus ajustes, sin telemetría y sin guardar la conversación.'

    $win.FindName('CloseX').Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).Close() })
    $win.FindName('Ok').Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).Close() })
    $win.FindName('Repo').Add_Click({ try { Start-Process $RepoUrl } catch { Write-Log "acerca de: $($_.Exception.Message)" } })
    $win.FindName('Bar').Add_MouseLeftButtonDown({ param($s, $e) try { [System.Windows.Window]::GetWindow($s).DragMove() } catch { } })
    return $win
}

function Show-About {
    if ($script:AboutWin) { [void]$script:AboutWin.Activate(); return }
    try {
        $win = New-AboutWindow
        $win.Owner = $window
        $win.Topmost = $window.Topmost
        $win.MaxHeight = [System.Windows.SystemParameters]::WorkArea.Height - 24
        $win.Add_Closed({ $script:AboutWin = $null })
        $script:AboutWin = $win
        $win.Show()
    } catch { Write-Log "acerca de: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- menú y ratón
$StartupLink =Join-Path ([Environment]::GetFolderPath('Startup')) 'Uso de Claude.lnk'

function Set-Autostart([bool]$on) {
    if ($on) { New-WidgetShortcut $StartupLink }
    elseif (Test-Path $StartupLink) { Remove-Item $StartupLink -Force }
}

$menu = [System.Windows.Controls.ContextMenu]::new()
function Add-MenuItem([string]$text, [scriptblock]$onClick, [bool]$checkable = $false, [bool]$checked = $false) {
    $mi = [System.Windows.Controls.MenuItem]::new()
    $mi.Header = $text
    $mi.IsCheckable = $checkable
    $mi.IsChecked = $checked
    $mi.Add_Click($onClick)
    [void]$menu.Items.Add($mi)
    return $mi
}

[void](Add-MenuItem 'Actualizar ahora' {
    # La consulta exacta tiene un mínimo entre pedidos: si se insiste, Anthropic la bloquea.
    # Dentro de ese mínimo (o durante un bloqueo) se actualiza con una sonda, que no tiene ese límite.
    if ($Demo -or ($script:BlockedWait -eq 0 -and ([datetime]::Now - $script:LastAttempt).TotalSeconds -ge $MinIntervalSeconds)) { Start-Update }
    elseif ((Get-ProbeSeconds) -gt 0 -and (Test-SessionActive)) { $script:NextProbe = [datetime]::Now.AddSeconds((Get-ProbeSeconds)); Start-Probe }
})
$miEvery = [System.Windows.Controls.MenuItem]::new()
$miEvery.Header = 'Actualizar cada'
foreach ($opt in @(@(120, '2 minutos'), @(180, '3 minutos'), @(300, '5 minutos'), @(600, '10 minutos'))) {
    $it = [System.Windows.Controls.MenuItem]::new()
    $it.Header = $opt[1]
    $it.Tag = [int]$opt[0]
    $it.IsCheckable = $true
    $it.IsChecked = ([int](Get-IntervalSeconds) -eq [int]$opt[0])
    $it.Add_Click({
        param($s, $e)
        $Config.intervaloSegundos = [int]$s.Tag
        Save-Config
        foreach ($o in $miEvery.Items) { $o.IsChecked = ([int]$o.Tag -eq [int]$s.Tag) }
        if ($script:BlockedWait -eq 0) { $script:NextUpdate = $script:LastAttempt.AddSeconds((Get-IntervalSeconds)) }
    })
    [void]$miEvery.Items.Add($it)
}
[void]$menu.Items.Add($miEvery)
$miProbe = [System.Windows.Controls.MenuItem]::new()
$miProbe.Header = 'Seguir toda la cuenta (otros equipos, celular)'
foreach ($opt in @(@(30, 'Cada 30 segundos'), @(60, 'Cada minuto'), @(120, 'Cada 2 minutos'), @(0, 'Desactivado'))) {
    $it = [System.Windows.Controls.MenuItem]::new()
    $it.Header = $opt[1]
    $it.Tag = [int]$opt[0]
    $it.IsCheckable = $true
    $it.IsChecked = ([int]$Config.sondaSegundos -eq [int]$opt[0])
    $it.Add_Click({
        param($s, $e)
        $Config.sondaSegundos = [int]$s.Tag
        Save-Config
        foreach ($o in $miProbe.Items) { $o.IsChecked = ([int]$o.Tag -eq [int]$s.Tag) }
        $script:ProbeFails = 0
        $script:ProbeExeChecked = $false
        $script:NextProbe = [datetime]::Now.AddSeconds(2)
    })
    [void]$miProbe.Items.Add($it)
}
[void]$menu.Items.Add($miProbe)
[void]$menu.Items.Add([System.Windows.Controls.Separator]::new())
$miCompact = Add-MenuItem 'Modo compacto' { param($s, $e) $Config.compacto = [bool]$s.IsChecked; Save-Config; Update-View } $true ([bool]$Config.compacto)
[void](Add-MenuItem 'Mostrar lo que queda (en vez de lo usado)' { param($s, $e) $Config.mostrarRestante = [bool]$s.IsChecked; Save-Config; Update-View } $true ([bool]$Config.mostrarRestante))
[void](Add-MenuItem 'Mostrar decimales' { param($s, $e) $Config.decimales = [bool]$s.IsChecked; Save-Config; Update-View } $true ([bool]$Config.decimales))
[void](Add-MenuItem 'Siempre encima de las otras ventanas' { param($s, $e) $Config.siempreVisible = [bool]$s.IsChecked; $window.Topmost = [bool]$s.IsChecked; Save-Config } $true ([bool]$Config.siempreVisible))
[void](Add-MenuItem 'Iniciar con Windows' {
    param($s, $e)
    try { Set-Autostart ([bool]$s.IsChecked) }
    catch { Write-Log "inicio automático: $($_.Exception.Message)"; $s.IsChecked = Test-Path $StartupLink }
} $true (Test-Path $StartupLink))
[void](Add-MenuItem 'Crear acceso directo en el Escritorio' {
    try { New-WidgetShortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Uso de Claude.lnk') }
    catch { Write-Log "acceso directo: $($_.Exception.Message)" }
})
[void]$menu.Items.Add([System.Windows.Controls.Separator]::new())
[void](Add-MenuItem 'Iniciar sesión en Claude Code…' { Start-Process (Get-Process -Id $PID).Path -ArgumentList '-NoExit', '-Command', 'claude auth login' })
[void](Add-MenuItem 'Abrir la página de uso en claude.ai' { Start-Process 'https://claude.ai/settings/usage' })
[void](Add-MenuItem 'Acerca de…' { Show-About })
[void]$menu.Items.Add([System.Windows.Controls.Separator]::new())
[void](Add-MenuItem 'Salir' { $window.Close() })
$window.ContextMenu = $menu

function Save-Position {
    if ($script:Anchored) { return }
    $Config.izquierda = [math]::Round($window.Left)
    $Config.arriba = [math]::Round($window.Top)
    Save-Config
}

$window.Add_MouseLeftButtonDown({
    param($s, $e)
    try {
        if ($e.ClickCount -ge 2) {
            $Config.compacto = -not [bool]$Config.compacto
            $miCompact.IsChecked = [bool]$Config.compacto
            Save-Config
            Update-View
        } else {
            $l0 = $window.Left; $t0 = $window.Top
            $window.DragMove()
            if ($window.Left -ne $l0 -or $window.Top -ne $t0) { $script:Anchored = $false; Save-Position }
        }
    } catch { }
})

# Sin posición guardada el widget vive pegado abajo a la derecha; si el usuario lo movió,
# solo se corrige lo necesario para que no quede fuera de la pantalla al cambiar de tamaño.
$script:Anchored = ($null -eq $Config.izquierda -or $null -eq $Config.arriba)

function Update-Placement {
    $sp = [System.Windows.SystemParameters]
    if ($script:Anchored) {
        $wa = $sp::WorkArea
        $window.Left = $wa.Right - $window.ActualWidth - 12
        $window.Top  = $wa.Bottom - $window.ActualHeight - 12
        return
    }
    $minL = $sp::VirtualScreenLeft; $maxL = $sp::VirtualScreenLeft + $sp::VirtualScreenWidth - $window.ActualWidth
    $minT = $sp::VirtualScreenTop;  $maxT = $sp::VirtualScreenTop + $sp::VirtualScreenHeight - $window.ActualHeight
    $l = [math]::Max($minL, [math]::Min($maxL, $window.Left))
    $t = [math]::Max($minT, [math]::Min($maxT, $window.Top))
    if ($l -ne $window.Left) { $window.Left = $l }
    if ($t -ne $window.Top) { $window.Top = $t }
}

$window.Add_Loaded({
    if (-not $script:Anchored) {
        $window.Left = [double]$Config.izquierda
        $window.Top  = [double]$Config.arriba
    }
    Update-Placement
    $timer.Start()
})
$window.Add_SizeChanged({ if ($window.IsLoaded) { Update-Placement } })

$window.Add_Closing({ if (-not $Captura) { Save-Position }; Stop-Probe })
$window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    Write-Log "error: $($e.Exception.Message)"
    $e.Handled = $true
})

# ---------------------------------------------------------------- captura de prueba
function Save-Png($visual, [double]$width, [double]$height, [string]$path) {
    $scale = 2
    $w = [int][math]::Ceiling($width)
    $h = [int][math]::Ceiling($height)
    $rtb = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($w * $scale, $h * $scale, 96 * $scale, 96 * $scale, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($visual)
    $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [System.IO.File]::Create($path)
    try { $enc.Save($fs) } finally { $fs.Dispose() }
}
function Save-Snapshot([string]$path) {
    $window.UpdateLayout()
    Save-Png $window.Content ($shell.ActualWidth + 16) ($shell.ActualHeight + 16) $path
}
# La ventana «Acerca de», dibujada sin mostrarla.
function Save-AboutSnapshot([string]$path, [double]$maxHeight = [double]::PositiveInfinity) {
    $about = New-AboutWindow
    $el = $about.Content
    $el.Measure([System.Windows.Size]::new(640, $maxHeight))
    $h = $el.DesiredSize.Height
    $el.Arrange([System.Windows.Rect]::new(0, 0, 640, $h))
    $el.UpdateLayout()
    Save-Png $el 640 $h $path
}

if ($Captura) {
    $window.Add_ContentRendered({
        try {
            Set-Data (Get-DemoData)
            # simulo tokens nuevos en la sesión de 5 h para ver cómo se marca un valor estimado
            $script:Calib = @{ five_hour = @{ sumU = 1.9; sumX = 1.0; n = 5 } }
            $script:Msgs['prueba'] = @{ X = 0.42; Model = 'claude-fable-5-2'; Ts = [DateTimeOffset]::Now.AddSeconds(1) }
            Update-View
            Save-Snapshot $Captura
            $Config.compacto = $true
            Update-View
            Save-Snapshot ($Captura -replace '\.png$', '-compacto.png')
            $Config.compacto = $false
            Set-Problem 'Falta iniciar sesión en Claude Code. Clic derecho → «Iniciar sesión…», o en una terminal: claude auth login'
            Save-Snapshot ($Captura -replace '\.png$', '-aviso.png')
            # la ventana «Acerca de», con datos en vivo de ejemplo
            $script:ProbeCount = 412; $script:ProbeCost = 412 * 0.0000083
            $script:LastRealAt = [datetime]::Now.AddSeconds(-95)
            $script:LastProbeAt = [datetime]::Now.AddSeconds(-12); $script:LastProbeText = 'sesión 26 % · semanal 68 %'
            Save-AboutSnapshot ($Captura -replace '\.png$', '-acerca.png')
            Save-AboutSnapshot ($Captura -replace '\.png$', '-acerca-pantalla-chica.png') 560
            # y que de verdad abre y cierra
            Show-About
            $opened = [bool]($script:AboutWin -and $script:AboutWin.IsVisible)
            if ($script:AboutWin) { $script:AboutWin.Close() }
            if (-not $opened -or $script:AboutWin) { Write-Log 'captura: la ventana «Acerca de» no abrió o no cerró bien' }
            # Imágenes para el README: sin el aviso de demo, y una secuencia que muestra el valor
            # calculado subiendo mientras "Claude Code responde" hasta que llega la lectura exacta.
            $doc = { param([string]$name) $status.Visibility = 'Collapsed'; Update-View; Save-Snapshot ($Captura -replace '\.png$', "-doc-$name.png") }
            $Config.compacto = $false; $Config.mostrarRestante = $false; $Config.decimales = $true
            $Config.intervaloSegundos = 180; $Config.sondaSegundos = 30
            $script:Msgs = @{}; $script:Est = @{}
            $script:Calib = @{ five_hour = @{ sumU = 1.9; sumX = 1.0; n = 5 } }
            Clear-Problem
            Set-Data (Get-DemoData)
            & $doc 'cuadro-00'
            foreach ($i in 1..6) {
                Start-Sleep -Milliseconds 5
                $script:Msgs["doc$i"] = @{ X = 0.24; Model = 'claude-fable-5-2'; Ts = [DateTimeOffset]::Now }
                Start-Sleep -Milliseconds 5
                & $doc ('cuadro-{0:00}' -f $i)
            }
            & $doc 'normal'
            $Config.compacto = $true
            & $doc 'compacto'
            $Config.compacto = $false
            Start-Sleep -Milliseconds 20
            Set-Data (Get-DemoData 2.8)
            & $doc 'cuadro-07'
            foreach ($key in 'seven_day', 'weekly_scoped:Fable') { $script:Calib[$key] = @{ sumU = 0.3; sumX = 1.0; n = 5 } }
            Save-AboutSnapshot ($Captura -replace '\.png$', '-doc-acerca.png')
        } catch { Write-Log "captura: $($_.Exception.Message)" }
        $window.Close()
    })
}

Update-View
[void]$window.ShowDialog()

$timer.Stop()
$Http.Dispose()
if ($script:Mutex) { try { $script:Mutex.ReleaseMutex() } catch { } }
