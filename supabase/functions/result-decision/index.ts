// Public landing page for one-time admin email decision links.
// GET only displays a form. A deliberate form POST performs settlement.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Cache-Control": "no-store",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
  });

const escapeHtml = (value: unknown) =>
  String(value ?? "").replace(/[&<>"']/g, (c) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  }[c] || c));

const html = (content: string, status = 200) =>
  new Response(content, {
    status,
    headers: new Headers({
      ...corsHeaders,
      "content-type": "text/html; charset=utf-8",
      "x-content-type-options": "nosniff",
    }),
  });

const pageShell = (title: string, body: string, status = 200) => html(`<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${escapeHtml(title)}</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#0c1017;color:#f3f6fa;font:16px/1.5 system-ui,-apple-system,sans-serif;display:grid;min-height:100vh;place-items:center;padding:18px}
main{width:100%;max-width:460px;padding:28px;background:#151c27;border:1px solid #2b394c;border-radius:18px;text-align:center;box-shadow:0 16px 48px #0005}
h1{font-size:23px;margin:0 0 12px}p{color:#aab8c8;line-height:1.55}.choice{font-size:20px;font-weight:850;margin:22px 0;color:#45d69a}
button{width:100%;padding:15px;border:0;border-radius:10px;background:#45d69a;color:#09251c;font-weight:900;font-size:16px;cursor:pointer}
button:active{transform:scale(.99)}.secondary{display:inline-block;margin-top:14px;color:#aab8c8;font-size:13px}
</style></head><body><main>${body}</main></body></html>`, status);

const validToken = (token: string) =>
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(token);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });

  const url = new URL(req.url);

  if (req.method === "GET") {
    const token = url.searchParams.get("token") || "";
    const result = (url.searchParams.get("result") || "").toUpperCase();

    if (!validToken(token) || !["WIN", "LOSE"].includes(result)) {
      return pageShell("Invalid result link", `
        <h1>Invalid result link</h1>
        <p>This result link is invalid. Please use the latest email.</p>`, 400);
    }

    const label = result === "WIN" ? "The first player won" : "The second player won";
    return pageShell("Confirm Perez Darts result", `
      <h1>Confirm match result</h1>
      <p>You selected:</p><div class="choice">${label}</div>
      <p>Press confirm to settle the pending virtual bets for this match. Opening this page does not settle anything. This link can only be used once.</p>
      <form method="POST" action="/functions/v1/result-decision">
        <input type="hidden" name="token" value="${escapeHtml(token)}">
        <input type="hidden" name="result" value="${escapeHtml(result)}">
        <button type="submit">Confirm result</button>
      </form>
      <p class="secondary">Virtual bets only · No real money involved</p>`);
  }

  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const contentType = req.headers.get("content-type") || "";
  const isForm = contentType.includes("application/x-www-form-urlencoded") || contentType.includes("multipart/form-data");
  let token = "";
  let result = "";

  try {
    if (isForm) {
      const form = await req.formData();
      token = String(form.get("token") || "");
      result = String(form.get("result") || "").toUpperCase();
    } else {
      const body = await req.json();
      token = String(body.token || "");
      result = String(body.result || "").toUpperCase();
    }
  } catch {
    return isForm
      ? pageShell("Could not confirm result", "<h1>Could not confirm result</h1><p>The submitted form was invalid. Please open the latest email link again.</p>", 400)
      : json({ error: "Invalid request." }, 400);
  }

  if (!validToken(token) || !["WIN", "LOSE"].includes(result)) {
    return isForm
      ? pageShell("Invalid result link", "<h1>Invalid result link</h1><p>Please use the latest email.</p>", 400)
      : json({ error: "Invalid result link or selection." }, 400);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !serviceKey) {
    return isForm
      ? pageShell("Settlement unavailable", "<h1>Settlement unavailable</h1><p>The result service is not configured. Please contact the site administrator.</p>", 503)
      : json({ error: "Result settlement is not configured." }, 503);
  }

  const supabase = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await supabase.rpc("settle_pending_match_from_link", {
    p_token: token,
    p_result: result,
  });

  if (error) {
    const message = error.message || "Could not settle this match.";
    return isForm
      ? pageShell("Result not applied", `<h1>Result not applied</h1><p>${escapeHtml(message)}</p><p>Please check the latest email or contact the site administrator.</p>`, 409)
      : json({ error: message }, 409);
  }

  if (!isForm) return json(data);

  return pageShell("Result confirmed", `
    <h1>Result confirmed</h1>
    <p>${escapeHtml(data?.event || "Match")}</p>
    <div class="choice">Winner: ${escapeHtml(data?.winner || "")}</div>
    <p>${Number(data?.bets_settled || 0)} virtual bets settled. You can close this page.</p>`);
});
