// IRIS — delete-account Edge Function.
//
// Deletes the caller's own account, or (when the caller's profile is_admin)
// another user's account. Deletes the photo folder in the private bucket, the
// profile row (courses cascade) and finally the Supabase Auth user.
//
// Privileged access uses the built-in SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY
// environment variables that every Supabase project injects into functions.
// No custom secret is required.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.119.2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ??
    Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ?? serviceKey;
  const authHeader = req.headers.get("Authorization") ?? "";

  if (!authHeader.startsWith("Bearer ")) return json({ error: "Not authenticated" }, 401);
  const token = authHeader.replace(/^Bearer\s+/i, "").trim();
  if (!token) return json({ error: "Not authenticated" }, 401);

  // Identify the caller from their own JWT (no persisted session in a function).
  const userClient = createClient(url, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser(token);
  if (userError || !userData.user) return json({ error: "Not authenticated" }, 401);
  const callerId = userData.user.id;

  let targetId = callerId;
  try {
    const body = await req.json();
    if (body && typeof body.user_id === "string" && body.user_id !== callerId) {
      // Only a server-verified admin may delete somebody else.
      const admin = createClient(url, serviceKey, {
        auth: { persistSession: false, autoRefreshToken: false },
      });
      const { data: caller, error } = await admin
        .from("profiles")
        .select("is_admin")
        .eq("id", callerId)
        .maybeSingle();
      if (error) return json({ error: "Lookup failed" }, 500);
      if (!caller?.is_admin) return json({ error: "Forbidden" }, 403);
      targetId = body.user_id;
    }
  } catch {
    // No body / invalid JSON means "delete my own account".
  }

  const admin = createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // 1. Remove every object in the user's photo folder.
  const bucket = "avatars";
  const { data: files } = await admin.storage.from(bucket).list(targetId, { limit: 100 });
  if (files && files.length) {
    await admin.storage.from(bucket).remove(files.map((f) => `${targetId}/${f.name}`));
  }

  // 2. Delete the auth user. profiles.id references auth.users ON DELETE CASCADE,
  //    so the profile and its courses go with it.
  const { error: authDeleteError } = await admin.auth.admin.deleteUser(targetId);
  if (authDeleteError) {
    return json({ error: "Could not delete auth user", detail: authDeleteError.message }, 500);
  }

  // 3. Defensive cleanup in case a profile row outlived its auth user.
  await admin.from("profiles").delete().eq("id", targetId);

  return json({ deleted: targetId });
});
