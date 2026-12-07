-- Thầu cũ (Quota 1.4) được nhiều đợt: mỗi HĐ ký trước năm tài chính 1 đợt (tháng thầu = tháng ký,
-- hiệu lực tính cả tháng ký và tháng hết hạn), phần quota chưa gắn HĐ thành đợt "chưa khớp HĐ"
-- không có tháng / hiệu lực. User chốt 07/12/2026:
--   * áp cho mọi nhóm gắn từ 2 HĐ, và nhóm gắn 1 HĐ mà còn phần chưa gắn;
--   * quota thầu cũ vẫn tính đủ vào on hand / định mức (tháng, hiệu lực chỉ để hiển thị);
--   * chỉ admin thêm / xoá đợt thầu cũ; người khác sửa tháng / hiệu lực và quota từng đợt.
--
-- 1) Bỏ CHECK dot_thau_cu_mot_dot.
-- 2) app_sale.tach_dot_cu_theo_hop_dong (mới): tách 1 lần cho nhóm đủ điều kiện, ghi log.
--    dien_dot_cu_tu_hop_dong: điền tháng / HL theo từng đợt thầu cũ thay vì cả nhóm.
--    chay_gan_quota_hop_dong (cron 01:30): gắn → tách nhóm mới đủ điều kiện → điền.
-- 3) upsert_dot_thau / upsert_quota_thau / luu_quota_thau / delete_dot_thau nhận đợt thầu cũ > 1;
--    xoá đợt thầu cũ chỉ khi đợt đã hết quota.
-- 4) Chạy tách cho FY26 (log buoc 'tach_dot_cu_20261207') rồi điền lại.
-- Rollback: supabase/rollbacks/20261207100000_nhieu_dot_thau_cu_ROLLBACK.sql

alter table shared.dot_thau drop constraint if exists dot_thau_cu_mot_dot;

