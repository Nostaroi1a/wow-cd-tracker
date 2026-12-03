"""Prueft die Cooldowns im Gist und schickt fuer jeden fertigen CD genau eine
ntfy-Benachrichtigung. Bereits gemeldete CDs stehen in state/notified.json.

Umgebung:
  GIST_ID      (Pflicht)  ID des Gists mit cooldowns.json
  NTFY_TOPIC   (Pflicht)  geheimes ntfy-Topic
  NTFY_SERVER  (optional) Standard: https://ntfy.sh
  NTFY_TOKEN   (optional) Access-Token, falls das Topic geschuetzt ist
  APP_URL      (optional) Link, der beim Antippen der Nachricht geoeffnet wird
  GITHUB_REPOSITORY_OWNER (von Actions gesetzt) Gist-Besitzer fuer die Raw-URL
"""

import json
import os
import sys
import time
import urllib.request
from pathlib import Path

STATE = Path(__file__).resolve().parent.parent / "state" / "notified.json"
GRACE = 30 * 24 * 3600  # sehr alte, nie gemeldete CDs (z.B. beim ersten Start) nicht mehr melden


def http(url, data=None, headers=None, method=None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read()


def load_cooldowns(gist_id):
    # Raw-URL zuerst: kein API-Rate-Limit (der Actions-Token darf Gists nicht lesen -> 403)
    owner = os.environ.get("GITHUB_REPOSITORY_OWNER", "").strip()
    if owner:
        try:
            raw = f"https://gist.githubusercontent.com/{owner}/{gist_id}/raw/cooldowns.json?t={int(time.time())}"
            return json.loads(http(raw, headers={"User-Agent": "wow-cd-tracker"}))
        except Exception as e:  # noqa: BLE001
            print("Raw-URL fehlgeschlagen, nehme API:", e)
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "wow-cd-tracker"}
    gist = json.loads(http(f"https://api.github.com/gists/{gist_id}", headers=headers))
    f = gist["files"]["cooldowns.json"]
    content = f["content"] if not f.get("truncated") else http(f["raw_url"]).decode("utf-8")
    return json.loads(content)


def send(server, topic, token, title, message, click):
    body = {"topic": topic, "title": title, "message": message, "tags": ["hourglass_done"], "priority": 4}
    if click:
        body["click"] = click
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    http(server.rstrip("/"), data=json.dumps(body).encode("utf-8"), headers=headers, method="POST")


def main():
    gist_id = os.environ.get("GIST_ID", "").strip()
    topic = os.environ.get("NTFY_TOPIC", "").strip()
    if not gist_id or not topic:
        sys.exit("GIST_ID und NTFY_TOPIC muessen gesetzt sein.")
    server = os.environ.get("NTFY_SERVER", "").strip() or "https://ntfy.sh"
    token = os.environ.get("NTFY_TOKEN", "").strip()
    click = os.environ.get("APP_URL", "").strip()

    data = load_cooldowns(gist_id)
    state = json.loads(STATE.read_text("utf-8")) if STATE.exists() else {"notified": []}
    notified = set(state.get("notified", []))
    now = int(time.time())

    current = set()
    sent = 0
    by_pc = set(data.get("scheduled", []))  # vom PC schon bei ntfy eingeplant
    notified |= by_pc
    for char in data.get("chars", []):
        for cd in char.get("cds", []):
            key = f'{char["id"]}|{cd["key"]}|{cd["expires"]}'
            current.add(key)
            if key in notified or cd["expires"] > now:
                continue
            if now - cd["expires"] < GRACE:
                title = f'{char["name"]}: {cd["name"]} ist bereit'
                late = (now - cd["expires"]) // 60
                msg = "Cooldown ist abgelaufen." + (f" (seit {late} min)" if late >= 5 else "")
                send(server, topic, token, title, msg, click)
                print("gesendet:", title)
                sent += 1
            notified.add(key)

    # Nur Eintraege behalten, die es im Gist noch gibt -> Datei bleibt klein
    new_state = {"notified": sorted(notified & current)}
    if new_state != state:
        STATE.parent.mkdir(parents=True, exist_ok=True)
        STATE.write_text(json.dumps(new_state, indent=2) + "\n", "utf-8")
    print(f"{sent} Benachrichtigung(en) gesendet, Stand vom PC: "
          f'{time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime(data.get("updated", 0)))}')


if __name__ == "__main__":
    main()
