<#
.SYNOPSIS
  Liest die SavedVariables von "Profession Cooldown Tracker Forever" und
  laedt die Cooldowns als JSON in einen (geheimen) GitHub Gist.

  Wird von der Aufgabenplanung alle paar Minuten gestartet. Hochgeladen
  wird nur, wenn sich die Cooldown-Daten seit dem letzten Upload geaendert
  haben (WoW schreibt die Datei nur beim Ausloggen / /reload).

.PARAMETER DryRun
  Nur parsen und das JSON ausgeben, nichts hochladen.
.PARAMETER Force
  Auch hochladen, wenn sich nichts geaendert hat.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Force,
    [string]$ConfigPath = (Join-Path $env:USERPROFILE 'WowCdTracker\config.json')
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'LuaTable.ps1')

$configDir = Split-Path -Parent $ConfigPath
$logPath   = Join-Path $configDir 'sync.log'
$lastPath  = Join-Path $configDir 'last-upload.json'
$schedPath = Join-Path $configDir 'scheduled.json'
$MaxDelay  = 3 * 86400 - 600   # ntfy.sh stellt geplante Nachrichten bis max. 3 Tage im Voraus zu
$Grace     = 30 * 86400        # laenger abgelaufene CDs nicht mehr melden

$Tolerance = 300              # das Addon speichert "expires" manchmal ein paar Sekunden versetzt

