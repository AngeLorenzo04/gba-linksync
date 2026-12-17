-- Security Hardening Migration (v0.5.0)
-- 1. Enforce cross-tenant parent ownership on branches & save_revisions INSERT/UPDATE policies
-- 2. Principle of least privilege: REVOKE ALL from anon/public, revoke TRUNCATE/TRIGGER/REFERENCES from authenticated
-- 3. Tighten private storage bucket "saves" to max 256 KB and allowed MIME types (.sav + .png only)

-- 1. Cross-tenant parent ownership policies
drop policy if exists "branches_insert_own" on public.branches;
create policy "branches_insert_own" on public.branches
  for insert to authenticated
  with check (
    (select auth.uid()) = user_id
    and exists (
      select 1 from public.games g
      where g.id = game_id
        and g.user_id = (select auth.uid())
    )
  );

drop policy if exists "branches_update_own" on public.branches;
create policy "branches_update_own" on public.branches
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check (
    (select auth.uid()) = user_id
    and exists (
      select 1 from public.games g
      where g.id = game_id
        and g.user_id = (select auth.uid())
    )
  );

drop policy if exists "revisions_insert_own" on public.save_revisions;
create policy "revisions_insert_own" on public.save_revisions
  for insert to authenticated
  with check (
    (select auth.uid()) = user_id
    and exists (
      select 1 from public.branches b
      where b.id = branch_id
        and b.user_id = (select auth.uid())
    )
  );

-- 2. Defense-in-depth table grants: zero privileges for anon/public, minimal CRUD for authenticated
revoke all on public.games, public.branches, public.save_revisions, public.active_sessions from public, anon, authenticated;

grant select, insert, update, delete on public.games to authenticated;
grant select, insert, update, delete on public.branches to authenticated;
grant select, insert, delete on public.save_revisions to authenticated; -- revisions are immutable (no UPDATE)
grant select, insert, update, delete on public.active_sessions to authenticated;

-- 3. Restrict private "saves" storage bucket to 256 KB max and .sav / .png MIME types only
update storage.buckets
   set file_size_limit = 262144,
       allowed_mime_types = array['application/octet-stream', 'image/png']
 where id = 'saves';
