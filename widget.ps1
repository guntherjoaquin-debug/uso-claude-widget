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
            foreach ($part in 'model', 'surface') {
                if ($scopeName) { break }
                $v = Get-Field $scope @($part)
                if ($v -is [string]) { $scopeName = $v }
                elseif ($v) { $scopeName = [string](Get-Field $v @('display_name', 'name', 'id')) }
            }
            if ($kind -eq 'session' -and -not $scopeName) { $key = 'five_hour'; $lab = $KnownLabels['five_hour'] }
            elseif ($kind -eq 'weekly_all' -and -not $scopeName) { $key = 'seven_day'; $lab = $KnownLabels['seven_day'] }
            elseif ($scopeName) {
                $prefix = if ((Get-Field $it @('group')) -eq 'session' -or $kind -like 'session*') { 'Sesión' } else { 'Semanal' }
                $key = "${kind}:$scopeName"; $lab = @("$prefix · $scopeName", $scopeName)
            }
            else { $key = $kind; $lab = Get-Labels $kind }
            $list.Add([pscustomobject]@{ Key = $key; Label = $lab[0]; Short = $lab[1]; Used = [double]$u; ResetsAt = ConvertTo-Dto (Get-Field $it $resetNames) })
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
        $list.Add([pscustomobject]@{ Key = $p.Name; Label = $lab[0]; Short = $lab[1]; Used = [double]$u; ResetsAt = ConvertTo-Dto (Get-Field $p.Value $resetNames) })
    }

    $extra =$obj.PSObject.Properties['extra_usage']
    if ($extra -and (Get-Field $extra.Value @('is_enabled', 'enabled')) -eq $true) {
        $u = Get-Field $extra.Value $utilNames
        if ($null -ne $u) {
            $list.Add([pscustomobject]@{ Key = 'extra_usage'; Label = 'Créditos de uso extra'; Short = 'Extra'; Used = [double]$u; ResetsAt = ConvertTo-Dto (Get-Field $extra.Value $resetNames) })
        }
    }

    $rank = { param($k) switch ($k) { 'five_hour' { 0 } 'seven_day' { 1 } 'extra_usage' { 3 } default { 2 } } }
    $sorted = [System.Collections.Generic.List[object]]::new()
    foreach ($r in 0..3) { foreach ($w in $list) { if ((& $rank $w.Key) -eq $r) { $sorted.Add($w) } } }
    return $sorted
}

