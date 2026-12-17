// Sends pending virtual-match result requests through Resend with secure WIN/LOSE links.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-darts-trigger-secret",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
const escapeHtml = (value: string) =>
  value.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c] || c));

async function recordOperation(supabase: ReturnType<typeof createClient>, status: "success" | "failed", message: string, reference: string) {
  try {
    const { error } = await supabase.rpc("record_darts_operation", {
      p_event_type: "email",
      p_status: status,
      p_message: message.replace(/[\\r\\n\\t]/g, " ").slice(0, 500),
      p_reference: reference.slice(0, 200),
    });
    if (error) console.error("Could not write email diagnostics:", error.message);
  } catch (error) {
    console.error("Could not write email diagnostics:", error);
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  const triggerSecret = Deno.env.get("DARTS_EMAIL_TRIGGER_SECRET") || "";
  const suppliedSecret = req.headers.get("x-darts-trigger-secret") || "";
  if (!triggerSecret || suppliedSecret !== triggerSecret) return json({ error: "Unauthorized" }, 401);

  const resendKey = Deno.env.get("RESEND_API_KEY") || "";
  const from = Deno.env.get("RESULT_EMAIL_FROM") || "";
  const adminEmail = Deno.env.get("ADMIN_EMAIL") || "";
  const missing = [
    !supabaseUrl && "SUPABASE_URL",
    !serviceKey && "SUPABASE_SERVICE_ROLE_KEY",
    !resendKey && "RESEND_API_KEY",
    !from && "RESULT_EMAIL_FROM",
    !adminEmail && "ADMIN_EMAIL",
  ].filter(Boolean);
  const supabase = supabaseUrl && serviceKey ? createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  }) : null;
  if (missing.length) {
    console.error("Email sender configuration missing:", missing.join(", "));
    if (supabase) await recordOperation(supabase, "failed", "Email sender configuration missing: " + missing.join(", "), "Configuration");
    return json({ error: "Email sender configuration is incomplete.", missing }, 503);
  }
  if (!supabase) return json({ error: "Email diagnostics could not connect to Supabase." }, 503);
  const { data: requests, error } = await supabase.rpc("claim_pending_sms_result_requests");
  if (error) {
    console.error("Could not claim pending result requests:", error.message);
    await recordOperation(supabase, "failed", "Could not claim pending result requests: " + error.message, "Email queue");
    return json({ error: "Could not load pending result requests: " + error.message }, 500);
  }

  const sent: string[] = [];
  const failed: Array<{ code: string; error: string }> = [];
  const items = Array.isArray(requests) ? requests : [];

  for (const item of items) {
    const event = String(item.match_event || "");
    const parts = event.split(/\s+vs\s+/i);
    const code = String(item.request_code || "").toUpperCase();
    const token = String(item.decision_token || "");
    if (parts.length !== 2) {
      failed.push({ code, error: "Match name could not be split into two players." });
      await recordOperation(supabase, "failed", "Match name could not be split into two players.", event);
      continue;
    }
    const first = parts[0].replace(/^.*[·:]\s*/, "").trim();
    const second = parts[1].trim();
    if (!first || !second) {
      failed.push({ code, error: "One or both player names are empty." });
      await recordOperation(supabase, "failed", "One or both player names are empty.", event);
      continue;
    }
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(token)) {
      failed.push({ code, error: "A secure decision token was not returned by the database." });
      await recordOperation(supabase, "failed", "Secure decision token was missing or invalid.", event);
      continue;
    }

    const base = supabaseUrl.replace(/\/$/, "") + "/functions/v1/result-decision";
    const winUrl = base + "?token=" + encodeURIComponent(token) + "&result=WIN";
    const loseUrl = base + "?token=" + encodeURIComponent(token) + "&result=LOSE";
    const subject = "Perez Darts: result needed – " + event;
    const text = [
      "Perez Darts needs you to confirm a match result.", "",
      "Did " + first + " beat " + second + "?", "",
      "WIN (first player won): " + winUrl,
      "LOSE (second player won): " + loseUrl, "",
      "Open the link and press Confirm result. The link expires after 7 days and can only be used once.",
      "This settles virtual bets only; no real money is involved.", "", "Match: " + event,
    ].join("\n");
    const html = `<!doctype html><html><body style="margin:0;padding:24px;background:#0c1017;color:#f3f6fa;font-family:Arial,sans-serif">
      <div style="max-width:520px;margin:auto;padding:24px;background:#151c27;border:1px solid #2b394c;border-radius:16px">
      <h2 style="margin-top:0">Perez Darts – result needed</h2>
      <p>Did <strong>${escapeHtml(first)}</strong> beat <strong>${escapeHtml(second)}</strong>?</p>
      <p><a href="${winUrl}" style="display:inline-block;padding:13px 24px;margin:8px 8px 8px 0;background:#45d69a;color:#09251c;text-decoration:none;font-weight:bold;border-radius:8px">WIN – first player</a>
      <a href="${loseUrl}" style="display:inline-block;padding:13px 24px;margin:8px 0;background:#ff7777;color:#351010;text-decoration:none;font-weight:bold;border-radius:8px">LOSE – second player</a></p>
      <p style="color:#aab8c8;font-size:13px">After choosing, press Confirm result on the page that opens. Links expire after 7 days and work once only.</p>
      <p style="color:#aab8c8;font-size:12px">Match: ${escapeHtml(event)}<br>This settles virtual bets only. No real money is involved.</p>
      </div></body></html>`;

    try {
      const response = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: {
          "Authorization": "Bearer " + resendKey,
          "Content-Type": "application/json",
          "Idempotency-Key": "perez-darts-result-link-" + code,
        },
        body: JSON.stringify({ from, to: [adminEmail], subject, text, html }),
      });
      const raw = await response.text();
      let result: Record<string, unknown> = {};
      try { result = raw ? JSON.parse(raw) : {}; } catch { /* retain safe generic API error */ }
      if (!response.ok) {
        const detail = String(result.message || result.name || ("Resend returned HTTP " + response.status));
        throw new Error(detail);
      }

      const { error: markError } = await supabase.rpc("mark_sms_result_request_notified", { p_code: code });
      if (markError) throw new Error("Email accepted by Resend, but notification state could not be saved: " + markError.message);
      sent.push(code);
      await recordOperation(supabase, "success", "Result email accepted and notification marked as sent.", event);
    } catch (e) {
      const message = e instanceof Error ? e.message : String(e);
      console.error("Could not send result email for request", code, message);
      await recordOperation(supabase, "failed", "Result email failed: " + message, event);
      failed.push({ code, error: message });
    }
  }

  return json({ success: failed.length === 0, sent, failed, checked: items.length });
});
