<#
.SYNOPSIS
  Richtet den WoW-Cooldown-Sync auf diesem PC ein:
   1. findet die SavedVariables-Datei des Addons
   2. legt (falls noetig) einen geheimen GitHub Gist an
   3. kopiert die Scripts nach %USERPROFILE%\WowCdTracker
   4. registriert eine Aufgabe in der Aufgabenplanung (alle 5 Minuten, unsichtbar)

  Erneut ausfuehren ist ungefaehrlich (aktualisiert Scripts und Aufgabe).

.PARAMETER GhUser
  GitHub-Account aus der gh CLI, der fuer den Gist verwendet wird.
  Leer lassen, um stattdessen einen Personal Access Token (Scope "gist") einzugeben.
.PARAMETER GistId
  Bestehenden Gist verwenden statt einen neuen anzulegen.
#>
[CmdletBinding()]
param(
    [string]$GhUser,
    [string]$GistId,
    [string]$SavedVariablesPath,
    [string]$NtfyTopic,   # geheimes ntfy-Topic: PC plant die Benachrichtigungen direkt bei ntfy ein
    [string]$AppUrl,
    [int]$IntervalMinutes = 5
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$src       = Split-Path -Parent $MyInvocation.MyCommand.Path
$appDir    = Join-Path $env:USERPROFILE 'WowCdTracker'
$binDir    = Join-Path $appDir 'bin'
$cfgPath   = Join-Path $appDir 'config.json'
$taskName  = 'WoW Cooldown Sync'

$old = if (Test-Path $cfgPath) { Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }

# --- 1. SavedVariables finden -----------------------------------------------
if (-not $SavedVariablesPath) {
    if ($old -and $old.SavedVariablesPath -and (Test-Path $old.SavedVariablesPath)) {
        $SavedVariablesPath = $old.SavedVariablesPath
    } else {
        $roots = @("${env:ProgramFiles(x86)}\World of Warcraft", "$env:ProgramFiles\World of Warcraft", 'C:\World of Warcraft', 'D:\World of Warcraft')
        $found = foreach ($r in $roots) {
            if (Test-Path $r) { Get-ChildItem -Path $r -Recurse -Filter 'ProfessionCooldownTrackerForever.lua' -ErrorAction SilentlyContinue | Where-Object { $_.DirectoryName -like '*\WTF\Account\*\SavedVariables' } }
        }
        $found = @($found)
        if ($found.Count -eq 0) { $SavedVariablesPath = Read-Host 'Pfad zu ProfessionCooldownTrackerForever.lua' }
        elseif ($found.Count -eq 1) { $SavedVariablesPath = $found[0].FullName }
        else {
            for ($k = 0; $k -lt $found.Count; $k++) { Write-Host "  [$k] $($found[$k].FullName)" }
            $SavedVariablesPath = $found[[int](Read-Host 'Welche Datei? Nummer')].FullName
        }
    }
}
if (-not (Test-Path $SavedVariablesPath)) { throw "Datei nicht gefunden: $SavedVariablesPath" }
Write-Host "SavedVariables: $SavedVariablesPath" -ForegroundColor Cyan

# --- 2. GitHub-Zugang -------------------------------------------------------
$cfg = [ordered]@{
    SavedVariablesPath = $SavedVariablesPath
    GistId             = $null
    GhUser             = $null
    TokenEncrypted     = $null
    NtfyTopic          = if ($NtfyTopic) { $NtfyTopic } elseif ($old) { $old.NtfyTopic } else { $null }
    NtfyServer         = if ($old -and $old.NtfyServer) { $old.NtfyServer } else { 'https://ntfy.sh' }
    AppUrl             = if ($AppUrl) { $AppUrl } elseif ($old) { $old.AppUrl } else { $null }
}
if (-not $GhUser -and $old -and $old.GhUser) { $GhUser = $old.GhUser }
if (-not $GhUser -and -not ($old -and $old.TokenEncrypted) -and (Get-Command gh -ErrorAction SilentlyContinue)) {
    $GhUser = Read-Host 'GitHub-Account aus der gh CLI verwenden? Account-Name eingeben (leer = Token eingeben)'
}
if ($GhUser) {
    $cfg.GhUser = $GhUser
    $token = (& gh auth token --user $GhUser).Trim()
    if (-not $token) { throw "gh liefert keinen Token fuer '$GhUser'." }
} elseif ($old -and $old.TokenEncrypted) {
    $cfg.TokenEncrypted = $old.TokenEncrypted
    $sec = ConvertTo-SecureString $old.TokenEncrypted
    $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
} else {
    Write-Host 'GitHub Personal Access Token mit Scope "gist" (classic) bzw. Gists: Read/Write (fine-grained):'
    $sec = Read-Host -AsSecureString 'Token'
    $cfg.TokenEncrypted = ConvertFrom-SecureString $sec    # per Windows-DPAPI verschluesselt, nur dieser User kann es lesen
    $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
}
$headers = @{
    Authorization          = "Bearer $token"
    Accept                 = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
    'User-Agent'           = 'wow-cd-tracker'
}

# --- 3. Gist ----------------------------------------------------------------
if (-not $GistId -and $old -and $old.GistId) { $GistId = $old.GistId }
if ($GistId) {
    Invoke-RestMethod -Uri "https://api.github.com/gists/$GistId" -Headers $headers | Out-Null
} else {
    $body = ConvertTo-Json -Depth 5 -Compress -InputObject @{
        description = 'WoW profession cooldowns (wow-cd-tracker)'
        public      = $false
        files       = @{ 'cooldowns.json' = @{ content = '{"version":1,"updated":0,"chars":[]}' } }
    }
    $gist = Invoke-RestMethod -Method Post -Uri 'https://api.github.com/gists' -Headers $headers `
        -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body))
    $GistId = $gist.id
    Write-Host "Geheimer Gist angelegt: $($gist.html_url)" -ForegroundColor Green
}
$cfg.GistId = $GistId

# --- 4. Dateien kopieren + Config schreiben ---------------------------------
New-Item -ItemType Directory -Force -Path $binDir | Out-Null
Copy-Item (Join-Path $src 'Sync-Cooldowns.ps1'), (Join-Path $src 'LuaTable.ps1') -Destination $binDir -Force
ConvertTo-Json -InputObject $cfg | Set-Content -Path $cfgPath -Encoding UTF8

# --- 5. Aufgabenplanung -----------------------------------------------------
$script = Join-Path $binDir 'Sync-Cooldowns.ps1'
# conhost --headless verhindert, dass alle 5 Minuten ein Fenster aufblitzt
$action  = New-ScheduledTaskAction -Execute 'conhost.exe' `
    -Argument "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
$repeat  = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
$logon   = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($repeat, $logon) -Settings $settings `
    -Principal $principal -Description 'Laedt WoW-Berufs-Cooldowns in einen GitHub Gist (wow-cd-tracker)' -Force | Out-Null
Write-Host "Aufgabe '$taskName' registriert (alle $IntervalMinutes min)." -ForegroundColor Green

# --- 6. Erster Upload -------------------------------------------------------
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Force
if ($LASTEXITCODE -ne 0) { throw 'Erster Upload fehlgeschlagen, siehe Log.' }

Write-Host ''
Write-Host '=== Fertig ===' -ForegroundColor Green
Write-Host "Gist-ID: $GistId"
Write-Host 'Diese ID brauchst du fuer das GitHub-Repo (Variable GIST_ID) und die Handy-App (#gist=...).'
Write-Host "Log: $(Join-Path $appDir 'sync.log')"
