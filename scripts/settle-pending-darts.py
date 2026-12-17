#!/usr/bin/env python3
"""Hourly unattended darts settlement and email-reply result handling."""
import email
import imaplib
import json
import os
import re
import smtplib
import sys
import urllib.parse
import urllib.request
from email.header import decode_header, make_header
from email.message import EmailMessage
from email.utils import parseaddr
from datetime import date, timedelta

BASE = os.environ["SUPABASE_URL"].rstrip("/")
KEY = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
FEED = "https://live2sport.com/api/v1/matches"
MAIL_ADDRESS = os.environ.get("ICLOUD_EMAIL_ADDRESS", "").strip()
MAIL_PASSWORD = os.environ.get("ICLOUD_APP_PASSWORD", "").strip()
SMTP_HOST = "smtp.mail.me.com"
IMAP_HOST = "imap.mail.me.com"


def request(url, method="GET", payload=None):
    body = None if payload is None else json.dumps(payload).encode()
    headers = {"Accept": "application/json"}
    # Never send the Supabase service-role key to the public sports feed.
    if url.startswith(BASE + "/"):
        headers["apikey"] = KEY
        headers["Authorization"] = "Bearer " + KEY
    if body is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=35) as res:
        raw = res.read()
        return json.loads(raw) if raw else {}


def send_email(subject, body):
    if not MAIL_ADDRESS or not MAIL_PASSWORD:
        raise RuntimeError("iCloud email secrets are not configured.")
    msg = EmailMessage()
    msg["From"] = MAIL_ADDRESS
    msg["To"] = MAIL_ADDRESS
    msg["Subject"] = subject
    msg["Reply-To"] = MAIL_ADDRESS
    msg.set_content(body)
    with smtplib.SMTP(SMTP_HOST, 587, timeout=30) as smtp:
        smtp.ehlo()
        smtp.starttls()
        smtp.ehlo()
        smtp.login(MAIL_ADDRESS, MAIL_PASSWORD)
        smtp.send_message(msg)


def send_result_email(code, event, selections):
    if len(selections) < 2:
        raise RuntimeError("Match does not have two player selections.")
    first, second = selections[0], selections[1]
    subject = f"[Perez Darts Result: {code}] {event}"
    body = (
        "Perez Darts needs you to confirm this match result.\n\n"
        f"Did {first} beat {second}?\n\n"
        "Reply to this email with just one word:\n"
        "WIN  = Yes, the first player beat the second player.\n"
        "LOSE = No, the second player beat the first player.\n\n"
        f"Match: {event}\n"
        f"Result code: {code}\n\n"
        "Only reply to this email once the match result is known. "
        "This settles virtual bets only."
    )
    send_email(subject, body)


def decoded_subject(message):
    value = message.get("Subject", "")
    try:
        return str(make_header(decode_header(value)))
    except Exception:
        return value


def plain_body(message):
    parts = message.walk() if message.is_multipart() else [message]
    for part in parts:
        if part.get_content_type() != "text/plain" or part.get_content_disposition() == "attachment":
            continue
        raw = part.get_payload(decode=True)
        if raw is None:
            continue
        charset = part.get_content_charset() or "utf-8"
        try:
            return raw.decode(charset, errors="replace")
        except LookupError:
            return raw.decode("utf-8", errors="replace")
    return ""


def first_reply_word(body):
    for line in body.splitlines():
        line = line.strip()
        if not line or line.startswith(">") or line.lower().startswith(("on ", "from:", "sent:", "to:", "subject:")):
            continue
        match = re.match(r"^(WIN|LOSE)\b", line, re.IGNORECASE)
        if match:
            return match.group(1).upper()
        # The first actual line is the reply; don't accidentally read quoted instructions.
        return None
    return None


