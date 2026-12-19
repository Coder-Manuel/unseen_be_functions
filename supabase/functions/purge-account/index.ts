// Permanently deletes one account whose 30-day deletion grace period has
// passed. Internal: called by dispatch_account_purges (daily cron) with an
// UNSEEN_FN_KEY-signed token. Safe to call again: each step skips what is
// already gone.
import "@supabase/functions-js/edge-runtime.d.ts";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { ServiceAuthMiddleware } from "shared";

const GRACE_MS = 30 * 24 * 60 * 60 * 1000;

async function avatarPaths(supabase: SupabaseClient, userId: string) {
  const bucket = supabase.storage.from("avatars");
  const { data: entries, error } = await bucket.list(userId, { limit: 1000 });
  if (error) throw error;

  const paths: string[] = [];
  for (const entry of entries ?? []) {
    const path = `${userId}/${entry.name}`;
    if (entry.id) {
      paths.push(path);
      continue;
    }
    const { data: files, error: folderErr } = await bucket.list(path, {
      limit: 1000,
    });
    if (folderErr) throw folderErr;
    paths.push(...(files ?? []).map((f) => `${path}/${f.name}`));
  }
  return paths;
}

Deno.serve((r) =>
  ServiceAuthMiddleware(r, async (req) => {
    let userId: string | undefined;
    try {
      ({ user_id: userId } = await req.json());
    } catch {
      return Response.json({ error: "Invalid JSON body" }, { status: 400 });
    }
    if (!userId) {
      return Response.json({ error: "user_id is required" }, { status: 400 });
    }

    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );

    const { data: user, error: userErr } = await supabase
      .from("users")
      .select("deletion_requested_at")
      .eq("id", userId)
      .maybeSingle();
    if (userErr) {
      return Response.json({ error: userErr.message }, { status: 500 });
    }
    const requestedAt = user?.deletion_requested_at;
    if (!requestedAt || Date.now() - Date.parse(requestedAt) < GRACE_MS) {
      return Response.json({ status: "not_due" });
    }

    try {
      const paths = await avatarPaths(supabase, userId);
      if (paths.length) {
        const { error } = await supabase.storage.from("avatars").remove(paths);
        if (error) throw error;
      }

      const { error: authErr } = await supabase.auth.admin.deleteUser(userId);
      if (authErr && authErr.status !== 404) throw authErr;

      const { error: deleteErr } = await supabase
        .from("users")
        .delete()
        .eq("id", userId);
      if (deleteErr) throw deleteErr;
    } catch (e) {
      return Response.json({ error: String(e) }, { status: 500 });
    }

    return Response.json({ status: "purged" });
  })
);
