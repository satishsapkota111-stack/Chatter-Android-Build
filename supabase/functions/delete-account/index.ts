import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: Record<string, unknown>, status = 200) {
  return Response.json(body, { status, headers: corsHeaders });
}

function tokenClaims(token: string): Record<string, unknown> | null {
  try {
    const part = token.split(".")[1];
    if (!part) return null;
    const normalized = part.replace(/-/g, "+").replace(/_/g, "/");
    return JSON.parse(atob(normalized.padEnd(Math.ceil(normalized.length / 4) * 4, "=")));
  } catch {
    return null;
  }
}

async function removeProfilePhotos(admin: ReturnType<typeof createClient>, userId: string) {
  const bucket = admin.storage.from("profile-photos");
  const pageSize = 500;
  // Read from offset zero after each removal; a growing offset can skip objects
  // because deleting each page shrinks the remaining list.
  while (true) {
    const { data, error } = await bucket.list(userId, { limit: pageSize, offset: 0 });
    if (error) throw new Error("Profile photo cleanup failed: " + error.message);
    const names = (data ?? [])
      .filter((item) => item.id !== null)
      .map((item) => userId + "/" + item.name);
    if (names.length === 0) break;
    const { error: removeError } = await bucket.remove(names);
    if (removeError) throw new Error("Profile photo cleanup failed: " + removeError.message);
  }
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json({ error: "Method not allowed." }, 405);

  try {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) return json({ error: "Authentication required." }, 401);

    const url = Deno.env.get("SUPABASE_URL");
    const publishableKeys = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
    const legacyAnon = Deno.env.get("SUPABASE_ANON_KEY");
    const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
    const legacyServiceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!url) return json({ error: "Server configuration is incomplete." }, 503);

    const publishable = publishableKeys ? JSON.parse(publishableKeys).default : legacyAnon;
    const secret = secretKeys ? JSON.parse(secretKeys).default : legacyServiceRole;
    if (!publishable || !secret) return json({ error: "Server configuration is incomplete." }, 503);

    const accessToken = authorization.slice("Bearer ".length);
    const userClient = createClient(url, publishable, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData, error: userError } = await userClient.auth.getUser(accessToken);
    const user = userData.user;
    if (userError || !user) return json({ error: "Invalid session." }, 401);
    if (!user.email || !user.email_confirmed_at) {
      return json({ error: "A verified email address is required." }, 403);
    }

    // Require a recently verified password-recovery OTP, not an old login session.
    const claims = tokenClaims(accessToken);
    const now = Math.floor(Date.now() / 1000);
    const issuedAt = typeof claims?.iat === "number" ? claims.iat : 0;
    const methods = Array.isArray(claims?.amr) ? claims.amr as Array<Record<string, unknown>> : [];
    const latestMethod = methods[0];
    const recoveryAt = typeof latestMethod?.timestamp === "number" ? latestMethod.timestamp : 0;
    if (
      issuedAt <= 0 ||
      issuedAt > now + 30 ||
      now - issuedAt > 300 ||
      latestMethod?.method !== "recovery" ||
      recoveryAt <= 0 ||
      recoveryAt > now + 30 ||
      now - recoveryAt > 300
    ) {
      return json({ error: "A fresh email recovery code is required before account deletion." }, 401);
    }

    const admin = createClient(url, secret, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    // Storage objects do not cascade with auth.users. Remove every profile
    // photo first; if cleanup fails, keep the account intact and report failure.
    try {
      await removeProfilePhotos(admin, user.id);
    } catch (error) {
      console.error("delete-account: profile photo cleanup failed:", error);
      return json({ error: "Profile photo cleanup failed. Your account was not deleted; please retry." }, 409);
    }

    const { error: deleteError } = await admin.auth.admin.deleteUser(user.id);
    if (deleteError) {
      console.error("delete-account: Supabase rejected account deletion:", deleteError.message);
      return json({ error: "Account deletion could not be completed. Please retry or contact support." }, 409);
    }

    return json({ deleted: true });
  } catch (error) {
    console.error("delete-account failed:", error);
    return json({ error: "Account deletion failed safely. No success was reported." }, 500);
  }
});
