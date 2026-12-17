/**
 * Perez Darts Gmail result helper.
 * Run setup() once after setting Script Properties.
 * A time trigger checks pending result requests and Gmail replies every 5 minutes.
 */
const LABEL_NAME = "PerezDartsProcessed";
const SUBJECT_PREFIX = "[Perez Darts Result:";

function setup() {
  const props = PropertiesService.getScriptProperties();
  ["SUPABASE_URL", "SUPABASE_SERVICE_ROLE_KEY", "ADMIN_EMAIL"].forEach(k => {
    if (!props.getProperty(k)) throw new Error("Missing Script Property: " + k);
  });
  ScriptApp.getProjectTriggers()
    .filter(t => t.getHandlerFunction() === "runPerezDarts")
    .forEach(t => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger("runPerezDarts").timeBased().everyMinutes(5).create();
  runPerezDarts();
}

function runPerezDarts() {
  processReplies_();
  sendPendingRequests_();
}

function config_() {
  const p = PropertiesService.getScriptProperties();
  return {
    url: p.getProperty("SUPABASE_URL").replace(/\\/$/, ""),
    key: p.getProperty("SUPABASE_SERVICE_ROLE_KEY"),
    email: p.getProperty("ADMIN_EMAIL").trim().toLowerCase()
  };
}

function supabase_(path, method, body) {
  const c = config_();
  const options = {
    method: method || "get",
    contentType: "application/json",
    headers: { apikey: c.key, Authorization: "Bearer " + c.key },
    muteHttpExceptions: true
  };
  if (body !== undefined) options.payload = JSON.stringify(body);
  const response = UrlFetchApp.fetch(c.url + path, options);
  const status = response.getResponseCode();
  const text = response.getContentText();
  if (status < 200 || status >= 300) throw new Error("Supabase " + status + ": " + text);
  return text ? JSON.parse(text) : null;
}

function sendPendingRequests_() {
  const requests = supabase_("/rest/v1/rpc/claim_pending_sms_result_requests", "post", {});
  (Array.isArray(requests) ? requests : []).forEach(r => {
    const parts = String(r.match_event || "").split(/\\s+vs\\s+/i);
    if (parts.length !== 2) {
      console.error("Cannot parse match name: " + r.match_event);
      return;
    }
    const first = parts[0].replace(/^.*[·:]\\s*/, "").trim();
    const second = parts[1].trim();
    const subject = SUBJECT_PREFIX + " " + r.request_code + "] " + r.match_event;
    const body =
      "Perez Darts needs you to confirm this match result.\n\n" +
      "Did " + first + " beat " + second + "?\n\n" +
      "Reply to this email with just one word:\n" +
      "WIN = Yes, the first player beat the second player.\n" +
      "LOSE = No, the second player beat the first player.\n\n" +
      "Match: " + r.match_event + "\n" +
      "This settles virtual bets only.";
    GmailApp.sendEmail(config_().email, subject, body, { name: "Perez Darts" });
    supabase_("/rest/v1/rpc/mark_sms_result_request_notified", "post", { p_code: r.request_code });
  });
}

function processReplies_() {
  const c = config_();
  let label = GmailApp.getUserLabelByName(LABEL_NAME);
  if (!label) label = GmailApp.createLabel(LABEL_NAME);
  const threads = GmailApp.search('in:anywhere subject:"Perez Darts Result:" newer_than:8d -label:' + LABEL_NAME);
  threads.forEach(thread => {
    const messages = thread.getMessages();
    if (messages.length < 2) return;
    const subject = thread.getFirstMessageSubject();
    const match = subject.match(/\\[Perez Darts Result:\\s*([A-F0-9]{8})\\]/i);
    if (!match) return;
    const code = match[1].toUpperCase();
    // Only accept a reply sent by the configured admin account, not the original notification.
    for (let i = messages.length - 1; i >= 1; i--) {
      const msg = messages[i];
      const from = (msg.getFrom().match(/<([^>]+)>/) || [null, msg.getFrom()])[1].trim().toLowerCase();
      if (from !== c.email) continue;
      const firstLine = msg.getPlainBody().split(/\\r?\\n/)
        .map(s => s.trim()).find(s => s && !s.startsWith(">"));
      const result = firstLine && firstLine.match(/^(WIN|LOSE)\\b/i);
      if (!result) continue;
      const applied = supabase_("/rest/v1/rpc/settle_pending_match_from_email", "post", {
        p_code: code, p_result: result[1].toUpperCase()
      });
      console.log("Settled " + applied.event + " with " + result[1].toUpperCase());
      thread.addLabel(label);
      break;
    }
  });
}
