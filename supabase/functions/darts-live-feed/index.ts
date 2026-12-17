import "jsr:@supabase/functions-js/edge-runtime.d.ts";
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "apikey, authorization, content-type, x-client-info",
  "Access-Control-Max-Age": "86400",
  "Content-Type": "application/json; charset=utf-8",
  "Cache-Control": "public, max-age=30, s-maxage=45",
};
function reply(body: unknown, status = 200, cache = true) {
  const headers = { ...corsHeaders };
  if (!cache) headers["Cache-Control"] = "no-store";
  return new Response(JSON.stringify(body), { status, headers });
}
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
  if (req.method !== "GET") return reply({ ok: false, error: "Method not allowed" }, 405, false);
  const url = new URL(req.url);
  const date = url.searchParams.get("date") || new Date().toISOString().slice(0, 10);
  if (!/^\\d{4}-\\d{2}-\\d{2}$/.test(date)) return reply({ ok: false, error: "Invalid date. Use YYYY-MM-DD." }, 400, false);
  const providers = ["https://live2sport.com/api/v1/matches", "https://tvevents.org/api/v1/matches"];
  const failures: string[] = [];
  for (const base of providers) {
    try {
      const endpoint = new URL(base);
      endpoint.searchParams.set("sport", "darts");
      endpoint.searchParams.set("date", date);
      endpoint.searchParams.set("limit", "250");
      const upstream = await fetch(endpoint, { headers: { Accept: "application/json", "User-Agent": "PerezDarts/1.0" }, signal: AbortSignal.timeout(10000) });
      if (!upstream.ok) { failures.push(new URL(base).hostname + " returned HTTP " + upstream.status); continue; }
      const payload = await upstream.json();
      const matches = Array.isArray(payload?.matches) ? payload.matches : Array.isArray(payload?.data) ? payload.data : Array.isArray(payload) ? payload : null;
      if (!matches) { failures.push(new URL(base).hostname + " returned an unsupported response format"); continue; }
      return reply({ ok: true, date, matches, source: new URL(base).hostname });
    } catch (error) {
      failures.push(new URL(base).hostname + ": " + (error instanceof Error ? error.message : String(error)));
    }
  }
  console.error("All darts feed providers failed", { date, failures });
  return reply({ ok: false, error: "Darts feed providers are temporarily unavailable", details: failures }, 502, false);
});