function Get-DemoData {
    $now = [DateTimeOffset]::UtcNow
    $week = $now.AddHours(58).ToString('o')
    $fable = [pscustomobject]@{ model = [pscustomobject]@{ id = $null; display_name = 'Fable' }; surface = $null }
    [pscustomobject]@{
        limits      = @(
            [pscustomobject]@{ kind = 'session'; group = 'session'; percent = 25; resets_at = $now.AddMinutes(97).ToString('o'); scope = $null }
            [pscustomobject]@{ kind = 'weekly_all'; group = 'weekly'; percent = 68; resets_at = $week; scope = $null }
            [pscustomobject]@{ kind = 'weekly_scoped'; group = 'weekly'; percent = 91; resets_at = $week; scope = $fable }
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
            ToolTip="Arrastrar para mover · doble clic: modo compacto · clic derecho: opciones">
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
        $used = [math]::Min(100.0, [math]::Max(0.0, [double]$w.Used))
        $color = Get-Color $used
        $shown = if ($Config.mostrarRestante) { 100 - $used } else { $used }
        $num = [string][int][math]::Round($shown)
        if ($compact) {
            $left = if ($i -eq 0) { 0 } else { 12 }
            $frag = @"
<StackPanel $Ns Orientation="Horizontal" Margin="$left,0,0,0">
  <TextBlock Text="$(Esc $w.Short)" Foreground="#99FFFFFF" FontSize="11.5" VerticalAlignment="Center" Margin="0,0,5,0"/>
  <TextBlock Text="$num %" Foreground="$color" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
</StackPanel>
"@
        } else {
            $fill = [int][math]::Round($used)
            if ($used -gt 0 -and $fill -lt 2) { $fill = 2 }
            $word = if ($Config.mostrarRestante) { 'libre' } else { 'usado' }
            $frag = @"
<StackPanel $Ns Margin="0,8,0,0">
  <DockPanel>
    <TextBlock DockPanel.Dock="Right" VerticalAlignment="Bottom"><Run Text="$num" FontSize="15" FontWeight="SemiBold" Foreground="$color"/><Run Text=" % $word" FontSize="10.5" Foreground="#99FFFFFF"/></TextBlock>
    <TextBlock Text="$(Esc $w.Label)" Foreground="#E6FFFFFF" FontSize="12" VerticalAlignment="Bottom" Margin="0,0,10,1"/>
  </DockPanel>
  <Border Height="6" CornerRadius="3" Background="#26FFFFFF" Margin="0,4,0,3">
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="$fill*"/><ColumnDefinition Width="$(100 - $fill)*"/></Grid.ColumnDefinitions>
      <Border Grid.Column="0" CornerRadius="3" Background="$color"/>
    </Grid>
  </Border>
  <TextBlock Text="$(Esc (Format-Reset $w.ResetsAt))" Foreground="#80FFFFFF" FontSize="10.5"/>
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
    $script:Windows = ConvertTo-Windows $obj
    $script:LastOk = [datetime]::Now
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
            if (-not $due -and $script:Windows -and $script:BlockedWait -eq 0 -and ($now - $script:LastAttempt).TotalSeconds -gt 90) {
                # una ventana acaba de reiniciarse: pido los números nuevos
                $passed = $script:Windows | Where-Object { $_.ResetsAt -and $_.ResetsAt -lt [DateTimeOffset]::Now }
                if ($passed) { $due = $true }
            }
            if ($due) { Start-Update }
        }
        if (($now - $script:LastRender).TotalSeconds -ge 20) { Update-View }
    } catch { Write-Log "tick: $($_.Exception.Message)" }
})

# ---------------------------------------------------------------- menú y ratón
$StartupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'Uso de Claude.lnk'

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

[void](Add-MenuItem 'Actualizar ahora' { Start-Update })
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
[void]$menu.Items.Add([System.Windows.Controls.Separator]::new())
$miCompact = Add-MenuItem 'Modo compacto' { param($s, $e) $Config.compacto = [bool]$s.IsChecked; Save-Config; Update-View } $true ([bool]$Config.compacto)
[void](Add-MenuItem 'Mostrar lo que queda (en vez de lo usado)' { param($s, $e) $Config.mostrarRestante = [bool]$s.IsChecked; Save-Config; Update-View } $true ([bool]$Config.mostrarRestante))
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

$window.Add_Closing({ if (-not $Captura) { Save-Position } })
$window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    Write-Log "error: $($e.Exception.Message)"
    $e.Handled = $true
})

# ---------------------------------------------------------------- captura de prueba
function Save-Snapshot([string]$path) {
    $window.UpdateLayout()
    $scale = 2
    $w = [int][math]::Ceiling($shell.ActualWidth + 16)
    $h = [int][math]::Ceiling($shell.ActualHeight + 16)
    $rtb = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($w * $scale, $h * $scale, 96 * $scale, 96 * $scale, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($window.Content)
    $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [System.IO.File]::Create($path)
    try { $enc.Save($fs) } finally { $fs.Dispose() }
}

if ($Captura) {
    $window.Add_ContentRendered({
        try {
            Set-Data (Get-DemoData)
            Save-Snapshot $Captura
            $Config.compacto = $true
            Update-View
            Save-Snapshot ($Captura -replace '\.png$', '-compacto.png')
            $Config.compacto = $false
            Set-Problem 'Falta iniciar sesión en Claude Code. Clic derecho → «Iniciar sesión…», o en una terminal: claude auth login'
            Save-Snapshot ($Captura -replace '\.png$', '-aviso.png')
        } catch { Write-Log "captura: $($_.Exception.Message)" }
        $window.Close()
    })
}

Update-View
[void]$window.ShowDialog()

$timer.Stop()
$Http.Dispose()
if ($script:Mutex) { try { $script:Mutex.ReleaseMutex() } catch { } }