-- Tách thầu cũ của 1 nhóm SP (FY × PS × KH × nhóm) thành nhiều đợt theo HĐ ký trước năm.
-- Nhóm được tách: toàn bộ quota thầu cũ còn ở đợt 1, dòng đợt thầu cũ do hệ thống quản
-- (updated_by 'tu_dong_hop_dong' hoặc chưa có dòng), và quota gắn từ 2 HĐ trở lên, hoặc gắn 1 HĐ
-- mà còn phần chưa gắn. Nhóm đã tách hoặc do người dùng sửa tay thì bỏ qua.
-- Mỗi HĐ 1 đợt, đánh số theo ngày ký (để hàm gắn tự động FIFO theo tháng thầu giữ đúng HĐ);
-- phần chưa gắn HĐ thành đợt cuối, chưa có tháng / hiệu lực (đợt "chưa khớp HĐ").
-- Mỗi dòng quota tách theo SL đã gắn từng HĐ (làm tròn số nguyên); liên kết chuyển theo.
-- Mọi thay đổi ghi app_sale.quota_chuan_hoa_log (buoc = p_buoc) để hoàn tác được.
create or replace function app_sale.tach_dot_cu_theo_hop_dong(p_nam text default 'FY26', p_buoc text default null)
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
as $function$
declare
  v_buoc text := coalesce(p_buoc, 'tach_dot_cu_' || to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYYMMDD'));
  g record;
  p record;
  v_nhom int := 0;
  v_dong_moi int := 0;
  v_dot_moi int := 0;
  v_id bigint;
  v_n_hd int;
  v_co_con boolean;
begin
  for g in
    with q as (
      select q.* from shared.quota_thau q
      where q.nam_tai_chinh = p_nam and q.loai = 'cu' and q.trang_thai = 'chinh_thuc'
    ), nhom as (
      select q.nam_tai_chinh, q.ps, q.ma_khach_hang, q.nhom_san_pham,
        min(q.bu) as bu, min(q.mien) as mien, max(q.dot) as max_dot,
        sum(q.so_luong) as sl
      from q group by 1, 2, 3, 4
    )
    select n.* from nhom n
    where n.max_dot = 1 and n.sl > 0
      and not exists (
        select 1 from shared.dot_thau d
        where d.nam_tai_chinh = n.nam_tai_chinh and d.ps = n.ps and d.ma_khach_hang = n.ma_khach_hang
          and d.nhom_san_pham = n.nhom_san_pham and d.loai = 'cu'
          and (d.dot <> 1 or d.updated_by is distinct from 'tu_dong_hop_dong'))
  loop
    -- Phần của từng HĐ trên từng dòng quota: SL gắn làm tròn, cộng dồn theo thứ tự ký không vượt SL quota.
    drop table if exists _tach;
    create temp table _tach on commit drop as
    with q as (
      select q.id, q.so_luong from shared.quota_thau q
      where q.nam_tai_chinh = g.nam_tai_chinh and q.ps = g.ps and q.ma_khach_hang = g.ma_khach_hang
        and q.nhom_san_pham = g.nhom_san_pham and q.loai = 'cu' and q.trang_thai = 'chinh_thuc'
        and q.so_luong > 0
    ), lk as (
      select x.quota_id, x.ma_hd, c.ngay_ky, c.thoi_han, round(sum(x.sl_quota)) as sl
      from app_sale.quota_hop_dong x
      join q on q.id = x.quota_id
      join app_contract.contract_contracts c on c.ma_hd = x.ma_hd
      where x.cua_so = 'quota_1_4' and c.ngay_ky is not null
      group by 1, 2, 3, 4
    ), cap as (
      select lk.*, q.so_luong,
        greatest(0, least(lk.sl, q.so_luong - coalesce(sum(lk.sl) over (
          partition by lk.quota_id order by lk.ngay_ky, lk.ma_hd
          rows between unbounded preceding and 1 preceding), 0))) as phan
      from lk join q on q.id = lk.quota_id
    )
    select quota_id, ma_hd, ngay_ky, thoi_han, phan from cap where phan > 0
    union all
    select q.id, null, null, null, q.so_luong - coalesce((select sum(c.phan) from cap c where c.quota_id = q.id), 0)
    from q
    where q.so_luong - coalesce((select sum(c.phan) from cap c where c.quota_id = q.id), 0) > 0;

    select count(distinct ma_hd), bool_or(ma_hd is null) into v_n_hd, v_co_con from _tach;
    v_co_con := coalesce(v_co_con, false);
    continue when v_n_hd = 0 or (v_n_hd = 1 and not v_co_con);

    -- Số đợt: HĐ theo ngày ký, phần chưa gắn sau cùng.
    alter table _tach add column dot int;
    update _tach t set dot = s.rn
    from (select ma_hd, row_number() over (order by min(ngay_ky), ma_hd) as rn
          from _tach where ma_hd is not null group by ma_hd) s
    where t.ma_hd = s.ma_hd;
    update _tach set dot = v_n_hd + 1 where ma_hd is null;

    -- Dòng quota: phần có đợt nhỏ nhất giữ dòng gốc, phần khác thành dòng mới; liên kết đi theo HĐ.
    for p in
      select t.*, row_number() over (partition by t.quota_id order by t.dot) as thu_tu
      from _tach t order by t.quota_id, t.dot
    loop
      if p.thu_tu = 1 then
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        select v_buoc, 'shared.quota_thau', q.id,
          jsonb_build_object('dot', q.dot, 'so_luong', q.so_luong),
          jsonb_build_object('dot', p.dot, 'so_luong', p.phan)
        from shared.quota_thau q where q.id = p.quota_id;
        update shared.quota_thau set dot = p.dot, so_luong = p.phan, updated_at = now()
        where id = p.quota_id;
        v_id := p.quota_id;
      else
        insert into shared.quota_thau
          (nam_tai_chinh, bu, mien, ps, ma_khach_hang, khach_hang, nhom_san_pham, bo_vat_tu, san_pham,
           don_gia, loai, dot, so_luong, updated_by, trang_thai, nguon, ma_san_pham)
        select nam_tai_chinh, bu, mien, ps, ma_khach_hang, khach_hang, nhom_san_pham, bo_vat_tu, san_pham,
           don_gia, loai, p.dot, p.phan, updated_by, trang_thai, nguon, ma_san_pham
        from shared.quota_thau where id = p.quota_id
        returning id into v_id;
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        values (v_buoc, 'shared.quota_thau', v_id, null,
                jsonb_build_object('goc', p.quota_id, 'dot', p.dot, 'so_luong', p.phan));
        v_dong_moi := v_dong_moi + 1;
      end if;
      if p.ma_hd is not null and v_id <> p.quota_id then
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        select v_buoc, 'app_sale.quota_hop_dong', x.id,
          jsonb_build_object('quota_id', x.quota_id), jsonb_build_object('quota_id', v_id)
        from app_sale.quota_hop_dong x where x.quota_id = p.quota_id and x.ma_hd = p.ma_hd;
        update app_sale.quota_hop_dong set quota_id = v_id
        where quota_id = p.quota_id and ma_hd = p.ma_hd;
      end if;
    end loop;

    -- Dòng đợt thầu cũ: thay đợt 1 cũ bằng 1 đợt / HĐ (tháng = tháng ký, HL tính cả tháng ký và
    -- tháng hết hạn) + đợt chưa khớp HĐ để trống tháng / hiệu lực.
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    select v_buoc, 'shared.dot_thau', d.id, to_jsonb(d), null
    from shared.dot_thau d
    where d.nam_tai_chinh = g.nam_tai_chinh and d.ps = g.ps and d.ma_khach_hang = g.ma_khach_hang
      and d.nhom_san_pham = g.nhom_san_pham and d.loai = 'cu';
    delete from shared.dot_thau d
    where d.nam_tai_chinh = g.nam_tai_chinh and d.ps = g.ps and d.ma_khach_hang = g.ma_khach_hang
      and d.nhom_san_pham = g.nhom_san_pham and d.loai = 'cu';

    with dots as (
      select dot, min(ma_hd) as ma_hd, min(ngay_ky) as ngay_ky, max(thoi_han) as thoi_han
      from _tach group by dot
    ), moi as (
      insert into shared.dot_thau
        (nam_tai_chinh, bu, mien, ps, ma_khach_hang, nhom_san_pham, loai, dot, thang_thau, thoi_gian,
         trang_thai, nguon, updated_at, updated_by)
      select g.nam_tai_chinh, g.bu, g.mien, g.ps, g.ma_khach_hang, g.nhom_san_pham, 'cu', d.dot,
        case when d.ma_hd is not null then to_char(d.ngay_ky, 'YYYY-MM') end,
        case when d.ma_hd is not null and d.thoi_han > d.ngay_ky then
          least(120, greatest(1,
            (extract(year from d.thoi_han) * 12 + extract(month from d.thoi_han))
            - (extract(year from d.ngay_ky) * 12 + extract(month from d.ngay_ky)) + 1))::numeric end,
        'chinh_thuc', case when d.ma_hd is not null then 'hop_dong:' || d.ma_hd end,
        now(), 'tu_dong_hop_dong'
      from dots d
      returning id, dot
    )
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    select v_buoc, 'shared.dot_thau', m.id, null, jsonb_build_object('dot', m.dot)
    from moi m;
    get diagnostics v_id = row_count;
    v_dot_moi := v_dot_moi + v_id;
    v_nhom := v_nhom + 1;
  end loop;

  return json_build_object('nhom', v_nhom, 'dong_quota_moi', v_dong_moi, 'dot_moi', v_dot_moi, 'buoc', v_buoc);
end;
$function$;
revoke all on function app_sale.tach_dot_cu_theo_hop_dong(text, text) from public, anon, authenticated;
grant execute on function app_sale.tach_dot_cu_theo_hop_dong(text, text) to service_role;

-- Tháng thầu / hiệu lực của TỪNG đợt thầu cũ theo HĐ đã gắn với quota của đợt đó: HĐ có giá trị
-- gắn lớn nhất, hoà thì HĐ ký sau. Chỉ ghi đè dòng do hệ thống quản ('tu_dong_hop_dong') hoặc
-- còn trống; dòng người dùng sửa tay giữ nguyên. Đợt chưa khớp HĐ để trống tháng / hiệu lực.
create or replace function app_sale.dien_dot_cu_tu_hop_dong(p_nam text default 'FY26')
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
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
    select q.nam_tai_chinh as fy, q.ps, q.ma_khach_hang as kh, q.nhom_san_pham as grp, q.dot,
      min(q.bu) as bu, min(q.mien) as mien
    from shared.quota_thau q
    where q.nam_tai_chinh = p_nam and q.loai = 'cu' and q.so_luong > 0 and q.trang_thai = 'chinh_thuc'
    group by 1, 2, 3, 4, 5
  ),
  l as (
    select q.nam_tai_chinh as fy, q.ps, q.ma_khach_hang as kh, q.nhom_san_pham as grp, q.dot,
      c.ma_hd, c.ngay_ky, c.thoi_han, sum(x.sl_quota * q.don_gia) as tien
    from app_sale.quota_hop_dong x
    join shared.quota_thau q on q.id = x.quota_id and q.loai = 'cu' and q.nam_tai_chinh = p_nam
    join app_contract.contract_contracts c on c.ma_hd = x.ma_hd
    where x.cua_so = 'quota_1_4' and c.ngay_ky is not null
    group by 1, 2, 3, 4, 5, 6, 7, 8
  ),
  chon as (
    select distinct on (fy, ps, kh, grp, dot) *
    from l
    order by fy, ps, kh, grp, dot, tien desc nulls last, ngay_ky desc, ma_hd
  )
  select g.*, c.ma_hd,
    to_char(c.ngay_ky, 'YYYY-MM') as thang,
    case when c.thoi_han > c.ngay_ky then
      least(120, greatest(1,
        (extract(year from c.thoi_han) * 12 + extract(month from c.thoi_han))
        - (extract(year from c.ngay_ky) * 12 + extract(month from c.ngay_ky)) + 1))::numeric end as hl
  from g left join chon c using (fy, ps, kh, grp, dot);

  select count(*), count(ma_hd) into v_nhom, v_co_hd from _dien_dot_cu;

  update shared.dot_thau d set
    thang_thau = x.thang, thoi_gian = x.hl,
    nguon = case when x.ma_hd is not null then 'hop_dong:' || x.ma_hd end,
    trang_thai = 'chinh_thuc', updated_at = now(), updated_by = 'tu_dong_hop_dong'
  from _dien_dot_cu x
  where d.nam_tai_chinh = x.fy and d.ps = x.ps and d.ma_khach_hang = x.kh
    and d.nhom_san_pham = x.grp and d.loai = 'cu' and d.dot = x.dot
    and (d.updated_by = 'tu_dong_hop_dong'
         or (x.ma_hd is not null and (d.thang_thau is null or d.thoi_gian is null)))
    and (d.thang_thau, d.thoi_gian, d.trang_thai) is distinct from (x.thang, x.hl, 'chinh_thuc');
  get diagnostics v_sua = row_count;

  insert into shared.dot_thau
    (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, loai, dot, thang_thau, thoi_gian,
     bu, mien, trang_thai, nguon, updated_at, updated_by)
  select x.fy, x.ps, x.kh, x.grp, 'cu', x.dot, x.thang, x.hl, x.bu, x.mien, 'chinh_thuc',
    case when x.ma_hd is not null then 'hop_dong:' || x.ma_hd end, now(), 'tu_dong_hop_dong'
  from _dien_dot_cu x
  where not exists (
    select 1 from shared.dot_thau d
    where d.nam_tai_chinh = x.fy and d.ps = x.ps and d.ma_khach_hang = x.kh
      and d.nhom_san_pham = x.grp and d.loai = 'cu' and d.dot = x.dot);
  get diagnostics v_them = row_count;

  -- Dòng tự động của đợt thầu cũ không còn quota: bỏ (dòng người dùng sửa tay thì giữ).
  delete from shared.dot_thau d
  where d.nam_tai_chinh = p_nam and d.loai = 'cu' and d.updated_by = 'tu_dong_hop_dong'
    and not exists (
      select 1 from _dien_dot_cu x
      where x.fy = d.nam_tai_chinh and x.ps = d.ps and x.kh = d.ma_khach_hang
        and x.grp = d.nhom_san_pham and x.dot = d.dot);
  get diagnostics v_xoa = row_count;

  return json_build_object('dot', v_nhom, 'coHd', v_co_hd, 'them', v_them, 'sua', v_sua, 'xoa', v_xoa);
