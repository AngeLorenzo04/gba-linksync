-- Move qr_auth_sessions to public with strict RLS lockdown (zero policies, revoked grants for anon/authenticated)
drop schema if exists private cascade;

create table if not exists public.qr_auth_sessions (
  id uuid primary key default gen_random_uuid(),
  challenge_hash text not null,
  device_name text not null default 'Desktop',
  platform text not null default 'linux',
  status text not null default 'pending' check (status in ('pending', 'approved', 'consumed', 'expired')),
  session_payload jsonb,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);

create index if not exists idx_qr_auth_expires on public.qr_auth_sessions(expires_at);

alter table public.qr_auth_sessions enable row level security;
revoke all on public.qr_auth_sessions from public, anon, authenticated;
