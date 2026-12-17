import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return json({ error: "method not allowed" }, 405);
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  const jwt = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
  if (!jwt) {
    return json({ error: "missing bearer token" }, 401);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const admin = createClient(supabaseUrl, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });

  const { data: userRes, error: userErr } = await admin.auth.getUser(jwt);
  if (userErr || !userRes.user) {
    return json({ error: "invalid or expired token" }, 401);
  }
  const uid = userRes.user.id;

  // 1. Delete all Storage objects stored under `<uid>/...` in the private `saves` bucket
  try {
    const { data: revRows } = await admin
      .from("save_revisions")
      .select("sav_blob_key, screenshot_blob_key")
      .eq("user_id", uid);

    const keys = new Set<string>();
    for (const r of revRows ?? []) {
      if (r.sav_blob_key) keys.add(String(r.sav_blob_key));
      if (r.screenshot_blob_key) keys.add(String(r.screenshot_blob_key));
    }

    // Also sweep any folders under `<uid>/` in case of orphan files
    const { data: folders } = await admin.storage.from("saves").list(uid, { limit: 200 });
    for (const f of folders ?? []) {
      if (f.id === null) {
        const { data: files } = await admin.storage
          .from("saves")
          .list(`${uid}/${f.name}`, { limit: 1000 });
        for (const item of files ?? []) {
          keys.add(`${uid}/${f.name}/${item.name}`);
        }
      } else {
        keys.add(`${uid}/${f.name}`);
      }
    }

    const keyList = Array.from(keys);
    for (let i = 0; i < keyList.length; i += 100) {
      await admin.storage.from("saves").remove(keyList.slice(i, i + 100));
    }
  } catch (_) {
    // Proceed with auth user deletion even if storage cleanup had nothing to remove
  }

  // 2. Permanently delete auth user (cascades games, branches, save_revisions, active_sessions)
  const { error: delErr } = await admin.auth.admin.deleteUser(uid);
  if (delErr) {
    return json({ error: delErr.message }, 500);
  }

  return json({ status: "deleted", user_id: uid }, 200);
});
