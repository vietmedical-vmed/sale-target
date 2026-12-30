import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { getAllowedOrigin, corsHeaders, json as _json } from "../_shared/cors.ts";
import { signToken } from "../_shared/auth.ts";
import { ghiLanThu, layIp, LOI_KHOA } from "./gioi_han.ts"; // same file as in the other login functions

const TOKEN_TTL_SEC = 2 * 60 * 60;

Deno.serve(async (req) => {
  const _origin = getAllowedOrigin(req);
  const json = (body: unknown, status = 200) => _json(body, status, req);
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders(_origin) });
  if (req.method !== "POST") return json({ ok: false, error: "method" }, 405);

  const secret = Deno.env.get("TOKEN_SECRET");
  if (!secret) return json({ ok: false, error: "config_error" }, 500);

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ ok: false, error: "bad_body" }, 400); }

  const { username, password, newPassword } = body;
  if (!username || !password) return json({ ok: false, error: "missing_credentials" }, 400);

  const db = createClient(
    Deno.env.get("SUPABASE_URL") ?? "",
    (Deno.env.get("SERVICE_KEY") || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")) ?? "",
  );

  const ip = layIp(req);

  // --- Rate limit check ---
  // The attempt is written first and counted afterwards, so requests sent at the same time
  // cannot all pass the limit. A wrong password leaves the row; anything else removes it.
  const attempt = await ghiLanThu(db, String(username), ip);
  if (attempt.khoa) {
    return json({ ok: false, error: "account_locked", message: LOI_KHOA }, 429);
  }

  // --- Fetch user ---
  const { data: user, error } = await db
    .schema("shared").from("users")
    .select("username, role, scope, bu, mien, nhom_san_pham, ho_va_ten, active")
    .eq("username", username as string)
    .maybeSingle();

  if (error) {
    // Server failure, not a wrong password: do not count it towards the lockout.
    await attempt.xoa();
    console.error("users:", error.message);
    return json({ ok: false, error: "Không kiểm tra được mật khẩu, thử lại sau" }, 500);
  }

  // Locked accounts (active = false) get the same "invalid" answer as unknown users.
  if (!user || user.active === false) {
    return json({ ok: false, error: "invalid" }, 401);
  }

  // --- Verify password ---
  // Passwords are checked and set only through shared.kiem_tra_mat_khau / shared.dat_mat_khau;
  // this function never reads a hash.
  const { data: matches, error: checkErr } = await db.schema("shared")
    .rpc("kiem_tra_mat_khau", { p_username: user.username, p_mat_khau: String(password) });
  if (checkErr) {
    // Server failure, not a wrong password: do not count it towards the lockout.
    await attempt.xoa();
    console.error("kiem_tra_mat_khau:", checkErr.message);
    return json({ ok: false, error: "Không kiểm tra được mật khẩu, thử lại sau" }, 500);
  }
  if (matches !== true) {
    return json({ ok: false, error: "invalid" }, 401);
  }

  // --- Successful login ---
  await attempt.xoa();
  await recordSuccess(db, user.username, ip);

  // --- Change password ---
  if (newPassword !== undefined && newPassword !== null && newPassword !== "") {
    if ([...String(newPassword)].length < 8) {
      return json({ ok: false, error: "weak_password" }, 400);
    }
    if (String(newPassword) === String(password)) {
      return json({ ok: false, error: "same_password" }, 400);
    }
    const { error: upErr } = await db.schema("shared")
      .rpc("dat_mat_khau", { p_username: user.username, p_mat_khau: String(newPassword) });
    if (upErr) {
      console.error("dat_mat_khau:", upErr.message);
      return json({ ok: false, error: "update_failed" }, 500);
    }
    return json({ ok: true, changed: true });
  }

  // --- Issue token ---
  const at = Math.floor(Date.now() / 1000);
  const exp = at + TOKEN_TTL_SEC;
  const token = await signToken(
    {
      username: user.username,
      ho_ten: user.ho_va_ten || user.username,
      role: String(user.role || "").toLowerCase(),
      mien: user.mien || "MB",
      bu: user.bu ?? "",
      scope: user.scope ?? "",
      nhom_san_pham: user.nhom_san_pham ?? "",
      exp,
      at,
    },
    secret,
  );

  return json({
    ok: true,
    token,
    username: user.username,
    role: user.role,
    scope: user.scope,
    bu: user.bu,
    nhom_san_pham: user.nhom_san_pham,
    expiresAt: exp,
  });
});

async function recordSuccess(
  db: ReturnType<typeof createClient>,
  username: string,
  ip: string,
) {
  try {
    await db.schema("app_sale").from("login_attempts")
      .insert({ username, success: true, ip: ip || null });
  } catch (_) { /* logging failure is non-fatal */ }
}
