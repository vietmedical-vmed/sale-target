-- Rollback 20261207100000_nhieu_dot_thau_cu: gộp quota thầu cũ đã tách về đợt 1, trả dòng đợt
-- thầu cũ cũ, khôi phục 7 hàm và CHECK dot_thau_cu_mot_dot.
-- Hoàn tác MỌI lần tách có log 'tach_dot_cu%' (lần chạy migration + các lần cron tự tách sau đó),
-- lần mới nhất trước. Đợt thầu cũ admin thêm tay (không có log) phải gộp / xoá tay trước, nếu
-- không thì bước thêm lại CHECK sẽ báo lỗi.
-- Liên kết quota ↔ HĐ: chuyển về dòng gốc nếu còn; liên kết tự động sẽ được cron gắn lại.
-- Chạy trước khi gỡ client / edge của bản nhiều đợt.
do $$
declare b text;
begin
  for b in select distinct buoc from app_sale.quota_chuan_hoa_log
           where buoc like 'tach_dot_cu%' order by buoc desc
  loop
    -- liên kết đã chuyển sang dòng mới → về dòng gốc
    update app_sale.quota_hop_dong x set quota_id = (l.truoc->>'quota_id')::bigint
    from app_sale.quota_chuan_hoa_log l
    where l.buoc = b and l.bang = 'app_sale.quota_hop_dong' and x.id = l.ban_ghi_id
      and exists (select 1 from shared.quota_thau q where q.id = (l.truoc->>'quota_id')::bigint);
    -- liên kết cron gắn vào dòng mới sau khi tách → về dòng gốc (bỏ nếu trùng khoá)
    update app_sale.quota_hop_dong x set quota_id = (l.sau->>'goc')::bigint
    from app_sale.quota_chuan_hoa_log l
    where l.buoc = b and l.bang = 'shared.quota_thau' and l.truoc is null and x.quota_id = l.ban_ghi_id
      and not exists (select 1 from app_sale.quota_hop_dong y
                      where y.quota_id = (l.sau->>'goc')::bigint and y.contract_item_id = x.contract_item_id
                        and y.khoa_sp = x.khoa_sp);
    -- dòng quota mới → xoá (SL đã nằm trong số gốc khôi phục ở bước sau)
    delete from shared.quota_thau q
    using app_sale.quota_chuan_hoa_log l
    where l.buoc = b and l.bang = 'shared.quota_thau' and l.truoc is null and q.id = l.ban_ghi_id;
    -- dòng gốc → đợt, SL ban đầu
    update shared.quota_thau q set dot = (l.truoc->>'dot')::int, so_luong = (l.truoc->>'so_luong')::numeric,
      updated_at = now()
    from app_sale.quota_chuan_hoa_log l
    where l.buoc = b and l.bang = 'shared.quota_thau' and l.truoc is not null and q.id = l.ban_ghi_id;
    -- dòng đợt: xoá đợt tạo mới, trả đợt cũ
    delete from shared.dot_thau d
    using app_sale.quota_chuan_hoa_log l
    where l.buoc = b and l.bang = 'shared.dot_thau' and l.truoc is null and d.id = l.ban_ghi_id;
    insert into shared.dot_thau
    select (jsonb_populate_record(null::shared.dot_thau, l.truoc)).*
    from app_sale.quota_chuan_hoa_log l
    where l.buoc = b and l.bang = 'shared.dot_thau' and l.truoc is not null
    on conflict do nothing;
    delete from app_sale.quota_chuan_hoa_log where buoc = b;
  end loop;
end $$;

-- Đợt thầu cũ tự động > 1 mà không còn quota (vd quota đã gộp về) → bỏ.
delete from shared.dot_thau d
where d.loai = 'cu' and d.dot > 1 and d.updated_by = 'tu_dong_hop_dong'
  and not exists (select 1 from shared.quota_thau q
                  where q.nam_tai_chinh = d.nam_tai_chinh and q.ps = d.ps and q.ma_khach_hang = d.ma_khach_hang
                    and q.nhom_san_pham = d.nhom_san_pham and q.loai = 'cu' and q.dot = d.dot);

alter table shared.dot_thau add constraint dot_thau_cu_mot_dot check ((loai <> 'cu'::text) or (dot = 1));

drop function if exists app_sale.tach_dot_cu_theo_hop_dong(text, text);

