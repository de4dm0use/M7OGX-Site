// Supabase Edge Function: sends pending admin result requests through Resend.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type" };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  const auth = req.headers.get("authorization") || "";
  if (!serviceKey || auth !== "Bearer " + serviceKey) return json({ error: "Unauthorized" }, 401);

  const resendKey = Deno.env.get("RESEND_API_KEY") || "";
  const from = Deno.env.get("RESULT_EMAIL_FROM") || "";
  const adminEmail = Deno.env.get("ADMIN_EMAIL") || "";
  const replyTo = Deno.env.get("RESULT_EMAIL_REPLY_TO") || "";
  if (!resendKey || !from || !adminEmail || !replyTo || !supabaseUrl) {
    return json({ error: "Missing RESEND_API_KEY, RESULT_EMAIL_FROM, ADMIN_EMAIL, RESULT_EMAIL_REPLY_TO or Supabase configuration." }, 503);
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
    const subject = "[Perez Darts Result: " + code + "] " + event;
    const text = [
      "Perez Darts needs you to confirm this match result.",
      "",
      "Did " + first + " beat " + second + "?",
      "",
      "Reply to this email with just one word:",
      "WIN = Yes, the first player beat the second player.",
      "LOSE = No, the second player beat the first player.",
      "",
      "Match: " + event,
      "This settles virtual bets only."
    ].join("\n");
    try {
      const response = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { "Authorization": "Bearer " + resendKey, "Content-Type": "application/json", "Idempotency-Key": "perez-darts-result-" + code },
        body: JSON.stringify({ from, to: [adminEmail], reply_to: [replyTo], subject, text })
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