end;
$function$;

create or replace function app_sale.chay_gan_quota_hop_dong(p_actor text default 'cron'::text)
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
as $function$
declare
  v jsonb;
begin
  if not pg_try_advisory_xact_lock(hashtext('app_sale.gan_quota_hop_dong')) then
    return json_build_object('dang_chay', true);
  end if;
  -- Gắn lại liên kết → tách thầu cũ theo HĐ cho nhóm mới đủ điều kiện → điền tháng / HL từng đợt.
  v := app_sale.gan_quota_hop_dong_tu_dong()::jsonb
       || jsonb_build_object('tach_cu', app_sale.tach_dot_cu_theo_hop_dong()::jsonb)
       || jsonb_build_object('dot_cu', app_sale.dien_dot_cu_tu_hop_dong()::jsonb)
       || jsonb_build_object('luc', now(), 'nguoi', p_actor);
  insert into shared.app_config (key, value, updated_at)
  values ('gan_quota_hop_dong_lan_cuoi', v, now())
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
  return v::json;
end;
$function$;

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

    -- Thầu cũ có thể nhiều đợt (mỗi HĐ ký trước năm 1 đợt, cộng đợt chưa khớp HĐ); không gửi số = đợt 1.
    v_dot := coalesce(nullif(r->>'dot', '')::int, CASE WHEN v_loai = 'cu' THEN 1 END);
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
        -- Thầu cũ: đợt đã có quota thì chỉ thêm tháng thầu / hiệu lực. Đợt thầu cũ mới (chưa có
        -- quota) chỉ tạo cùng quota qua luu_quota_thau; edge chỉ cho admin gửi đợt thầu cũ mới.
        IF coalesce(current_setting('app.cho_tao_dot', true), '') <> '1' AND NOT EXISTS (
             SELECT 1 FROM shared.quota_thau q
             WHERE q.nam_tai_chinh = v_fy AND q.ps = v_ps AND q.ma_khach_hang = v_cust
               AND q.nhom_san_pham = v_grp AND q.loai = 'cu' AND q.dot = v_dot AND q.so_luong > 0) THEN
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
$function$;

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
      -- Thầu cũ: đợt 1 có từ trước, không cần dòng đợt; đợt khác phải có dòng đợt. Quota thầu cũ
      -- luôn tính đủ nên không bắt tháng thầu / hiệu lực.
      v_dot := coalesce(nullif(r->>'dot', '')::int, 1);
      IF v_dot <> 1 AND NOT EXISTS (
           SELECT 1 FROM shared.dot_thau d
           WHERE d.nam_tai_chinh = v_fy AND d.ps = v_ps AND d.ma_khach_hang = v_cust
             AND d.nhom_san_pham = v_grp AND d.loai = 'cu' AND d.dot = v_dot) THEN
        RAISE EXCEPTION 'dot_khong_ton_tai: thầu cũ đợt % của nhóm % — tạo đợt trước khi nhập quota',
                        v_dot, v_grp USING ERRCODE = '23503';
      END IF;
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
$function$;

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
    -- Thầu cũ: chỉ đợt mới phải kèm quota; đợt thầu cũ có sẵn được để trống (admin xoá sau).
    WHERE x->>'loai' IN ('chinh', 'bo_sung')
       OR (x->>'loai' = 'cu' AND x IN (SELECT e FROM jsonb_array_elements(coalesce(p_dots, '[]'::jsonb)) e))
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
                      CASE k.loai WHEN 'chinh' THEN 'Thầu chính' WHEN 'cu' THEN 'Thầu cũ' ELSE 'Thầu bổ sung' END, k.dot, k.grp
        USING ERRCODE = '22023';
    END IF;
  END LOOP;

  RETURN jsonb_build_object('dot', v_n_dot, 'quota', v_n_quota);
