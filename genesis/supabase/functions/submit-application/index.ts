import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

const cors = {
  "Access-Control-Allow-Origin": "https://main.black-dex.online",
  "Access-Control-Allow-Headers": "content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceKey) return json({ error: "Application service is not configured" }, 503);

  try {
    const body = await req.json();
    const full_name = String(body.full_name ?? "").trim();
    const email = String(body.email ?? "").trim().toLowerCase();
    const company = String(body.company ?? "").trim() || null;
    const country = String(body.country ?? "").trim();
    const amount_band = String(body.amount_band ?? "");
    const preferred_asset = String(body.preferred_asset ?? "");
    const wallet_address = String(body.wallet_address ?? "").trim() || null;
    const interest = String(body.interest ?? "");
    const privacy_consent = body.privacy_consent === true;
    const updates_consent = body.updates_consent === true;

    if (full_name.length < 2 || full_name.length > 120) return json({ error: "Enter a valid full name." }, 400);
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) return json({ error: "Enter a valid email address." }, 400);
    if (!country || country.length > 100) return json({ error: "Country is required." }, 400);
    if (!privacy_consent) return json({ error: "Privacy consent is required." }, 400);
    if (!["€5,000–€9,999","€10,000–€24,999","€25,000–€49,999","€50,000–€99,999","€100,000+"].includes(amount_band)) return json({ error: "Select a contribution range." }, 400);
    if (!["USDC","USDT","ETH","Open to discussion"].includes(preferred_asset)) return json({ error: "Select a valid asset." }, 400);
    if (!["DEX liquidity","EURBX infrastructure","Market-making and integrations","Strategic partnership"].includes(interest)) return json({ error: "Select an area of interest." }, 400);
    if (wallet_address && !/^0x[a-fA-F0-9]{40}$/.test(wallet_address)) return json({ error: "Wallet address must be an EVM address." }, 400);

    const supabase = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const reference = "GEN-" + crypto.randomUUID().slice(0, 8).toUpperCase();
    const { error } = await supabase.schema("genesis").from("applications").insert({
      reference, full_name, email, company, country, amount_band, preferred_asset,
      wallet_address, interest, privacy_consent, updates_consent,
      privacy_notice_version: "genesis-privacy-v1",
    });
    if (error) throw error;

    return json({ ok: true, reference });
  } catch (error) {
    console.error("genesis application error", error);
    return json({ error: "Unable to submit application. Please try again later." }, 500);
  }
});
