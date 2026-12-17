import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const DEFAULT_GOOGLE_CLIENT_ID =
  "172993863577-ba2bjc1tgn0v1kk0spgup0sv8md5194m.apps.googleusercontent.com";

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

async function exchangeGoogleCode(params: {
  clientId: string;
  clientSecret: string;
  code: string;
  codeVerifier: string;
  redirectUri: string;
}) {
  const form = new URLSearchParams({
    client_id: params.clientId,
    client_secret: params.clientSecret,
    code: params.code,
    code_verifier: params.codeVerifier,
    redirect_uri: params.redirectUri,
    grant_type: "authorization_code",
  });

  const tokenResp = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: form.toString(),
  });
  const tokenData = await tokenResp.json();
  if (!tokenResp.ok) {
    throw new Error(tokenData.error_description ?? tokenData.error ?? "token exchange failed");
  }
  return tokenData as Record<string, unknown>;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return json({ error: "method not allowed" }, 405);
  }

  const clientId = Deno.env.get("GOOGLE_OAUTH_CLIENT_ID") ?? DEFAULT_GOOGLE_CLIENT_ID;
  const clientSecret = Deno.env.get("GOOGLE_OAUTH_CLIENT_SECRET") ?? "";
  if (!clientSecret) {
    return json({ error: "GOOGLE_OAUTH_CLIENT_SECRET not configured on server" }, 500);
  }

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid json" }, 400);
  }

  const action = String(body.action ?? "");

  if (action === "exchange" || action === "exchange_and_login") {
    const code = String(body.code ?? "");
    const codeVerifier = String(body.code_verifier ?? "");
    const redirectUri = String(body.redirect_uri ?? "");

    if (!code || !codeVerifier || !redirectUri) {
      return json({ error: "code, code_verifier, and redirect_uri are required" }, 400);
    }
    if (!/^http:\/\/(127\.0\.0\.1|localhost):\d+\/callback$/.test(redirectUri)) {
      return json({ error: "invalid loopback redirect_uri" }, 400);
    }

    let tokenData: Record<string, unknown>;
    try {
      tokenData = await exchangeGoogleCode({
        clientId,
        clientSecret,
        code,
        codeVerifier,
        redirectUri,
      });
    } catch (e) {
      return json({ error: e instanceof Error ? e.message : "token exchange failed" }, 400);
    }

    const googleAccessToken = String(tokenData.access_token ?? "");
    const googleRefreshToken = String(tokenData.refresh_token ?? "");
    const expiresIn = Number(tokenData.expires_in ?? 3500);
    const idToken = String(tokenData.id_token ?? "");

    let email = "";
    let displayName = "";
    let emailVerified = false;

    // Verify Google ID token cryptographically via Google tokeninfo when present
    if (idToken) {
      const infoResp = await fetch(
        `https://oauth2.googleapis.com/tokeninfo?id_token=${encodeURIComponent(idToken)}`,
      );
      if (infoResp.ok) {
        const info = await infoResp.json();
        if (String(info.aud ?? "") === clientId) {
          email = String(info.email ?? "");
          displayName = String(info.name ?? "");
          emailVerified = String(info.email_verified ?? "") === "true";
        }
      }
    }

    // Fallback to Drive about endpoint for display email when only Drive scope was requested
    if (!email && googleAccessToken) {
      try {
        const aboutResp = await fetch(
          "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,displayName)",
          { headers: { Authorization: `Bearer ${googleAccessToken}` } },
        );
        if (aboutResp.ok) {
          const about = await aboutResp.json();
          email = String(about?.user?.emailAddress ?? "");
          displayName = displayName || String(about?.user?.displayName ?? "");
        }
      } catch (_) {}
    }

    const drivePayload = {
      access_token: googleAccessToken,
      refresh_token: googleRefreshToken,
      expires_in: expiresIn,
      email,
      display_name: displayName,
    };

    if (action === "exchange") {
      return json(drivePayload);
    }

    // action === "exchange_and_login": mint or link a real Supabase Auth session for this verified Google user
    if (!email || !emailVerified) {
      return json(
        { error: "Verified Google email required to sign in (missing openid/email scope)." },
        401,
      );
    }

    const deviceName = String(body.device_name ?? "Desktop").slice(0, 64);
    const platform = String(body.platform ?? "other").slice(0, 16);

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;

    const admin = createClient(supabaseUrl, serviceKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    // Try generating a magic link for existing user; if user doesn't exist yet, auto-create confirmed user
    let { data: linkData, error: linkErr } = await admin.auth.admin.generateLink({
      type: "magiclink",
      email,
    });

    if (linkErr || !linkData?.properties?.hashed_token) {
      const { error: createErr } = await admin.auth.admin.createUser({
        email,
        email_confirm: true,
        user_metadata: {
          full_name: displayName,
          auth_provider: "google",
        },
      });
      if (createErr && !createErr.message.toLowerCase().includes("already")) {
        return json({ error: `failed to create account: ${createErr.message}` }, 500);
      }
      const retry = await admin.auth.admin.generateLink({
        type: "magiclink",
        email,
      });
      linkData = retry.data;
      linkErr = retry.error;
    }

    if (linkErr || !linkData?.properties?.hashed_token) {
      return json({ error: linkErr?.message ?? "failed to mint Supabase session link" }, 500);
    }

    const anonClient = createClient(supabaseUrl, anonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const { data: verifyData, error: verifyErr } = await anonClient.auth.verifyOtp({
      token_hash: linkData.properties.hashed_token,
      type: "magiclink",
    });
    if (verifyErr || !verifyData.session || !verifyData.user) {
      return json({ error: verifyErr?.message ?? "failed to verify Supabase session" }, 500);
    }

    return json({
      drive: drivePayload,
      supabase: {
        access_token: verifyData.session.access_token,
        refresh_token: verifyData.session.refresh_token,
        user: {
          id: verifyData.user.id,
          email: verifyData.user.email,
        },
        device: {
          id: crypto.randomUUID(),
          name: deviceName,
          platform,
        },
      },
    });
  }

  if (action === "refresh") {
    const refreshToken = String(body.refresh_token ?? "");
    if (!refreshToken) {
      return json({ error: "refresh_token required" }, 400);
    }

    const params = new URLSearchParams({
      client_id: clientId,
      client_secret: clientSecret,
      refresh_token: refreshToken,
      grant_type: "refresh_token",
    });

    const tokenResp = await fetch("https://oauth2.googleapis.com/token", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: params.toString(),
    });
    const tokenData = await tokenResp.json();
    if (!tokenResp.ok) {
      return json(
        { error: tokenData.error_description ?? tokenData.error ?? "token refresh failed" },
        tokenResp.status,
      );
    }

    return json({
      access_token: tokenData.access_token,
      expires_in: tokenData.expires_in ?? 3500,
    });
  }

  return json({ error: "unknown action" }, 400);
});
