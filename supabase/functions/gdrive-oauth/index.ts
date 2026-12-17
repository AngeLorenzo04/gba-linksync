import "jsr:@supabase/functions-js/edge-runtime.d.ts";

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

  if (action === "exchange") {
    const code = String(body.code ?? "");
    const codeVerifier = String(body.code_verifier ?? "");
    const redirectUri = String(body.redirect_uri ?? "");

    if (!code || !codeVerifier || !redirectUri) {
      return json({ error: "code, code_verifier, and redirect_uri are required" }, 400);
    }
    if (!/^http:\/\/(127\.0\.0\.1|localhost):\d+\/callback$/.test(redirectUri)) {
      return json({ error: "invalid loopback redirect_uri" }, 400);
    }

    const params = new URLSearchParams({
      client_id: clientId,
      client_secret: clientSecret,
      code,
      code_verifier: codeVerifier,
      redirect_uri: redirectUri,
      grant_type: "authorization_code",
    });

    const tokenResp = await fetch("https://oauth2.googleapis.com/token", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: params.toString(),
    });
    const tokenData = await tokenResp.json();
    if (!tokenResp.ok) {
      return json(
        { error: tokenData.error_description ?? tokenData.error ?? "token exchange failed" },
        tokenResp.status,
      );
    }

    let email = "";
    let displayName = "";
    try {
      const aboutResp = await fetch(
        "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,displayName)",
        { headers: { Authorization: `Bearer ${tokenData.access_token}` } },
      );
      if (aboutResp.ok) {
        const about = await aboutResp.json();
        email = String(about?.user?.emailAddress ?? "");
        displayName = String(about?.user?.displayName ?? "");
      }
    } catch (_) {
      // Non-fatal: email is cosmetic
    }

    return json({
      access_token: tokenData.access_token,
      refresh_token: tokenData.refresh_token ?? "",
      expires_in: tokenData.expires_in ?? 3500,
      email,
      display_name: displayName,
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
