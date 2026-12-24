import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { createPublicClient, http, parseAbiItem, parseEventLogs, formatUnits } from "npm:viem@2.21.54";
import { arbitrum } from "npm:viem@2.21.54/chains";

const EVENT = parseAbiItem("event ContributionReceived(address indexed participant,address indexed asset,uint256 amount,uint256 valueEur)");
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { "Content-Type": "application/json" }
});

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const secret = Deno.env.get("GENESIS_CHAIN_HOOK_SECRET");
  const supplied = req.headers.get("authorization")?.replace(/^Bearer\s+/i, "");
  if (!secret || !supplied || supplied !== secret) return json({ error: "Unauthorized" }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const rpcUrl = Deno.env.get("ARBITRUM_RPC_URL");
  const escrow = Deno.env.get("GENESIS_ESCROW_ADDRESS") as `0x${string}` | undefined;
  const assetsJson = Deno.env.get("GENESIS_ASSETS_JSON");
  if (!supabaseUrl || !serviceKey || !rpcUrl || !escrow || !assetsJson) return json({ error: "Verifier is not configured" }, 503);

  try {
    const { txHash, applicationReference } = await req.json();
    if (typeof txHash !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(txHash)) return json({ error: "Invalid transaction hash" }, 400);
    if (typeof applicationReference !== "string" || applicationReference.length > 32) return json({ error: "Invalid application reference" }, 400);

    const assets = JSON.parse(assetsJson) as Record<string, { symbol: "USDC" | "USDT" | "ETH"; decimals: number }>;
    const client = createPublicClient({ chain: arbitrum, transport: http(rpcUrl) });
    if (await client.getChainId() !== 42161) return json({ error: "RPC is not Arbitrum One" }, 503);

    const receipt = await client.getTransactionReceipt({ hash: txHash as `0x${string}` });
    if (receipt.status !== "success") return json({ error: "Transaction failed" }, 400);
    const head = await client.getBlockNumber();
    const confirmations = Number(head - receipt.blockNumber + 1n);
    const minConfirmations = Number(Deno.env.get("GENESIS_MIN_CONFIRMATIONS") || "20");
    if (confirmations < minConfirmations) return json({ error: "Transaction is not sufficiently confirmed", confirmations }, 409);

    const logs = parseEventLogs({ abi: [EVENT], logs: receipt.logs, strict: true });
    const match = logs.find((log) => log.address.toLowerCase() === escrow.toLowerCase());
    if (!match) return json({ error: "No Genesis escrow contribution event found" }, 400);

    const participant = match.args.participant.toLowerCase();
    const asset = match.args.asset.toLowerCase();
    const amount = match.args.amount;
    const valueEur = match.args.valueEur;
    const assetConfig = assets[asset];
    if (!assetConfig) return json({ error: "Unsupported asset contract" }, 400);

    const supabase = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const { data: app, error: appError } = await supabase.schema("genesis").from("applications")
      .select("id,wallet_address,eligibility_status")
      .eq("reference", applicationReference).maybeSingle();
    if (appError || !app) return json({ error: "Application not found" }, 404);
    if (app.eligibility_status !== "approved" || !app.wallet_address || app.wallet_address.toLowerCase() !== participant) {
      return json({ error: "Applicant is not approved for this wallet" }, 403);
    }
    const { data: agreement, error: agreementError } = await supabase.schema("genesis").from("agreements")
      .select("id").eq("application_id", app.id).eq("status", "signed").limit(1).maybeSingle();
    if (agreementError || !agreement) return json({ error: "Signed agreement not found" }, 403);

    const logIndex = receipt.logs.findIndex((log) => log.topics[0] === match.topics[0] &&
      log.address.toLowerCase() === escrow.toLowerCase() &&
      log.topics.join(":") === match.topics.join(":") && log.data === match.data);
    if (logIndex < 0) return json({ error: "Unable to identify event log" }, 400);

    const { error: insertError } = await supabase.schema("genesis").from("contributions").insert({
      application_id: app.id,
      chain_id: 42161,
      tx_hash: txHash.toLowerCase(),
      log_index: logIndex,
      participant_wallet: participant,
      asset_address: asset,
      asset_symbol: assetConfig.symbol,
      raw_amount: amount.toString(),
      amount_decimal: formatUnits(amount, assetConfig.decimals),
      eur_value_at_receipt: formatUnits(valueEur, 18),
      block_number: Number(receipt.blockNumber),
      confirmations,
      status: "confirmed",
      escrow_address: escrow.toLowerCase(),
      verified_at: new Date().toISOString()
    });
    if (insertError) {
      if (insertError.code === "23505") return json({ ok: true, duplicate: true });
      throw insertError;
    }
    return json({ ok: true, txHash, participant, asset: assetConfig.symbol, confirmations });
  } catch (error) {
    console.error("Genesis chain ingestion failed", error);
    return json({ error: "Contribution verification failed" }, 500);
  }
});
