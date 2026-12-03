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
    [string]$ConfigPath = (Join-Path $env:APPDATA 'WowCdTracker\config.json')
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'LuaTable.ps1')

$configDir = Split-Path -Parent $ConfigPath
$logPath   = Join-Path $configDir 'sync.log'
$lastPath  = Join-Path $configDir 'last-upload.json'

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

    $previous = if (Test-Path $lastPath) { Get-Content $lastPath -Raw -Encoding UTF8 } else { '' }
    if (-not $Force -and $previous -eq $charsJson) { return }   # nichts Neues

    $payload = [ordered]@{
        version = 1
        updated = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        chars   = $chars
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
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-RestMethod -Method Patch -Uri "https://api.github.com/gists/$($cfg.GistId)" -Headers $headers `
        -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) | Out-Null

    Set-Content -Path $lastPath -Value $charsJson -Encoding UTF8 -NoNewline
    $summary = ($chars | ForEach-Object { '{0}: {1}' -f $_.name, (@($_.cds | ForEach-Object { $_.name }) -join ', ') }) -join ' | '
    Write-Log "Hochgeladen. $summary"
}
catch {
    Write-Log "FEHLER: $($_.Exception.Message)"
    exit 1
}
