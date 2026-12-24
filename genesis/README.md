# Black DEX Genesis Liquidity Round

## Current mode
The public page is **applications only**. No contribution is accepted. The existing `/presale/` route remains the separate $BLACK token presale; this new route is `/genesis/`.

## Provisioned Supabase project
- Project: `black-dex-genesis`
- Region: `eu-west-1` (EU West)
- Project ref: `zselsdxesyyhaorwuxvh`
- API URL: `https://zselsdxesyyhaorwuxvh.supabase.co`
- Migration `black_dex_genesis_round` is applied; all seven Genesis tables are present with RLS enabled.
- Edge Functions deployed: `genesis-submit-application` (JWT verification currently enabled) and `genesis-admin-api` (JWT verification enabled).
- The public application page is not connected to the submit endpoint yet. Keep it disconnected until the privacy notice is finalized and abuse protection is added.
- Add `genesis` to the project's Data API **Exposed schemas** before using the Edge Functions that call `.schema("genesis")`. Keep all table grants restricted to `service_role`; do not grant anonymous or authenticated table access.
- Admin dashboard source is configured with the project's public publishable key and admin function URL. The admin user's server-managed `app_metadata.genesis_admin=true` claim still needs to be assigned.

## Confirmed commercial parameters
- Instrument: proposed revenue-sharing agreement.
- Minimum indicative contribution: EUR 5,000.
- Network: Arbitrum One (chain ID 42161).
- Assets: USDC, USDT and ETH.
- Custody: smart-contract escrow until funding conditions are met.
- Issuer / counterparty: to be confirmed in definitive documents. The proposed Gibraltar entity must exist and be authorized/eligible to enter the agreements before opening.

## Not yet defined — hard launch blockers
1. Exact legal entity name, registration details and signatory.
2. Eligible participant jurisdictions and onboarding / identity checks.
3. Revenue pool definition (gross or net), deductions, participant share formula, allocation among contributors, duration, payment frequency, reporting/audit rights, loss treatment, termination and dispute process.
4. Funding target (minimum successful close), hard cap, deadline and conditions hash.
5. Refund triggers, refund deadline, gas/fees treatment and process for participants who do not claim.
6. Independent oracle feed addresses and max staleness for ETH/USD, USDC/USD, USDT/USD and EUR/USD on Arbitrum.
7. Verified escrow treasury and multisig owner addresses.
8. Final agreement PDF, privacy notice, risk disclosure and electronic signature process.

## Files
- `index.html`: public application page; no payment controls.
- `contracts/GenesisEscrow.sol`: draft escrow contract; not audited or deployable as-is.
- `supabase/migrations/202612250001_genesis_round.sql`: private schema for a dedicated Supabase project.
- `supabase/functions/submit-application/index.ts`: application intake function.
- `supabase/functions/ingest-chain-contribution/index.ts`: signed chain-event ingestion and on-chain receipt verification.
- `supabase/functions/genesis-admin-api/index.ts`: admin-metadata-gated dashboard read API.
- `admin/index.html`: OTP sign-in and read-only operations dashboard shell.

## Escrow contract notes
- Owner should be a Safe multisig, never an EOA.
- Set eligibility only after off-chain checks and signed agreement completion.
- Configure only verified Arbitrum Chainlink feeds and exact canonical token addresses.
- The minimum and cap are checked in EUR using USD asset feeds and a USD-per-EUR feed. Constructor EUR amounts use 18-decimal fixed-point units (for example, EUR 5,000 is 5000e18).
- The current draft records contributions but does not calculate or distribute revenue share.
- The current draft uses an explicit owner/multisig funding-condition approval flag and preserves refund claims while refund mode is active. Review all state transitions and refund logic carefully; do not deploy without tests and an independent audit.
- Use exact token decimals and feed configuration. Confirm each feed's units, decimals, freshness and proxy address.
- Do not use this contract for USDC/USDT if feed coverage or depeg handling is inadequate.

## Application service
Deploy `submit-application` as a Supabase Edge Function in a dedicated Genesis project. Set `window.GENESIS_APPLICATION_ENDPOINT` on the page to the function URL after deployment. Store the service-role key only as a server-side Edge Function secret. Add rate limiting, bot protection, email verification, deletion/retention workflows and a privacy notice before public launch.

## Edge Function secrets
- `SUPABASE_URL`
- `SUPABASE_SERVICE_ROLE_KEY` (server-side only)
- `ARBITRUM_RPC_URL`
- `GENESIS_ESCROW_ADDRESS`
- `GENESIS_ASSETS_JSON` (verified token address to symbol/decimals map)
- `GENESIS_CHAIN_HOOK_SECRET`
- `GENESIS_MIN_CONFIRMATIONS` (initially 20; confirm operational finality policy)

The admin page additionally requires public `GENESIS_SUPABASE_URL`, `GENESIS_SUPABASE_ANON_KEY` and `GENESIS_ADMIN_API_URL` configuration. The Edge Function checks the server-managed `app_metadata.genesis_admin` claim.

## Chain event verification
Do not accept transaction hashes submitted by the browser as proof. A separate indexer / verifier must:
1. Read finalized Arbitrum receipts from a trusted RPC.
2. Confirm chain ID, escrow address, event signature, participant, token address, amount and log index.
3. Confirm required block finality / confirmation depth.
4. Match the contributor wallet to an approved application and signed agreement.
5. Insert idempotently using `(tx_hash, log_index)`.
6. Reconcile contract balances against indexed contributions.

## Admin dashboard
The dashboard reads through `genesis-admin-api`; it is not an operational funds-control console. Production admin actions must use Supabase Auth with server-side authorization via `app_metadata` or a dedicated admin table. Never trust user-editable metadata. All status changes must create an audit log. Never put service-role credentials in browser JavaScript.

## Deployment sequence
1. Confirm legal/commercial terms and entity.
2. Create a dedicated Supabase project in the selected organization.
3. Apply and verify the SQL migration; run security advisors.
4. Deploy and test the application Edge Function.
5. Add application endpoint to the public page.
6. Finish escrow state machine, tests, oracle configuration and audit.
7. Deploy escrow to Arbitrum only after approval.
8. Enable the contribution UI only after agreement signing, eligibility and contract verification are complete.
