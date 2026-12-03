# WoW Cooldown Tracker fürs Handy

Zeigt die Berufs-Cooldowns aus dem Addon **Profession Cooldown Tracker Forever** auf dem Handy an
und schickt eine Push-Benachrichtigung, sobald ein Cooldown bereit ist.

```
WoW (Logout / /reload) ─► SavedVariables\ProfessionCooldownTrackerForever.lua
        │
PC: Aufgabe "WoW Cooldown Sync" (alle 5 min, unsichtbar) ─► geheimer GitHub Gist (cooldowns.json)
        │                                                          │
        │                                     GitHub Action alle 10 min ─► ntfy ─► Push aufs Handy
        ▼
Handy-App (GitHub Pages, /docs) liest den Gist und zeigt Live-Countdowns
```

## Einrichtung

Voraussetzung: [GitHub CLI](https://cli.github.com) ist installiert und angemeldet (`gh auth status`).

1. **ntfy-App** installieren (Android: Play Store/F-Droid, iOS: App Store).
2. In PowerShell:
   ```powershell
   cd C:\TEMP\wow-cd-tracker
   powershell -ExecutionPolicy Bypass -File .\Deploy.ps1 -GhUser <dein-github-account>
   ```
   Das Script installiert den PC-Sync, legt den Gist und das Repo an, aktiviert GitHub Pages
   und gibt am Ende **ntfy-Topic** und **Handy-Link** aus.
3. In der ntfy-App **+** tippen und das ausgegebene Topic abonnieren.
4. Den Handy-Link einmal öffnen (merkt sich die Gist-ID), dann **Zum Startbildschirm hinzufügen**.
   GitHub Pages braucht nach dem ersten Einrichten ein bis zwei Minuten.

Nur den PC-Teil (z.B. auf einem zweiten PC): `pc\Install.ps1 -GhUser <account> -GistId <id>`.

## Gut zu wissen

- WoW schreibt die Datei nur beim **Ausloggen oder `/reload`**. Nach dem Craften also einmal ausloggen.
- Die Benachrichtigung kommt 0 bis ca. 20 min nach Ablauf, weil GitHub Actions geplante Jobs oft verzögert ausführt.
- Jeder fertige Cooldown wird genau einmal gemeldet (Status in `state/notified.json`).
- Das ntfy-Topic ist dein „Passwort“: Wer es kennt, kann deine Nachrichten mitlesen. Es liegt nur als Repo-Secret vor.
- Der Gist ist geheim (nicht gelistet). Er enthält nur Charnamen, Klassen und Zeitstempel.
- Log des PC-Syncs: `%APPDATA%\WowCdTracker\sync.log`. Test ohne Upload:
  `powershell -File %APPDATA%\WowCdTracker\bin\Sync-Cooldowns.ps1 -DryRun`
- Entfernen: `pc\Uninstall.ps1`, danach Repo und Gist auf GitHub löschen.
