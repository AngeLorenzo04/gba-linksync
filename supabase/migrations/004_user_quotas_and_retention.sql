-- Anti-abuse per-user quotas and automatic retention for public multi-user operation
-- Limits:
--   * Max 100 games per user
--   * Max 25 branches per game
--   * Max 256 KB per .sav revision (real GBA Flash 1M max is 128 KB)
--   * Max 200 save_revisions per user (automatically prunes oldest non-HEAD revisions)

create or replace function public.enforce_games_quota()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count int;
begin
  select count(*) into v_count from public.games where user_id = new.user_id;
  if v_count >= 100 then
    raise exception 'Quota giochi raggiunta (max 100 giochi per account).';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_enforce_games_quota on public.games;
create trigger trg_enforce_games_quota
  before insert on public.games
  for each row execute function public.enforce_games_quota();

create or replace function public.enforce_branches_quota()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count int;
begin
  select count(*) into v_count from public.branches where game_id = new.game_id;
  if v_count >= 25 then
    raise exception 'Quota branch raggiunta (max 25 branch per gioco).';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_enforce_branches_quota on public.branches;
create trigger trg_enforce_branches_quota
  before insert on public.branches
  for each row execute function public.enforce_branches_quota();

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
  v_rev_count int;
begin
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;

  if p_sav_size_bytes is null or p_sav_size_bytes <= 0 or p_sav_size_bytes > 262144 then
    raise exception 'Invalid save size (max 256 KB)';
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
    coalesce(p_playtime_delta_sec, 0), left(coalesce(p_note, ''), 200)
  )
  returning * into v_new_rev;

  update public.branches
     set head_revision_id = v_new_rev.id
   where id = p_branch_id
     and user_id = v_uid;

  -- Rolling retention: keep at most 200 revisions per user, never deleting any active branch HEAD
  select count(*) into v_rev_count from public.save_revisions where user_id = v_uid;
  if v_rev_count > 200 then
    delete from public.save_revisions
     where id in (
       select r.id
         from public.save_revisions r
        where r.user_id = v_uid
          and r.id not in (
            select b.head_revision_id
              from public.branches b
             where b.user_id = v_uid
               and b.head_revision_id is not null
          )
        order by r.created_at asc
        limit (v_rev_count - 200)
     );
  end if;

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
