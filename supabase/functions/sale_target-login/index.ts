import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { getAllowedOrigin, corsHeaders, json as _json } from "../_shared/cors.ts";
import { signToken } from "../_shared/auth.ts";

const MAX_ATTEMPTS = 5;      // username × IP
const MAX_PER_USER = 20;     // username, mọi IP
const MAX_PER_IP = 50;       // IP, mọi username (cả văn phòng có thể chung 1 IP NAT)
const LOCKOUT_WINDOW_SEC = 15 * 60;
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

  const ip = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() || "";

  // --- Rate limit check ---
  // Trước đây chỉ khoá theo username: ai biết tên đăng nhập của người khác gõ sai 5 lần là
  // khoá được họ 15 phút. Nay:
  //  - username × IP sai >= MAX_ATTEMPTS → khoá cặp đó (người dùng thật ở IP khác vẫn vào);
  //  - username sai >= MAX_PER_USER từ mọi IP → khoá tài khoản (chặn dò mật khẩu rải IP);
  //  - IP sai >= MAX_PER_IP với mọi username → khoá IP (chặn dò rải nhiều tài khoản).
  // IP lấy từ x-forwarded-for; client có thể giả phần đầu header, nên ngưỡng theo username
  // vẫn là chốt chặn cuối.
  const since = new Date(Date.now() - LOCKOUT_WINDOW_SEC * 1000).toISOString();
  const fails = (col: "username" | "ip" | "pair") => {
    let q = db.schema("app_sale").from("login_attempts")
      .select("id", { count: "exact", head: true })
      .eq("success", false)
      .gte("attempted_at", since);
    if (col !== "ip") q = q.eq("username", username as string);
    if (col !== "username") q = ip ? q.eq("ip", ip) : q.is("ip", null);
    return q.then((r) => r.count ?? 0, () => 0);
  };
  const [pairFails, userFails, ipFails] = await Promise.all([
    fails("pair"), fails("username"), ip ? fails("ip") : Promise.resolve(0),
  ]);
  if (pairFails >= MAX_ATTEMPTS || userFails >= MAX_PER_USER || ipFails >= MAX_PER_IP) {
    return json({
      ok: false,
      error: "account_locked",
      message: "Đăng nhập sai quá nhiều lần. Thử lại sau 15 phút.",
    }, 429);
  }

  // --- Fetch user ---
  const { data: user, error } = await db
    .schema("shared").from("users")
    .select("username, role, scope, bu, mien, nhom_san_pham, ho_va_ten, active")
    .eq("username", username as string)
    .maybeSingle();

  // Locked accounts (active = false) get the same "invalid" answer as unknown users.
  if (error || !user || user.active === false) {
    await recordAttempt(db, username as string, false, ip);
    return json({ ok: false, error: "invalid" }, 401);
  }

  // --- Verify password ---
  // Passwords are checked and set only through shared.kiem_tra_mat_khau / shared.dat_mat_khau;
  // this function never reads a hash.
  const { data: matches, error: checkErr } = await db.schema("shared")
    .rpc("kiem_tra_mat_khau", { p_username: user.username, p_mat_khau: String(password) });
  if (checkErr) {
    // Server failure, not a wrong password: do not count it towards the lockout.
    console.error("kiem_tra_mat_khau:", checkErr.message);
    return json({ ok: false, error: "Không kiểm tra được mật khẩu, thử lại sau" }, 500);
  }
  if (matches !== true) {
    await recordAttempt(db, user.username, false, ip);
    return json({ ok: false, error: "invalid" }, 401);
  }

  // --- Successful login ---
  await recordAttempt(db, user.username, true, ip);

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

async function recordAttempt(
  db: ReturnType<typeof createClient>,
  username: string,
  success: boolean,
  ip: string,
) {
  try {
    await db.schema("app_sale").from("login_attempts")
      .insert({ username, success, ip: ip || null });
  } catch (_) { /* logging failure is non-fatal */ }
}
