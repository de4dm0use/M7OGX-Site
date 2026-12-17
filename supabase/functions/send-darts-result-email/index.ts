// Sends pending virtual-match result requests through Resend with secure WIN/LOSE links.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-darts-trigger-secret" };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });
const escapeHtml = (value: string) => value.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c] || c));

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "https://nvgnvpekbuecsrnqtnjm.supabase.co";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  const auth = req.headers.get("authorization") || "";
  if (!serviceKey || auth !== "Bearer " + serviceKey) return json({ error: "Unauthorized" }, 401);

  const resendKey = Deno.env.get("RESEND_API_KEY") || "";
  const from = Deno.env.get("RESULT_EMAIL_FROM") || "";
  const adminEmail = Deno.env.get("ADMIN_EMAIL") || "";
  if (!resendKey || !from || !adminEmail || !supabaseUrl) {
    return json({ error: "Missing RESEND_API_KEY, RESULT_EMAIL_FROM, ADMIN_EMAIL or Supabase configuration." }, 503);
  }

  const supabase = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: requests, error } = await supabase.rpc("claim_pending_sms_result_requests");
  if (error) return json({ error: "Could not load pending result requests: " + error.message }, 500);

  const sent: string[] = [];
  const failed: Array<{ code: string; error: string }> = [];
  for (const item of (Array.isArray(requests) ? requests : [])) {
    const event = String(item.match_event || "");
    const parts = event.split(/\s+vs\s+/i);
    if (parts.length !== 2) {
      failed.push({ code: item.request_code, error: "Match name could not be split into two players." });
      continue;
    }
    const first = parts[0].replace(/^.*[·:]\s*/, "").trim();
    const second = parts[1].trim();
    const code = String(item.request_code || "").toUpperCase();
    const token = String(item.decision_token || "");
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(token)) {
      failed.push({ code, error: "A secure decision token was not returned by the database." });
      continue;
    }
    const base = supabaseUrl.replace(/\/$/, "") + "/functions/v1/result-decision";
    const winUrl = base + "?token=" + encodeURIComponent(token) + "&result=WIN";
    const loseUrl = base + "?token=" + encodeURIComponent(token) + "&result=LOSE";
    const subject = "Perez Darts: result needed – " + event;
    const text = [
      "Perez Darts needs you to confirm a match result.",
      "",
      "Did " + first + " beat " + second + "?",
      "",
      "WIN (first player won): " + winUrl,
      "LOSE (second player won): " + loseUrl,
      "",
      "Open the link and press Confirm result. The link expires after 7 days and can only be used once.",
      "This settles virtual bets only; no real money is involved.",
      "",
      "Match: " + event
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
        headers: { "Authorization": "Bearer " + resendKey, "Content-Type": "application/json", "Idempotency-Key": "perez-darts-result-link-" + code },
        body: JSON.stringify({ from, to: [adminEmail], subject, text, html })
      });
      const result = await response.json();
      if (!response.ok) throw new Error(result.message || result.name || "Resend rejected the email.");
      const { error: markError } = await supabase.rpc("mark_sms_result_request_notified", { p_code: code });
      if (markError) throw markError;
      sent.push(code);
    } catch (e) {
      failed.push({ code, error: e instanceof Error ? e.message : String(e) });
    }
  }
  return json({ sent, failed, checked: Array.isArray(requests) ? requests.length : 0 });
});