def process_email_replies():
    if not MAIL_ADDRESS or not MAIL_PASSWORD:
        print("Email reply checking skipped: iCloud email secrets are not configured.")
        return
    mailbox = imaplib.IMAP4_SSL(IMAP_HOST, 993)
    try:
        mailbox.login(MAIL_ADDRESS, MAIL_PASSWORD)
        mailbox.select("INBOX")
        status, data = mailbox.search(None, "UNSEEN")
        if status != "OK":
            raise RuntimeError("Could not search the iCloud inbox.")
        for message_id in data[0].split():
            status, fetched = mailbox.fetch(message_id, "(RFC822)")
            if status != "OK" or not fetched or not isinstance(fetched[0], tuple):
                continue
            message = email.message_from_bytes(fetched[0][1])
            subject = decoded_subject(message)
            match = re.search(r"\[Perez Darts Result:\s*([A-F0-9]{8})\]", subject, re.IGNORECASE)
            if not match:
                continue
            code = match.group(1).upper()
            sender = parseaddr(message.get("From", ""))[1].strip().lower()
            if sender != MAIL_ADDRESS.lower():
                print(f"Ignored result reply {code}: sender is not the configured admin email.")
                mailbox.store(message_id, "+FLAGS", "\\Seen")
                continue
            result_word = first_reply_word(plain_body(message))
            if result_word not in ("WIN", "LOSE"):
                print(f"Ignored reply for {code}: reply must start with WIN or LOSE.")
                mailbox.store(message_id, "+FLAGS", "\\Seen")
                continue

            query = urllib.parse.urlencode({
                "code": "eq." + code,
                "status": "eq.Pending",
                "select": "event,selections"
            })
            rows = request(BASE + "/rest/v1/admin_sms_result_requests?" + query)
            if not rows:
                print(f"Reply {code} ignored: request is missing, expired or already settled.")
                mailbox.store(message_id, "+FLAGS", "\\Seen")
                continue
            selections = rows[0].get("selections") or []
            if len(selections) < 2:
                print(f"Reply {code} ignored: match has fewer than two selections.")
                mailbox.store(message_id, "+FLAGS", "\\Seen")
                continue
            # WIN means selections[0] beat selections[1]; LOSE means selections[1] won.
            result_code = "WIN:" + selections[0] if result_word == "WIN" else "LOSE:" + selections[1]
            try:
                result = request(BASE + "/rest/v1/rpc/settle_pending_match_from_sms",
                                 "POST", {"p_code": code, "p_result_code": result_code})
                print(f"Email reply {result_word} applied to {rows[0]['event']}: "
                      f"{result.get('bets_settled', 0)} virtual bets settled.")
            except Exception as exc:
                print(f"Could not apply email reply {code}: {exc}")
                try:
                    send_email(f"[Perez Darts] Could not apply result {code}",
                               f"The reply could not be applied: {exc}\n\n"
                               "The request may already be settled or the result may be invalid.")
                except Exception as mail_exc:
                    print("Could not send reply error email:", mail_exc)
            mailbox.store(message_id, "+FLAGS", "\\Seen")
    finally:
        try:
            mailbox.logout()
        except Exception:
            pass


def score_pair(value):
    if isinstance(value, list) and len(value) >= 2:
        a, b = value[0], value[1]
    elif isinstance(value, dict):
        a = value.get("home", value.get("home_score", value.get("player1", value.get("p1", value.get("0")))))
        b = value.get("away", value.get("away_score", value.get("player2", value.get("p2", value.get("1")))))
    elif isinstance(value, str):
        m = re.search(r"(\d+)\s*[-–:]\s*(\d+)", value)
        if not m:
            return None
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


def notify_admin_pending_matches():
    if not MAIL_ADDRESS or not MAIL_PASSWORD:
        print("Email alerts skipped: add ICLOUD_EMAIL_ADDRESS and ICLOUD_APP_PASSWORD secrets.")
        return
    requests = request(BASE + "/rest/v1/rpc/claim_pending_sms_result_requests",
                       "POST", {})
    for item in requests if isinstance(requests, list) else []:
        code = item["request_code"]
        event = item["match_event"]
        selections = item.get("player_selections") or []
        try:
            send_result_email(code, event, selections)
            request(BASE + "/rest/v1/rpc/mark_sms_result_request_notified",
                    "POST", {"p_code": code})
            print(f"Email result request sent for {event}.")
        except Exception as exc:
            print(f"Could not send email result request for {event}: {exc}")


def main():
    # Process replies first so manual results are applied before the next alert sweep.
    try:
        process_email_replies()
    except Exception as exc:
        print("Email reply sweep failed:", exc, file=sys.stderr)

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
            if isinstance(raw, list):
                matches.extend(raw)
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
        winner = (match.get("home_team") or match.get("homeTeam")) if pair[0] > pair[1] else (match.get("away_team") or match.get("awayTeam"))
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
        print("Email notification sweep failed:", exc, file=sys.stderr)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print("Worker failed:", exc, file=sys.stderr)
        sys.exit(1)
