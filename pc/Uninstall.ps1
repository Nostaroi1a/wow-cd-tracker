# Entfernt die geplante Aufgabe und die lokalen Dateien (der Gist bleibt bestehen).
$ErrorActionPreference = 'Stop'
Unregister-ScheduledTask -TaskName 'WoW Cooldown Sync' -Confirm:$false -ErrorAction SilentlyContinue
$appDir = Join-Path $env:USERPROFILE 'WowCdTracker'
if (Test-Path $appDir) { Remove-Item -Recurse -Force $appDir }
Write-Host 'WoW Cooldown Sync entfernt. Den Gist kannst du auf gist.github.com loeschen.'
