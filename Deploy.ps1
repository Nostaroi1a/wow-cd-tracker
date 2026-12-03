<#
.SYNOPSIS
  Komplett-Setup ueber die gh CLI (kein git noetig):
   1. PC-Sync installieren (Install.ps1) -> Gist
   2. oeffentliches GitHub-Repo anlegen und Dateien hochladen
   3. Variablen/Secrets setzen (GIST_ID, APP_URL, NTFY_TOPIC)
   4. GitHub Pages fuer /docs aktivieren
  Am Ende werden ntfy-Topic und Handy-Link ausgegeben.

.EXAMPLE
  .\Deploy.ps1 -GhUser meinaccount
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GhUser,
    [string]$RepoName = 'wow-cd-tracker',
    [string]$NtfyTopic
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$env:GH_TOKEN = (& gh auth token --user $GhUser).Trim()
if (-not $env:GH_TOKEN) { throw "Kein gh-Token fuer $GhUser" }
$repo = "$GhUser/$RepoName"

function Invoke-Gh { & gh @args; if ($LASTEXITCODE -ne 0) { throw "gh $($args -join ' ') fehlgeschlagen" } }
# gh-Aufruf, dessen Fehler erwartet sein kann (404 usw.): gibt stdout zurueck, $LASTEXITCODE bleibt gesetzt
function Invoke-GhTry {
    $ErrorActionPreference = 'Continue'
    $out = & gh @args 2>$null
    $out
}

if (-not $NtfyTopic) {
    $old = Join-Path $env:USERPROFILE 'WowCdTracker\config.json'
    if (Test-Path $old) { $NtfyTopic = (Get-Content $old -Raw | ConvertFrom-Json).NtfyTopic }
}
if (-not $NtfyTopic) {
    $bytes = New-Object byte[] 12; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $NtfyTopic = 'wowcd-' + (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
}
$appUrl = "https://$($GhUser.ToLower()).github.io/$RepoName/"

# 1. PC-Sync + Gist
& (Join-Path $root 'pc\Install.ps1') -GhUser $GhUser -NtfyTopic $NtfyTopic -AppUrl $appUrl
$cfg = Get-Content (Join-Path $env:USERPROFILE 'WowCdTracker\config.json') -Raw | ConvertFrom-Json
$gistId = $cfg.GistId

# 2. Repo
Invoke-GhTry repo view $repo > $null
if ($LASTEXITCODE -ne 0) {
    Invoke-Gh repo create $repo --public --description 'WoW Berufs-Cooldowns aufs Handy' --add-readme
    Start-Sleep -Seconds 2
}
$files = @(
    'README.md', 'notify/notify.py', 'state/notified.json', '.github/workflows/notify.yml',
    'docs/index.html', 'docs/manifest.webmanifest', 'docs/sw.js', 'docs/icon-192.png', 'docs/icon-512.png',
    'pc/Install.ps1', 'pc/Sync-Cooldowns.ps1', 'pc/LuaTable.ps1', 'pc/Uninstall.ps1', 'Deploy.ps1'
)
foreach ($f in $files) {
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $root $f)))
    $sha = Invoke-GhTry api "repos/$repo/contents/$f" --jq .sha
    $ghArgs = @('api', '-X', 'PUT', "repos/$repo/contents/$f", '-f', "message=Upload $f", '-f', "content=$b64")
    if ($LASTEXITCODE -eq 0 -and $sha) { $ghArgs += @('-f', "sha=$sha") }
    Invoke-Gh @ghArgs > $null
    Write-Host "  hochgeladen: $f"
}

# 3. Pages
Invoke-GhTry api "repos/$repo/pages" > $null
if ($LASTEXITCODE -ne 0) {
    Invoke-Gh api -X POST "repos/$repo/pages" -f 'source[branch]=main' -f 'source[path]=/docs' > $null
}

# 4. Variablen + Secrets
Invoke-Gh variable set GIST_ID --repo $repo --body $gistId
Invoke-Gh variable set APP_URL --repo $repo --body $appUrl
Invoke-Gh secret set NTFY_TOPIC --repo $repo --body $NtfyTopic
Invoke-GhTry workflow enable notify.yml --repo $repo > $null

Write-Host ''
Write-Host '=== Alles eingerichtet ===' -ForegroundColor Green
Write-Host "ntfy-Topic (in der ntfy-App abonnieren): $NtfyTopic" -ForegroundColor Yellow
Write-Host "Handy-App (einmal so oeffnen, dann zum Startbildschirm): $appUrl#gist=$gistId" -ForegroundColor Yellow
Write-Host "Repo: https://github.com/$repo"
