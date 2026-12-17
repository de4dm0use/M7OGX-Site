#!/usr/bin/env python3
"""Hourly unattended darts result settlement. Uses GitHub Actions secrets only."""
import base64
import json
import os
import sys
import urllib.parse
import urllib.request
from datetime import date, timedelta

BASE = os.environ["SUPABASE_URL"].rstrip("/")
KEY = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
FEED = "https://live2sport.com/api/v1/matches"

def request(url, method="GET", payload=None):
    body = None if payload is None else json.dumps(payload).encode()
    headers = {"apikey": KEY, "Authorization": "Bearer " + KEY,
               "Accept": "application/json"}
    if body is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=35) as res:
        raw = res.read()
        return json.loads(raw) if raw else {}

def score_pair(value):
    if isinstance(value, list) and len(value) >= 2:
        a, b = value[0], value[1]
    elif isinstance(value, dict):
        a = value.get("home", value.get("home_score", value.get("player1", value.get("p1", value.get("0")))))
        b = value.get("away", value.get("away_score", value.get("player2", value.get("p2", value.get("1")))))
    elif isinstance(value, str):
        import re
        m = re.search(r"(\d+)\s*[-–:]\s*(\d+)", value)
        if not m: return None
        a, b = m.group(1), m.group(2)
    else:
        return None
    try:
        return int(a), int(b)
    except (TypeError, ValueError):
        return None

def event_name(m):
    home = m.get("home_team") or m.get("homeTeam") or "TBC"
    away = m.get("away_team") or m.get("awayTeam") or "TBC"
    return (m.get("league") or "Darts") + " · " + home + " vs " + away


def send_twilio_sms(message):
    sid = os.environ["TWILIO_ACCOUNT_SID"]
    token = os.environ["TWILIO_AUTH_TOKEN"]
    sender = os.environ["TWILIO_FROM_NUMBER"]
    recipient = os.environ["ADMIN_PHONE_NUMBER"]
    url = f"https://api.twilio.com/2010-04-01/Accounts/{sid}/Messages.json"
    body = urllib.parse.urlencode({
        "From": sender, "To": recipient, "Body": message
    }).encode()
    auth = base64.b64encode(f"{sid}:{token}".encode()).decode()
    req = urllib.request.Request(url, data=body, headers={
        "Authorization": "Basic " + auth,
        "Content-Type": "application/x-www-form-urlencoded",
        "Accept": "application/json",
    }, method="POST")
    with urllib.request.urlopen(req, timeout=25) as response:
        payload = json.loads(response.read() or b"{}")
        if response.status not in (200, 201) or not payload.get("sid"):
            raise RuntimeError("Twilio did not confirm the SMS.")
        return payload["sid"]

def notify_admin_pending_matches():
    required = ("TWILIO_ACCOUNT_SID", "TWILIO_AUTH_TOKEN",
                "TWILIO_FROM_NUMBER", "ADMIN_PHONE_NUMBER")
    if not all(os.environ.get(name) for name in required):
        print("SMS alerts skipped: Twilio GitHub Actions secrets are not configured.")
        return
    requests = request(BASE + "/rest/v1/rpc/claim_pending_sms_result_requests",
                       "POST", {})
    for item in requests if isinstance(requests, list) else []:
        code = item["request_code"]
        event = item["match_event"]
        selections = item.get("player_selections") or []
        names = ", ".join(selections)
        if len(selections) >= 2:
            instructions = f"Reply WIN {code} <winner name> or LOSE {code} <loser name>."
        else:
            instructions = f"Reply WIN {code} <winner name>."
        message = (f"Perez Darts result needed: {event}. Selections: {names}. "
                   f"{instructions} Reply HELP for format.")
        try:
            sid = send_twilio_sms(message)
            request(BASE + "/rest/v1/rpc/mark_sms_result_request_notified",
                    "POST", {"p_code": code})
            print(f"SMS result request sent for {event} (Twilio {sid}).")
        except Exception as exc:
            print(f"Could not send SMS result request for {event}: {exc}")

def main():
    query = urllib.parse.urlencode({"status": "eq.Pending", "select": "event"})
    rows = request(BASE + "/rest/v1/virtual_bets?" + query)
    events = {str(x.get("event") or "").strip() for x in rows if x.get("event")}
    if not events:
        print("No pending bets. Nothing to settle.")
        return

    today = date.today()
    dates = [today - timedelta(days=i) for i in range(15)]
    matches = []
    for day in dates:
        url = FEED + "?" + urllib.parse.urlencode(
            {"sport": "darts", "date": day.isoformat(), "limit": 250})
        try:
            payload = request(url)
            raw = payload.get("matches", payload.get("data", [])) if isinstance(payload, dict) else payload
            if isinstance(raw, list): matches.extend(raw)
        except Exception as exc:
            print("Feed unavailable for", day.isoformat(), ":", exc)

    pending_keys = {e.casefold() for e in events}
    by_event = {}
    for m in matches:
        if str(m.get("status", "")).lower() != "finished":
            continue
        event = event_name(m)
        if event.casefold() in pending_keys:
            score = m.get("score") or {}
            pair = score_pair(score.get("final") or score.get("live"))
            if pair and pair[0] != pair[1]:
                by_event[event.casefold()] = (event, m, pair)

    settled = 0
    for event_key, (event, match, pair) in by_event.items():
        winner = match.get("home_team") or match.get("homeTeam") if pair[0] > pair[1] else match.get("away_team") or match.get("awayTeam")
        if not winner:
            continue
        try:
            result = request(BASE + "/rest/v1/rpc/settle_pending_match_from_feed",
                             "POST", {"p_event": event, "p_winner": winner})
            count = int(result.get("bets_settled", 0))
            settled += count
            print(f"{event}: {winner} won; settled {count} bets.")
        except Exception as exc:
            print("Settlement failed for", event, ":", exc)
    print(f"Checked {len(events)} pending match names across {len(dates)} dates; settled {settled} bets.")
    try:
        notify_admin_pending_matches()
    except Exception as exc:
        print("SMS notification sweep failed:", exc, file=sys.stderr)

if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print("Worker failed:", exc, file=sys.stderr)
        sys.exit(1)