CREATE OR REPLACE FUNCTION app_sale.dien_dot_cu_tu_hop_dong(p_nam text DEFAULT 'FY26'::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
declare
  v_nhom int;
  v_co_hd int;
  v_them int;
  v_sua int;
  v_xoa int;
begin
  drop table if exists _dien_dot_cu;
  create temp table _dien_dot_cu on commit drop as
  with g as (
    select q.nam_tai_chinh as fy, q.ps, q.ma_khach_hang as kh, q.nhom_san_pham as grp,
      min(q.bu) as bu, min(q.mien) as mien
    from shared.quota_thau q
    where q.nam_tai_chinh = p_nam and q.loai = 'cu' and q.so_luong > 0 and q.trang_thai = 'chinh_thuc'
    group by 1, 2, 3, 4
  ),
  l as (
    select q.nam_tai_chinh as fy, q.ps, q.ma_khach_hang as kh, q.nhom_san_pham as grp,
      c.ma_hd, c.ngay_ky, c.thoi_han, sum(x.sl_quota * q.don_gia) as tien
    from app_sale.quota_hop_dong x
    join shared.quota_thau q on q.id = x.quota_id and q.loai = 'cu' and q.nam_tai_chinh = p_nam
    join app_contract.contract_contracts c on c.ma_hd = x.ma_hd
    where x.cua_so = 'quota_1_4' and c.ngay_ky is not null
    group by 1, 2, 3, 4, 5, 6, 7
  ),
  chon as (
    select distinct on (fy, ps, kh, grp) *
    from l
    order by fy, ps, kh, grp, tien desc nulls last, ngay_ky desc, ma_hd
  )
  select g.*, c.ma_hd,
    to_char(c.ngay_ky, 'YYYY-MM') as thang,
    case when c.thoi_han > c.ngay_ky then
      least(120, greatest(1,
        (extract(year from c.thoi_han) * 12 + extract(month from c.thoi_han))
        - (extract(year from c.ngay_ky) * 12 + extract(month from c.ngay_ky)) + 1))::numeric end as hl
  from g left join chon c using (fy, ps, kh, grp);

  select count(*), count(ma_hd) into v_nhom, v_co_hd from _dien_dot_cu;

  -- Dòng tự động (hoặc còn trống): cập nhật theo HĐ hiện tại; không còn HĐ thì để trống.
  update shared.dot_thau d set
    thang_thau = x.thang, thoi_gian = x.hl,
    nguon = case when x.ma_hd is not null then 'hop_dong:' || x.ma_hd end,
    trang_thai = 'chinh_thuc', updated_at = now(), updated_by = 'tu_dong_hop_dong'
  from _dien_dot_cu x
  where d.nam_tai_chinh = x.fy and d.ps = x.ps and d.ma_khach_hang = x.kh
    and d.nhom_san_pham = x.grp and d.loai = 'cu' and d.dot = 1
    and (d.updated_by = 'tu_dong_hop_dong'
         or (x.ma_hd is not null and (d.thang_thau is null or d.thoi_gian is null)))
    and (d.thang_thau, d.thoi_gian, d.trang_thai) is distinct from (x.thang, x.hl, 'chinh_thuc');
  get diagnostics v_sua = row_count;

  insert into shared.dot_thau
    (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, loai, dot, thang_thau, thoi_gian,
     bu, mien, trang_thai, nguon, updated_at, updated_by)
  select x.fy, x.ps, x.kh, x.grp, 'cu', 1, x.thang, x.hl, x.bu, x.mien, 'chinh_thuc',
    case when x.ma_hd is not null then 'hop_dong:' || x.ma_hd end, now(), 'tu_dong_hop_dong'
  from _dien_dot_cu x
  where not exists (
    select 1 from shared.dot_thau d
    where d.nam_tai_chinh = x.fy and d.ps = x.ps and d.ma_khach_hang = x.kh
      and d.nhom_san_pham = x.grp and d.loai = 'cu' and d.dot = 1);
  get diagnostics v_them = row_count;

  -- Dòng tự động mà nhóm không còn quota thầu cũ: bỏ (dòng người dùng sửa tay thì giữ).
  delete from shared.dot_thau d
  where d.nam_tai_chinh = p_nam and d.loai = 'cu' and d.updated_by = 'tu_dong_hop_dong'
    and not exists (
      select 1 from _dien_dot_cu x
      where x.fy = d.nam_tai_chinh and x.ps = d.ps and x.kh = d.ma_khach_hang and x.grp = d.nhom_san_pham);
  get diagnostics v_xoa = row_count;

  return json_build_object('nhom', v_nhom, 'coHd', v_co_hd, 'them', v_them, 'sua', v_sua, 'xoa', v_xoa);
end;
$function$
;

CREATE OR REPLACE FUNCTION app_sale.chay_gan_quota_hop_dong(p_actor text DEFAULT 'cron'::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
AS $function$
declare
  v jsonb;
begin
  if not pg_try_advisory_xact_lock(hashtext('app_sale.gan_quota_hop_dong')) then
    return json_build_object('dang_chay', true);
  end if;
  v := app_sale.gan_quota_hop_dong_tu_dong()::jsonb
       || jsonb_build_object('dot_cu', app_sale.dien_dot_cu_tu_hop_dong()::jsonb)
       || jsonb_build_object('luc', now(), 'nguoi', p_actor);
  insert into shared.app_config (key, value, updated_at)
  values ('gan_quota_hop_dong_lan_cuoi', v, now())
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
  return v::json;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.upsert_dot_thau(p_rows jsonb, p_bu text, p_mien text, p_ps text, p_groups text[], p_actor text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
DECLARE
  r      jsonb;
  v_bu   text;
  v_mien text;
  v_fy   text;
  v_ps   text;
  v_cust text;
  v_grp  text;
  v_loai text;
  v_dot  int;
  v_thang text;
  v_tg   numeric;
  v_done int := 0;
BEGIN
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_rows, '[]'::jsonb))
  LOOP
    v_fy   := r->>'fy';
    v_ps   := r->>'ps';
    v_cust := coalesce(r->>'custId', '');
    v_grp  := coalesce(r->>'grp', '');
    v_loai := r->>'loai';
    v_thang := nullif(r->>'thang', '');

    IF v_loai IS NULL OR v_loai NOT IN ('cu', 'chinh', 'bo_sung') THEN
      RAISE EXCEPTION 'loai_khong_hop_le: %', v_loai USING ERRCODE = '22023';
    END IF;
    IF v_thang IS NOT NULL AND v_thang !~ '^\d{4}-\d{2}$' THEN
      RAISE EXCEPTION 'thang_sai_dinh_dang: % (cần yyyy-mm)', v_thang USING ERRCODE = '22023';
    END IF;

    SELECT s.bu, s.mien INTO v_bu, v_mien
    FROM shared.scope_nhom_sp(v_fy, v_ps, v_cust, v_grp, p_bu, p_mien, p_ps, p_groups) s;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'out_of_scope: nhóm % / KH % / PS % nằm ngoài phạm vi quyền hoặc không tồn tại',
                      v_grp, v_cust, v_ps USING ERRCODE = '42501';
    END IF;

    -- Thầu cũ chỉ có 1 đợt.
    v_dot := CASE WHEN v_loai = 'cu' THEN 1 ELSE nullif(r->>'dot', '')::int END;
    IF v_dot IS NULL THEN
      SELECT coalesce(max(d.dot), 0) + 1 INTO v_dot
      FROM   shared.dot_thau d
      WHERE  d.nam_tai_chinh = v_fy AND d.ps = v_ps
        AND  d.ma_khach_hang = v_cust AND d.nhom_san_pham = v_grp
        AND  d.loai = v_loai;
    END IF;

    IF NOT EXISTS (
         SELECT 1 FROM shared.dot_thau d
         WHERE d.nam_tai_chinh = v_fy AND d.ps = v_ps AND d.ma_khach_hang = v_cust
           AND d.nhom_san_pham = v_grp AND d.loai = v_loai AND d.dot = v_dot) THEN
      IF v_loai = 'cu' THEN
        -- Thầu cũ: quota có sẵn, đợt chỉ mang tháng thầu / hiệu lực.
        IF NOT EXISTS (
             SELECT 1 FROM shared.quota_thau q
             WHERE q.nam_tai_chinh = v_fy AND q.ps = v_ps AND q.ma_khach_hang = v_cust
               AND q.nhom_san_pham = v_grp AND q.loai = 'cu' AND q.so_luong > 0) THEN
          RAISE EXCEPTION 'dot_moi_phai_kem_quota: nhóm chưa có quota thầu cũ — nhập quota thầu cũ trước'
            USING ERRCODE = '22023';
        END IF;
      ELSIF coalesce(current_setting('app.cho_tao_dot', true), '') <> '1' THEN
        -- Đợt chính / bổ sung mới chỉ tạo cùng quota (qua luu_quota_thau), không tạo đợt rỗng.
        RAISE EXCEPTION 'dot_moi_phai_kem_quota: thêm đợt trong bảng nhập quota, điền tháng thầu, hiệu lực và quota rồi lưu một lần'
          USING ERRCODE = '22023';
      END IF;
    END IF;

    -- Bắt buộc tháng thầu + hiệu lực (số tháng). Không gửi thoiGian = giữ hiệu lực đang có.
    IF r ? 'thoiGian' THEN
      v_tg := nullif(r->>'thoiGian', '')::numeric;
    ELSE
      SELECT d.thoi_gian INTO v_tg FROM shared.dot_thau d
      WHERE d.nam_tai_chinh = v_fy AND d.ps = v_ps AND d.ma_khach_hang = v_cust
        AND d.nhom_san_pham = v_grp AND d.loai = v_loai AND d.dot = v_dot;
    END IF;
    IF v_thang IS NULL THEN
      RAISE EXCEPTION 'dot_thieu_thong_tin: đợt thầu phải có tháng thầu (yyyy-mm)' USING ERRCODE = '22023';
    END IF;
    IF v_tg IS NULL OR v_tg <= 0 OR v_tg > 120 OR v_tg <> trunc(v_tg) THEN
      RAISE EXCEPTION 'dot_thieu_thong_tin: đợt thầu phải có hiệu lực (số tháng nguyên, 1–120)' USING ERRCODE = '22023';
    END IF;

    INSERT INTO shared.dot_thau
      (nam_tai_chinh, bu, mien, ps, ma_khach_hang, nhom_san_pham,
       loai, dot, thang_thau, thoi_gian, updated_by)
    VALUES
      (v_fy, v_bu, v_mien, v_ps, v_cust, v_grp,
       v_loai, v_dot, v_thang, v_tg, p_actor)
    ON CONFLICT (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, loai, dot)
    DO UPDATE SET
      trang_thai = 'chinh_thuc',
      thang_thau = EXCLUDED.thang_thau,
      thoi_gian  = EXCLUDED.thoi_gian,
      updated_at = now(),
      updated_by = p_actor;

    v_done := v_done + 1;
  END LOOP;

  RETURN v_done;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.upsert_quota_thau(p_rows jsonb, p_bu text, p_mien text, p_ps text, p_groups text[], p_actor text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
DECLARE
  r       jsonb;
  v_bu    text;
  v_mien  text;
  v_fy    text;
  v_ps    text;
  v_cust  text;
  v_grp   text;
  v_mset  text;
  v_prod  text;
  v_price numeric;
  v_loai  text;
  v_dot   int;
  v_qty   numeric;
  v_done  int := 0;
  v_keys  jsonb := '[]'::jsonb;
BEGIN
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_rows, '[]'::jsonb))
  LOOP
    v_fy    := r->>'fy';
    v_ps    := r->>'ps';
    v_cust  := coalesce(r->>'custId', '');
    v_grp   := coalesce(r->>'grp', '');
    v_mset  := coalesce(r->>'mset', '');
    v_prod  := coalesce(r->>'prod', '');
    v_price := coalesce(nullif(r->>'price', '')::numeric, 0);
    v_loai  := r->>'loai';
    v_qty   := nullif(r->>'qty', '')::numeric;

    IF v_loai NOT IN ('cu', 'chinh', 'bo_sung') THEN
      RAISE EXCEPTION 'loai_khong_hop_le: %', v_loai USING ERRCODE = '22023';
    END IF;

    SELECT s.bu, s.mien INTO v_bu, v_mien
    FROM shared.scope_nhom_sp(v_fy, v_ps, v_cust, v_grp, p_bu, p_mien, p_ps, p_groups) s;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'out_of_scope: nhóm % / KH % / PS % nằm ngoài phạm vi quyền hoặc không tồn tại',
                      v_grp, v_cust, v_ps USING ERRCODE = '42501';
    END IF;

    IF v_loai = 'cu' THEN
      v_dot := 1;
    ELSE
      v_dot := coalesce(nullif(r->>'dot', '')::int, 1);
      PERFORM 1 FROM shared.dot_thau d
       WHERE d.nam_tai_chinh = v_fy AND d.ps = v_ps
         AND d.ma_khach_hang = v_cust AND d.nhom_san_pham = v_grp
         AND d.loai = v_loai AND d.dot = v_dot;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'dot_khong_ton_tai: % đợt % của nhóm % — tạo đợt trước khi nhập quota',
                        v_loai, v_dot, v_grp USING ERRCODE = '23503';
      END IF;
      -- Quota > 0 chỉ nhập được vào đợt đã có tháng thầu + hiệu lực (xoá / về 0 vẫn được).
      IF coalesce(v_qty, 0) <> 0 AND EXISTS (
           SELECT 1 FROM shared.dot_thau d
           WHERE d.nam_tai_chinh = v_fy AND d.ps = v_ps AND d.ma_khach_hang = v_cust
             AND d.nhom_san_pham = v_grp AND d.loai = v_loai AND d.dot = v_dot
             AND (d.thang_thau IS NULL OR d.thoi_gian IS NULL OR d.thoi_gian <= 0)) THEN
        RAISE EXCEPTION 'dot_thieu_thong_tin: % đợt % của nhóm % chưa có tháng thầu / hiệu lực — điền trước khi nhập quota',
                        v_loai, v_dot, v_grp USING ERRCODE = '22023';
      END IF;
    END IF;

    IF v_qty IS NULL OR v_qty = 0 THEN
      DELETE FROM shared.quota_thau q
      WHERE q.nam_tai_chinh = v_fy AND q.ps = v_ps
        AND q.ma_khach_hang = v_cust AND q.nhom_san_pham = v_grp
        AND q.bo_vat_tu = v_mset AND q.san_pham = v_prod
        AND q.don_gia = v_price AND q.loai = v_loai AND q.dot = v_dot;
    ELSE
      INSERT INTO shared.quota_thau
        (nam_tai_chinh, bu, mien, ps, ma_khach_hang, khach_hang, nhom_san_pham,
         bo_vat_tu, san_pham, don_gia, loai, dot, so_luong, updated_by)
      VALUES
        (v_fy, v_bu, v_mien, v_ps, v_cust, nullif(r->>'cust', ''), v_grp,
         v_mset, v_prod, v_price, v_loai, v_dot, v_qty, p_actor)
      ON CONFLICT (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu,
                   san_pham, don_gia, loai, dot)
      DO UPDATE SET
        trang_thai = 'chinh_thuc',
        so_luong   = EXCLUDED.so_luong,
        khach_hang = coalesce(EXCLUDED.khach_hang, shared.quota_thau.khach_hang),
        updated_at = now(),
        updated_by = p_actor;
    END IF;

    v_keys := v_keys || jsonb_build_object(
      'fy', v_fy, 'ps', v_ps, 'cust', v_cust,
      'grp', v_grp, 'mset', v_mset, 'prod', v_prod
    );
    v_done := v_done + 1;
  END LOOP;

  RETURN v_done;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.luu_quota_thau(p_dots jsonb, p_rows jsonb, p_bu text, p_mien text, p_ps text, p_groups text[], p_actor text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
DECLARE
  r         jsonb;
  k         record;
  v_n_dot   int := 0;
  v_n_quota int := 0;
BEGIN
  -- Đợt mới: client đánh số (max + 1) để quota cùng lô trỏ đúng đợt; trùng số nghĩa là
  -- người khác vừa thêm đợt → bắt tải lại thay vì ghi đè tháng của họ.
  FOR r IN SELECT * FROM jsonb_array_elements(coalesce(p_dots, '[]'::jsonb))
  LOOP
    IF nullif(r->>'dot', '') IS NULL THEN
      RAISE EXCEPTION 'dot_moi_thieu_so: đợt mới phải có số đợt' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (
         SELECT 1 FROM shared.dot_thau d
         WHERE d.nam_tai_chinh = r->>'fy' AND d.ps = r->>'ps'
           AND d.ma_khach_hang = coalesce(r->>'custId', '') AND d.nhom_san_pham = coalesce(r->>'grp', '')
           AND d.loai = r->>'loai' AND d.dot = (r->>'dot')::int) THEN
      RAISE EXCEPTION 'dot_da_ton_tai: nhóm % vừa có người thêm đợt — tải lại rồi nhập lại', r->>'grp'
        USING ERRCODE = '23505';
    END IF;
  END LOOP;

  IF jsonb_array_length(coalesce(p_dots, '[]'::jsonb)) > 0 THEN
    PERFORM set_config('app.cho_tao_dot', '1', true);
    v_n_dot := public.upsert_dot_thau(p_dots, p_bu, p_mien, p_ps, p_groups, p_actor);
    PERFORM set_config('app.cho_tao_dot', '', true);
  END IF;

  IF jsonb_array_length(coalesce(p_rows, '[]'::jsonb)) > 0 THEN
    v_n_quota := public.upsert_quota_thau(p_rows, p_bu, p_mien, p_ps, p_groups, p_actor);
  END IF;

  -- Mọi đợt chạm tới trong lần lưu phải còn ít nhất 1 quota > 0 (giá trị thầu).
  FOR k IN
    SELECT DISTINCT x->>'fy' AS fy, x->>'ps' AS ps, coalesce(x->>'custId', '') AS cust,
           coalesce(x->>'grp', '') AS grp, x->>'loai' AS loai,
           coalesce(nullif(x->>'dot', '')::int, 1) AS dot
    FROM jsonb_array_elements(coalesce(p_dots, '[]'::jsonb) || coalesce(p_rows, '[]'::jsonb)) x
    WHERE x->>'loai' IN ('chinh', 'bo_sung')
  LOOP
    IF EXISTS (
         SELECT 1 FROM shared.dot_thau d
         WHERE d.nam_tai_chinh = k.fy AND d.ps = k.ps AND d.ma_khach_hang = k.cust
           AND d.nhom_san_pham = k.grp AND d.loai = k.loai AND d.dot = k.dot)
       AND NOT EXISTS (
         SELECT 1 FROM shared.quota_thau q
         WHERE q.nam_tai_chinh = k.fy AND q.ps = k.ps AND q.ma_khach_hang = k.cust
           AND q.nhom_san_pham = k.grp AND q.loai = k.loai AND q.dot = k.dot
           AND q.so_luong > 0) THEN
      RAISE EXCEPTION 'dot_khong_co_quota: % đợt % của nhóm % chưa có quota — nhập quota cho đợt, hoặc xoá đợt nếu không dùng',
                      CASE k.loai WHEN 'chinh' THEN 'Thầu chính' ELSE 'Thầu bổ sung' END, k.dot, k.grp
        USING ERRCODE = '22023';
    END IF;
  END LOOP;

  RETURN jsonb_build_object('dot', v_n_dot, 'quota', v_n_quota);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.delete_dot_thau(p_fy text, p_ps_row text, p_cust text, p_grp text, p_loai text, p_dot integer, p_bu text, p_mien text, p_ps text, p_groups text[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
DECLARE
  v_cust text := coalesce(p_cust, '');
  v_grp  text := coalesce(p_grp, '');
  v_n    int;
  v_keys jsonb;
BEGIN
  -- Xoá đợt kéo theo xoá quota của đợt: thầu cũ không xoá theo đường này.
  IF p_loai IS NULL OR p_loai NOT IN ('chinh', 'bo_sung') THEN
    RAISE EXCEPTION 'loai_khong_hop_le: %', p_loai USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM shared.scope_nhom_sp(p_fy, p_ps_row, v_cust, v_grp,
                                      p_bu, p_mien, p_ps, p_groups);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'out_of_scope: nhóm % / KH % / PS % nằm ngoài phạm vi quyền hoặc không tồn tại',
                    v_grp, v_cust, p_ps_row USING ERRCODE = '42501';
  END IF;

  WITH deleted_quotas AS (
    DELETE FROM shared.quota_thau q
    WHERE q.nam_tai_chinh = p_fy AND q.ps = p_ps_row
      AND q.ma_khach_hang = v_cust AND q.nhom_san_pham = v_grp
      AND q.loai = p_loai AND q.dot = p_dot
    RETURNING q.bo_vat_tu, q.san_pham
  )
  SELECT jsonb_agg(DISTINCT jsonb_build_object(
    'fy', p_fy, 'ps', p_ps_row, 'cust', v_cust, 'grp', v_grp,
    'mset', bo_vat_tu, 'prod', san_pham
  ))
  FROM deleted_quotas INTO v_keys;

  DELETE FROM shared.dot_thau d
  WHERE d.nam_tai_chinh = p_fy AND d.ps = p_ps_row
    AND d.ma_khach_hang = v_cust AND d.nhom_san_pham = v_grp
    AND d.loai = p_loai AND d.dot = p_dot;

  GET DIAGNOSTICS v_n = ROW_COUNT;

  RETURN v_n;
END;
$function$
;

