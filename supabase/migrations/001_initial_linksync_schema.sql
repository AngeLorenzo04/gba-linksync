-- GBA LinkSync schema for Supabase (Postgres + RLS + Storage + Atomic Branching RPC)
-- Applied to Supabase project ahznymysioodtzfsffmm (eu-central-1)

create table if not exists public.games (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  rom_sha256 text not null,
  game_code text not null default '',
  title text not null,
  created_at timestamptz not null default now(),
  unique (user_id, rom_sha256)
);

create index if not exists idx_games_user_id on public.games(user_id);

create table if not exists public.branches (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  game_id uuid not null references public.games(id) on delete cascade,
  name text not null,
  head_revision_id uuid,
  created_at timestamptz not null default now(),
  unique (game_id, name)
);

create index if not exists idx_branches_game_id on public.branches(game_id);
create index if not exists idx_branches_user_id on public.branches(user_id);

create table if not exists public.save_revisions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  branch_id uuid not null references public.branches(id) on delete cascade,
  parent_revision_id uuid references public.save_revisions(id) on delete set null,
  device_id text not null default '',
  sav_sha256 text not null,
  sav_size_bytes bigint not null,
  sav_blob_key text not null,
  screenshot_blob_key text not null default '',
  playtime_delta_sec int not null default 0,
  note text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists idx_save_revisions_branch_created on public.save_revisions(branch_id, created_at desc);
create index if not exists idx_save_revisions_user_id on public.save_revisions(user_id);

create table if not exists public.active_sessions (
  user_id uuid not null references auth.users(id) on delete cascade default auth.uid(),
  device_id text not null,
  platform text not null default 'other',
  rom_sha256 text not null default '',
  game_title text not null default '',
  branch_id text not null default '',
  status text not null default 'playing',
  handoff_payload jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id, device_id)
);

create index if not exists idx_active_sessions_user_updated on public.active_sessions(user_id, updated_at desc);

alter table public.games enable row level security;
alter table public.branches enable row level security;
alter table public.save_revisions enable row level security;
alter table public.active_sessions enable row level security;

grant select, insert, update, delete on public.games to authenticated;
grant select, insert, update, delete on public.branches to authenticated;
grant select, insert, update, delete on public.save_revisions to authenticated;
grant select, insert, update, delete on public.active_sessions to authenticated;

create policy "games_select_own" on public.games for select to authenticated using ((select auth.uid()) = user_id);
create policy "games_insert_own" on public.games for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "games_update_own" on public.games for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "games_delete_own" on public.games for delete to authenticated using ((select auth.uid()) = user_id);

create policy "branches_select_own" on public.branches for select to authenticated using ((select auth.uid()) = user_id);
create policy "branches_insert_own" on public.branches for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "branches_update_own" on public.branches for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "branches_delete_own" on public.branches for delete to authenticated using ((select auth.uid()) = user_id);

create policy "revisions_select_own" on public.save_revisions for select to authenticated using ((select auth.uid()) = user_id);
create policy "revisions_insert_own" on public.save_revisions for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "revisions_delete_own" on public.save_revisions for delete to authenticated using ((select auth.uid()) = user_id);

create policy "sessions_select_own" on public.active_sessions for select to authenticated using ((select auth.uid()) = user_id);
create policy "sessions_insert_own" on public.active_sessions for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "sessions_update_own" on public.active_sessions for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "sessions_delete_own" on public.active_sessions for delete to authenticated using ((select auth.uid()) = user_id);

create or replace function public.push_save_revision(
  p_branch_id uuid,
  p_expected_head uuid,
  p_device_id text,
  p_sav_sha256 text,
  p_sav_size_bytes bigint,
  p_sav_blob_key text,
  p_screenshot_blob_key text default '',
  p_playtime_delta_sec int default 0,
  p_note text default ''
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_current_head uuid;
  v_remote_rev jsonb;
  v_new_rev public.save_revisions%rowtype;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  select b.head_revision_id
    into v_current_head
    from public.branches b
   where b.id = p_branch_id
     and b.user_id = v_uid
     for update;

  if not found then
    raise exception 'Branch not found';
  end if;

  if (v_current_head is distinct from p_expected_head) then
    if v_current_head is not null then
      select jsonb_build_object(
        'id', r.id,
        'branch_id', r.branch_id,
        'parent_revision_id', r.parent_revision_id,
        'device_id', r.device_id,
        'sav_sha256', r.sav_sha256,
        'sav_size_bytes', r.sav_size_bytes,
        'has_screenshot', (r.screenshot_blob_key <> ''),
        'playtime_delta_sec', r.playtime_delta_sec,
        'note', r.note,
        'created_at', r.created_at
      )
      into v_remote_rev
      from public.save_revisions r
      where r.id = v_current_head and r.user_id = v_uid;
    end if;

    return jsonb_build_object('conflict', true, 'remote_head', v_remote_rev);
  end if;

  insert into public.save_revisions (
    user_id, branch_id, parent_revision_id, device_id,
    sav_sha256, sav_size_bytes, sav_blob_key, screenshot_blob_key,
    playtime_delta_sec, note
  ) values (
    v_uid, p_branch_id, v_current_head, coalesce(p_device_id, ''),
    p_sav_sha256, p_sav_size_bytes, p_sav_blob_key, coalesce(p_screenshot_blob_key, ''),
    coalesce(p_playtime_delta_sec, 0), coalesce(p_note, '')
  )
  returning * into v_new_rev;

  update public.branches
     set head_revision_id = v_new_rev.id
   where id = p_branch_id
     and user_id = v_uid;

  return jsonb_build_object(
    'conflict', false,
    'revision', jsonb_build_object(
      'id', v_new_rev.id,
      'branch_id', v_new_rev.branch_id,
      'parent_revision_id', v_new_rev.parent_revision_id,
      'device_id', v_new_rev.device_id,
      'sav_sha256', v_new_rev.sav_sha256,
      'sav_size_bytes', v_new_rev.sav_size_bytes,
      'has_screenshot', (v_new_rev.screenshot_blob_key <> ''),
      'playtime_delta_sec', v_new_rev.playtime_delta_sec,
      'note', v_new_rev.note,
      'created_at', v_new_rev.created_at
    )
  );
end;
$$;

grant execute on function public.push_save_revision(uuid, uuid, text, text, bigint, text, text, int, text) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit)
values ('saves', 'saves', false, 2097152)
on conflict (id) do nothing;

create policy "saves_select_own" on storage.objects for select to authenticated using (bucket_id = 'saves' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "saves_insert_own" on storage.objects for insert to authenticated with check (bucket_id = 'saves' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "saves_update_own" on storage.objects for update to authenticated using (bucket_id = 'saves' and (storage.foldername(name))[1] = (select auth.uid())::text) with check (bucket_id = 'saves' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "saves_delete_own" on storage.objects for delete to authenticated using (bucket_id = 'saves' and (storage.foldername(name))[1] = (select auth.uid())::text);
