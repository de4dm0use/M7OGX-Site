// Public landing page for one-time admin email decision links.
// GET only displays a confirmation screen; settlement happens only after an explicit POST.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const page = (result: "WIN" | "LOSE", token: string) => {
  const label = result === "WIN" ? "The first player won" : "The second player won";
  const safeToken = JSON.stringify(token);
  const safeResult = JSON.stringify(result);
  return new Response(`<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Confirm Perez Darts result</title>
<style>
body{margin:0;background:#0c1017;color:#f3f6fa;font:16px system-ui;display:grid;min-height:100vh;place-items:center}
main{max-width:440px;margin:20px;padding:28px;background:#151c27;border:1px solid #2b394c;border-radius:18px;text-align:center}
h1{font-size:23px}p{color:#aab8c8;line-height:1.5}.choice{font-size:20px;font-weight:800;margin:24px 0;color:#45d69a}
button{width:100%;padding:14px;border:0;border-radius:10px;background:#45d69a;color:#09251c;font-weight:900;font-size:16px;cursor:pointer}
#status{margin-top:16px;min-height:24px}
</style>
<main><h1>Confirm match result</h1><p>You selected:</p><div class="choice">${label}</div>
<p>Press confirm to settle the pending virtual bets for this match. This link can only be used once.</p>
<button id="confirm">Confirm result</button><p id="status" role="status"></p></main>
<script>
const token=${safeToken}, result=${safeResult};
document.getElementById("confirm").addEventListener("click",async()=>{
 const button=document.getElementById("confirm"),status=document.getElementById("status");
 button.disabled=true;status.textContent="Applying result…";
 try{
  const response=await fetch(location.pathname,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({token,result})});
  const data=await response.json();
  if(!response.ok)throw new Error(data.error||"Could not settle this match.");
  const main=document.querySelector("main");main.replaceChildren();const heading=document.createElement("h1");heading.textContent="Result confirmed";const match=document.createElement("p");match.textContent=String(data.event||"Match");const winner=document.createElement("div");winner.className="choice";winner.textContent="Winner: "+String(data.winner||"");const settled=document.createElement("p");settled.textContent=Number(data.bets_settled||0)+" virtual bets settled. You can close this page.";main.append(heading,match,winner,settled);
 }catch(error){status.textContent=error.message;button.disabled=false;}
});
</script></html>`, { headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } });
};

Deno.serve(async (req) => {
  const url = new URL(req.url);
  if (req.method === "GET") {
    const token = url.searchParams.get("token") || "";
    const result = (url.searchParams.get("result") || "").toUpperCase();
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(token) || !["WIN", "LOSE"].includes(result)) {
      return new Response("This result link is invalid. Please use the latest email.", { status: 400 });
    }
    return page(result as "WIN" | "LOSE", token);
  }
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !serviceKey) return json({ error: "Result settlement is not configured." }, 503);

  let body: { token?: string; result?: string };
  try { body = await req.json(); } catch { return json({ error: "Invalid request." }, 400); }
  const token = String(body.token || "");
  const result = String(body.result || "").toUpperCase();
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(token) || !["WIN", "LOSE"].includes(result)) {
    return json({ error: "Invalid result link or selection." }, 400);
  }

  const supabase = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data, error } = await supabase.rpc("settle_pending_match_from_link", {
    p_token: token,
    p_result: result
  });
  if (error) return json({ error: error.message }, 409);
  return json(data);
});
