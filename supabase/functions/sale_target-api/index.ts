import { getAllowedOrigin, corsHeaders, json as _json } from "../_shared/cors.ts";
import { verifyToken, signToken } from "../_shared/auth.ts";
import { COL, FIELDS, EDITABLE, ADMIN_EDITABLE, MANAGER_EDITABLE, LAP_EDITABLE, DEMO_BU, PAGE, onlyMonths } from "./config.ts";
import { thangCuaNam, chonNam, laMaNam, loiSuaTheoNam } from "./nam.ts";
import { applyScope, scopeParams, readScopeParams, parseGroups, mienScope, auditScopeParams } from "./scope.ts";
import {
  admin, getRev, writeAuditLog, diaBanErr, kiemTraPsThemDiaBan,
  psInfo, buForPs, mienForPs,
  fetchAll, namCuaRequest, dsNam, namHienThi, docDongTheoId, loiGhiNamKhoa, fetchOopClassify, fetchQuotaThau, absorbOop,
  applyScopeTombstone, taoDotTuThangThau, kiemTraThangHieuLuc,
  BU_GIA_DANH_MUC, giaDanhMucCttm, giaDanhMuc, fetchPaged, bumpEpoch, chonMaSanPham,
} from "./helpers.ts";

const QUIET_ACTIONS = new Set(["getChanges", "getRev"]);