# Plant fuer jeden CD eine ntfy-Nachricht zur exakten Ablaufzeit (bzw. sendet sofort,
# wenn er schon abgelaufen ist). Merkt sich pro Char+CD die ntfy-Nachrichten-ID, damit
# eine noch nicht zugestellte Nachricht geloescht werden kann, wenn der CD ausgeblendet
# wird oder sich die Zeit aendert. Gibt "guid|cdkey|expires" aller erledigten CDs zurueck.
function Sync-NtfySchedule($cfg, $chars) {
    $state = @{}   # "guid|cdkey" -> @{ expires; id }
    if (Test-Path $schedPath) {
        $raw = Get-Content $schedPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($raw -is [array]) {   # altes Format: Liste "guid|cdkey|expires" (ohne ID)
            foreach ($k in $raw) { $p = $k -split '\|'; $state["$($p[0])|$($p[1])"] = @{ expires = [long]$p[2]; id = $null } }
        } elseif ($raw) {
            foreach ($prop in $raw.PSObject.Properties) { $state[$prop.Name] = @{ expires = [long]$prop.Value.expires; id = $prop.Value.id } }
        }
    }
    if (-not $cfg.NtfyTopic) { return ,@() }
    $server = if ($cfg.NtfyServer) { $cfg.NtfyServer.TrimEnd('/') } else { 'https://ntfy.sh' }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

    $cancel = {
        param($slot)
        $old = $state[$slot]
        if ($old -and $old.id -and $old.expires -gt $now) {
            try { Invoke-RestMethod -Method Delete -Uri "$server/$($cfg.NtfyTopic)/$($old.id)" | Out-Null; Write-Log "ntfy geloescht: $slot" }
            catch { Write-Log "ntfy-Loeschen fehlgeschlagen ($slot): $($_.Exception.Message)" }
        }
        $state.Remove($slot)
    }

    $seen = @{}
    foreach ($c in $chars) {
        foreach ($cd in $c.cds) {
            $slot = '{0}|{1}' -f $c.id, $cd.key
            $seen[$slot] = $true
            $old = $state[$slot]
            if ($old -and [math]::Abs($old.expires - $cd.expires) -le $Tolerance) { continue }   # schon erledigt
            if ($old) { & $cancel $slot }                                                       # neue Zeit -> alte Nachricht weg
            $left = $cd.expires - $now
            if ($left -gt $MaxDelay) { continue }            # spaeter planen
            if ($left -lt -$Grace) { $state[$slot] = @{ expires = $cd.expires; id = $null }; continue }
            $msg = [ordered]@{
                topic    = $cfg.NtfyTopic
                title    = '{0}: {1} ist bereit' -f $c.name, $cd.name
                message  = 'Cooldown ist abgelaufen.'
                tags     = @('hourglass_done')
                priority = 4
            }
            if ($cfg.AppUrl) { $msg.click = $cfg.AppUrl }
            if ($left -gt 15) { $msg.delay = [string]$cd.expires }
            $json = ConvertTo-Json -InputObject $msg -Compress
            $res = Invoke-RestMethod -Method Post -Uri $server -ContentType 'application/json; charset=utf-8' `
                -Body ([Text.Encoding]::UTF8.GetBytes($json))
            $state[$slot] = @{ expires = $cd.expires; id = $res.id }
            Write-Log ("ntfy {0}: {1}" -f $(if ($msg.delay) { 'geplant fuer ' + [DateTimeOffset]::FromUnixTimeSeconds($cd.expires).LocalDateTime.ToString('ddd HH:mm') } else { 'sofort' }), $msg.title)
        }
    }
    # Ausgeblendete oder verschwundene CDs: noch ausstehende Nachricht loeschen
    foreach ($slot in @($state.Keys)) { if (-not $seen.ContainsKey($slot)) { & $cancel $slot } }

    $out = [ordered]@{}
    foreach ($slot in ($state.Keys | Sort-Object)) { $out[$slot] = [ordered]@{ expires = $state[$slot].expires; id = $state[$slot].id } }
    Set-Content -Path $schedPath -Value (ConvertTo-Json -InputObject $out -Compress) -Encoding UTF8

    # Fuer die GitHub-Action: mit den aktuellen expires-Werten, damit sie exakt passen
    $keys = foreach ($c in $chars) { foreach ($cd in $c.cds) {
        $slot = '{0}|{1}' -f $c.id, $cd.key
        if ($state.ContainsKey($slot)) { '{0}|{1}' -f $slot, $cd.expires } } }
    return ,@($keys)
}

function Write-Log([string]$msg) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $msg
    Write-Host $line
    if (Test-Path $configDir) {
        Add-Content -Path $logPath -Value $line -Encoding UTF8
        # Log klein halten
        $lines = Get-Content $logPath -Encoding UTF8
        if ($lines.Count -gt 500) { $lines | Select-Object -Last 300 | Set-Content $logPath -Encoding UTF8 }
    }
}

function Get-Config {
    if (-not (Test-Path $ConfigPath)) {
        throw "Keine Konfiguration gefunden ($ConfigPath). Bitte zuerst Install.ps1 ausfuehren."
    }
    Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Get-GitHubToken($cfg) {
    if ($cfg.GhUser) {
        $t = & gh auth token --user $cfg.GhUser 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $t) { throw "gh auth token fuer '$($cfg.GhUser)' fehlgeschlagen." }
        return $t.Trim()
    }
    if ($cfg.TokenEncrypted) {
        $sec  = ConvertTo-SecureString $cfg.TokenEncrypted
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    throw 'Kein GitHub-Zugang konfiguriert (GhUser oder TokenEncrypted).'
}

function Get-CooldownData([string]$savedVarsPath) {
    $text = [IO.File]::ReadAllText($savedVarsPath, [Text.Encoding]::UTF8)
    $vars = ConvertFrom-LuaSavedVariables $text
    $db = $vars['ProfessionCooldownTrackerForeverDB']
    if (-not $db) { throw 'ProfessionCooldownTrackerForeverDB nicht in der Datei gefunden.' }

    # Im Addon ausgeblendete CDs: settings.hidden["<realm>|<guid>|<cdkey>"] = true
    $hidden = @{}
    if ($db['settings'] -and $db['settings']['hidden']) {
        foreach ($k in $db['settings']['hidden'].Keys) { if ($db['settings']['hidden'][$k]) { $hidden[[string]$k] = $true } }
    }

    $chars = New-Object System.Collections.ArrayList
    $realms = $db['realms']
    if ($realms) {
        foreach ($realmName in ($realms.Keys | Sort-Object)) {
            $realm = $realms[$realmName]
            foreach ($guid in ($realm.Keys | Sort-Object)) {
                $c = $realm[$guid]
                $cds = New-Object System.Collections.ArrayList
                if ($c['cds']) {
                    foreach ($key in ($c['cds'].Keys | Sort-Object)) {
                        if ($hidden.ContainsKey("$realmName|$guid|$key")) { continue }
                        $cd = $c['cds'][$key]
                        [void]$cds.Add([ordered]@{
                            key      = [string]$key
                            name     = if ($cd['name']) { [string]$cd['name'] } else { [string]$key }
                            expires  = [long][math]::Floor([double]$cd['expires'])
                            duration = [long][math]::Floor([double]$cd['duration'])
                            icon     = if ($cd['icon']) { [long]$cd['icon'] } else { $null }
                        })
                    }
                }
                [void]$chars.Add([ordered]@{
                    id    = [string]$guid
                    name  = [string]$c['name']
                    class = [string]$c['class']
                    realm = [string]$realmName
                    cds   = @($cds)
                })
            }
        }
    }
    return @($chars)
}

# ---------------------------------------------------------------------------

try {
    $cfg = Get-Config
    if (-not (Test-Path $cfg.SavedVariablesPath)) { throw "SavedVariables nicht gefunden: $($cfg.SavedVariablesPath)" }

    $chars = Get-CooldownData $cfg.SavedVariablesPath
    $charsJson = ConvertTo-Json -InputObject $chars -Depth 10 -Compress

    if ($DryRun) {
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        foreach ($c in $chars) {
            foreach ($cd in $c.cds) {
                $left = $cd.expires - $now
                $when = [DateTimeOffset]::FromUnixTimeSeconds($cd.expires).LocalDateTime
                $state = if ($left -le 0) { 'BEREIT' } else { '{0}h {1:00}m' -f [math]::Floor($left / 3600), [math]::Floor(($left % 3600) / 60) }
                '{0,-14} {1,-12} {2,-10} {3:ddd dd.MM. HH:mm}' -f $c.name, $cd.name, $state, $when
            }
        }
        ''
        $charsJson
        return
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $scheduled = @()
    try { $scheduled = Sync-NtfySchedule $cfg $chars }
    catch { Write-Log "ntfy-FEHLER: $($_.Exception.Message)" }

    # Die GitHub-Action ueberspringt alles, was der PC schon bei ntfy eingeplant hat
    $stateJson = $charsJson + '|' + (ConvertTo-Json -InputObject @($scheduled) -Compress)
    $previous = if (Test-Path $lastPath) { Get-Content $lastPath -Raw -Encoding UTF8 } else { '' }
    if (-not $Force -and $previous -eq $stateJson) { return }   # nichts Neues

    $payload = [ordered]@{
        version   = 1
        updated   = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        chars     = $chars
        scheduled = @($scheduled)
    }
    $content = ConvertTo-Json -InputObject $payload -Depth 10
    $body = ConvertTo-Json -Depth 5 -Compress -InputObject @{
        files = @{ 'cooldowns.json' = @{ content = $content } }
    }

    $token = Get-GitHubToken $cfg
    $headers = @{
        Authorization          = "Bearer $token"
        Accept                 = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
        'User-Agent'           = 'wow-cd-tracker'
    }
    Invoke-RestMethod -Method Patch -Uri "https://api.github.com/gists/$($cfg.GistId)" -Headers $headers `
        -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) | Out-Null

    Set-Content -Path $lastPath -Value $stateJson -Encoding UTF8 -NoNewline
    $summary = ($chars | ForEach-Object { '{0}: {1}' -f $_.name, (@($_.cds | ForEach-Object { $_.name }) -join ', ') }) -join ' | '
    Write-Log "Hochgeladen. $summary"
}
catch {
    Write-Log "FEHLER: $($_.Exception.Message)"
    exit 1
}
