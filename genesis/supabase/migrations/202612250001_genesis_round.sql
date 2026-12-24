-- BLACK DEX GENESIS — private application and payment reconciliation schema.
-- Run only in a dedicated Genesis Supabase project after selecting the organization.
-- No service-role key belongs in the browser.

create schema if not exists genesis;
revoke all on schema genesis from public, anon, authenticated;
grant usage on schema genesis to service_role;

create table if not exists genesis.round_config (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  status text not null default 'applications_only'
    check (status in ('applications_only','open','paused','successful','refunding','closed')),
  network text not null default 'arbitrum-one' check (network = 'arbitrum-one'),
  chain_id bigint not null default 42161 check (chain_id = 42161),
  min_contribution_eur numeric(20,2) not null default 5000 check (min_contribution_eur >= 5000),
  target_eur numeric(20,2),
  deadline timestamptz,
  escrow_address text,
  funding_conditions_hash text,
  funding_conditions_uri text,
  revenue_share_terms_version text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

insert into genesis.round_config (slug, status, network, chain_id, min_contribution_eur)
values ('black-dex-genesis', 'applications_only', 'arbitrum-one', 42161, 5000)
on conflict (slug) do nothing;

create table if not exists genesis.applications (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique,
  full_name text not null,
  email text not null,
  company text,
  country text not null,
  amount_band text not null,
  preferred_asset text not null check (preferred_asset in ('USDC','USDT','ETH','Open to discussion')),
  wallet_address text,
  interest text not null,
  privacy_consent boolean not null default false check (privacy_consent),
  privacy_notice_version text not null,
  updates_consent boolean not null default false,
  eligibility_status text not null default 'pending'
    check (eligibility_status in ('pending','under_review','approved','rejected','withdrawn')),
  admin_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists applications_created_at_idx on genesis.applications(created_at desc);
create index if not exists applications_status_idx on genesis.applications(eligibility_status);
create index if not exists applications_email_idx on genesis.applications(lower(email));

create table if not exists genesis.agreements (
  id uuid primary key default gen_random_uuid(),
  application_id uuid not null references genesis.applications(id),
  version text not null,
  document_hash text not null,
  document_uri text not null,
  signed_at timestamptz,
  signature_provider_ref text,
  status text not null default 'draft' check (status in ('draft','sent','signed','superseded','cancelled')),
  created_at timestamptz not null default now(),
  unique(application_id, version)
);

create table if not exists genesis.contributions (
  id uuid primary key default gen_random_uuid(),
  application_id uuid not null references genesis.applications(id),
  chain_id bigint not null default 42161 check (chain_id = 42161),
  tx_hash text not null unique,
  log_index integer not null,
  participant_wallet text not null,
  asset_address text not null,
  asset_symbol text not null check (asset_symbol in ('USDC','USDT','ETH')),
  raw_amount numeric(78,0) not null,
  amount_decimal numeric(38,18) not null,
  eur_value_at_receipt numeric(24,8) not null,
  block_number bigint not null,
  confirmations integer not null default 0,
  status text not null default 'detected'
    check (status in ('detected','confirmed','reconciled','refunded','released','rejected')),
  escrow_address text not null,
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  unique(tx_hash, log_index)
);

create index if not exists contributions_application_idx on genesis.contributions(application_id);
create index if not exists contributions_status_idx on genesis.contributions(status);

create table if not exists genesis.webhook_events (
  id uuid primary key default gen_random_uuid(),
  provider text not null,
  event_id text not null,
  event_type text not null,
  payload_hash text not null,
  processed_at timestamptz,
  processing_status text not null default 'received'
    check (processing_status in ('received','processed','ignored','failed')),
  error_message text,
  created_at timestamptz not null default now(),
  unique(provider, event_id)
);

create table if not exists genesis.funding_allocations (
  id uuid primary key default gen_random_uuid(),
  category text not null,
  approved_budget_eur numeric(20,2) not null check (approved_budget_eur >= 0),
  actual_spend_eur numeric(20,2) not null default 0 check (actual_spend_eur >= 0),
  approval_reference text,
  approved_by text,
  approved_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists genesis.audit_log (
  id bigint generated always as identity primary key,
  actor text not null,
  action text not null,
  entity_type text not null,
  entity_id text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- Keep all PII and financial records private. Access through authenticated,
-- audited Edge Functions using server-side service-role credentials only.
alter table genesis.round_config enable row level security;
alter table genesis.applications enable row level security;
alter table genesis.agreements enable row level security;
alter table genesis.contributions enable row level security;
alter table genesis.webhook_events enable row level security;
alter table genesis.funding_allocations enable row level security;
alter table genesis.audit_log enable row level security;

revoke all on all tables in schema genesis from public, anon, authenticated;
grant select, insert, update, delete on all tables in schema genesis to service_role;
grant usage, select on all sequences in schema genesis to service_role;

alter default privileges in schema genesis revoke all on tables from public, anon, authenticated;
alter default privileges in schema genesis grant select, insert, update, delete on tables to service_role;
alter default privileges in schema genesis grant usage, select on sequences to service_role;
