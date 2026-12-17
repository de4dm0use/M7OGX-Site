import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const xml = (message: string) =>
  `<?xml version="1.0" encoding="UTF-8"?><Response><Message>${message.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" }[c]!))}</Message></Response>`;

function constantTimeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let out = 0;
  for (let i = 0; i < a.length; i++) out |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return out === 0;
}

async function validTwilioSignature(req: Request, form: FormData, token: string) {
  const signature = req.headers.get("x-twilio-signature") || "";
  const canonicalUrl = Deno.env.get("TWILIO_WEBHOOK_URL") || req.url;
  const entries = [...form.entries()].sort(([a], [b]) => a.localeCompare(b));
  const payload = canonicalUrl + entries.map(([key, value]) => key + String(value)).join("");
  const cryptoKey = await crypto.subtle.importKey(
    "raw", new TextEncoder().encode(token),
    { name: "HMAC", hash: "SHA-1" }, false, ["sign"],
  );
  const digest = await crypto.subtle.sign("HMAC", cryptoKey, new TextEncoder().encode(payload));
  const expected = btoa(String.fromCharCode(...new Uint8Array(digest)));
  return constantTimeEqual(signature, expected);
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 });
  const token = Deno.env.get("TWILIO_AUTH_TOKEN") || "";
  const adminPhone = Deno.env.get("TWILIO_ADMIN_PHONE") || "";
  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!token || !adminPhone || !supabaseUrl || !serviceKey) {
    return new Response(xml("SMS result service is not configured."), {
      status: 503, headers: { "Content-Type": "text/xml" },
    });
  }

  let form: FormData;
  try { form = await req.formData(); }
  catch { return new Response(xml("Invalid SMS request."), { status: 400, headers: { "Content-Type": "text/xml" } }); }

  if (!(await validTwilioSignature(req, form, token))) {
    return new Response("Invalid Twilio signature", { status: 403 });
  }
  const from = String(form.get("From") || "").trim();
  if (from !== adminPhone) {
    return new Response(xml("This number is not authorised to settle results."), {
      status: 403, headers: { "Content-Type": "text/xml" },
    });
  }

  const body = String(form.get("Body") || "").trim();
  if (/^help$/i.test(body)) {
    return new Response(xml("Reply WIN CODE Player Name or LOSE CODE Player Name. Example: WIN A1B2C3D4 Luke Littler."), {
      headers: { "Content-Type": "text/xml" },
    });
  }
  const match = body.match(/^(WIN|LOSE)\s+([A-F0-9]{8})\s+(.+)$/i);
  if (!match) {
    return new Response(xml("Format: WIN CODE Player Name or LOSE CODE Player Name. Reply HELP for an example."), {
      headers: { "Content-Type": "text/xml" },
    });
  }

  const supabase = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const resultCode = match[1].toUpperCase() + ":" + match[3].trim();
  const { data, error } = await supabase.rpc("settle_pending_match_from_sms", {
    p_code: match[2].toUpperCase(),
    p_result_code: resultCode,
  });
  const reply = error
    ? "Result not applied: " + error.message
    : "Result saved. " + (data?.winner || "Winner") + " won; " + (data?.bets_settled || 0) + " virtual bets settled.";
  return new Response(xml(reply), { headers: { "Content-Type": "text/xml" } });
});