END;
$function$;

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
  -- Xoá đợt chính / bổ sung kéo theo xoá quota của đợt. Thầu cũ (edge chỉ cho admin) chỉ xoá
  -- được đợt đã hết quota: quota thầu cũ phải chuyển sang đợt khác hoặc xoá trong bảng nhập trước.
  IF p_loai IS NULL OR p_loai NOT IN ('cu', 'chinh', 'bo_sung') THEN
    RAISE EXCEPTION 'loai_khong_hop_le: %', p_loai USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM shared.scope_nhom_sp(p_fy, p_ps_row, v_cust, v_grp,
                                      p_bu, p_mien, p_ps, p_groups);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'out_of_scope: nhóm % / KH % / PS % nằm ngoài phạm vi quyền hoặc không tồn tại',
                    v_grp, v_cust, p_ps_row USING ERRCODE = '42501';
  END IF;

  IF p_loai = 'cu' AND EXISTS (
       SELECT 1 FROM shared.quota_thau q
       WHERE q.nam_tai_chinh = p_fy AND q.ps = p_ps_row AND q.ma_khach_hang = v_cust
         AND q.nhom_san_pham = v_grp AND q.loai = 'cu' AND q.dot = p_dot AND q.so_luong > 0) THEN
    RAISE EXCEPTION 'dot_cu_con_quota: thầu cũ đợt % còn quota — chuyển quota sang đợt khác hoặc xoá quota trước', p_dot
      USING ERRCODE = '22023';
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
$function$;

select app_sale.tach_dot_cu_theo_hop_dong('FY26', 'tach_dot_cu_20261207');
select app_sale.dien_dot_cu_tu_hop_dong('FY26');
