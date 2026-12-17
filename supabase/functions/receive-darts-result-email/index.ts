// Resend inbound webhook: accepts only the configured administrator's WIN/LOSE replies.
import { Webhook } from "npm:svix@1.84.1";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
const emailAddress = (value: string) => {
  const match = value.match(/<([^>]+)>/);
  return (match ? match[1] : value).trim().toLowerCase();
};

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const resendKey = Deno.env.get("RESEND_API_KEY") || "";
  const webhookSecret = Deno.env.get("RESEND_WEBHOOK_SECRET") || "";
  const adminEmail = (Deno.env.get("ADMIN_EMAIL") || "").trim().toLowerCase();
  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!resendKey || !webhookSecret || !adminEmail || !supabaseUrl || !serviceKey) {
    return json({ error: "Inbound result email service is not configured." }, 503);
  }

  const raw = await req.text();
  let event: any;
  try {
    const verifier = new Webhook(webhookSecret);
    event = verifier.verify(raw, Object.fromEntries(req.headers.entries()));
  } catch {
    return json({ error: "Invalid webhook signature." }, 401);
  }
  if (event?.type !== "email.received") return json({ received: true, ignored: true });

  const data = event.data || {};
  if (emailAddress(String(data.from || "")) !== adminEmail) {
    return json({ received: true, ignored: true, reason: "Sender is not the administrator." });
  }
  const subject = String(data.subject || "");
  const codeMatch = subject.match(/\[Perez Darts Result:\s*([A-F0-9]{8})\]/i);
  if (!codeMatch || !data.email_id) return json({ received: true, ignored: true, reason: "Not a result reply." });

  const emailResponse = await fetch("https://api.resend.com/emails/receiving/" + encodeURIComponent(String(data.email_id)), {
    headers: { "Authorization": "Bearer " + resendKey }
  });
  const email = await emailResponse.json();
  if (!emailResponse.ok) return json({ error: "Could not retrieve received email: " + (email.message || emailResponse.statusText) }, 502);

  if (email.authentication?.dmarc !== "pass") return json({ received: true, ignored: true, reason: "Sender authentication did not pass DMARC." });

  const body = String(email.text || email.html?.replace(/<[^>]*>/g, " ") || "");
  const firstLine = body.split(/\r?\n/).map((line: string) => line.trim()).find((line: string) => line && !line.startsWith(">"));
  const result = firstLine?.match(/^(WIN|LOSE)\b/i);
  if (!result) return json({ received: true, ignored: true, reason: "Reply must start with WIN or LOSE." });

  const supabase = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: settled, error } = await supabase.rpc("settle_pending_match_from_email", {
    p_code: codeMatch[1].toUpperCase(),
    p_result: result[1].toUpperCase()
  });
  if (error) return json({ error: error.message }, 409);
  return json({ success: true, event: settled?.event, winner: settled?.winner, bets_settled: settled?.bets_settled });
});
