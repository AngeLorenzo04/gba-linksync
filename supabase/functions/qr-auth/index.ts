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

async function sha256Hex(raw: string): Promise<string> {
  const bytes = new TextEncoder().encode(raw);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function randomBase64Url(len = 24): string {
  const buf = new Uint8Array(len);
  crypto.getRandomValues(buf);
  return btoa(String.fromCharCode(...buf))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/, "");
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return json({ error: "method not allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;

  const admin = createClient(supabaseUrl, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const qrTable = admin.from("qr_auth_sessions");

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid json" }, 400);
  }

  const action = String(body.action ?? "");

  // Clean up expired sessions opportunistically
  await qrTable.delete().lt("expires_at", new Date(Date.now() - 60_000).toISOString());

  if (action === "init") {
    // Anti-flood protection: cap concurrent pending QR auth sessions
    const { count: pendingCount } = await qrTable
      .select("id", { count: "exact", head: true })
      .eq("status", "pending");
    if ((pendingCount ?? 0) >= 500) {
      return json({ error: "too many active qr sessions, retry shortly" }, 429);
    }

    const deviceName = String(body.device_name ?? "Desktop").slice(0, 64);
    const platform = String(body.platform ?? "linux").slice(0, 16);
    const challenge = randomBase64Url(24);
    const challengeHash = await sha256Hex(challenge);
    const expiresAt = new Date(Date.now() + 120_000).toISOString();

    const { data, error } = await qrTable
      .insert({
        challenge_hash: challengeHash,
        device_name: deviceName,
        platform,
        status: "pending",
        expires_at: expiresAt,
      })
      .select("id")
      .single();

    if (error || !data) {
      return json({ error: error?.message ?? "failed to create qr session" }, 500);
    }

    const qrPayload = JSON.stringify({
      v: 1,
      t: "qr_auth",
      s: data.id,
      c: challenge,
      srv: supabaseUrl,
      dev: deviceName,
      exp: Date.parse(expiresAt),
    });

    return json(
      {
        session_id: data.id,
        challenge,
        expires_at: expiresAt,
        qr_payload: qrPayload,
      },
      201,
    );
  }

  if (action === "poll") {
    const sessionId = String(body.session_id ?? "");
    const challenge = String(body.challenge ?? "");
    if (!sessionId || !challenge) {
      return json({ error: "session_id and challenge required" }, 400);
    }
    const challengeHash = await sha256Hex(challenge);
    const { data, error } = await qrTable
      .select("id, challenge_hash, status, session_payload, expires_at")
      .eq("id", sessionId)
      .single();

    if (error || !data || data.challenge_hash !== challengeHash) {
      return json({ error: "not found" }, 404);
    }
    if (new Date(data.expires_at).getTime() < Date.now()) {
      await qrTable.update({ status: "expired", session_payload: null }).eq("id", sessionId);
      return json({ status: "expired" }, 410);
    }
    if (data.status === "approved" && data.session_payload) {
      // One-time consumption: wipe stored tokens immediately after delivery
      await qrTable.update({ status: "consumed", session_payload: null }).eq("id", sessionId);
      return json({ status: "approved", ...data.session_payload }, 200);
    }
    return json({ status: data.status }, 200);
  }

  if (action === "approve") {
    const authHeader = req.headers.get("Authorization") ?? "";
    const jwt = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
    if (!jwt) {
      return json({ error: "missing bearer token" }, 401);
    }

    const { data: userRes, error: userErr } = await admin.auth.getUser(jwt);
    if (userErr || !userRes.user?.email) {
      return json({ error: "invalid user token" }, 401);
    }

    const sessionId = String(body.session_id ?? "");
    const challenge = String(body.challenge ?? "");
    if (!sessionId || !challenge) {
      return json({ error: "session_id and challenge required" }, 400);
    }
    const challengeHash = await sha256Hex(challenge);

    const { data: sess, error: sessErr } = await qrTable
      .select("id, challenge_hash, status, expires_at, device_name, platform")
      .eq("id", sessionId)
      .single();

    if (sessErr || !sess) {
      return json({ error: "qr session not found" }, 404);
    }
    if (sess.challenge_hash !== challengeHash || sess.status !== "pending") {
      return json({ error: "qr session already used or invalid challenge" }, 409);
    }
    if (new Date(sess.expires_at).getTime() < Date.now()) {
      await qrTable.update({ status: "expired" }).eq("id", sessionId);
      return json({ error: "qr session expired" }, 410);
    }

    // Mint an independent fresh session for the Desktop device so phone & PC never clash on refresh tokens
    const { data: linkData, error: linkErr } = await admin.auth.admin.generateLink({
      type: "magiclink",
      email: userRes.user.email,
    });
    if (linkErr || !linkData?.properties?.hashed_token) {
      return json({ error: linkErr?.message ?? "failed to mint desktop link" }, 500);
    }

    const anonClient = createClient(supabaseUrl, anonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const { data: verifyData, error: verifyErr } = await anonClient.auth.verifyOtp({
      token_hash: linkData.properties.hashed_token,
      type: "magiclink",
    });
    if (verifyErr || !verifyData.session || !verifyData.user) {
      return json({ error: verifyErr?.message ?? "failed to mint desktop session" }, 500);
    }

    const payload = {
      access_token: verifyData.session.access_token,
      refresh_token: verifyData.session.refresh_token,
      user: {
        id: verifyData.user.id,
        email: verifyData.user.email,
      },
      device: {
        id: crypto.randomUUID(),
        name: sess.device_name,
        platform: sess.platform,
      },
    };

    const { error: updErr } = await qrTable
      .update({ status: "approved", session_payload: payload })
      .eq("id", sessionId)
      .eq("status", "pending");

    if (updErr) {
      return json({ error: updErr.message }, 500);
    }

    return json({ status: "approved", device: payload.device }, 200);
  }

  return json({ error: "unknown action" }, 400);
});
