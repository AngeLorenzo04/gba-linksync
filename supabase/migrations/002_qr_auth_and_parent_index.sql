-- Cover parent_revision_id FK + private ephemeral QR login table (not exposed to Data API)

create index if not exists idx_save_revisions_parent on public.save_revisions(parent_revision_id);

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table if not exists private.qr_auth_sessions (
  id uuid primary key default gen_random_uuid(),
  challenge_hash text not null,
  device_name text not null default 'Desktop',
  platform text not null default 'linux',
  status text not null default 'pending' check (status in ('pending', 'approved', 'consumed', 'expired')),
  session_payload jsonb,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);

create index if not exists idx_private_qr_expires on private.qr_auth_sessions(expires_at);
