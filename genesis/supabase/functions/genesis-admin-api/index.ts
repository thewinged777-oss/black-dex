import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
});

Deno.serve(async (req) => {
  if (req.method !== "GET") return json({ error: "Method not allowed" }, 405);
  const authorization = req.headers.get("authorization") || "";
  const token = authorization.replace(/^Bearer\s+/i, "");
  if (!token || token === authorization) return json({ error: "Unauthorized" }, 401);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return json({ error: "Admin API is not configured" }, 503);

  const authClient = createClient(url, serviceKey, { auth: { persistSession: false } });
  const { data: userData, error: userError } = await authClient.auth.getUser(token);
  if (userError || !userData.user || userData.user.app_metadata?.genesis_admin !== true) {
    return json({ error: "Forbidden" }, 403);
  }

  const db = authClient;
  const [apps, contributions, config] = await Promise.all([
    db.schema("genesis").from("applications").select("id,reference,full_name,email,company,country,amount_band,preferred_asset,wallet_address,interest,eligibility_status,created_at").order("created_at", { ascending: false }).limit(100),
    db.schema("genesis").from("contributions").select("id,tx_hash,participant_wallet,asset_symbol,amount_decimal,eur_value_at_receipt,confirmations,status,created_at").order("created_at", { ascending: false }).limit(100),
    db.schema("genesis").from("round_config").select("slug,status,network,chain_id,min_contribution_eur,target_eur,deadline,escrow_address,funding_conditions_hash").limit(1).maybeSingle()
  ]);
  if (apps.error || contributions.error || config.error) return json({ error: "Unable to load dashboard data" }, 500);

  const raised = (contributions.data || []).filter((c) => ["confirmed","reconciled","released"].includes(c.status))
    .reduce((sum, c) => sum + Number(c.eur_value_at_receipt || 0), 0);
  return json({
    config: config.data,
    metrics: {
      applications: apps.data?.length || 0,
      approved: apps.data?.filter((a) => a.eligibility_status === "approved").length || 0,
      verifiedContributions: contributions.data?.filter((c) => ["confirmed","reconciled","released"].includes(c.status)).length || 0,
      reconciledRaisedEur: raised
    },
    applications: apps.data,
    contributions: contributions.data
  });
});