Deno.serve(async (req) => {
  const _origin = getAllowedOrigin(req);
  const requestId = crypto.randomUUID().slice(0, 8);
  const t0 = Date.now();
  let _action = "";
  let _user = "";
  let _role = "";
  const json = (body: Record<string, unknown>, status = 200) => {
    // Poll thành công (client gọi mỗi 45s/tab) không ghi log — chiếm phần lớn Log Ingestion.
    if (_action && !(status < 400 && QUIET_ACTIONS.has(_action))) {
      console.log(JSON.stringify({
        requestId, action: _action, user: _user, role: _role,
        status, duration: Date.now() - t0,
      }));
    }
    return _json({ ...body, requestId }, status, req);
  };
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders(_origin) });
  if (req.method !== "POST") return json({ ok: false, error: "method" }, 405);

  const secret = Deno.env.get("TOKEN_SECRET");
  if (!secret) return json({ ok: false, error: "config_error" }, 500);

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ ok: false, error: "bad_body" }, 400); }

  const { action, token, payload = {} } = body;
  _action = String(action || "");
  const sess = await verifyToken(token as string, secret);
  if (!sess) return json({ ok: false, error: "unauthorized" }, 401);
  sess.r = String(sess.r || "").toLowerCase();
  _user = sess.u;
  _role = sess.r;

  const db = admin();
  // Token còn hạn chưa đủ: tài khoản bị khoá (shared.users.active = false) phải mất quyền ngay,
  // và quyền (role / scope / BU / miền / nhóm SP) lấy theo shared.users HIỆN TẠI chứ không theo
  // claim lúc đăng nhập — admin đổi quyền là có hiệu lực ở request kế tiếp, kể cả khi client
  // cứ refreshToken liên tục.
  const { data: dbUser, error: userErr } = await db.schema("shared").from("users")
    .select("active, role, scope, bu, mien, nhom_san_pham, ho_va_ten")
    .eq("username", sess.u).maybeSingle();
  if (userErr) return json({ ok: false, error: "server_error" }, 500);
  if (!dbUser || dbUser.active === false) return json({ ok: false, error: "unauthorized" }, 401);
  sess.r = String(dbUser.role || "").toLowerCase();
  sess.s = dbUser.scope ?? "";
  sess.b = dbUser.bu ?? "";
  sess.m = dbUser.mien || "MB";
  sess.g = dbUser.nhom_san_pham ?? "";
  sess.n = dbUser.ho_va_ten || sess.u;
  _role = sess.r;
  const canEdit = ["admin", "ps", "manager", "area_manager"].includes(sess.r);

  try {
    if (action === "ping") {
      return json({
        ok: true, role: sess.r, scope: sess.s, bu: sess.b, username: sess.u,
        ho_ten: sess.n || sess.u, nhom_san_pham: sess.g || "",
      });
    }

    if (action === "refreshToken") {
      const now = Math.floor(Date.now() / 1000);
      const remaining = sess.exp - now;
      if (remaining < 0) return json({ ok: false, error: "expired" }, 401);
      // Phiên tối đa MAX_SESSION_SEC kể từ lúc đăng nhập (claim `at`), dù client refresh liên
      // tục. Token cũ chưa có `at` → tính từ lần refresh này.
      const MAX_SESSION_SEC = 24 * 60 * 60;
      const at = sess.at || now;
      if (now - at > MAX_SESSION_SEC) return json({ ok: false, error: "expired" }, 401);
      const exp = Math.min(now + 2 * 60 * 60, at + MAX_SESSION_SEC);
      const newToken = await signToken({
        username: sess.u, ho_ten: sess.n, role: sess.r,
        mien: sess.m, bu: sess.b, scope: sess.s,
        nhom_san_pham: sess.g, exp, at,
      }, secret);
      return json({ ok: true, token: newToken, expiresAt: exp });
    }

    if (action === "getData") {
      const nams = await namHienThi(db, sess, await dsNam(db));
      const fy = chonNam(payload && payload.fy, nams);
      if (!fy) return json({ ok: false, error: "nam_khong_ton_tai" }, 400);
      // Chốt rev TRƯỚC khi đọc dòng: mọi thay đổi commit sau mốc này có rev lớn hơn nên lần
      // getChanges sau sẽ nhận; đọc rev song song/sau thì có thể nhảy qua dòng chưa đọc kịp.
      const rev = await getRev(db, sess, payload);
      const [allRows, classMap, cfgRows, quotaThau, maxDocDateRes] = await Promise.all([
        fetchAll(db, sess, payload, thangCuaNam(fy)),
        fetchOopClassify(db, sess, payload).catch(() => new Map()),
        db.schema("shared").from("app_config").select("key, value").then(r => r.data || []),
        fetchQuotaThau(db, sess, { ...payload, fy }).catch(() => ({ dots: [], quotas: [] })),
        db.schema("app_sale").from("hoa_don_bovattu")
          .select("ngay_tai_lieu")
          .order("ngay_tai_lieu", { ascending: false })
          .limit(1)
          .then(r => (r.data && r.data[0]?.ngay_tai_lieu) || null)
          .catch(() => null),
      ]);
      const cfg: Record<string, unknown> = {};
      for (const r of cfgRows) cfg[r.key] = r.value;
      const dbRows: Record<string, unknown>[] = [];
      const oopDbRows: Record<string, unknown>[] = [];
      for (const r of allRows) {
        if (r[COL.oop]) oopDbRows.push(r);
        else dbRows.push(r);
      }
      const mapRow = (r: Record<string, unknown>) => FIELDS.map((f) => {
        const v = r[COL[f]];
        return v === null || v === undefined ? "" : v;
      });
      const rows = dbRows.map(mapRow);
      const rowNums = dbRows.map((r) => r.id);
      const rowRevs = dbRows.map((r) => Number(r._rev) || 0);
      const oopRows = oopDbRows.map(mapRow);
      const oopMeta = oopDbRows.map((r) => {
        const c = classMap.get(r.id);
        return { ly_do: c?.ly_do || "", ps_dia_ban: c?.ps_dia_ban || "" };
      });
      const oopRowNums = oopDbRows.map((r) => r.id);
      const oopRowRevs = oopDbRows.map((r) => Number(r._rev) || 0);
      return json({
        ok: true, fy, nams, fields: FIELDS, rows, rowNums, rowRevs,
        oopRows, oopMeta, oopRowNums, oopRowRevs, rev,
        dots: quotaThau.dots, quotas: quotaThau.quotas,
        role: sess.r, scope: sess.s, bu: sess.b, username: sess.u,
        config: cfg, maxDocDate: maxDocDateRes,
      });
    }

    if (action === "getRev") {
      return json({ ok: true, rev: await getRev(db, sess, payload) });
    }

    // Đồng bộ delta. _rev lấy từ sequence lúc GHI nhưng chỉ thấy được lúc COMMIT, nên
    // một transaction lấy rev nhỏ mà commit muộn sẽ lọt qua con trỏ của client. Chống:
    //  - đọc lùi REV_LOOKBACK rev trước con trỏ (client bỏ dòng đã biết _rev) — đủ cho
    //    transaction ngắn (sửa ô, thêm SP, địa bàn);
    //  - maxRev = rev lớn nhất trong chính các dòng trả về, không query getRev riêng sau đó;
    //  - transaction dài (đồng bộ thực hiện ~50 s, ghi hàng nghìn dòng) tăng
    //    app_config.sale_target_epoch → client thấy epoch đổi thì tải lại toàn bộ.
    if (action === "getChanges") {
      const fy = await namCuaRequest(db, payload);
      if (!fy) return json({ ok: false, error: "nam_khong_ton_tai" }, 400);
      const months = thangCuaNam(fy);
      const REV_LOOKBACK = 500;
      const sinceRev = Number(payload.sinceRev) || 0;
      const fromRev = Math.max(0, sinceRev - REV_LOOKBACK);
      const cols = FIELDS.map((f) => COL[f]).join(",") + ",id,_rev";
      const epochP = db.schema("shared").from("app_config")
        .select("value").eq("key", "sale_target_epoch").maybeSingle()
        .then((r) => (r.data ? r.data.value : null), () => null);
      const changed: Record<string, unknown>[] = [];
      for (let from = 0; ; from += PAGE) {
        let q = db.schema("shared").from("sale_target").select(cols)
          .gt("_rev", fromRev)
          .order("_rev", { ascending: true })
          .range(from, from + PAGE - 1);
        q = onlyMonths(applyScope(q, sess, payload), months);
        const { data, error } = await q;
        if (error) throw new Error(error.message);
        changed.push(...(data || []));
        if (!data || data.length < PAGE) break;
      }
      const deleted: number[] = [];
      let maxRev = sinceRev;
      for (const r of changed) maxRev = Math.max(maxRev, Number(r._rev) || 0);
      for (let from = 0; ; from += PAGE) {
        let q = db.schema("app_sale").from("sale_target_tombstone")
          .select("id, _rev")
          .gt("_rev", fromRev)
          .order("_rev", { ascending: true })
          .range(from, from + PAGE - 1);
        q = applyScopeTombstone(q, sess, payload);
        const { data, error } = await q;
        if (error) throw new Error(error.message);
        for (const d of (data || []) as Record<string, unknown>[]) {
          deleted.push(d.id as number);
          maxRev = Math.max(maxRev, Number(d._rev) || 0);
        }
        if (!data || data.length < PAGE) break;
      }
      // Client chỉ dùng dòng OOP để biết phải tải lại danh sách OOP (getOop tự phân loại),
      // nên không chạy classify (~1 s) ở đây; oopMeta để rỗng.
      const mapRow = (r: Record<string, unknown>) => FIELDS.map((f) => {
        const v = r[COL[f]];
        return v === null || v === undefined ? "" : v;
      });
      const dbRows = changed.filter((r) => !r[COL.oop]);
      const oopDbRows = changed.filter((r) => r[COL.oop]);
      return json({
        ok: true,
        rows: dbRows.map(mapRow),
        rowNums: dbRows.map((r) => r.id),
        rowRevs: dbRows.map((r) => Number(r._rev) || 0),
        oopRows: oopDbRows.map(mapRow),
        oopMeta: [],
        oopRowNums: oopDbRows.map((r) => r.id),
        oopRowRevs: oopDbRows.map((r) => Number(r._rev) || 0),
        deleted,
        maxRev,
        epoch: await epochP,
      });
    }

    if (action === "getQuotaThau") {
      const fy = await namCuaRequest(db, payload);
      if (!fy) return json({ ok: false, error: "nam_khong_ton_tai" }, 400);
      const { dots, quotas } = await fetchQuotaThau(db, sess, { ...payload, fy });
      return json({ ok: true, dots, quotas });
    }

    // Contract links of one product group (Quota thầu popup + round bar). Same scope
    // as getQuotaThau: the RPC only returns links of quota the session can see.
    if (action === "getHopDongNhom") {
      const fy = String(payload.fy || "").trim();
      const ps = String(payload.ps || "").trim();
      if (!fy || !ps) return json({ ok: false, error: "thieu_tham_so" }, 400);
      const { data, error } = await db.rpc("get_quota_hop_dong_nhom", {
        p_fy: fy,
        p_ps_nhom: ps,
        p_cust: String(payload.custId ?? ""),
        p_grp: String(payload.grp ?? ""),
        ...readScopeParams(sess, payload),
      });
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "getCatalog") {
      const catalog: Record<string, unknown>[] = [];
      const seen = new Set<string>();
      for (let from = 0; ; from += PAGE) {
        const { data, error } = await db.schema("shared").from("dm_bo_vat_tu_mapping")
          .select("bu, nhom_san_pham, bo_vat_tu, san_pham, ma_bo_vat_tu, ma_san_pham")
          .order("id", { ascending: true })
          .range(from, from + PAGE - 1);
        if (error) throw new Error(error.message);
        if (!data || data.length === 0) break;
        for (const c of data) {
          const key = `${c.nhom_san_pham || ""}||${c.bo_vat_tu || ""}||${c.san_pham || ""}`;
          if (seen.has(key)) continue;
          seen.add(key);
          catalog.push({
            bu: c.bu || '',
            grp: c.nhom_san_pham, mset: c.bo_vat_tu, prod: c.san_pham,
            maBvt: c.ma_bo_vat_tu || '', maSp: c.ma_san_pham || '',
          });
        }
        if (data.length < PAGE) break;
      }
      // SP của BU CTTM & CTUT kèm đơn giá danh mục (giaDm) để màn thêm SP gợi ý đúng giá
      // addProduct/addProducts sẽ ghi. BU khác: chỉ vật tư riêng lẻ có giá gợi ý (giaGoiY)
      // từ dm_vat_tu, người dùng vẫn sửa được. Mapping lưu nhãn BU dài ("CTTM & CTUT")
      // → tra bu_code qua dm_ps.
      const { data: psBu } = await db.schema("shared").from("dm_ps")
        .select("bu, bu_code").not("bu_code", "is", null).limit(2000);
      const buCodeOf = new Map<string, string>();
      for (const r of psBu || []) {
        if (r.bu && r.bu_code && !buCodeOf.has(String(r.bu))) buCodeOf.set(String(r.bu), String(r.bu_code));
      }
      const giaTheoBu = new Map<string, (sp: unknown, ma: unknown) => number | null>();
      for (const c of catalog) {
        const code = buCodeOf.get(String(c.bu));
        if (!code) continue;
        const cttm = code === BU_GIA_DANH_MUC;
        if (!cttm && !/^vật tư riêng lẻ/i.test(String(c.mset || "").trim())) continue;
        let tra = giaTheoBu.get(code);
        if (!tra) giaTheoBu.set(code, tra = await giaDanhMuc(db, code));
        const g = tra(c.prod || "", c.maSp || null);
        if (g === null) continue;
        if (cttm) c.giaDm = g;
        else c.giaGoiY = g;
      }
      // Mã bộ vật tư chuẩn (dm_bo_vat_tu): bảng Chi tiết hiển thị mã này cho dòng là bộ
      // (SP = tên bộ, không có trong mapping) và cho SP thuộc bộ không phải vật tư riêng lẻ.
      const { data: bvt, error: bvtErr } = await db.schema("shared").from("dm_bo_vat_tu")
        .select("bo_vat_tu, ma_bo_vat_tu").limit(5000);
      if (bvtErr) throw new Error(bvtErr.message);
      const boVatTu = (bvt || [])
        .filter((r) => r.bo_vat_tu && r.ma_bo_vat_tu)
        .map((r) => ({ mset: String(r.bo_vat_tu), ma: String(r.ma_bo_vat_tu) }));
      return json({ ok: true, catalog, boVatTu });
    }

    if (action === "getCustomers") {
      const out: { custId: string; cust: string; alias: string; loaiBv: string; truSo?: string; soChiNhanh?: number }[] = [];
      // Chi nhánh đang gộp về trụ sở (ánh xạ còn hiệu lực đến nay): ẩn khỏi ô chọn KH.
      const thangNay = new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 7);
      const truSoCua = new Map<string, string>();
      const soCn = new Map<string, number>();
      {
        const { data, error } = await db.schema("app_sale").from("kh_tru_so")
          .select("ma_kh_con, ma_kh_cha, tu_thang, den_thang");
        // bảng chưa có (migration chưa chạy) -> coi như không có ánh xạ
        if (!error) {
          for (const g of data || []) {
            if (g.den_thang && g.den_thang < thangNay) continue;
            truSoCua.set(g.ma_kh_con, g.ma_kh_cha);
            soCn.set(g.ma_kh_cha, (soCn.get(g.ma_kh_cha) || 0) + 1);
          }
        }
      }
      for (let from = 0; ; from += PAGE) {
        const { data, error } = await db.schema("shared").from("dm_khach_hang")
          .select("customer_id, customer_name, customer_alias, type_lvl2")
          .order("customer_id", { ascending: true })
          .range(from, from + PAGE - 1);
        if (error) throw new Error(error.message);
        if (!data || data.length === 0) break;
        for (const c of data) {
          // type_lvl2 là Công/Tư cho bệnh viện; cột có lẫn giá trị rác (chức danh, tên NCC) nên chỉ nhận 2 giá trị này.
          const t = String(c.type_lvl2 ?? "").trim();
          out.push({
            custId: c.customer_id ?? "",
            cust: c.customer_name ?? "",
            alias: String(c.customer_alias ?? "").trim(),
            loaiBv: t === "Công" || t === "Tư" ? t : "",
            ...(truSoCua.has(c.customer_id) ? { truSo: truSoCua.get(c.customer_id) } : {}),
            ...(soCn.has(c.customer_id) ? { soChiNhanh: soCn.get(c.customer_id) } : {}),
          });
        }
        if (data.length < PAGE) break;
      }
      const customers = out.filter((c) => c.cust || c.custId);
      return json({ ok: true, customers });
    }

    // Phần thông tin KH chỉ thẻ chi tiết ở màn Địa bàn cần (địa chỉ dài, không nhét vào getCustomers).
    if (action === "getThongTinKh") {
      const custId = String(payload.custId || "").trim();
      if (!custId) return json({ ok: false, error: "thieu_du_lieu" }, 400);
      const { data, error } = await db.schema("shared").from("dm_khach_hang")
        .select("address, type_lvl1, area").eq("customer_id", custId).limit(1);
      if (error) throw new Error(error.message);
      const k = (data || [])[0];
      const chu = (v: unknown) => String(v ?? "").trim();
      return json({ ok: true, kh: k ? { diaChi: chu(k.address), loaiKh: chu(k.type_lvl1), mien: chu(k.area) } : {} });
    }

    if (action === "getPs") {
      const { data, error } = await db.schema("shared").from("dm_ps")
        .select("ps, ten_ps, bu, bu_code, area, team, trang_thai")
        .order("ps", { ascending: true }).limit(1000);
      if (error) throw new Error(error.message);
      let list = (data || []).map((d: Record<string, unknown>) => ({
        ps: d.ps ?? "", tenPs: d.ten_ps ?? "",
        bu: d.bu_code ?? "", buLabel: d.bu ?? "",
        mien: d.area ?? "", team: d.team ?? "",
        active: String(d.trang_thai || "").toLowerCase() !== "inactive",
      })).filter((p: { ps: unknown }) => p.ps);
      const role = sess.r;
      if (role === "ps") list = list.filter((p: { ps: unknown }) => p.ps === sess.s);
      else if (role === "area_manager") list = list.filter((p: { mien: unknown }) => mienScope(sess).includes(String(p.mien)));
      else if ((role === "admin" || role === "manager") && payload.bu) {
        list = list.filter((p: { bu: unknown }) => p.bu === payload.bu);
      }
      return json({ ok: true, ps: list });
    }

    if (action === "savePs") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const p = payload || {};
      const ten = String(p.tenPs || "").trim();
      const ps  = String(p.ps || "").trim();
      if (!ten || !ps) return json({ ok: false, error: "thieu_du_lieu" }, 400);
      const bu_code = String(p.buCode || "").trim().toLowerCase();
      const known = new Set(["chcs", "cttm", "thnk", "test"]);
      if (bu_code && !known.has(bu_code)) {
        return json({ ok: false, error: `bu_code không hợp lệ: ${bu_code}` }, 400);
      }
      const row = {
        ten_ps: ten, ps, bu: p.bu || null, bu_code: bu_code || null,
        area: p.mien || null, team: p.team || null,
        trang_thai: p.active === false ? "Inactive" : "Active",
      };
      const q = db.schema("shared").from("dm_ps");
      const { data: existed } = await q.select("ten_ps").eq("ten_ps", ten).limit(1);
      const { error } = existed && existed.length
        ? await q.update(row).eq("ten_ps", ten)
        : await q.insert(row);
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("duplicate") || msg.includes("unique"))
          return json({ ok: false, error: "dup_ps" }, 409);
        return json({ ok: false, error: msg }, 500);
      }
      await writeAuditLog(db, sess, "savePs", 1, { ten_ps: ten, ps });
      return json({ ok: true });
    }

    if (action === "getOop") {
      const fy = await namCuaRequest(db, payload);
      if (!fy) return json({ ok: false, error: "nam_khong_ton_tai" }, 400);
      const months = thangCuaNam(fy);
      const cols = FIELDS.map((f) => COL[f]).join(",") + ",id,_rev";
      const classMap = await fetchOopClassify(db, sess, payload).catch(() => new Map());
      const out: Record<string, unknown>[] = [];
      for (let from = 0; ; from += PAGE) {
        let q = db.schema("shared").from("sale_target").select(cols)
          .eq("ngoai_ke_hoach", true)
          .order("id", { ascending: true })
          .range(from, from + PAGE - 1);
        q = onlyMonths(applyScope(q, sess, payload), months);
        const { data, error } = await q;
        if (error) throw new Error(error.message);
        out.push(...(data || []));
        if (!data || data.length < PAGE) break;
      }
      const oopRows = out.map((r) => FIELDS.map((f) => {
        const v = r[COL[f]];
        return v === null || v === undefined ? "" : v;
      }));
      const oopMeta = out.map((r) => {
        const c = classMap.get(r.id);
        return { ly_do: c?.ly_do || "", ps_dia_ban: c?.ps_dia_ban || "" };
      });
      return json({ ok: true, oopRows, oopMeta, rev: await getRev(db, sess, payload) });
    }

    if (action === "suaPsHoaDonBulk") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const rows = (payload && payload.rows) || [];
      if (!rows.length) return json({ ok: false, error: "no_rows" }, 400);
      const p_rows = rows.map((r: Record<string, unknown>) => ({
        thang:      String(r.thang || ""),
        ma_kh:      String(r.maKh || ""),
        bo_vat_tu:  String(r.boVatTu || ""),
        san_pham:   String(r.sanPham || ""),
        ps_cu:      String(r.psCu || ""),
        ps_moi:     String(r.psMoi || ""),
      })).filter((r: { thang: string; ma_kh: string; ps_moi: string }) => r.thang && r.ma_kh && r.ps_moi);
      if (!p_rows.length) return json({ ok: false, error: "no_rows" }, 400);
      const { data, error } = await db.rpc("sua_ps_hoa_don_bulk", { p_rows });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("thieu_du_lieu")) return json({ ok: false, error: msg }, 400);
        return json({ ok: false, error: msg }, 500);
      }
      await bumpEpoch(db);
      await writeAuditLog(db, sess, "suaPsHoaDonBulk", p_rows.length, { stats: data });
      return json({ ok: true, stats: data, rev: await getRev(db, sess, payload) });
    }

    if (action === "suaPsHoaDon") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const p = payload || {};
      if (!p.thang || !p.maKh || !p.psMoi) {
        return json({ ok: false, error: "thieu_du_lieu" }, 400);
      }
      const { data, error } = await db.rpc("sua_ps_hoa_don", {
        p_thang:     String(p.thang),
        p_ma_kh:     String(p.maKh),
        p_bo_vat_tu: String(p.boVatTu || ""),
        p_san_pham:  String(p.sanPham || ""),
        p_ps_cu:     String(p.psCu || ""),
        p_ps_moi:    String(p.psMoi),
      });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("ps_khong_ton_tai")) return json({ ok: false, error: msg }, 404);
        if (msg.includes("thieu_du_lieu"))    return json({ ok: false, error: msg }, 400);
        return json({ ok: false, error: msg }, 500);
      }
      await bumpEpoch(db);
      await writeAuditLog(db, sess, "suaPsHoaDon", 1, {
        thang: p.thang, maKh: p.maKh, psCu: p.psCu, psMoi: p.psMoi,
      });
      return json({ ok: true, stats: data, rev: await getRev(db, sess, payload) });
    }

    if (action === "updateCells") {
      if (!canEdit) return json({ ok: false, error: "forbidden" }, 403);
      const isAdmin = sess.r === "admin";
      const isManager = sess.r === "manager";
      const updates = payload.updates || [];
      const rowRevs: Record<number, number> = payload.rowRevs || {};
      const byRow = new Map<number, Record<string, unknown>>();
      for (const u of updates) {
        const allowed = EDITABLE.has(u.key)
          || (isAdmin && ADMIN_EDITABLE.has(u.key))
          || (isManager && MANAGER_EDITABLE.has(u.key))
          || (!isAdmin && !isManager && LAP_EDITABLE.has(u.key));
        if (!allowed) continue;
        const id = Number(u.row);
        if (!Number.isFinite(id)) continue;
        let patch = byRow.get(id);
        if (!patch) { patch = {}; byRow.set(id, patch); }
        patch[COL[u.key]] = u.value === "" ? null : u.value;
      }
      // Ngoài admin, không ai ghi thẳng doanh thu đầu năm: khi lượt sửa đổi SL đầu năm hoặc
      // đơn giá, server tự tính = SL × đơn giá (giá trị mới trong lượt sửa nếu có, không thì
      // giá trị đang có trên dòng). Trước đây chỉ tính khi đổi SL nên manager đổi đơn giá
      // (tab So sánh đơn giá / ô chi tiết) để doanh thu đầu năm lệch giá mới.
      if (!isAdmin) {
        const dtIds = [...byRow].filter(([, p]) => COL.rev in p || COL.price in p).map(([id]) => id);
        if (dtIds.length) {
          const curMap = await docDongTheoId(db, dtIds, `id, ${COL.price}, ${COL.rev}`);
          for (const id of dtIds) {
            const patch = byRow.get(id)!;
            const cur = curMap.get(id) || {};
            const price = COL.price in patch ? patch[COL.price] : cur[COL.price];
            const sl = COL.rev in patch ? patch[COL.rev] : cur[COL.rev];
            patch[COL.dt] = (Number(sl) || 0) * (Number(price) || 0);
          }
        }
      }
      let conflicts: Record<string, unknown>[] = [];
      if (byRow.size > 0) {
        const rowIds = [...byRow.keys()];
        const changedDbCols = new Set<string>();
        for (const [, patch] of byRow) for (const c of Object.keys(patch)) changedDbCols.add(c);
        const selectCols = [...new Set([
          "id", COL.fy, COL.bu, "ps", "khach_hang", "ma_khach_hang", "thang_ke_hoach",
          "nhom_san_pham", "bo_vat_tu", "san_pham", ...changedDbCols,
        ])].join(",");
        const [oldMap, nams] = await Promise.all([docDongTheoId(db, rowIds, selectCols), dsNam(db)]);

        // Quyền theo năm của từng dòng: năm đang lập mở SL đầu năm cho mọi vai trò sửa được (tới khi
        // admin khoá team), năm đã khoá không sửa gì. Một dòng sai thì từ chối cả lượt.
        const truong = Object.entries(COL);
        for (const id of rowIds) {
          const old = oldMap.get(id);
          const patch = byRow.get(id) || {};
          const loi = loiSuaTheoNam(
            sess.r, truong.filter(([, cot]) => cot in patch).map(([k]) => k),
            String(old?.[COL.bu] || ""), nams.find((n) => n.fy === old?.[COL.fy]),
          );
          if (loi) return json({ ok: false, error: loi }, 403);
        }

        // Khoá SL KH update sau hạn chót (trừ admin): tháng M khoá từ ngày deadline_day + 1 của
        // chính tháng M (giờ VN) — bản ghi kế hoạch tháng đã chụp lúc 23:59 ngày hạn chót — và
        // mọi tháng trước tháng lịch hiện tại. Giao diện cũng khoá ô (isKhUpdateLocked).
        if (!isAdmin) {
          const updIds = rowIds.filter((id) => COL.revUpd in (byRow.get(id) || {}));
          if (updIds.length) {
            const { data: cfg } = await db.schema("shared").from("app_config")
              .select("value").eq("key", "deadline_day").maybeSingle();
            const han = Math.min(28, Math.max(1, Number(cfg?.value) || 5));
            const homNay = new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10);
            const thangNay = homNay.slice(0, 7), ngay = Number(homNay.slice(8, 10));
            const khoa = (mo: string) => !!mo && (mo < thangNay || (mo === thangNay && ngay > han));
            const biKhoa = [...new Set(updIds.map((id) => String(oldMap.get(id)?.thang_ke_hoach || "")).filter(khoa))].sort();
            if (biKhoa.length) {
              return json({
                ok: false,
                error: `Đã qua hạn chót ngày ${han}: không sửa được SL KH update tháng ${biKhoa.join(", ")}. Liên hệ admin nếu cần điều chỉnh.`,
              }, 403);
            }
          }
        }

        const p_updates = Array.from(byRow, ([id, patch]) => {
          const rev = rowRevs[id];
          return rev ? { id, patch, _rev: rev } : { id, patch };
        });
        const { data: rpcResult, error } = await db.rpc("update_sale_target_cells", {
          p_updates, ...scopeParams(sess),
        });
        if (error) {
          if (String(error.message || "").includes("out_of_scope")) {
            return json({ ok: false, error: "forbidden_rows" }, 403);
          }
          throw new Error(error.message);
        }
        if (rpcResult && Array.isArray(rpcResult.conflicts)) {
          const COL_INV: Record<string, string> = {};
          for (const [k, v] of Object.entries(COL)) COL_INV[v as string] = k;
          conflicts = rpcResult.conflicts.map((c: Record<string, unknown>) => {
            const vals = (c.values || {}) as Record<string, unknown>;
            const mapped: Record<string, unknown> = {};
            for (const [dbCol, val] of Object.entries(vals)) {
              const field = COL_INV[dbCol];
              if (field) mapped[field] = val;
            }
            return { id: c.id, _rev: c._rev, values: mapped };
          });
        }
        // Admin sửa đơn giá = điều chỉnh, không phải sale đổi kế hoạch: áp giá mới vào các bản
        // chụp kế hoạch để tab So sánh KH update không tính phần này vào chênh. Lỗi ở đây không
        // làm hỏng lượt ghi (đã ghi xong), chỉ log.
        if (isAdmin) {
          const conflictIds = new Set(conflicts.map((c) => Number(c.id)));
          const giaIds = rowIds.filter((id) => COL.price in (byRow.get(id) || {}) && !conflictIds.has(id));
          if (giaIds.length) {
            const { error: apErr } = await db.rpc("ap_gia_admin_vao_ban_chup", {
              p_ids: giaIds, p_nguoi: sess.n || sess.u || null,
            });
            if (apErr) {
              console.error(JSON.stringify({ level: "error", requestId, action: "ap_gia_admin_vao_ban_chup", error: apErr.message }));
            }
          }
        }
        const cols = new Set<string>();
        for (const u of updates) if (EDITABLE.has(u.key) || ADMIN_EDITABLE.has(u.key)) cols.add(u.key);
        // Lưu đủ ngữ cảnh (nhóm / bộ / sản phẩm / tháng) để tab Lịch sử cập nhật và lịch sử sản phẩm
        // đọc được mà không phải tra lại sale_target (dòng có thể đã bị xoá). Tối đa 500 dòng / lượt.
        const changes = rowIds.slice(0, 500).map(id => {
          const old = oldMap.get(id) || {};
          const patch = byRow.get(id) || {};
          const diff: Record<string, { old: unknown; new: unknown }> = {};
          for (const [col, newVal] of Object.entries(patch)) {
            diff[col] = { old: old[col] ?? null, new: newVal };
          }
          return {
            id, ps: old.ps, cust: old.khach_hang, custId: old.ma_khach_hang,
            grp: old.nhom_san_pham, mset: old.bo_vat_tu, prod: old.san_pham, mo: old.thang_ke_hoach,
            diff,
          };
        });
        await writeAuditLog(db, sess, "updateCells", byRow.size, {
          columns: [...cols],
          ids: rowIds,
          changes,
        });
      }
      // _rev mới của các dòng vừa ghi: client cập nhật để lần sửa tiếp theo cùng dòng không bị
      // báo xung đột với chính mình (trước đây client không biết rev mới tới khi tải lại).
      const newRevs: Record<number, number> = {};
      if (byRow.size > 0) {
        const conflictIds = new Set(conflicts.map((c) => Number(c.id)));
        const okIds = [...byRow.keys()].filter((id) => !conflictIds.has(id));
        for (let i = 0; i < okIds.length; i += 500) {
          const { data, error } = await db.schema("shared").from("sale_target")
            .select("id, _rev").in("id", okIds.slice(i, i + 500));
          if (error) throw new Error(error.message);
          for (const r of data || []) newRevs[r.id as number] = Number(r._rev) || 0;
        }
      }
      const rev = await getRev(db, sess, payload);
      return json({ ok: true, rev, conflicts, rowRevs: newRevs });
    }

    if (action === "saveDotThau") {
      if (!canEdit) return json({ ok: false, error: "forbidden" }, 403);
      const rows = Array.isArray(payload.rows) ? payload.rows : [];
      if (!rows.length) return json({ ok: false, error: "no_rows" }, 400);
      const loiKhoa = await loiGhiNamKhoa(db, { fys: rows.map((r: Record<string, unknown>) => r?.fy) });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = await db.rpc("upsert_dot_thau", {
        p_rows: rows, ...scopeParams(sess), p_actor: sess.u,
      });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("out_of_scope")) return json({ ok: false, error: "forbidden_rows" }, 403);
        if (msg.includes("thang_sai_dinh_dang")) return json({ ok: false, error: "thang_sai_dinh_dang" }, 400);
        if (msg.includes("dot_thieu_thong_tin")) return json({ ok: false, error: msg.replace(/^.*dot_thieu_thong_tin:\s*/, "") }, 400);
        if (msg.includes("dot_moi_phai_kem_quota")) return json({ ok: false, error: msg.replace(/^.*dot_moi_phai_kem_quota:\s*/, "") }, 400);
        if (msg.includes("loai_khong_hop_le")) return json({ ok: false, error: "loai_khong_hop_le" }, 400);
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, "saveDotThau", Number(data) || rows.length, {
        rows: rows.slice(0, 50),
      });
      return json({ ok: true, saved: Number(data) || 0 });
    }

    if (action === "deleteDotThau") {
      if (!canEdit) return json({ ok: false, error: "forbidden" }, 403);
      const dot = Number(payload.dot);
      if (!payload.fy || !payload.ps || !payload.loai || !Number.isFinite(dot)) {
        return json({ ok: false, error: "thieu_tham_so" }, 400);
      }
      // Đợt thầu cũ: chỉ admin xoá, và chỉ khi đợt đã hết quota (RPC kiểm).
      if (payload.loai === "cu" && sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const loiKhoa = await loiGhiNamKhoa(db, { fys: [payload.fy] });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = await db.rpc("delete_dot_thau", {
        p_fy: payload.fy, p_ps_row: payload.ps,
        p_cust: payload.custId ?? "", p_grp: payload.grp ?? "",
        p_loai: payload.loai, p_dot: dot,
        ...scopeParams(sess),
      });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("out_of_scope")) return json({ ok: false, error: "forbidden_rows" }, 403);
        if (msg.includes("dot_cu_con_quota")) return json({ ok: false, error: msg.replace(/^.*dot_cu_con_quota:\s*/, "") }, 400);
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, "deleteDotThau", Number(data) || 0, {
        fy: payload.fy, ps: payload.ps, custId: payload.custId ?? "",
        grp: payload.grp ?? "", loai: payload.loai, dot,
      });
      return json({ ok: true, deleted: Number(data) || 0 });
    }

    if (action === "saveQuotaThau") {
      if (!canEdit) return json({ ok: false, error: "forbidden" }, 403);
      const rows = Array.isArray(payload.rows) ? payload.rows : [];
      // Đợt mới đi cùng quota của nó trong một lần lưu (luu_quota_thau kiểm đủ tháng,
      // hiệu lực và quota > 0).
      const dots = Array.isArray(payload.dots) ? payload.dots : [];
      if (!rows.length) return json({ ok: false, error: "no_rows" }, 400);
      // Thêm đợt thầu cũ: chỉ admin (người khác chỉ sửa quota / tháng / hiệu lực của đợt có sẵn).
      if (sess.r !== "admin" && dots.some((d: Record<string, unknown>) => d && d.loai === "cu")) {
        return json({ ok: false, error: "forbidden" }, 403);
      }
      const loiKhoa = await loiGhiNamKhoa(db, { fys: [...rows, ...dots].map((r: Record<string, unknown>) => r?.fy) });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = await db.rpc("luu_quota_thau", {
        p_dots: dots, p_rows: rows, ...scopeParams(sess), p_actor: sess.u,
      });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("out_of_scope")) return json({ ok: false, error: "forbidden_rows" }, 403);
        if (msg.includes("dot_khong_ton_tai")) return json({ ok: false, error: "dot_khong_ton_tai" }, 400);
        const loi = msg.match(/(dot_thieu_thong_tin|dot_khong_co_quota|dot_da_ton_tai|dot_moi_thieu_so|thang_sai_dinh_dang):\s*(.*)$/s);
        if (loi) return json({ ok: false, error: loi[2] }, 400);
        if (msg.includes("loai_khong_hop_le")) return json({ ok: false, error: "loai_khong_hop_le" }, 400);
        throw new Error(msg);
      }
      const saved = Number(data?.quota) || 0;
      await writeAuditLog(db, sess, "saveQuotaThau", saved || rows.length, {
        rows: rows.slice(0, 50),
        ...(dots.length ? { dots } : {}),
      });
      return json({ ok: true, saved, dot: Number(data?.dot) || 0 });
    }

    if (action === "deleteProduct") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const ids = (payload.rows || []).map(Number).filter((n: number) => Number.isFinite(n));
      if (!ids.length) return json({ ok: false, error: "no_rows" }, 400);
      const loiKhoa = await loiGhiNamKhoa(db, { bang: "sale_target", ids });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { error } = await db.schema("shared").from("sale_target").delete().in("id", ids);
      if (error) throw new Error(error.message);
      await writeAuditLog(db, sess, "deleteProduct", ids.length, { ids: ids.slice(0, 50) });
      return json({ ok: true, rev: await getRev(db, sess, payload) });
    }

    if (action === "deleteCustomer") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const ids = (payload.rows || []).map(Number).filter((n: number) => Number.isFinite(n));
      if (!ids.length) return json({ ok: false, error: "no_rows" }, 400);
      const loiKhoa = await loiGhiNamKhoa(db, { bang: "sale_target", ids });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const CHUNK = 200;
      // Chặn xoá lan sang PS khác: 1 KH thường do nhiều PS cùng phụ trách. Client
      // phải gửi multiPs=true (người dùng đã thấy danh sách PS khi xác nhận).
      const psSet = new Set<string>();
      for (let i = 0; i < ids.length; i += CHUNK) {
        const { data, error } = await db.schema("shared").from("sale_target")
          .select("ps").in("id", ids.slice(i, i + CHUNK));
        if (error) throw new Error(error.message);
        for (const r of data || []) psSet.add(String(r.ps ?? ""));
      }
      if (psSet.size > 1 && payload.multiPs !== true) {
        return json({ ok: false, error: "multi_ps", ps: [...psSet] }, 409);
      }
      for (let i = 0; i < ids.length; i += CHUNK) {
        const { error } = await db.schema("shared").from("sale_target").delete().in("id", ids.slice(i, i + CHUNK));
        if (error) throw new Error(error.message);
      }
      await writeAuditLog(db, sess, "deleteCustomer", ids.length, { ids: ids.slice(0, 50), ps: [...psSet] });
      return json({ ok: true, deleted: ids.length, rev: await getRev(db, sess, payload) });
    }

    if (action === "addProduct") {
      if (!canEdit) return json({ ok: false, error: "forbidden" }, 403);
      const s = payload;
      const fy = await namCuaRequest(db, payload);
      if (!fy) return json({ ok: false, error: "nam_khong_ton_tai" }, 400);
      const loiKhoa = await loiGhiNamKhoa(db, { fys: [fy] });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const MONTHS = thangCuaNam(fy);
      const psName = sess.r === "ps" ? sess.s : String(s.ps || "").trim();
      if (!psName) return json({ ok: false, error: "Chưa chọn PS phụ trách" }, 400);
      const priceNum = Number(s.price);
      let price = Number.isFinite(priceNum) && priceNum > 0 ? priceNum : null;
      let bu: string;
      try {
        bu = await buForPs(db, psName, sess.b);
      } catch (e) {
        return json({ ok: false, error: String(e && (e as Error).message || e) }, 409);
      }
      if (sess.r === "area_manager") {
        const psMien = await mienForPs(db, psName);
        if (bu !== sess.b || !psMien || !mienScope(sess).includes(psMien)) {
          return json({
            ok: false,
            error: !psMien
              ? `PS "${psName}" chưa xác định được miền (chưa có trong dm_ps và chưa có dữ liệu sale_target). Nhờ admin thêm PS vào dm_ps trước.`
              : `PS "${psName}" không thuộc phạm vi của bạn (${sess.b} / ${sess.s})`,
          }, 403);
        }
      }
      const gLimits = parseGroups(sess.g);
      if (gLimits.length && !gLimits.includes(String(s.grp || "").trim())) {
        return json({
          ok: false,
          error: `Nhóm SP "${s.grp || ""}" không thuộc phạm vi của bạn (${gLimits.join(", ")})`,
        }, 403);
      }
      // area_manager: miền của dòng = miền của PS (đã kiểm tra thuộc phạm vi ở trên).
      let mien = sess.r === "area_manager" ? "" : String(s.region || "").trim();
      if (!mien) mien = await mienForPs(db, psName) || "";
      const prodTrim = String(s.prod || "").trim();
      const msetTrim = String(s.mset || "").trim();
      let maSp: string | null = null;
      let maBvt: string | null = null;
      if (prodTrim) {
        const custIdTrim = String(s.custId || "");
        const maChon = await chonMaSanPham(db, [{ custId: custIdTrim, prod: prodTrim }]);
        maSp = maChon.get(`${custIdTrim}\0${prodTrim}`) ?? null;
      }
      if (msetTrim) {
        const { data: dbvt } = await db.schema("shared").from("dm_bo_vat_tu")
          .select("ma_bo_vat_tu").ilike("bo_vat_tu", msetTrim).limit(1);
        if (dbvt && dbvt[0]) maBvt = dbvt[0].ma_bo_vat_tu || null;
      }
      if (!maSp && prodTrim) {
        const { data: dbvtSp } = await db.schema("shared").from("dm_bo_vat_tu")
          .select("ma_bo_vat_tu").ilike("bo_vat_tu", prodTrim).limit(1);
        if (dbvtSp && dbvtSp[0]) maSp = dbvtSp[0].ma_bo_vat_tu || null;
      }
      // CTTM & CTUT: đơn giá theo danh mục vật tư, thay giá nhập tay khi khớp.
      if (bu === BU_GIA_DANH_MUC) {
        const giaDm = (await giaDanhMucCttm(db))(s.prod || "", maSp);
        if (giaDm !== null) price = giaDm;
      }
      let dupQ = db.schema("shared").from("sale_target")
        .select("id", { count: "exact", head: true })
        .eq("nam_tai_chinh", fy).eq("thang_ke_hoach", MONTHS[0])
        .eq("ps", psName).eq("ma_khach_hang", s.custId || "")
        .eq("nhom_san_pham", s.grp || "").eq("bo_vat_tu", s.mset || "")
        .eq("san_pham", s.prod || "")
        // Dòng OOP (đồng bộ thực hiện) không phải kế hoạch — hấp thụ sau insert.
        .not("ngoai_ke_hoach", "is", true);
      if (price !== null) dupQ = dupQ.eq("don_gia", price);
      else dupQ = dupQ.is("don_gia", null);
      const { count: dupCount } = await dupQ;
      if (dupCount && dupCount > 0) {
        return json({ ok: false, error: "duplicate", message: "Sản phẩm đã tồn tại trong kế hoạch" }, 409);
      }
      const loiHieuLuc = kiemTraThangHieuLuc([s]);
      if (loiHieuLuc) return json({ ok: false, error: loiHieuLuc }, 400);
      const rowsIns = MONTHS.map((mo) => ({
        nam_tai_chinh: fy, thang_ke_hoach: mo, mien, ps: psName,
        khach_hang: s.cust, ma_khach_hang: s.custId, nhom_san_pham: s.grp,
        san_pham: s.prod, bo_vat_tu: s.mset,
        ma_san_pham: maSp, ma_bo_vat_tu: maBvt,
        don_gia: price,
        bu,
        sl_ke_hoach_dau_nam: 0, sl_thuc_hien: 0,
      }));
      const cols = FIELDS.map((f) => COL[f]).join(",") + ",id,_rev";
      const { data: ins, error } = await db.schema("shared").from("sale_target").insert(rowsIns).select(cols);
      if (error) throw new Error(error.message);
      const inserted = ins || [];
      const absorbed = await absorbOop(db, inserted, cols);
      // Tháng thầu → đợt thầu của nhóm (sale_target không còn lưu tháng thầu).
      const dotMoi = await taoDotTuThangThau(db, sess, [
        { fy, ps: psName, custId: s.custId, grp: s.grp, mMain: s.mMain, mAdd: s.mAdd, hlMain: s.hlMain, hlAdd: s.hlAdd },
      ]);
      await writeAuditLog(db, sess, "addProduct", inserted.length, {
        ps: psName, cust: s.cust, grp: s.grp, prod: s.prod, mset: s.mset, bu, absorbed, dotMoi,
      });
      return json({
        ok: true,
        rows: inserted.map((r: Record<string, unknown>) =>
          FIELDS.map((f) => {
            const v = r[COL[f]];
            return v === null || v === undefined ? "" : v;
          })
        ),
        rowNums: inserted.map((r: Record<string, unknown>) => r.id),
        rowRevs: inserted.map((r: Record<string, unknown>) => Number(r._rev) || 0),
        absorbed,
        dotMoi,
        rev: await getRev(db, sess, payload),
      });
    }

    if (action === "ensureMonthRow") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const refRow = Number(payload.refRow);
      const month = String(payload.month || "");
      const rev = Number(payload.rev) || 0;
      if (!refRow || !month) return json({ ok: false, error: "refRow and month required" }, 400);
      const cols = FIELDS.map((f) => COL[f]).join(",") + ",id,_rev";
      const { data: ref, error: refErr } = await db.schema("shared").from("sale_target")
        .select(cols).eq("id", refRow).single();
      if (refErr || !ref) return json({ ok: false, error: "ref row not found" }, 404);
      const loiKhoa = await loiGhiNamKhoa(db, { fys: [ref.nam_tai_chinh] });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      // Manager chỉ trong nhóm SP được giao (scopeParams.p_groups); admin không giới hạn.
      const { p_groups } = scopeParams(sess);
      if (p_groups && !p_groups.includes(String(ref.nhom_san_pham))) {
        return json({ ok: false, error: "forbidden_rows" }, 403);
      }
      let dupQ = db.schema("shared").from("sale_target")
        .select("id", { count: "exact", head: true })
        .eq("nam_tai_chinh", ref.nam_tai_chinh)
        .eq("thang_ke_hoach", month)
        .eq("ps", ref.ps)
        .eq("ma_khach_hang", ref.ma_khach_hang)
        .eq("nhom_san_pham", ref.nhom_san_pham)
        .eq("bo_vat_tu", ref.bo_vat_tu)
        .eq("san_pham", ref.san_pham)
        .not("ngoai_ke_hoach", "is", true);
      if (ref.don_gia !== null) dupQ = dupQ.eq("don_gia", ref.don_gia);
      else dupQ = dupQ.is("don_gia", null);
      // head:true không trả data — số dòng nằm ở `count`.
      const { count: dupCount } = await dupQ;
      if (dupCount && dupCount > 0) {
        return json({ ok: false, error: "row_exists" }, 409);
      }
      const price = Number(ref.don_gia) || 0;
      const newRow = {
        nam_tai_chinh: ref.nam_tai_chinh,
        thang_ke_hoach: month,
        mien: ref.mien,
        ps: ref.ps,
        khach_hang: ref.khach_hang,
        ma_khach_hang: ref.ma_khach_hang,
        nhom_san_pham: ref.nhom_san_pham,
        san_pham: ref.san_pham,
        bo_vat_tu: ref.bo_vat_tu,
        ma_san_pham: ref.ma_san_pham,
        ma_bo_vat_tu: ref.ma_bo_vat_tu,
        don_gia: ref.don_gia,
        bu: ref.bu,
        sl_ke_hoach_dau_nam: rev,
        doanh_thu_kh_dau_nam: rev * price,
        sl_thuc_hien: 0,
      };
      const { data: ins, error: insErr } = await db.schema("shared").from("sale_target")
        .insert([newRow]).select(cols);
      if (insErr) throw new Error(insErr.message);
      const inserted = (ins || [])[0];
      if (!inserted) return json({ ok: false, error: "insert failed" }, 500);
      await writeAuditLog(db, sess, "ensureMonthRow", 1, {
        refRow, month, rev, newId: inserted.id,
      });
      return json({
        ok: true,
        row: FIELDS.map((f) => {
          const v = (inserted as Record<string, unknown>)[COL[f]];
          return v === null || v === undefined ? "" : v;
        }),
        rowNum: inserted.id,
        rowRev: Number(inserted._rev) || 0,
        rev: await getRev(db, sess, payload),
      });
    }

    if (action === "addProducts") {
      if (!canEdit) return json({ ok: false, error: "forbidden" }, 403);
      const items = payload.items;
      if (!Array.isArray(items) || items.length === 0)
        return json({ ok: false, error: "items required" }, 400);
      if (items.length > 200)
        return json({ ok: false, error: "max 200 items per batch" }, 400);
      const loiHieuLucLo = kiemTraThangHieuLuc(items);
      if (loiHieuLucLo) return json({ ok: false, error: loiHieuLucLo }, 400);

      const fy = await namCuaRequest(db, payload);
      if (!fy) return json({ ok: false, error: "nam_khong_ton_tai" }, 400);
      const loiKhoa = await loiGhiNamKhoa(db, { fys: [fy] });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const MONTHS = thangCuaNam(fy);

      const psInfoCache = new Map<string, { bu: string; mien: string } | null>();
      for (const s of items) {
        const ps = sess.r === "ps" ? sess.s : String(s.ps || "").trim();
        if (!ps || psInfoCache.has(ps)) continue;
        try {
          const psBu = await buForPs(db, ps, sess.b);
          let psMien = "";
          if (sess.r === "area_manager") {
            const m = await mienForPs(db, ps);
            if (psBu !== sess.b || !m || !mienScope(sess).includes(m)) {
              psInfoCache.set(ps, null);
              continue;
            }
            psMien = m;
          } else {
            psMien = await mienForPs(db, ps) || "";
          }
          psInfoCache.set(ps, { bu: psBu, mien: psMien });
        } catch {
          psInfoCache.set(ps, null);
        }
      }

      const gLimits = parseGroups(sess.g);
      const raws: {
        ps: string; bu: string; mien: string; custId: string; cust: string;
        grp: string; mset: string; prod: string; price: number | null;
        mMain: unknown; mAdd: unknown; hlMain: unknown; hlAdd: unknown;
      }[] = [];
      for (const s of items) {
        const ps = sess.r === "ps" ? sess.s : String(s.ps || "").trim();
        const info = psInfoCache.get(ps);
        if (!info) continue;
        const grp = String(s.grp || "");
        if (gLimits.length && !gLimits.includes(grp)) continue;
        const priceNum = Number(s.price);
        const price = Number.isFinite(priceNum) && priceNum > 0 ? priceNum : null;
        raws.push({
          // area_manager: miền của dòng = miền của PS (đã kiểm thuộc phạm vi), không nhận miền client gửi.
          ps, bu: info.bu, mien: sess.r === "area_manager" ? info.mien : (s.region || info.mien),
          custId: String(s.custId || ""),
          cust: String(s.cust || ""), grp, mset: String(s.mset || ""), prod: String(s.prod || ""),
          price, mMain: s.mMain, mAdd: s.mAdd, hlMain: s.hlMain, hlAdd: s.hlAdd,
        });
      }

      const uniqProds = [...new Set(raws.map(c => c.prod).filter(Boolean))];
      const uniqMsets = [...new Set(raws.map(c => c.mset).filter(Boolean))];
      // Mã vật tư theo khách × tên SP; maSpMap chỉ còn giữ mã bộ (tên SP là tên bộ).
      const maSpTheoKh = await chonMaSanPham(db, raws.map(c => ({ custId: c.custId, prod: c.prod })));
      const maSpMap = new Map<string, string>();
      const maSpOf = (c: { custId: string; prod: string }) =>
        maSpTheoKh.get(`${c.custId}\0${c.prod}`) || maSpMap.get(c.prod) || null;
      const maBvtMap = new Map<string, string>();
      for (const c of raws) {
        const ma = maSpTheoKh.get(`${c.custId}\0${c.prod}`);
        if (ma && !maSpMap.has(c.prod)) maSpMap.set(c.prod, ma);
      }
      if (uniqMsets.length) {
        const { data: dbvt } = await db.schema("shared").from("dm_bo_vat_tu")
          .select("bo_vat_tu, ma_bo_vat_tu").in("bo_vat_tu", uniqMsets);
        for (const r of dbvt || []) {
          if (r.bo_vat_tu && r.ma_bo_vat_tu && !maBvtMap.has(r.bo_vat_tu))
            maBvtMap.set(r.bo_vat_tu, r.ma_bo_vat_tu);
        }
      }
      const prodsNeedFallback = uniqProds.filter(p => !maSpMap.has(p));
      if (prodsNeedFallback.length) {
        const { data: dbvtSp } = await db.schema("shared").from("dm_bo_vat_tu")
          .select("bo_vat_tu, ma_bo_vat_tu").in("bo_vat_tu", prodsNeedFallback);
        for (const r of dbvtSp || []) {
          if (r.bo_vat_tu && r.ma_bo_vat_tu && !maSpMap.has(r.bo_vat_tu))
            maSpMap.set(r.bo_vat_tu, r.ma_bo_vat_tu);
        }
      }

      // CTTM & CTUT: đơn giá theo danh mục vật tư thay cho giá hoá đơn (ex-VAT) gửi lên,
      // để không sinh lại dòng lệch giá danh mục. Không khớp danh mục → giữ giá cũ.
      if (raws.some(c => c.bu === BU_GIA_DANH_MUC)) {
        const giaDm = await giaDanhMucCttm(db);
        for (const c of raws) {
          if (c.bu !== BU_GIA_DANH_MUC) continue;
          const g = giaDm(c.prod, maSpOf(c));
          if (g !== null) c.price = g;
        }
      }

      // Khoá dedup / trùng kế hoạch tính theo giá SAU khi thay.
      const candidates: (typeof raws[number] & { key: string })[] = [];
      const seenKeys = new Set<string>();
      for (const c of raws) {
        const key = `${c.ps}\0${c.custId}\0${c.grp}\0${c.mset}\0${c.prod}\0${c.price}`;
        if (seenKeys.has(key)) continue;
        seenKeys.add(key);
        candidates.push({ ...c, key });
      }

      const existSet = new Set<string>();
      const uniquePs = [...new Set(candidates.map(c => c.ps))];
      if (uniquePs.length && candidates.length) {
        const data = await fetchPaged((from, to) => db.schema("shared").from("sale_target")
          .select("id, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu, san_pham, don_gia")
          .eq("nam_tai_chinh", fy)
          .eq("thang_ke_hoach", MONTHS[0])
          .in("ps", uniquePs)
          // Dòng OOP (đồng bộ thực hiện) không phải kế hoạch — hấp thụ sau insert.
          .not("ngoai_ke_hoach", "is", true)
          .order("id", { ascending: true })
          .range(from, to));
        for (const r of data) {
          const p = Number(r.don_gia);
          const price = Number.isFinite(p) && p > 0 ? p : null;
          existSet.add(`${r.ps}\0${r.ma_khach_hang}\0${r.nhom_san_pham}\0${r.bo_vat_tu}\0${r.san_pham}\0${price}`);
        }
      }

      const toInsert = candidates.filter(c => !existSet.has(c.key));
      const skipped = items.length - toInsert.length;

      if (toInsert.length === 0) {
        return json({ ok: true, rows: [], rowNums: [], rowRevs: [], skipped, rev: await getRev(db, sess, payload) });
      }

      const allRowsIns = toInsert.flatMap(c =>
        MONTHS.map(mo => ({
          nam_tai_chinh: fy, thang_ke_hoach: mo, mien: c.mien, ps: c.ps,
          khach_hang: c.cust, ma_khach_hang: c.custId, nhom_san_pham: c.grp,
          san_pham: c.prod, bo_vat_tu: c.mset,
          ma_san_pham: maSpOf(c),
          ma_bo_vat_tu: maBvtMap.get(c.mset) || null,
          don_gia: c.price,
          bu: c.bu, sl_ke_hoach_dau_nam: 0, sl_thuc_hien: 0,
        }))
      );

      const cols = FIELDS.map((f) => COL[f]).join(",") + ",id,_rev";
      const inserted: Record<string, unknown>[] = [];
      for (let i = 0; i < allRowsIns.length; i += PAGE) {
        const batch = allRowsIns.slice(i, i + PAGE);
        const { data: ins, error } = await db.schema("shared").from("sale_target").insert(batch).select(cols);
        if (error) throw new Error(error.message);
        inserted.push(...(ins || []));
      }
      const absorbed = await absorbOop(db, inserted, cols);
      const dotMoi = await taoDotTuThangThau(db, sess, toInsert.map((c) => ({
        fy, ps: c.ps, custId: c.custId, grp: c.grp, mMain: c.mMain, mAdd: c.mAdd, hlMain: c.hlMain, hlAdd: c.hlAdd,
      })));

      await writeAuditLog(db, sess, "addProduct", inserted.length, {
        batch: items.length, inserted: toInsert.length, skipped, absorbed, dotMoi,
      });
      return json({
        ok: true,
        rows: inserted.map((r) => FIELDS.map((f) => { const v = r[COL[f]]; return v === null || v === undefined ? "" : v; })),
        rowNums: inserted.map((r) => r.id),
        rowRevs: inserted.map((r) => Number(r._rev) || 0),
        skipped,
        absorbed,
        dotMoi,
        rev: await getRev(db, sess, payload),
      });
    }

    if (action === "getDiaBan") {
      const out: Record<string, unknown>[] = [];
      for (let from = 0; ; from += PAGE) {
        let q = db.schema("shared").from("dm_dia_ban")
          .select("id, bu, ma_khach_hang, khach_hang, nhom_san_pham, mien, ps, active, tu_thang, den_thang")
          .order("id", { ascending: true })
          .range(from, from + PAGE - 1);
        q = applyScope(q, sess, payload);
        const { data, error } = await q;
        if (error) throw new Error(error.message);
        if (!data || data.length === 0) break;
        for (const d of data) {
          out.push({
            id: d.id, bu: d.bu ?? "", custId: d.ma_khach_hang ?? "",
            cust: d.khach_hang ?? "", grp: d.nhom_san_pham ?? "",
            mien: d.mien ?? "", ps: d.ps ?? "", active: d.active !== false,
            tuThang: d.tu_thang ?? "", denThang: d.den_thang ?? "",
          });
        }
        if (data.length < PAGE) break;
      }
      return json({ ok: true, diaBan: out });
    }

    if (action === "saveDiaBan") {
      const isPs = sess.r === "ps";
      if (sess.r !== "admin" && sess.r !== "manager" && !isPs) return json({ ok: false, error: "forbidden" }, 403);
      const rows = payload.rows || [];
      if (!rows.length) return json({ ok: false, error: "no_rows" }, 400);
      // Khai báo mới không gửi tháng bắt đầu → tháng đầu của năm đang xem.
      const fy = await namCuaRequest(db, payload);
      if (!fy) return json({ ok: false, error: "nam_khong_ton_tai" }, 400);
      const dauNam = thangCuaNam(fy)[0];
      if (isPs) {
        const chan = await kiemTraPsThemDiaBan(db, sess, rows);
        if (chan) return json({ ok: false, error: chan.error }, chan.status);
      }
      const ids = rows.map((r: Record<string, unknown>) => Number(r.id)).filter((n: number) => Number.isFinite(n));
      const oldMien = new Map<number, string>();
      if (ids.length) {
        const { data, error } = await db.schema("shared").from("dm_dia_ban").select("id, mien").in("id", ids);
        if (error) throw new Error(error.message);
        for (const d of data || []) oldMien.set(d.id, d.mien ?? "");
      }
      const buCache = new Map<string, string>();
      const mienCache = new Map<string, string | null>();
      const p_rows: Record<string, unknown>[] = [];
      for (const r of rows) {
        const ps = String(r.ps || "").trim();
        const id = Number(r.id);
        let bu = "";
        if (!Number.isFinite(id)) {
          if (!buCache.has(ps)) {
            try {
              buCache.set(ps, await buForPs(db, ps, sess.b));
            } catch (e) {
              return json({ ok: false, error: String(e && (e as Error).message || e) }, 409);
            }
          }
          bu = buCache.get(ps) || "";
        }
        if (!mienCache.has(ps)) mienCache.set(ps, await mienForPs(db, ps));
        p_rows.push({
          id: Number.isFinite(id) ? id : null,
          bu,
          ma_khach_hang: r.custId ?? "",
          khach_hang: r.cust ?? "",
          nhom_san_pham: r.grp ?? "",
          mien: mienCache.get(ps) || oldMien.get(id) || "",
          ps,
          active: r.active !== false,
          tu_thang: r.tuThang || (Number.isFinite(id) ? "" : dauNam),
          den_thang: r.denThang ?? "",
        });
      }
      const { data, error } = await db.rpc("upsert_dm_dia_ban", {
        p_rows, ...scopeParams(sess),
      });
      if (error) return diaBanErr(error, req);
      await writeAuditLog(db, sess, "saveDiaBan", p_rows.length, { count: p_rows.length });
      return json({ ok: true, stats: data });
    }

    // Đổi PS từ một tháng cho nhiều khai báo (một giao dịch), rồi áp vào kế hoạch từ tháng đó.
    if (action === "chuyenDiaBan") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const tuThang = String(payload.tuThang || "").trim();
      const rows = (Array.isArray(payload.rows) ? payload.rows : [])
        .map((r: Record<string, unknown>) => ({ id: Number(r.id), ps: String(r.ps || "").trim() }));
      if (!rows.length || !tuThang || rows.some((r: { id: number; ps: string }) => !Number.isFinite(r.id) || !r.ps)) {
        return json({ ok: false, error: "thieu_du_lieu: thiếu khai báo, PS mới hoặc tháng bắt đầu" }, 400);
      }
      const mien = new Map<string, string | null>();
      for (const r of rows) if (!mien.has(r.ps)) mien.set(r.ps, await mienForPs(db, r.ps));
      const { data, error } = await db.rpc("chuyen_dia_ban_hang_loat", {
        p_rows: rows.map((r: { id: number; ps: string }) => ({ ...r, mien: mien.get(r.ps) || "" })),
        p_tu_thang: tuThang, ...scopeParams(sess),
      });
      if (error) return diaBanErr(error, req);
      await writeAuditLog(db, sess, "chuyenDiaBan", rows.length, { tuThang, rows: rows.slice(0, 200) });
      return json({ ok: true, stats: data });
    }

    // Kéo dài hạn cho nhiều khai báo. denThang rỗng = không thời hạn; xemTruoc = chỉ tính.
    if (action === "giaHanDiaBan") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const ids = (Array.isArray(payload.ids) ? payload.ids : []).map(Number).filter((n: number) => Number.isFinite(n));
      if (!ids.length) return json({ ok: false, error: "no_rows" }, 400);
      const denThang = String(payload.denThang || "").trim() || null;
      const xemTruoc = payload.xemTruoc === true;
      const { data, error } = await db.rpc("gia_han_dia_ban", {
        p_ids: ids, p_den_thang: denThang, p_xem_truoc: xemTruoc, ...scopeParams(sess),
      });
      if (error) return diaBanErr(error, req);
      if (!xemTruoc) {
        const n = Number((data as Record<string, unknown>)?.gia_han) || 0;
        const boQua = new Set(((data as { bo_qua?: { id: number }[] })?.bo_qua || []).map((b) => b.id));
        await writeAuditLog(db, sess, "giaHanDiaBan", n, { denThang, ids: ids.filter((i: number) => !boQua.has(i)) });
      }
      return json({ ok: true, stats: data });
    }

    if (action === "dopChongLan") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const thang = String((payload && payload.thang) || "").trim();
      if (!/^\d{4}-\d{2}$/.test(thang)) {
        return json({ ok: false, error: "thang_khong_hop_le" }, 400);
      }
      const { data, error } = await db.rpc("dep_dia_ban_chong_lan", { p_thang: thang });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("thang_khong_hop_le")) return json({ ok: false, error: msg }, 400);
        return json({ ok: false, error: msg }, 500);
      }
      await bumpEpoch(db);
      await writeAuditLog(db, sess, "dopChongLan", Number(data) || 0, { thang });
      return json({ ok: true, stats: data, rev: await getRev(db, sess, payload) });
    }

    if (action === "deleteDiaBan") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const ids = (payload.ids || []).map(Number).filter((n: number) => Number.isFinite(n));
      if (!ids.length) return json({ ok: false, error: "no_rows" }, 400);
      const { data, error } = await db.rpc("delete_dm_dia_ban", {
        p_ids: ids, ...scopeParams(sess),
      });
      if (error) return diaBanErr(error, req);
      await writeAuditLog(db, sess, "deleteDiaBan", ids.length, { ids: ids.slice(0, 50) });
      return json({ ok: true, stats: data });
    }

    if (action === "getAuditLog") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const page = Math.max(1, Number(payload.page) || 1);
      const limit = Math.min(100, Math.max(1, Number(payload.limit) || 50));
      const from = (page - 1) * limit;
      let q = db.schema("app_sale").from("audit_log")
        .select("*", { count: "exact" })
        .order("created_at", { ascending: false })
        .range(from, from + limit - 1);
      // Log của admin (và script, role trống) chỉ admin xem được.
      if (sess.r !== "admin") q = q.not("role", "is", null).neq("role", "admin");
      if (payload.username) q = q.eq("username", payload.username);
      if (payload.action) q = q.eq("action", payload.action);
      if (payload.bu) q = q.eq("bu", payload.bu);
      if (payload.from) q = q.gte("created_at", payload.from);
      if (payload.to) q = q.lte("created_at", payload.to);
      const { data, error, count } = await q;
      if (error) throw new Error(error.message);
      return json({ ok: true, logs: data || [], total: count || 0, page, limit });
    }

    // Lịch sử cập nhật gom nhóm ở server (ngày VN + người + thao tác), phân trang theo nhóm.
    // Mọi vai trò gọi được; RPC tự lọc theo phạm vi xem của phiên (auditScopeParams).
    if (action === "getAuditNhom") {
      const limit = Math.min(200, Math.max(1, Number(payload.limit) || 50));
      const page = Math.max(1, Number(payload.page) || 1);
      const actions = Array.isArray(payload.actions)
        ? (payload.actions as unknown[]).map(String).filter(Boolean)
        : [];
      const { data, error } = await db.rpc("audit_nhom", {
        p_from: payload.from || null,
        p_to: payload.to || null,
        p_username: payload.username || null,
        p_actions: actions.length ? actions : null,
        p_bu: payload.bu || null,
        p_q: payload.q ? String(payload.q).slice(0, 100) : null,
        p_offset: (page - 1) * limit,
        p_limit: limit,
        ...auditScopeParams(sess),
      });
      if (error) throw new Error(error.message);
      return json({ ok: true, ...(data || {}), page, limit });
    }

    // Chi tiết một nhóm: thay đổi từng ô (updateCells) + details thô của các thao tác khác.
    // Log id ngoài phạm vi xem của phiên bị RPC bỏ qua.
    if (action === "getAuditChiTiet") {
      const ids = (Array.isArray(payload.logIds) ? payload.logIds as unknown[] : [])
        .map(Number).filter((n) => Number.isFinite(n)).slice(0, 300);
      if (!ids.length) return json({ ok: true, thayDoi: [], logs: [] });
      const { data, error } = await db.rpc("audit_chi_tiet", { p_log_ids: ids, ...auditScopeParams(sess) });
      if (error) throw new Error(error.message);
      const logs = (data && data.logs) || [];
      const thayDoi = (data && data.thay_doi) || [];
      // Bỏ mảng changes/ids nặng khỏi log thô: thay đổi đã trải phẳng ở thayDoi.
      const slim = logs.map((l: Record<string, unknown>) => {
        const d = (l.details || {}) as Record<string, unknown>;
        if (l.action !== "updateCells") return l;
        return { ...l, details: { columns: d.columns, so_dong_chi_tiet: Array.isArray(d.changes) ? d.changes.length : 0 } };
      });
      return json({ ok: true, thayDoi, logs: slim });
    }

    // Tổng quan deadline theo kỳ tháng: ai đã / chưa cập nhật SL KH update trước hạn chót.
    if (action === "getAuditDeadline") {
      const thang = String(payload.thang || "");
      if (!/^\d{4}-\d{2}$/.test(thang)) return json({ ok: false, error: "bad_thang" }, 400);
      const { data: cfg } = await db.schema("shared").from("app_config")
        .select("value").eq("key", "deadline_day").maybeSingle();
      const han = Math.min(28, Math.max(1, Number(cfg?.value) || 5));
      const { data, error } = await db.rpc("audit_deadline", {
        p_thang: thang, p_han: han, p_bu: payload.bu || null, ...auditScopeParams(sess),
      });
      if (error) throw new Error(error.message);
      return json({ ok: true, han, ...(data || {}) });
    }

    // Lịch sử sửa của một sản phẩm (các dòng sale_target mọi tháng) — mọi vai trò xem được,
    // nhưng chỉ với dòng nằm trong phạm vi của phiên.
    if (action === "getLichSuSanPham") {
      let ids = (Array.isArray(payload.ids) ? payload.ids as unknown[] : [])
        .map(Number).filter((n) => Number.isFinite(n)).slice(0, 500);
      if (!ids.length) return json({ ok: true, thay_doi: [], thieu_chi_tiet: [] });
      if (sess.r !== "admin" && sess.r !== "manager") {
        const { data: ok, error: sErr } = await applyScope(
          db.schema("shared").from("sale_target").select("id").in("id", ids), sess, payload,
        );
        if (sErr) throw new Error(sErr.message);
        ids = (ok || []).map((r: { id: number }) => r.id);
        if (!ids.length) return json({ ok: true, thay_doi: [], thieu_chi_tiet: [] });
      }
      const { data, error } = await db.rpc("audit_lich_su_dong", { p_row_ids: ids, ...auditScopeParams(sess) });
      if (error) throw new Error(error.message);
      return json({ ok: true, ...(data || {}) });
    }

    if (action === "getAppConfig") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const { data, error } = await db.schema("shared").from("app_config").select("key, value");
      if (error) throw new Error(error.message);
      const cfg: Record<string, unknown> = {};
      for (const r of data || []) cfg[r.key] = r.value;
      return json({ ok: true, config: cfg });
    }

    if (action === "setAppConfig") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const key = String(payload.key || "").trim();
      if (!key) return json({ ok: false, error: "missing_key" }, 400);
      const { error } = await db.schema("shared").from("app_config")
        .upsert({ key, value: payload.value, updated_at: new Date().toISOString() }, { onConflict: "key" });
      if (error) throw new Error(error.message);
      await writeAuditLog(db, sess, "setAppConfig", 1, { key, value: payload.value });
      return json({ ok: true });
    }

    // Kế hoạch năm sau (admin). bu = 'test' để chạy thử, trống = mọi team thật. xemTruoc = chỉ tính.
    if (action === "lapKeHoachNam" || action === "tinhLaiThauCu") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const fy = payload.fy;
      if (!laMaNam(fy)) return json({ ok: false, error: "nam_khong_hop_le" }, 400);
      const bu = payload.bu === DEMO_BU ? DEMO_BU : null;
      const xemTruoc = payload.xemTruoc !== false;
      const lap = action === "lapKeHoachNam";
      const boRong = payload.boRong === true;
      const { data, error } = await db.rpc(lap ? "lap_ke_hoach_nam_moi" : "chuyen_thau_cu_sang_nam", {
        p_fy_moi: fy, p_bu: bu, p_xem_truoc: xemTruoc, p_actor: sess.u,
        ...(lap ? { p_bo_rong: boRong } : {}),
      });
      if (error) {
        const msg = String(error.message || "");
        if (/^(nam_|thieu_thang|het_han_tinh_lai)/.test(msg)) return json({ ok: false, error: msg }, 400);
        throw new Error(msg);
      }
      if (!xemTruoc) {
        const kq = (data || {}) as Record<string, unknown>;
        await bumpEpoch(db);
        await writeAuditLog(db, sess, action, Number(lap ? kq.dong_da_ghi : kq.so_dong) || 0, {
          fy, bu, ...(lap ? { boRong } : {}), ketQua: kq,
        });
      }
      return json({ ok: true, ketQua: data });
    }

    // Chuyển sang năm mới (admin): khoá năm cũ, đổi năm mặc định và tháng hiện tại của mọi người.
    // Ngày được chuyển kiểm trong RPC. xemTruoc = chỉ kiểm tra.
    if (action === "chuyenNam") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const fy = payload.fy;
      if (!laMaNam(fy)) return json({ ok: false, error: "nam_khong_hop_le" }, 400);
      const xemTruoc = payload.xemTruoc !== false;
      const { data, error } = await db.rpc("chuyen_sang_nam_moi", {
        p_fy_moi: fy, p_xem_truoc: xemTruoc, p_actor: sess.u,
      });
      if (error) {
        const msg = String(error.message || "");
        if (/^(nam_|chua_toi_ngay|thieu_thang)/.test(msg)) return json({ ok: false, error: msg }, 400);
        throw new Error(msg);
      }
      if (!xemTruoc) {
        await bumpEpoch(db);
        await writeAuditLog(db, sess, "chuyenNam", 1, { fy, ketQua: data });
      }
      return json({ ok: true, ketQua: data });
    }

    if (action === "khoaSlDauNam") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const fy = String(payload.fy || "");
      const bu = String(payload.bu || "");
      const khoa = payload.khoa === true;
      const { data, error } = await db.rpc("khoa_sl_dau_nam", { p_fy: fy, p_bu: bu, p_khoa: khoa });
      if (error) {
        const msg = String(error.message || "");
        if (/^(nam_|team_)/.test(msg)) return json({ ok: false, error: msg }, 400);
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, "khoaSlDauNam", 1, { fy, bu, khoa });
      return json({ ok: true, buDaKhoa: data || [] });
    }

    if (action === "getGiaiTrinh") {
      let ps = String(payload.ps || "").trim();
      const custId = String(payload.customer_id || "").trim();
      const grp = String(payload.grp || "").trim();
      if (!ps || !custId) return json({ ok: false, error: "missing_params" }, 400);
      if (sess.r === "ps") ps = sess.s;
      else if (sess.r === "area_manager") {
        const info = await psInfo(db, ps);
        if (!info || !mienScope(sess).includes(String(info.area))) return json({ ok: false, error: "out_of_scope" }, 403);
      } else if (sess.r === "product_manager") {
        if (grp) {
          const groups = String(sess.s || "").split(",").map((x: string) => x.trim()).filter(Boolean);
          if (groups.length && !groups.includes(grp)) return json({ ok: false, error: "out_of_scope" }, 403);
        }
      }
      const gLimits = parseGroups(sess.g);
      if (gLimits.length && grp && !gLimits.includes(grp)) return json({ ok: false, error: "out_of_scope" }, 403);
      let q = db.schema("app_sale").from("giai_trinh")
        .select("id, content, created_by, created_at")
        .eq("ps", ps).eq("customer_id", custId);
      if (grp) q = q.eq("grp", grp);
      q = q.order("created_at", { ascending: false }).limit(50);
      const { data, error } = await q;
      if (error) throw new Error(error.message);
      return json({ ok: true, logs: data || [] });
    }

    // Xuất giải trình của một tháng (theo giờ VN) cho màn Tổng hợp theo PS.
    // Client tự ghép vào cây PS × KH × nhóm SP đang lọc; server chỉ chặn phạm vi.
    if (action === "getGiaiTrinhThang") {
      const month = String(payload.month || "").trim();
      if (!/^\d{4}-\d{2}$/.test(month)) return json({ ok: false, error: "bad_month" }, 400);
      const [y, m] = month.split("-").map(Number);
      // 00:00 ngày 1 giờ VN (UTC+7) = 17:00 UTC ngày cuối tháng trước.
      const tu = new Date(Date.UTC(y, m - 1, 1, -7)).toISOString();
      const den = new Date(Date.UTC(y, m, 1, -7)).toISOString();
      let psList: string[] | null = null;
      if (sess.r === "ps") psList = [String(sess.s || "")];
      else if (sess.r === "area_manager") {
        const { data: dm, error: dmErr } = await db.schema("shared").from("dm_ps")
          .select("ps, area").limit(2000);
        if (dmErr) throw new Error(dmErr.message);
        const miens = mienScope(sess);
        psList = [...new Set((dm || [])
          .filter((d: Record<string, unknown>) => miens.includes(String(d.area)))
          .map((d: Record<string, unknown>) => String(d.ps || "").trim())
          .filter(Boolean))];
      }
      if (psList && !psList.length) return json({ ok: true, logs: [] });
      let grpList: string[] = [];
      if (sess.r === "product_manager") grpList = parseGroups(sess.s);
      const gLimits = parseGroups(sess.g);
      if (gLimits.length) grpList = grpList.length ? grpList.filter((g) => gLimits.includes(g)) : gLimits;
      if (sess.r === "product_manager" && (parseGroups(sess.s).length || gLimits.length) && !grpList.length) {
        return json({ ok: true, logs: [] });
      }
      const logs = await fetchPaged((from, to) => {
        let q = db.schema("app_sale").from("giai_trinh")
          .select("id, ps, customer_id, grp, content, created_by, created_at")
          .gte("created_at", tu).lt("created_at", den);
        if (psList) q = q.in("ps", psList);
        if (grpList.length) q = q.in("grp", grpList);
        return q.order("id", { ascending: true }).range(from, to);
      });
      return json({ ok: true, logs });
    }

    if (action === "saveGiaiTrinh") {
      if (!canEdit) return json({ ok: false, error: "forbidden" }, 403);
      let ps = String(payload.ps || "").trim();
      const custId = String(payload.customer_id || "").trim();
      const grp = String(payload.grp || "").trim();
      const content = String(payload.content || "").trim();
      if (!ps || !custId || !content) return json({ ok: false, error: "missing_params" }, 400);
      if (sess.r === "ps") ps = sess.s;
      else if (sess.r === "area_manager") {
        const info = await psInfo(db, ps);
        if (!info || !mienScope(sess).includes(String(info.area))) return json({ ok: false, error: "out_of_scope" }, 403);
      } else if (sess.r === "product_manager") {
        if (grp) {
          const groups = String(sess.s || "").split(",").map((x: string) => x.trim()).filter(Boolean);
          if (groups.length && !groups.includes(grp)) return json({ ok: false, error: "out_of_scope" }, 403);
        }
      }
      const gLimits = parseGroups(sess.g);
      if (gLimits.length && grp && !gLimits.includes(grp)) return json({ ok: false, error: "out_of_scope" }, 403);
      const { data, error } = await db.schema("app_sale").from("giai_trinh")
        .insert({ ps, customer_id: custId, grp, content, created_by: sess.n || sess.u })
        .select("id, content, created_by, created_at")
        .single();
      if (error) throw new Error(error.message);
      await writeAuditLog(db, sess, "saveGiaiTrinh", 1, { ps, customer_id: custId, grp });
      return json({ ok: true, entry: data });
    }

    if (action === "syncThucHien") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const { data: jobId, error } = await db.rpc("start_sync_job", { p_actor: sess.u || null });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("sync_already_running")) {
          const match = msg.match(/job (\d+)/);
          return json({ ok: true, jobId: match ? Number(match[1]) : null, running: true });
        }
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, "syncThucHien", 0, { jobId });
      return json({ ok: true, jobId });
    }

    if (action === "syncJobStatus") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const jid = payload.jobId;
      if (!jid) return json({ ok: false, error: "jobId required" }, 400);
      const { data, error } = await db.schema("app_sale").from("sync_job")
        .select("id, status, started_at, finished_at, result, error")
        .eq("id", jid).single();
      if (error) throw new Error(error.message);
      return json({ ok: true, job: data });
    }

    // ---- Xuất quota thầu gộp quota_thau + cột cũ sale_target (tạm chỉ admin) ----
    if (action === "exportQuotaThau") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const rows: Record<string, unknown>[] = [];
      for (let from = 0; ; from += PAGE) {
        const { data, error } = await db.schema("app_sale").from("v_quota_thau_xuat")
          .select("*").order("stt", { ascending: true }).range(from, from + PAGE - 1);
        if (error) throw new Error(error.message);
        if (!data || data.length === 0) break;
        rows.push(...data);
        if (data.length < PAGE) break;
      }
      return json({ ok: true, rows });
    }

    // ---- Gắn lại liên kết quota ↔ hợp đồng (cron 01:30 hằng đêm cũng chạy) — chỉ admin ----
    if (action === "ganQuotaHopDong") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const { data, error } = await db.schema("app_sale").rpc("chay_gan_quota_hop_dong", {
        p_actor: sess.u || null,
      });
      if (error) throw new Error(error.message);
      const r = (data || {}) as Record<string, unknown>;
      if (!r.dang_chay) await writeAuditLog(db, sess, "ganQuotaHopDong", Number(r.them) || 0, r);
      return json({ ok: true, result: r });
    }

    // ---- Tab "Kiểm tra thông tin thầu" (admin + manager; ghi liên kết / ghép mã: admin) ----
    // Bước: 'dot' đợt thiếu tháng / hiệu lực, 'am' SP quota khả dụng âm, 'hd' quota ↔ hợp đồng.
    // Danh sách việc do app tính; server lưu trạng thái xử lý + ảnh chụp số liệu theo ngày.
    if (_action.startsWith("kt") && sess.r !== "admin" && sess.r !== "manager") {
      return json({ ok: false, error: "forbidden" }, 403);
    }
    const KT_BUOC = ["dot", "am", "hd"];
    const ngayVn = () => new Date(Date.now() + 7 * 3600e3).toISOString().slice(0, 10);

    if (action === "ktGetTrangThai") {
      const [xuLy, snap] = await Promise.all([
        fetchPaged((from, to) => db.schema("app_sale").from("kiem_tra_thau_xu_ly")
          .select("buoc, khoa, bu, trang_thai, nguoi_phu_trach, ghi_chu, mo_ta, cap_nhat_boi, cap_nhat_luc, xong_luc")
          .order("buoc", { ascending: true }).order("khoa", { ascending: true }).range(from, to)),
        // 45 ngày gần nhất là đủ để tìm bản trước ngày hôm nay của mỗi bước × BU.
        fetchPaged((from, to) => db.schema("app_sale").from("kiem_tra_thau_snapshot")
          .select("ngay, bu, buoc, so_viec, gia_tri, chi_tiet")
          .gte("ngay", new Date(Date.now() - 45 * 86400e3).toISOString().slice(0, 10))
          .order("ngay", { ascending: false }).range(from, to)),
      ]);
      return json({ ok: true, xuLy, snapshot: snap, homNay: ngayVn() });
    }

    if (action === "ktCapNhatXuLy") {
      const items = Array.isArray(payload.items) ? payload.items : [];
      if (!items.length) return json({ ok: false, error: "no_items" }, 400);
      if (items.length > 2000) return json({ ok: false, error: "too_many_items" }, 400);
      const up: Record<string, unknown>[] = [];
      const xoa: { buoc: string; khoa: string }[] = [];
      const now = new Date().toISOString();
      for (const it of items as Record<string, unknown>[]) {
        const buoc = String(it.buoc || "");
        const khoa = String(it.khoa || "");
        if (!KT_BUOC.includes(buoc) || !khoa) return json({ ok: false, error: "item_khong_hop_le" }, 400);
        const tt = it.trangThai == null || it.trangThai === "" ? null : String(it.trangThai);
        if (tt === null) {
          xoa.push({ buoc, khoa });
          continue;
        }
        if (!["dang_xu_ly", "bo_qua", "xong"].includes(tt)) return json({ ok: false, error: "trang_thai_khong_hop_le" }, 400);
        const ghiChu = String(it.ghiChu ?? "").trim();
        if (tt === "bo_qua" && !ghiChu) return json({ ok: false, error: "bo_qua_can_ly_do" }, 400);
        up.push({
          buoc, khoa, bu: String(it.bu ?? ""), trang_thai: tt,
          nguoi_phu_trach: String(it.nguoiPhuTrach ?? "").trim() || null,
          ghi_chu: ghiChu || null,
          mo_ta: String(it.moTa ?? "").slice(0, 500) || null,
          cap_nhat_boi: sess.n || sess.u, cap_nhat_luc: now,
          xong_luc: tt === "xong" ? now : null,
        });
      }
      for (let i = 0; i < up.length; i += 500) {
        const { error } = await db.schema("app_sale").from("kiem_tra_thau_xu_ly")
          .upsert(up.slice(i, i + 500), { onConflict: "buoc,khoa" });
        if (error) throw new Error(error.message);
      }
      for (const b of KT_BUOC) {
        const keys = xoa.filter((x) => x.buoc === b).map((x) => x.khoa);
        for (let i = 0; i < keys.length; i += 200) {
          const { error } = await db.schema("app_sale").from("kiem_tra_thau_xu_ly")
            .delete().eq("buoc", b).in("khoa", keys.slice(i, i + 200));
          if (error) throw new Error(error.message);
        }
      }
      // Tự đóng việc (xong) không ghi nhật ký để khỏi làm nhiễu tab Lịch sử.
      if (!payload.tuDong) {
        await writeAuditLog(db, sess, "ktCapNhatXuLy", items.length, {
          items: (items as Record<string, unknown>[]).slice(0, 50).map((it) => ({
            buoc: it.buoc, khoa: it.khoa, trangThai: it.trangThai ?? null,
            nguoiPhuTrach: it.nguoiPhuTrach ?? null, ghiChu: it.ghiChu ?? null,
          })),
        });
      }
      return json({ ok: true, upserted: up.length, deleted: xoa.length });
    }

    if (action === "ktLuuSnapshot") {
      const bu = String(payload.bu ?? "");
      if (bu === "test") return json({ ok: true, skipped: true });
      const items = Array.isArray(payload.items) ? payload.items as Record<string, unknown>[] : [];
      const rows = items
        .filter((it) => KT_BUOC.includes(String(it.buoc)))
        .map((it) => ({
          ngay: ngayVn(), bu, buoc: String(it.buoc),
          so_viec: Math.max(0, Math.trunc(Number(it.soViec) || 0)),
          gia_tri: Number(it.giaTri) || 0,
          chi_tiet: it.chiTiet ?? null,
          cap_nhat_boi: sess.n || sess.u, cap_nhat_luc: new Date().toISOString(),
        }));
      if (!rows.length) return json({ ok: false, error: "no_items" }, 400);
      const { error } = await db.schema("app_sale").from("kiem_tra_thau_snapshot")
        .upsert(rows, { onConflict: "ngay,bu,buoc" });
      if (error) throw new Error(error.message);
      return json({ ok: true, ngay: rows[0].ngay });
    }

    if (action === "ktDoiChieuHopDong") {
      const { data, error } = await db.schema("app_sale").rpc("kiem_tra_doi_chieu_hop_dong");
      if (error) throw new Error(error.message);
      const lanCuoi = await db.schema("shared").from("app_config")
        .select("value").eq("key", "gan_quota_hop_dong_lan_cuoi").maybeSingle();
      return json({ ok: true, rows: data || [], lanGan: lanCuoi.data?.value ?? null });
    }

    if (action === "ktGoiYDot") {
      const { data, error } = await db.schema("app_sale").rpc("goi_y_dot_tu_hop_dong");
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "ktHopDongTheoSanPham") {
      const items = Array.isArray(payload.items) ? payload.items : [];
      if (items.length > 5000) return json({ ok: false, error: "too_many_items" }, 400);
      if (!items.length) return json({ ok: true, rows: [] });
      const { data, error } = await db.schema("app_sale").rpc("hop_dong_theo_san_pham", { p_items: items });
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "ktChiTietKhoa") {
      const kh = String(payload.kh || "").trim();
      const khoa = String(payload.khoa || "").trim();
      if (!kh || !khoa) return json({ ok: false, error: "thieu_tham_so" }, 400);
      const { data, error } = await db.schema("app_sale").rpc("chi_tiet_khoa_hop_dong", {
        p_ma_kh: kh, p_khoa: khoa,
      });
      if (error) throw new Error(error.message);
      return json({ ok: true, ...(data || {}) });
    }

    if (
      action === "ktGanTay" || action === "ktBoGanTay" || action === "ktThemAlias" ||
      action === "ktThemCanh" || action === "ktXoaCanh"
    ) {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
    }

    // Cặp nối mã SP / mã bộ ↔ mã chung HĐ giữ ngoài danh mục dùng chung (danh mục nạp lại không
    // xoá), kèm trạng thái so với danh mục hiện tại: hieu_luc / thua / xung_dot / mo_coi.
    if (action === "ktCanhBoSung") {
      const { data, error } = await db.schema("app_sale").from("v_canh_sp_bo_sung_kiem_tra")
        .select("id,nut_sp,nut_hd,ma_sp,ma_chung,ghi_chu,nguon,tao_luc,tao_boi,danh_muc_sp,sp_trong_danh_muc,sp_trong_quota,ma_chung_trong_hd,trang_thai")
        .order("nut_sp", { ascending: true });
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "ktThemCanh" || action === "ktXoaCanh") {
      let soDong = 0;
      let chiTiet: Record<string, unknown> = {};
      if (action === "ktThemCanh") {
        const loai = payload.loai === "B" ? "B" : "S";
        const maSp = String(payload.maSp || "").trim();
        const maChung = String(payload.maChung || "").trim();
        if (!maSp || !maChung || maSp === "Chưa có" || maChung === "Chưa có") {
          return json({ ok: false, error: "thieu_tham_so" }, 400);
        }
        const { error } = await db.schema("app_sale").from("canh_sp_bo_sung").insert({
          nut_sp: `${loai}:${maSp}`, nut_hd: `C:${maChung}`,
          ghi_chu: String(payload.ghiChu || "").slice(0, 500) || null,
          nguon: "tay", tao_boi: sess.n || sess.u,
        });
        if (error) return json({ ok: false, error: error.code === "23505" ? "da_co" : error.message }, 409);
        soDong = 1;
        chiTiet = { loai, maSp, maChung };
      } else {
        const id = Number(payload.id);
        if (!Number.isFinite(id)) return json({ ok: false, error: "thieu_tham_so" }, 400);
        const { data, error } = await db.schema("app_sale").from("canh_sp_bo_sung")
          .delete().eq("id", id).select("nut_sp,nut_hd");
        if (error) throw new Error(error.message);
        soDong = (data || []).length;
        chiTiet = { id, canh: data?.[0] ?? null };
      }
      const gan = await db.schema("app_sale").rpc("chay_gan_quota_hop_dong", { p_actor: sess.u || null });
      await writeAuditLog(db, sess, action, soDong, chiTiet);
      return json({ ok: true, soDong, gan: gan.data ?? null });
    }

    if (action === "ktGanTay") {
      const quotaId = Number(payload.quotaId);
      const itemId = Number(payload.itemId);
      const slHd = Number(payload.slHd);
      const khoa = String(payload.khoa || "").trim();
      if (!Number.isFinite(quotaId) || !Number.isFinite(itemId) || !khoa || !(slHd > 0)) {
        return json({ ok: false, error: "thieu_tham_so" }, 400);
      }
      const { data, error } = await db.schema("app_sale").rpc("gan_tay_quota_hop_dong", {
        p_quota_id: quotaId, p_contract_item_id: itemId, p_khoa: khoa, p_sl_hd: slHd,
        p_nguoi: sess.n || sess.u,
      });
      if (error) return json({ ok: false, error: error.message }, 409);
      await writeAuditLog(db, sess, "ktGanTay", 1, { quotaId, itemId, khoa, slHd });
      return json({ ok: true, result: data });
    }

    if (action === "ktBoGanTay") {
      const id = Number(payload.id);
      if (!Number.isFinite(id)) return json({ ok: false, error: "thieu_tham_so" }, 400);
      const { data: lk, error: loiLk } = await db.schema("app_sale").from("quota_hop_dong")
        .select("quota_id").eq("id", id).maybeSingle();
      if (loiLk) throw new Error(loiLk.message);
      const loiKhoa = await loiGhiNamKhoa(db, { bang: "quota_thau", ids: lk ? [Number(lk.quota_id)] : [] });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = await db.schema("app_sale").rpc("bo_gan_tay_quota_hop_dong", { p_id: id });
      if (error) throw new Error(error.message);
      await writeAuditLog(db, sess, "ktBoGanTay", Number(data) || 0, { id });
      return json({ ok: true, deleted: Number(data) || 0 });
    }

    // Chuyển quota theo HĐ ký trong năm: Quota 1.4 → thầu chính / BS (quy tắc R1), hoặc quota
    // upcoming → đợt on hand (quy tắc V4). Đích: đợt có sẵn đã tới tháng thầu, hoặc đợt mới theo
    // tháng ký + hạn HĐ; rồi chạy lại gắn liên kết tự động. ktChuyen14TheoHd = tên cũ (client cũ).
    if (action === "ktChuyenTheoHd" || action === "ktChuyen14TheoHd") {
      const quotaId = Number(payload.quotaId);
      const itemId = Number(payload.itemId);
      const sl = Number(payload.sl);
      const slDich = payload.slDich == null || payload.slDich === "" ? null : Number(payload.slDich);
      if (slDich !== null && !(slDich > 0)) return json({ ok: false, error: "sl_khong_hop_le" }, 400);
      const khoa = String(payload.khoa || "").trim();
      const loaiDich = String(payload.loaiDich || "chinh");
      const dotDich = payload.dotDich == null || payload.dotDich === "" ? null : Number(payload.dotDich);
      const hieuLuc = payload.hieuLuc == null || payload.hieuLuc === "" ? null : Number(payload.hieuLuc);
      if (!Number.isFinite(quotaId) || !Number.isFinite(itemId) || !khoa || !(sl > 0)) {
        return json({ ok: false, error: "thieu_tham_so" }, 400);
      }
      const loiKhoa = await loiGhiNamKhoa(db, { bang: "quota_thau", ids: [quotaId] });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = await db.schema("app_sale").rpc("chuyen_quota_theo_hop_dong", {
        p_quota_id: quotaId, p_contract_item_id: itemId, p_khoa: khoa, p_sl: sl, p_sl_dich: slDich,
        p_loai_dich: loaiDich, p_dot_dich: dotDich, p_thang: String(payload.thang || "").trim() || null,
        p_hieu_luc: hieuLuc, p_nguoi: sess.n || sess.u,
      });
      if (error) return json({ ok: false, error: error.message }, 409);
      const gan = await db.schema("app_sale").rpc("chay_gan_quota_hop_dong", { p_actor: sess.u || null });
      await writeAuditLog(db, sess, "ktChuyenTheoHd", 1, { quotaId, itemId, khoa, sl, slDich, ketQua: data });
      return json({ ok: true, result: data, gan: gan.data ?? null });
    }

    // "Có HĐ, thiếu quota": sản phẩm ứng với khoá HĐ của 1 KH để chọn khi thêm quota.
    if (action === "ktUngVienQuota") {
      const kh = String(payload.kh || "").trim();
      const khoa = String(payload.khoa || "").trim();
      if (!kh || !khoa) return json({ ok: false, error: "thieu_tham_so" }, 400);
      const { data, error } = await db.schema("app_sale").rpc("ung_vien_quota_theo_khoa", {
        p_ma_kh: kh, p_khoa: khoa,
      });
      if (error) throw new Error(error.message);
      const { p_groups } = scopeParams(sess);
      const rows = ((data || []) as Record<string, unknown>[])
        .filter((r) => !p_groups || p_groups.includes(String(r.nhom)));
      return json({ ok: true, rows });
    }

    // Thêm quota theo dòng HĐ / chuyển thầu chính, bổ sung về thầu cũ theo HĐ ký trước năm TC, rồi
    // chạy lại gắn liên kết. Thầu cũ đợt 2 trở đi chỉ admin được tạo (như bảng nhập quota).
    if (action === "ktThemQuotaTheoHd" || action === "ktChuyenVeThauCu") {
      const itemId = Number(payload.itemId);
      const sl = Number(payload.sl);
      const khoa = String(payload.khoa || "").trim();
      const so = (v: unknown) => (v == null || v === "" ? null : Number(v));
      if (!Number.isInteger(itemId) || !khoa || !(sl > 0)) {
        return json({ ok: false, error: "thieu_tham_so" }, 400);
      }
      const chung = {
        p_contract_item_id: itemId, p_khoa: khoa, p_sl: sl, p_dot: so(payload.dotDich),
        p_thang: String(payload.thang || "").trim() || null, p_hieu_luc: so(payload.hieuLuc),
        p_tao_dot_cu: sess.r === "admin", p_groups: scopeParams(sess).p_groups,
        p_nguoi: sess.n || sess.u,
      };
      const them = action === "ktThemQuotaTheoHd";
      const sp = {
        ps: String(payload.ps || ""), nhom: String(payload.nhom || ""),
        boVatTu: String(payload.boVatTu || ""), sanPham: String(payload.sanPham || ""),
        donGia: Number(payload.donGia), loai: String(payload.loai || ""),
      };
      const quotaId = Number(payload.quotaId);
      if (them ? !(sp.ps && sp.nhom && sp.sanPham && sp.donGia > 0) : !Number.isInteger(quotaId)) {
        return json({ ok: false, error: "thieu_tham_so" }, 400);
      }
      const loiKhoa = await loiGhiNamKhoa(db, { bang: "quota_thau", ids: them ? [] : [quotaId] });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = them
        ? await db.schema("app_sale").rpc("them_quota_theo_hop_dong", {
          ...chung, p_ps: sp.ps, p_nhom: sp.nhom, p_bo_vat_tu: sp.boVatTu, p_san_pham: sp.sanPham,
          p_don_gia: sp.donGia, p_loai: sp.loai,
        })
        : await db.schema("app_sale").rpc("chuyen_quota_ve_thau_cu", { ...chung, p_quota_id: quotaId });
      if (error) return json({ ok: false, error: error.message }, 409);
      const gan = await db.schema("app_sale").rpc("chay_gan_quota_hop_dong", { p_actor: sess.u || null });
      await writeAuditLog(db, sess, action, 1, {
        itemId, khoa, sl, ...(them ? sp : { quotaId }), ketQua: data,
      });
      return json({ ok: true, result: data, gan: gan.data ?? null });
    }

    // Xử lý hàng loạt: đọc dòng quota / HĐ / sản phẩm ứng viên của nhiều khoá để app lập đề xuất.
    if (action === "ktDuLieuHangLoat") {
      const khoa = (Array.isArray(payload.khoa) ? payload.khoa : [])
        .map((x: Record<string, unknown>) => ({ kh: String(x?.kh || ""), khoa: String(x?.khoa || "") }))
        .filter((x: { kh: string; khoa: string }) => x.kh && x.khoa);
      if (!khoa.length) return json({ ok: true, rows: [] });
      if (khoa.length > 500) return json({ ok: false, error: "too_many_items" }, 400);
      const { data, error } = await db.schema("app_sale").rpc("du_lieu_khoa_hang_loat", { p_khoa: khoa });
      if (error) throw new Error(error.message);
      const { p_groups } = scopeParams(sess);
      const rows = ((data || []) as Record<string, unknown>[]).map((r) => ({
        ...r,
        ungVien: (r.ungVien as Record<string, unknown>[])
          .filter((u) => !p_groups || p_groups.includes(String(u.nhom))),
      }));
      return json({ ok: true, rows });
    }

    // Ghi một lô (≤ 50 dòng), trả kết quả từng dòng. Gắn lại liên kết quota ↔ HĐ tốn thời gian nên
    // app gọi một lần cuối với ketThuc = true thay vì sau mỗi lô.
    if (action === "ktGhiHangLoat") {
      const viec = Array.isArray(payload.viec) ? payload.viec as Record<string, unknown>[] : [];
      if (viec.length > 50) return json({ ok: false, error: "too_many_items" }, 400);
      let rows: Record<string, unknown>[] = [];
      if (viec.length) {
        const { data, error } = await db.schema("app_sale").rpc("ghi_quota_theo_hop_dong", {
          p_viec: viec.map((v) => ({ ...v, chanVuot: true })),
          p_tao_dot_cu: sess.r === "admin", p_groups: scopeParams(sess).p_groups,
          p_nguoi: sess.n || sess.u,
        });
        if (error) return json({ ok: false, error: error.message }, 409);
        rows = (data || []) as Record<string, unknown>[];
        await writeAuditLog(db, sess, "ktGhiHangLoat", rows.filter((r) => r.ok).length, { viec, ketQua: rows });
      }
      let gan = null;
      if (payload.ketThuc) {
        const g = await db.schema("app_sale").rpc("chay_gan_quota_hop_dong", { p_actor: sess.u || null });
        if (g.error) throw new Error(g.error.message);
        gan = g.data;
      }
      return json({ ok: true, rows, gan });
    }

    // Ghép mã quota → khoá HĐ riêng 1 KH rồi chạy lại gắn liên kết tự động để thấy kết quả ngay.
    if (action === "ktThemAlias") {
      const kh = String(payload.kh || "").trim();
      const khoaDen = String(payload.khoaDen || "").trim();
      const maSp = (Array.isArray(payload.maSp) ? payload.maSp : [])
        .map((x: unknown) => String(x || "").trim()).filter(Boolean);
      if (!kh || !khoaDen || !maSp.length) return json({ ok: false, error: "thieu_tham_so" }, 400);
      const { data, error } = await db.schema("app_sale").rpc("them_alias_khoa_sp", {
        p_ma_kh: kh, p_ma_sp: maSp, p_khoa_den: khoaDen,
        p_ghi_chu: String(payload.ghiChu || "").slice(0, 500) || null, p_nguoi: sess.n || sess.u,
      });
      if (error) return json({ ok: false, error: error.message }, 409);
      const gan = await db.schema("app_sale").rpc("chay_gan_quota_hop_dong", { p_actor: sess.u || null });
      await writeAuditLog(db, sess, "ktThemAlias", Number(data) || 0, { kh, maSp, khoaDen });
      return json({ ok: true, them: Number(data) || 0, gan: gan.data ?? null });
    }

    // ---- Quota chờ duyệt (chuyển từ cột cũ sale_target, app chưa hiện) — chỉ admin ----
    if (action === "getQuotaChoDuyet") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const rows: Record<string, unknown>[] = [];
      for (let from = 0; ; from += PAGE) {
        const { data, error } = await db.schema("shared").from("quota_thau")
          .select("id,nam_tai_chinh,bu,mien,ps,ma_khach_hang,khach_hang,nhom_san_pham,bo_vat_tu,san_pham,don_gia,loai,dot,so_luong,nguon")
          .eq("trang_thai", "cho_duyet").order("id", { ascending: true }).range(from, from + PAGE - 1);
        if (error) throw new Error(error.message);
        if (!data || data.length === 0) break;
        rows.push(...data);
        if (data.length < PAGE) break;
      }
      // Tháng thầu theo đợt (kể cả đợt chờ duyệt) của các nhóm có quota chờ duyệt.
      const nhoms = [...new Set(rows.map((r) => String(r.nhom_san_pham)))];
      const dots: Record<string, unknown>[] = [];
      for (let i = 0; i < nhoms.length; i += 50) {
        dots.push(...await fetchPaged((from, to) => db.schema("shared").from("dot_thau")
          .select("id,nam_tai_chinh,ps,ma_khach_hang,nhom_san_pham,loai,dot,thang_thau,trang_thai")
          .in("nhom_san_pham", nhoms.slice(i, i + 50))
          .order("id", { ascending: true }).range(from, to)));
      }
      const k = (r: Record<string, unknown>) =>
        [r.nam_tai_chinh, r.ps, r.ma_khach_hang, r.nhom_san_pham, r.loai, r.dot].join("||");
      const dotMap = new Map(dots.map((d) => [k(d), d]));
      // Đợt chờ duyệt không gắn quota nào (chỉ có tháng thầu chuyển từ cột cũ).
      const dangDung = new Set<string>();
      for (let from = 0; ; from += PAGE) {
        const { data, error } = await db.schema("shared").from("quota_thau")
          .select("nam_tai_chinh,ps,ma_khach_hang,nhom_san_pham,loai,dot").neq("loai", "cu")
          .order("id", { ascending: true }).range(from, from + PAGE - 1);
        if (error) throw new Error(error.message);
        for (const q of data || []) dangDung.add(k(q));
        if (!data || data.length < PAGE) break;
      }
      const dotCho = await fetchPaged((from, to) => db.schema("shared").from("dot_thau")
        .select("id,nam_tai_chinh,bu,ps,ma_khach_hang,nhom_san_pham,loai,dot,thang_thau,thoi_gian")
        .eq("trang_thai", "cho_duyet").order("id", { ascending: true }).range(from, to));
      return json({
        ok: true,
        rows: rows.map((r) => {
          const d = r.loai === "cu" ? null : dotMap.get(k(r));
          return { ...r, thang_thau: d ? d.thang_thau : null, dot_cho_duyet: d ? d.trang_thai === "cho_duyet" : false };
        }),
        dots: (dotCho || []).filter((d) => !dangDung.has(k(d))),
      });
    }

    if (action === "duyetQuotaThau") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const ids = (Array.isArray(payload.ids) ? payload.ids : [])
        .map((x: unknown) => Number(x)).filter((x: number) => Number.isFinite(x));
      if (!ids.length) return json({ ok: true, quota: 0, dot: 0 });
      const duyet = payload.duyet === true;
      const loiKhoa = await loiGhiNamKhoa(db, { bang: "quota_thau", ids });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = await db.rpc("duyet_quota_thau", {
        p_ids: ids, p_duyet: duyet, p_actor: sess.u,
      });
      if (error) throw new Error(error.message);
      await writeAuditLog(db, sess, duyet ? "duyetQuotaThau" : "loaiQuotaThau", ids.length, {
        ids: ids.slice(0, 200),
      });
      return json({ ok: true, ...(data || {}) });
    }

    if (action === "duyetDotThau") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const ids = (Array.isArray(payload.ids) ? payload.ids : [])
        .map((x: unknown) => Number(x)).filter((x: number) => Number.isFinite(x));
      if (!ids.length) return json({ ok: true, dot: 0 });
      const duyet = payload.duyet === true;
      const loiKhoa = await loiGhiNamKhoa(db, { bang: "dot_thau", ids });
      if (loiKhoa) return json({ ok: false, error: loiKhoa }, 403);
      const { data, error } = await db.rpc("duyet_dot_thau", { p_ids: ids, p_duyet: duyet, p_actor: sess.u });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("dot_thieu_thong_tin")) return json({ ok: false, error: msg.replace(/^.*dot_thieu_thong_tin:\s*/, "") }, 400);
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, duyet ? "duyetDotThau" : "loaiDotThau", ids.length, { ids: ids.slice(0, 200) });
      return json({ ok: true, ...(data || {}) });
    }

    // ---- Loại trừ hóa đơn khỏi thực hiện (app_sale.hoa_don_loai_tru) ----
    // Đổi cấu hình chỉ có hiệu lực sau "Đồng bộ thực hiện" (cap_nhat_thuc_hien).
    if (action === "getHoaDonLoaiTru") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const { data, error } = await db.rpc("get_hoa_don_loai_tru");
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "timHoaDon") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const q = String(payload.q || "").trim();
      if (q.length < 2) return json({ ok: true, rows: [] });
      const { data, error } = await db.rpc("tim_hoa_don", { p_q: q, p_limit: 50 });
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "luuHoaDonLoaiTru") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const soTaiLieu = String(payload.soTaiLieu || "").trim();
      const ngay = String(payload.ngayTaiLieu || "").trim();
      if (!soTaiLieu || !/^\d{4}-\d{2}-\d{2}$/.test(ngay)) {
        return json({ ok: false, error: "thieu_du_lieu" }, 400);
      }
      const dang = typeof payload.dangLoaiTru === "boolean" ? payload.dangLoaiTru : null;
      const lyDo = typeof payload.lyDo === "string" ? payload.lyDo : null;
      const { data, error } = await db.rpc("luu_hoa_don_loai_tru", {
        p_so_tai_lieu: soTaiLieu,
        p_ngay_tai_lieu: ngay,
        p_dang_loai_tru: dang,
        p_ly_do: lyDo,
        p_actor: sess.n || sess.u || null,
      });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("khong_tim_thay_hoa_don")) return json({ ok: false, error: "khong_tim_thay_hoa_don" }, 404);
        if (msg.includes("thieu_du_lieu")) return json({ ok: false, error: "thieu_du_lieu" }, 400);
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, "luuHoaDonLoaiTru", 1, {
        so_tai_lieu: soTaiLieu, ngay_tai_lieu: ngay, dang_loai_tru: dang, ly_do: lyDo,
      });
      return json({ ok: true, row: data });
    }

    if (action === "xoaHoaDonLoaiTru") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const id = Number(payload.id);
      if (!Number.isFinite(id)) return json({ ok: false, error: "thieu_du_lieu" }, 400);
      const { data, error } = await db.rpc("xoa_hoa_don_loai_tru", { p_id: id });
      if (error) {
        const msg = String(error.message || "");
        if (msg.includes("khong_ton_tai")) return json({ ok: false, error: "khong_ton_tai" }, 404);
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, "xoaHoaDonLoaiTru", 1, {
        so_tai_lieu: data?.so_tai_lieu, ngay_tai_lieu: data?.ngay_tai_lieu,
      });
      return json({ ok: true });
    }

    // ---- Gộp mã KH chi nhánh về trụ sở (app_sale.kh_tru_so) ----
    // Lưu = chuyển luôn kế hoạch / quota đang đứng tên chi nhánh sang trụ sở.
    // Thực hiện chỉ đổi sau "Đồng bộ thực hiện" (cap_nhat_thuc_hien).
    const loiTruSo = (msg: string) => {
      const m = msg.match(/kh_tru_so:\s*(.*)$/);
      if (m) return json({ ok: false, error: m[1] }, 400);
      if (msg.includes("khong_ton_tai")) return json({ ok: false, error: "khong_ton_tai" }, 404);
      return null;
    };
    const thangHopLe = (v: unknown) => {
      const s = String(v ?? "").trim();
      return s === "" ? null : /^\d{4}-(0[1-9]|1[0-2])$/.test(s) ? s : undefined;
    };

    if (action === "getKhTruSo") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const { data, error } = await db.rpc("get_kh_tru_so");
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "luuKhTruSo") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const id = payload.id == null || payload.id === "" ? null : Number(payload.id);
      const con = String(payload.con || "").trim();
      const cha = String(payload.cha || "").trim();
      const tu = thangHopLe(payload.tuThang);
      const den = thangHopLe(payload.denThang);
      if ((id !== null && !Number.isFinite(id)) || !con || !cha || tu === undefined || den === undefined) {
        return json({ ok: false, error: "thieu_du_lieu" }, 400);
      }
      const { data, error } = await db.rpc("luu_kh_tru_so", {
        p_id: id,
        p_con: con,
        p_cha: cha,
        p_tu_thang: tu,
        p_den_thang: den,
        p_ghi_chu: typeof payload.ghiChu === "string" ? payload.ghiChu : null,
        p_actor: sess.n || sess.u || null,
      });
      if (error) {
        const r = loiTruSo(String(error.message || ""));
        if (r) return r;
        throw new Error(error.message);
      }
      await writeAuditLog(db, sess, "luuKhTruSo", 1, {
        id, con, cha, tu_thang: tu, den_thang: den, chuyen: data?.chuyen,
      });
      return json({ ok: true, row: data?.row, chuyen: data?.chuyen });
    }

    if (action === "chuyenKhTruSo") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const id = Number(payload.id);
      if (!Number.isFinite(id)) return json({ ok: false, error: "thieu_du_lieu" }, 400);
      const { data, error } = await db.rpc("chuyen_kh_tru_so", { p_id: id, p_actor: sess.n || sess.u || null });
      if (error) {
        const r = loiTruSo(String(error.message || ""));
        if (r) return r;
        throw new Error(error.message);
      }
      await writeAuditLog(db, sess, "chuyenKhTruSo", 1, { id, chuyen: data });
      return json({ ok: true, chuyen: data });
    }

    if (action === "xoaKhTruSo") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const id = Number(payload.id);
      if (!Number.isFinite(id)) return json({ ok: false, error: "thieu_du_lieu" }, 400);
      const { data, error } = await db.rpc("xoa_kh_tru_so", { p_id: id });
      if (error) {
        const r = loiTruSo(String(error.message || ""));
        if (r) return r;
        throw new Error(error.message);
      }
      await writeAuditLog(db, sess, "xoaKhTruSo", 1, { con: data?.ma_kh_con, cha: data?.ma_kh_cha });
      return json({ ok: true });
    }

    // ---- Bản chụp kế hoạch update hằng tháng (app_sale.ke_hoach_chot*) — xem: admin + manager; chụp/xoá: admin ----
    // Lỗi nghiệp vụ từ RPC có tiền tố chot_*: trả nguyên câu tiếng Việt sau dấu ':'.
    const loiChot = (msg: string) => {
      const m = msg.match(/chot_[a-z_]+:\s*(.*)$/);
      return m ? json({ ok: false, error: m[1] }, 400) : null;
    };

    if (action === "getChotKy") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const { data, error } = await db.schema("app_sale").from("ke_hoach_chot_ky")
        .select("ky,nam_tai_chinh,thang_hien_tai,chot_luc,nguon,nguoi,so_dong,tong_dt_kh_update")
        .order("ky", { ascending: false });
      if (error) throw new Error(error.message);
      return json({ ok: true, rows: data || [] });
    }

    if (action === "chotKeHoach") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const ky = String(payload.ky || "").trim();
      const { data, error } = await db.rpc("chot_ke_hoach", {
        p_ky: ky, p_nguon: "thu_cong", p_nguoi: sess.n || sess.u || null, p_ghi_de: payload.ghiDe === true,
      });
      if (error) {
        const msg = String(error.message || "");
        const r = loiChot(msg);
        if (r) return r;
        throw new Error(msg);
      }
      await writeAuditLog(db, sess, "chotKeHoach", Number(data?.so_dong) || 0, {
        ky, ghi_de: payload.ghiDe === true, thang_hien_tai: data?.thang_hien_tai,
      });
      return json({ ok: true, ...(data || {}) });
    }

    if (action === "xoaChotKy") {
      if (sess.r !== "admin") return json({ ok: false, error: "forbidden" }, 403);
      const ky = String(payload.ky || "").trim();
      if (!ky) return json({ ok: false, error: "thieu_du_lieu" }, 400);
      const { data, error } = await db.schema("app_sale").from("ke_hoach_chot_ky")
        .delete().eq("ky", ky).select("ky,so_dong");
      if (error) throw new Error(error.message);
      if (!data || !data.length) return json({ ok: false, error: "khong_ton_tai" }, 404);
      await writeAuditLog(db, sess, "xoaChotKy", Number(data[0].so_dong) || 0, { ky });
      return json({ ok: true });
    }

    if (action === "soSanhChot") {
      if (sess.r !== "admin" && sess.r !== "manager") return json({ ok: false, error: "forbidden" }, 403);
      const a = String(payload.a || "").trim();
      const b = payload.b ? String(payload.b).trim() : null;
      if (!a) return json({ ok: false, error: "thieu_du_lieu" }, 400);
      // Chỉ admin được xem số thô (chưa loại điều chỉnh giá của admin / thay đổi ở tháng đã có
      // thực hiện); manager luôn nhận số đã loại.
      const laAdmin = sess.r === "admin";
      const loaiAdmin = laAdmin ? payload.loaiAdmin !== false : true;
      const loaiThucHien = laAdmin ? payload.loaiThucHien !== false : true;
      const { data, error } = await db.rpc("so_sanh_chot_ke_hoach", {
        p_a: a, p_b: b, p_loai_admin: loaiAdmin, p_loai_thuc_hien: loaiThucHien,
      });
      if (error) {
        const msg = String(error.message || "");
        const r = loiChot(msg);
        if (r) return r;
        throw new Error(msg);
      }
      // Thu hẹp theo nhóm SP phụ trách (shared.users.nhom_san_pham) như applyScope; cột 7 = nhóm.
      const nhoms = parseGroups(sess.g);
      const rows = Array.isArray(data) ? data : [];
      return json({ ok: true, rows: nhoms.length ? rows.filter((r: unknown[]) => nhoms.includes(String(r[7]))) : rows });
    }

    return json({ ok: false, error: "unknown_action" }, 400);
  } catch (err) {
    const msg = String(err && (err as Error).message || err);
    console.error(JSON.stringify({
      level: "error", requestId, action: _action, user: _user, role: _role,
      error: msg, duration: Date.now() - t0,
    }));
    // Ràng buộc uq_sale_target_khoa (migration 20261017100000): thao tác sẽ tạo 2 dòng
    // cùng KH × PS × nhóm × bộ VT × SP × mã SP × đơn giá × tháng.
    if (msg.includes("uq_sale_target_khoa")) {
      return json({
        ok: false,
        error: "Trùng dòng kế hoạch: đã có sản phẩm cùng bộ vật tư, mã SP và đơn giá cho khách hàng/PS này. Chưa ghi thay đổi.",
      }, 409);
    }
    return json({ ok: false, error: "internal_error" }, 500);
  }
});
