-- B1, bước 4 và 6: bỏ mặc định 'FY26' / 2026-04-01 trong các hàm quota và hợp đồng, sửa bản chụp kế hoạch,
-- chặn đổi kế hoạch và quota của năm đã khoá.
--   * p_nam không truyền = năm đang chạy (shared.nam_dang_chay()); p_fy_start không truyền = 01/04 của p_nam.
--     Cron gan-quota-hop-dong vì vậy chạy cho năm đang chạy và không đụng năm cũ.
--   * FY26 đang chạy thì kết quả của mọi hàm giống trước.
-- Chỉ thay hàm, không sửa dòng dữ liệu nào. Hoàn tác: supabase/rollbacks/.
begin;

-- Năm tài chính đang chạy; null nếu chưa có năm nào.
create or replace function shared.nam_dang_chay()
returns text language sql stable set search_path to ''
as $function$ select fy from shared.nam_tai_chinh where trang_thai = 'dang_chay' $function$;

-- Ngày đầu năm: FY27 → 2027-04-01.
create or replace function shared.dau_nam(p_fy text)
returns date language sql immutable strict set search_path to ''
as $function$ select pg_catalog.make_date(2000 + substr(p_fy, 3, 2)::int, 4, 1) $function$;

revoke all on function shared.nam_dang_chay(), shared.dau_nam(text) from public, anon, authenticated;
grant execute on function shared.nam_dang_chay(), shared.dau_nam(text) to service_role;


-- ── 1) Hàm chỉ đổi giá trị mặc định ──

CREATE OR REPLACE FUNCTION app_sale.dien_dot_cu_tu_hop_dong(p_nam text DEFAULT shared.nam_dang_chay())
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

CREATE OR REPLACE FUNCTION app_sale.tach_dot_cu_theo_hop_dong(p_nam text DEFAULT shared.nam_dang_chay(), p_buoc text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
AS $function$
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
      -- Nhóm đã tách một lần mà nay toàn bộ quota lại ở đợt 1 là do người dùng dồn tay:
      -- giữ nguyên, không tách lại (09/12/2026).
      and not exists (
        select 1 from app_sale.quota_chuan_hoa_log l
        where l.buoc like 'tach\_dot\_cu\_%' and l.bang = 'shared.dot_thau' and l.truoc is not null
          and l.truoc->>'nam_tai_chinh' = n.nam_tai_chinh and l.truoc->>'ps' = n.ps
          and l.truoc->>'ma_khach_hang' = n.ma_khach_hang and l.truoc->>'nhom_san_pham' = n.nhom_san_pham)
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

CREATE OR REPLACE FUNCTION app_sale.gan_tay_quota_hop_dong(p_quota_id bigint, p_contract_item_id integer, p_khoa text, p_sl_hd numeric, p_nguoi text, p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
declare
  q record;
  h record;
  v_id bigint;
begin
  if p_sl_hd is null or p_sl_hd <= 0 then
    raise exception 'sl_khong_hop_le';
  end if;
  select * into q from app_sale.quota_theo_khoa(p_nam) x
   where x.quota_id = p_quota_id and x.khoa_sp = p_khoa limit 1;
  if not found then raise exception 'khong_tim_thay_quota'; end if;
  select * into h from app_sale.v_hop_dong_dong x
   where x.contract_item_id = p_contract_item_id and x.khoa_sp = p_khoa limit 1;
  if not found then raise exception 'khong_tim_thay_dong_hd'; end if;
  if p_sl_hd > h.so_luong then raise exception 'sl_vuot_dong_hd'; end if;

  delete from app_sale.quota_hop_dong
   where cach_gan = 'tu_dong'
     and (quota_id = p_quota_id or contract_item_id = p_contract_item_id);

  insert into app_sale.quota_hop_dong
    (quota_id, contract_item_id, ma_hd, khoa_sp, cua_so, sl_hd, sl_quota, cach_gan, quy_tac, nguoi_gan)
  values (p_quota_id, p_contract_item_id, h.ma_hd, p_khoa,
    case when q.tt = 'cu' then 'quota_1_4' else 'trong_nam' end,
    p_sl_hd, p_sl_hd / q.dinh_muc / q.n_khoa_bo, 'tay', 'tay', p_nguoi)
  on conflict (quota_id, contract_item_id, khoa_sp) do update
    set sl_hd = excluded.sl_hd, sl_quota = excluded.sl_quota, cua_so = excluded.cua_so,
        cach_gan = 'tay', quy_tac = 'tay', nguoi_gan = excluded.nguoi_gan, gan_luc = now()
  returning id into v_id;
  return json_build_object('id', v_id);
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.them_quota_theo_hop_dong(p_contract_item_id integer, p_khoa text, p_ps text, p_nhom text, p_bo_vat_tu text, p_san_pham text, p_don_gia numeric, p_sl numeric, p_loai text, p_dot integer, p_thang text, p_hieu_luc numeric, p_tao_dot_cu boolean, p_groups text[], p_nguoi text, p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
declare
  r jsonb;
begin
  r := app_sale.ghi_quota_theo_hop_dong(jsonb_build_array(jsonb_build_object(
    'viec', 'them', 'khoa', p_khoa, 'itemId', p_contract_item_id, 'ps', p_ps, 'nhom', p_nhom,
    'kh', (select v.ma_kh from app_sale.v_hop_dong_dong v where v.contract_item_id = p_contract_item_id limit 1),
    'boVatTu', p_bo_vat_tu, 'sanPham', p_san_pham, 'donGia', p_don_gia, 'sl', p_sl, 'loai', p_loai,
    'dot', p_dot, 'thang', p_thang, 'hieuLuc', p_hieu_luc)), p_tao_dot_cu, p_groups, p_nguoi, p_nam)::jsonb -> 0;
  if not (r->>'ok')::boolean then raise exception '%', r->>'loi'; end if;
  return r::json;
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.ung_vien_quota_nhieu_khoa(p_khoa jsonb, p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS TABLE(ma_kh text, khoa text, nguon text, ps text, nhom text, bo_vat_tu text, san_pham text, ma_san_pham text, don_gia numeric, bu text, mien text, khach_hang text)
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
with can as materialized (
  select distinct x->>'kh' as ma_kh, x->>'khoa' as khoa from jsonb_array_elements(p_khoa) x
),
k as materialized (select v.nut, v.khoa from app_sale.v_khoa_so_sanh_sp v),
nut as materialized (
  -- Bỏ mã có cặp nối mã (riêng KH trước, chung sau) trỏ sang khoá khác: quota_theo_khoa đếm vào khoá kia.
  select c.ma_kh, c.khoa, k.nut
  from can c join k on k.khoa = c.khoa
  left join lateral (
    select coalesce(k2.khoa, a.nut_den) as khoa
    from app_sale.khoa_sp_alias a left join k k2 on k2.nut = a.nut_den
    where a.nut_tu = k.nut and (a.ma_kh = c.ma_kh or a.ma_kh is null)
    order by a.ma_kh nulls last limit 1
  ) al on true
  where left(k.nut, 2) in ('S:', 'B:') and coalesce(al.khoa, c.khoa) = c.khoa
  union
  select c.ma_kh, c.khoa, a.nut_tu
  from app_sale.khoa_sp_alias a left join k on k.nut = a.nut_den
  join can c on c.khoa = coalesce(k.khoa, a.nut_den) and (a.ma_kh = c.ma_kh or a.ma_kh is null)
  where left(a.nut_tu, 2) in ('S:', 'B:')
),
st as materialized (
  select s.ma_khach_hang as ma_kh, s.ps, s.nhom_san_pham as nhom, coalesce(s.bo_vat_tu, '') as bo_vat_tu,
    s.san_pham, btrim(s.ma_san_pham) as ma, coalesce(s.don_gia, 0) as don_gia,
    min(s.bu) as bu, min(s.mien) as mien, min(s.khach_hang) as khach_hang
  from shared.sale_target s
  where s.nam_tai_chinh = p_nam and s.ma_khach_hang in (select ma_kh from can) and s.bu is distinct from 'test'
  group by 1, 2, 3, 4, 5, 6, 7
),
nhom_ps as (
  select st.ma_kh, st.ps, st.nhom, min(st.bu) as bu, min(st.mien) as mien, min(st.khach_hang) as khach_hang
  from st group by 1, 2, 3
),
kh as materialized (
  select distinct nut.khoa, st.* from st
  join nut on nut.ma_kh = st.ma_kh and nut.nut in ('S:' || st.ma, 'B:' || st.ma)
),
dm as (
  select distinct nut.ma_kh, nut.khoa, btrim(m.nhom_san_pham) as nhom, m.bo_vat_tu, m.san_pham, btrim(m.ma_san_pham) as ma
  from shared.dm_bo_vat_tu_mapping m join nut on nut.nut = 'S:' || btrim(m.ma_san_pham)
  where m.bo_vat_tu like 'Vật tư riêng lẻ%'
  union
  select nut.ma_kh, nut.khoa, btrim(b.nhom_san_pham), b.bo_vat_tu, b.bo_vat_tu, btrim(b.ma_bo_vat_tu)
  from shared.dm_bo_vat_tu b join nut on nut.nut = 'B:' || btrim(b.ma_bo_vat_tu)
  union
  select nut.ma_kh, nut.khoa, btrim(v.nhom_san_pham), 'Vật tư riêng lẻ - ' || btrim(v.nhom_san_pham), v.san_pham, btrim(v.ma_san_pham)
  from shared.dm_vat_tu v join nut on nut.nut = 'S:' || btrim(v.ma_san_pham)
  where not exists (
    select 1 from shared.dm_bo_vat_tu_mapping m
    where btrim(m.ma_san_pham) = btrim(v.ma_san_pham) and btrim(m.nhom_san_pham) = btrim(v.nhom_san_pham)
      and m.bo_vat_tu like 'Vật tư riêng lẻ%')
)
select kh.ma_kh, kh.khoa, 'ke_hoach', kh.ps, kh.nhom, kh.bo_vat_tu, kh.san_pham, kh.ma, kh.don_gia, kh.bu, kh.mien, kh.khach_hang
from kh
union all
select dm.ma_kh, dm.khoa, 'danh_muc', n.ps, n.nhom, dm.bo_vat_tu, dm.san_pham, dm.ma, null, n.bu, n.mien, n.khach_hang
from dm join nhom_ps n on n.ma_kh = dm.ma_kh and n.nhom = dm.nhom
where coalesce(dm.san_pham, '') <> ''
  and not exists (
    select 1 from kh where kh.ma_kh = dm.ma_kh and kh.khoa = dm.khoa and kh.ps = n.ps and kh.nhom = n.nhom
      and kh.bo_vat_tu = dm.bo_vat_tu and kh.san_pham = dm.san_pham)
order by 1, 2, 3 desc, 4, 5, 7, 9;
$function$;

CREATE OR REPLACE FUNCTION app_sale.ung_vien_quota_theo_khoa(p_ma_kh text, p_khoa text, p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS TABLE(nguon text, ps text, nhom text, bo_vat_tu text, san_pham text, ma_san_pham text, don_gia numeric, bu text, mien text, khach_hang text)
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
  select u.nguon, u.ps, u.nhom, u.bo_vat_tu, u.san_pham, u.ma_san_pham, u.don_gia, u.bu, u.mien, u.khach_hang
  from app_sale.ung_vien_quota_nhieu_khoa(
    jsonb_build_array(jsonb_build_object('kh', p_ma_kh, 'khoa', p_khoa)), p_nam) u;
$function$;

CREATE OR REPLACE FUNCTION app_sale.hop_dong_theo_khoa(p_fy_start date DEFAULT shared.dau_nam(shared.nam_dang_chay()), p_thang text DEFAULT NULL::text)
 RETURNS TABLE(contract_item_id integer, ma_hd text, so_hd text, ma_chung text, ma_kh text, khoa_sp text, ps text, mien text, ngay_ky date, thoi_han date, cua_so text, so_luong numeric, thanh_tien numeric, sl_ban_truoc numeric, sl_con_lai_dau_fy numeric)
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'app_contract', 'pg_temp'
AS $function$
with tham_so as (
  select coalesce(p_thang,
           (select value #>> '{}' from shared.app_config where key = 'current_month'),
           to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM')) as thang
),
h as (
  select hd.contract_item_id, hd.ma_hd, hd.so_hd, hd.ma_chung, hd.ma_kh, hd.khoa_sp,
    coalesce(hd.ps, hd.ten_ps) as ps, hd.mien, hd.ngay_ky, hd.thoi_han,
    case
      when hd.ngay_ky < p_fy_start and coalesce(hd.thoi_han, 'infinity'::date) >= p_fy_start then 'truoc'
      when hd.ngay_ky >= p_fy_start
       and hd.ngay_ky < (to_date(ts.thang || '-01', 'YYYY-MM-DD') + interval '1 month') then 'trong'
    end as cua_so,
    hd.so_luong, hd.thanh_tien
  from app_sale.v_hop_dong_dong hd
  cross join tham_so ts
  where hd.khoa_sp is not null
),
-- SL đã xuất hóa đơn TRƯỚC đầu năm TC theo số HĐ × mã chung (cùng nguồn với
-- app_contract.contract_items_remaining_view). Hóa đơn chỉ có từ 04/2025.
ban_truoc as (
  select hb.so_hd, hb.ma_chung, sum(coalesce(hb.so_luong, 0)) as sl
  from app_contract.hoa_don_bovattu hb
  where hb.ma_chung is not null and hb.ngay_tai_lieu < p_fy_start
  group by 1, 2
),
luy_ke as (
  select h.*, coalesce(b.sl, 0) as ban,
    sum(h.so_luong) over (partition by h.so_hd, h.ma_chung order by h.contract_item_id) as cum_end
  from h
  left join ban_truoc b on b.so_hd = h.so_hd and b.ma_chung = h.ma_chung
  where h.cua_so is not null
)
-- phần đã bán trừ dần theo thứ tự dòng (FIFO) trong cùng số HĐ × mã chung
select l.contract_item_id, l.ma_hd, l.so_hd, l.ma_chung, l.ma_kh, l.khoa_sp, l.ps, l.mien,
  l.ngay_ky, l.thoi_han, l.cua_so, l.so_luong, l.thanh_tien,
  l.ban,
  case when l.cua_so = 'truoc'
       then l.cum_end - greatest(l.cum_end - l.so_luong, least(l.cum_end, l.ban)) end
from luy_ke l;
$function$;


-- ── 2) Hàm có ngày đầu năm: suy từ p_nam khi không truyền p_fy_start ──

CREATE OR REPLACE FUNCTION app_sale.quota_theo_khoa(p_nam text DEFAULT shared.nam_dang_chay(), p_fy_start date DEFAULT NULL::date, p_thang text DEFAULT NULL::text)
 RETURNS TABLE(quota_id bigint, ma_khach_hang text, khoa_sp text, ps text, loai text, dot integer, thang_thau text, tt text, chinh_truoc_fy boolean, bu text, mien text, nhom_san_pham text, san_pham text, ma_san_pham text, so_luong numeric, don_gia numeric, bung boolean, dinh_muc numeric, n_khoa_bo integer, sl numeric, tien numeric)
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
AS $function$
with tham_so as (
  select
    coalesce(p_thang,
             (select value #>> '{}' from shared.app_config where key = 'current_month'),
             to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM')) as thang,
    to_char(coalesce(p_fy_start, shared.dau_nam(p_nam)), 'YYYY-MM') as fy_thang
),
k as (select nut, khoa from app_sale.v_khoa_so_sanh_sp),
-- ghép mã đã duyệt (app_sale.khoa_sp_alias): nút quota → nút HĐ, riêng KH hoặc mọi KH (ma_kh null)
alias as (
  select a.ma_kh, a.nut_tu, coalesce(k.khoa, a.nut_den) as khoa
  from app_sale.khoa_sp_alias a left join k on k.nut = a.nut_den
),
-- quota chính thức của năm, kèm trạng thái đợt giống lib/quota.js trangThaiDot
q0 as (
  select q.id, q.ma_khach_hang, q.ps, q.loai, q.dot, q.bu, q.mien, q.nhom_san_pham,
    q.san_pham, q.ma_san_pham, q.so_luong, q.don_gia, d.thang_thau,
    case
      when q.loai = 'cu' then 'cu'
      when shared.het_han_dot(d.thang_thau, d.thoi_gian) is null or d.thang_thau > ts.thang then 'up'
      when shared.het_han_dot(d.thang_thau, d.thoi_gian) < ts.thang
       and shared.het_han_dot(d.thang_thau, d.thoi_gian) < ts.fy_thang then 'het'
      else 'on'
    end as tt,
    (q.loai = 'chinh' and d.thang_thau < ts.fy_thang) as chinh_truoc_fy
  from shared.quota_thau q
  cross join tham_so ts
  left join shared.dot_thau d
    on d.nam_tai_chinh = q.nam_tai_chinh and d.ps = q.ps and d.ma_khach_hang = q.ma_khach_hang
   and d.nhom_san_pham = q.nhom_san_pham and d.loai = q.loai and d.dot = q.dot
  where q.nam_tai_chinh = p_nam
    and q.trang_thai = 'chinh_thuc'
    and q.bu is distinct from 'test'
    and coalesce(q.so_luong, 0) <> 0
),
-- bộ chưa có mã chung → linh kiện (nhóm thay thế đã gộp 1 khoá trong v_khoa_so_sanh_sp)
bo_bung as (
  select trim(b.ma_bo_vat_tu) as ma_bo
  from shared.dm_bo_vat_tu b
  where coalesce(trim(b.ma_chung), '') in ('', 'Chưa có')
),
gia_sp as (
  select trim(ma_san_pham) as sp, avg(nullif(don_gia_thau_moi, 0)) as gia
  from shared.dm_vat_tu
  group by 1
),
linh_kien as (
  select trim(m.ma_bo_vat_tu) as ma_bo, k.khoa,
         max(m.so_luong_dinh_muc) as dinh_muc,
         avg(g.gia) as gia
  from shared.dm_bo_vat_tu_mapping m
  join bo_bung bb on bb.ma_bo = trim(m.ma_bo_vat_tu)
  join k on k.nut = 'S:' || trim(m.ma_san_pham)
  left join gia_sp g on g.sp = trim(m.ma_san_pham)
  group by 1, 2
),
linh_kien_gia as (
  select lk.*,
    lk.dinh_muc * coalesce(lk.gia, avg(lk.gia) over (partition by lk.ma_bo), 1) as trong_so
  from linh_kien lk
),
linh_kien_w as (
  select lk.*,
    lk.trong_so / nullif(sum(lk.trong_so) over (partition by lk.ma_bo), 0) as ty_trong,
    count(*) over (partition by lk.ma_bo)::int as n_khoa
  from linh_kien_gia lk
)
-- sản phẩm lẻ / bộ có mã chung
select q0.id, q0.ma_khach_hang,
       coalesce(al.khoa, kb.khoa, ks.khoa, 'Q:' || coalesce(trim(q0.ma_san_pham), q0.san_pham)),
       q0.ps, q0.loai, q0.dot, q0.thang_thau, q0.tt, q0.chinh_truoc_fy,
       q0.bu, q0.mien, q0.nhom_san_pham, q0.san_pham, q0.ma_san_pham,
       q0.so_luong, q0.don_gia,
       false, 1::numeric, 1,
       q0.so_luong, q0.so_luong * q0.don_gia
from q0
left join k kb on kb.nut = 'B:' || trim(q0.ma_san_pham)
left join k ks on ks.nut = 'S:' || trim(q0.ma_san_pham)
left join lateral (
  select al.khoa from alias al
  where (al.ma_kh = q0.ma_khach_hang or al.ma_kh is null)
    and al.nut_tu in ('S:' || trim(q0.ma_san_pham), 'B:' || trim(q0.ma_san_pham),
                      'Q:' || coalesce(trim(q0.ma_san_pham), q0.san_pham))
  order by al.ma_kh nulls last limit 1
) al on true
where not exists (select 1 from bo_bung bb where bb.ma_bo = trim(q0.ma_san_pham))
union all
-- bộ chưa có mã chung: bung ra linh kiện (SL × định mức; tiền chia theo giá × định mức)
select q0.id, q0.ma_khach_hang, lk.khoa,
       q0.ps, q0.loai, q0.dot, q0.thang_thau, q0.tt, q0.chinh_truoc_fy,
       q0.bu, q0.mien, q0.nhom_san_pham, q0.san_pham, q0.ma_san_pham,
       q0.so_luong, q0.don_gia,
       true, lk.dinh_muc, lk.n_khoa,
       q0.so_luong * lk.dinh_muc, q0.so_luong * q0.don_gia * lk.ty_trong
from q0
join linh_kien_w lk on lk.ma_bo = trim(q0.ma_san_pham);
$function$;

CREATE OR REPLACE FUNCTION shared.doi_chieu_quota_hop_dong(p_nam text DEFAULT shared.nam_dang_chay(), p_fy_start date DEFAULT NULL::date, p_thang text DEFAULT NULL::text)
 RETURNS TABLE(ma_khach_hang text, khach_hang text, mien text, bu text, nhom_san_pham text, khoa_sp text, ten_sp text, ma_san_pham_quota text, bung_bo text, ps_quota text, ps_hop_dong text, sl_quota_1_4 numeric, sl_quota_chinh_on numeric, sl_quota_bs_on numeric, sl_quota_up numeric, sl_quota_het numeric, tien_quota_1_4 numeric, tien_quota_on numeric, tien_quota_up numeric, sl_hd_truoc_fy numeric, sl_hd_con_lai_dau_fy numeric, sl_hd_trong_fy numeric, tien_hd_truoc_fy numeric, tien_hd_trong_fy numeric, gia_quota numeric, gia_hd numeric, so_hd_truoc_fy text, so_hd_trong_fy text, ngay_ky_gan_nhat date, kq_quota_1_4 text, kq_trong_fy text, canh_bao text)
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'public', 'pg_temp'
AS $function$
with k as (select nut, khoa from app_sale.v_khoa_so_sanh_sp),
qk as (select * from app_sale.quota_theo_khoa(p_nam, p_fy_start, p_thang)),
qa as (
  select qk.ma_khach_hang as ma_kh, qk.khoa_sp as khoa,
    string_agg(distinct qk.mien, ', ') as mien,
    string_agg(distinct qk.bu, ', ') as bu,
    string_agg(distinct qk.nhom_san_pham, ', ') as nhom_san_pham,
    string_agg(distinct qk.san_pham, ' | ') as ten_sp,
    string_agg(distinct qk.ma_san_pham, ' | ') as ma_sp,
    string_agg(distinct case when qk.bung then qk.ma_san_pham end, ', ') as bung_bo,
    string_agg(distinct qk.ps, ', ') as ps,
    sum(qk.sl) filter (where qk.tt = 'cu') as sl_cu,
    sum(qk.sl) filter (where qk.tt = 'on' and qk.loai = 'chinh') as sl_chinh_on,
    sum(qk.sl) filter (where qk.tt = 'on' and qk.loai = 'bo_sung') as sl_bs_on,
    sum(qk.sl) filter (where qk.tt = 'up') as sl_up,
    sum(qk.sl) filter (where qk.tt = 'het') as sl_het,
    sum(qk.tien) filter (where qk.tt = 'cu') as tien_cu,
    sum(qk.tien) filter (where qk.tt = 'on') as tien_on,
    sum(qk.tien) filter (where qk.tt = 'up') as tien_up,
    sum(qk.so_luong * qk.don_gia) filter (where not qk.bung)
      / nullif(sum(qk.so_luong) filter (where not qk.bung), 0) as gia,
    bool_or(qk.chinh_truoc_fy) as chinh_truoc_fy
  from qk
  group by 1, 2
),
hd as (select * from app_sale.hop_dong_theo_khoa(coalesce(p_fy_start, shared.dau_nam(p_nam)), p_thang)),
ha as (
  select h.ma_kh, h.khoa_sp as khoa,
    string_agg(distinct h.mien, ', ') as mien,
    string_agg(distinct h.ps, ', ') as ps,
    sum(h.so_luong) filter (where h.cua_so = 'truoc') as sl_truoc,
    sum(h.sl_con_lai_dau_fy) filter (where h.cua_so = 'truoc') as sl_con_lai_truoc,
    sum(h.so_luong) filter (where h.cua_so = 'trong') as sl_trong,
    sum(h.thanh_tien) filter (where h.cua_so = 'truoc') as tien_truoc,
    sum(h.thanh_tien) filter (where h.cua_so = 'trong') as tien_trong,
    sum(h.thanh_tien) / nullif(sum(h.so_luong), 0) as gia,
    string_agg(distinct case when h.cua_so = 'truoc' then h.so_hd end, ' | ') as so_hd_truoc,
    string_agg(distinct case when h.cua_so = 'trong' then h.so_hd end, ' | ') as so_hd_trong,
    max(h.ngay_ky) as ngay_ky_max,
    bool_or(h.cua_so = 'truoc' and h.ngay_ky < date '2025-04-01') as hd_truoc_du_lieu_hd
  from hd h
  group by 1, 2
),
ten_khoa as (
  select k.khoa,
    min(coalesce(b.bo_vat_tu, v.san_pham)) as ten,
    min(coalesce(b.nhom_san_pham, v.nhom_san_pham)) as nhom,
    min(coalesce(b.bu_code, v.bu_code)) as bu
  from k
  left join shared.dm_vat_tu v
    on k.nut = 'S:' || trim(v.ma_san_pham)
  left join shared.dm_bo_vat_tu b
    on k.nut = 'B:' || trim(b.ma_bo_vat_tu)
  group by 1
),
gop as (
  select coalesce(qa.ma_kh, ha.ma_kh) as ma_kh, coalesce(qa.khoa, ha.khoa) as khoa, qa, ha
  from qa full join ha on ha.ma_kh = qa.ma_kh and ha.khoa = qa.khoa
),
kq as (
  select g.*,
    coalesce((g.qa).sl_cu, 0) as q14,
    coalesce((g.qa).sl_chinh_on, 0) + coalesce((g.qa).sl_bs_on, 0) as qon,
    coalesce((g.qa).sl_up, 0) as qup,
    coalesce((g.ha).sl_con_lai_truoc, 0) as h14,
    coalesce((g.ha).sl_trong, 0) as hfy
  from gop g
)
select
  kq.ma_kh,
  kh.customer_name,
  coalesce((kq.qa).mien, (kq.ha).mien),
  coalesce((kq.qa).bu, tk.bu),
  coalesce((kq.qa).nhom_san_pham, tk.nhom),
  kq.khoa,
  coalesce((kq.qa).ten_sp, tk.ten),
  (kq.qa).ma_sp,
  (kq.qa).bung_bo,
  (kq.qa).ps,
  (kq.ha).ps,
  (kq.qa).sl_cu, (kq.qa).sl_chinh_on, (kq.qa).sl_bs_on, (kq.qa).sl_up, (kq.qa).sl_het,
  round((kq.qa).tien_cu), round((kq.qa).tien_on), round((kq.qa).tien_up),
  (kq.ha).sl_truoc, (kq.ha).sl_con_lai_truoc, (kq.ha).sl_trong,
  round((kq.ha).tien_truoc), round((kq.ha).tien_trong),
  round((kq.qa).gia), round((kq.ha).gia),
  (kq.ha).so_hd_truoc, (kq.ha).so_hd_trong, (kq.ha).ngay_ky_max,
  case when kq.q14 = 0 and kq.h14 = 0 then null
       when kq.h14 = 0 and coalesce((kq.ha).sl_truoc, 0) > 0 then 'HĐ đã bán hết trước 1/4'
       when kq.h14 = 0 then 'Chỉ có quota'
       when kq.q14 = 0 then 'Chỉ có HĐ'
       when kq.q14 = kq.h14 then 'Khớp'
       when kq.q14 > kq.h14 then 'Quota > HĐ'
       else 'HĐ > quota' end,
  case when kq.qon = 0 and kq.hfy = 0 then null
       when kq.hfy = 0 then 'Chỉ có quota'
       when kq.qon = 0 then 'Chỉ có HĐ'
       when kq.qon = kq.hfy then 'Khớp'
       when kq.qon > kq.hfy then 'Quota > HĐ'
       else 'HĐ > quota' end,
  nullif(concat_ws('; ',
    case when kq.qup > 0 and kq.hfy > kq.qon then 'Upcoming nhưng đã có HĐ trong năm' end,
    case when (kq.qa).chinh_truoc_fy then 'Quota chính có tháng thầu trước năm TC' end,
    case when (kq.qa).gia > 0 and (kq.ha).gia > 0
          and abs((kq.ha).gia / (kq.qa).gia - 1) > 0.01
          and abs((kq.ha).gia / (kq.qa).gia - 1.05) > 0.01 then 'Lệch giá' end,
    case when kq.khoa like 'Q:%' then 'Mã SP quota chưa có trong danh mục' end,
    case when (kq.ha).hd_truoc_du_lieu_hd then 'Có HĐ ký trước 04/2025: thiếu hóa đơn cũ, SL còn lại có thể cao hơn thực tế' end
  ), '')
from kq
left join ten_khoa tk on tk.khoa = kq.khoa
left join shared.dm_khach_hang kh on kh.customer_id = kq.ma_kh
order by kq.ma_kh, kq.khoa;
$function$;

CREATE OR REPLACE FUNCTION app_sale.gan_quota_hop_dong_tu_dong(p_nam text DEFAULT shared.nam_dang_chay(), p_fy_start date DEFAULT NULL::date, p_thang text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
AS $function$
declare
  v_xoa int;
  v_them int;
  v_kq json;
begin
  delete from app_sale.quota_hop_dong l
  using shared.quota_thau q
  where q.id = l.quota_id and q.nam_tai_chinh = p_nam and l.cach_gan = 'tu_dong';
  get diagnostics v_xoa = row_count;

  with khop as (
    select d.ma_khach_hang, d.khoa_sp, 'quota_1_4'::text as cua_so
    from shared.doi_chieu_quota_hop_dong(p_nam, p_fy_start, p_thang) d
    where d.kq_quota_1_4 = 'Khớp'
    union all
    select d.ma_khach_hang, d.khoa_sp, 'trong_nam'
    from shared.doi_chieu_quota_hop_dong(p_nam, p_fy_start, p_thang) d
    where d.kq_trong_fy = 'Khớp'
  ),
  tay_q as (select distinct quota_id from app_sale.quota_hop_dong where cach_gan = 'tay'),
  tay_h as (select distinct contract_item_id from app_sale.quota_hop_dong where cach_gan = 'tay'),
  qs as (
    select q.quota_id, q.ma_khach_hang, q.khoa_sp, kh.cua_so, q.sl, q.dinh_muc, q.n_khoa_bo,
      sum(q.sl) over w as e
    from app_sale.quota_theo_khoa(p_nam, p_fy_start, p_thang) q
    join khop kh on kh.ma_khach_hang = q.ma_khach_hang and kh.khoa_sp = q.khoa_sp
     and kh.cua_so = case when q.tt = 'cu' then 'quota_1_4' when q.tt = 'on' then 'trong_nam' end
    where q.quota_id not in (select quota_id from tay_q)
      and q.sl > 0
    window w as (partition by q.ma_khach_hang, q.khoa_sp, kh.cua_so
                 order by q.ps nulls last, q.thang_thau nulls last, q.loai, q.dot, q.quota_id
                 rows unbounded preceding)
  ),
  hs as (
    select h.contract_item_id, h.ma_hd, h.ma_kh, h.khoa_sp, kh.cua_so,
      case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end as sl,
      sum(case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end) over w as e
    from app_sale.hop_dong_theo_khoa(coalesce(p_fy_start, shared.dau_nam(p_nam)), p_thang) h
    join khop kh on kh.ma_khach_hang = h.ma_kh and kh.khoa_sp = h.khoa_sp
     and kh.cua_so = case h.cua_so when 'truoc' then 'quota_1_4' when 'trong' then 'trong_nam' end
    where h.contract_item_id not in (select contract_item_id from tay_h)
      and case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end > 0
    window w as (partition by h.ma_kh, h.khoa_sp, kh.cua_so
                 order by h.ps nulls last, h.ngay_ky, h.ma_hd, h.contract_item_id
                 rows unbounded preceding)
  ),
  cat as (
    select qs.quota_id, hs.contract_item_id, hs.ma_hd, qs.khoa_sp, qs.cua_so,
      least(qs.e, hs.e) - greatest(qs.e - qs.sl, hs.e - hs.sl) as sl_hd,
      qs.dinh_muc, qs.n_khoa_bo
    from qs
    join hs on hs.ma_kh = qs.ma_khach_hang and hs.khoa_sp = qs.khoa_sp and hs.cua_so = qs.cua_so
     and hs.e - hs.sl < qs.e and qs.e - qs.sl < hs.e
  )
  insert into app_sale.quota_hop_dong
    (quota_id, contract_item_id, ma_hd, khoa_sp, cua_so, sl_hd, sl_quota, cach_gan, quy_tac, nguoi_gan)
  select quota_id, contract_item_id, ma_hd, khoa_sp, cua_so, sl_hd,
    sl_hd / dinh_muc / n_khoa_bo, 'tu_dong', 'khop_sl_' || cua_so, 'gan_quota_hop_dong_tu_dong'
  from cat
  where sl_hd > 0;
  get diagnostics v_them = row_count;

  select json_build_object(
    'xoa_tu_dong', v_xoa,
    'them', v_them,
    'so_dong_quota_co_lien_ket', (select count(distinct l.quota_id) from app_sale.quota_hop_dong l
                                  join shared.quota_thau q on q.id = l.quota_id where q.nam_tai_chinh = p_nam),
    'so_dong_hd_co_lien_ket', (select count(distinct l.contract_item_id) from app_sale.quota_hop_dong l
                               join shared.quota_thau q on q.id = l.quota_id where q.nam_tai_chinh = p_nam)
  ) into v_kq;
  return v_kq;
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.dong_bo_dot_theo_hop_dong(p_nam text DEFAULT shared.nam_dang_chay(), p_fy_start date DEFAULT NULL::date)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
declare
  v_dau date := coalesce(p_fy_start, shared.dau_nam(p_nam));
  v_phu int;
  v_hop_le int;
  v_sua int;
  v_thang text := coalesce((select value #>> '{}' from shared.app_config where key = 'current_month'),
                           to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM'));
begin
  drop table if exists _dot_phu_du;
  create temp table _dot_phu_du on commit drop as
  with phu as (
    select q.ps, q.ma_khach_hang as kh, q.nhom_san_pham as grp, q.loai, q.dot
    from shared.quota_thau q
    where q.nam_tai_chinh = p_nam and q.so_luong > 0 and q.trang_thai = 'chinh_thuc'
      and q.bu is distinct from 'test'
    group by 1, 2, 3, 4, 5
    having bool_and(exists (select 1 from app_sale.quota_hop_dong x where x.quota_id = q.id))
  ),
  l as (
    select p.ps, p.kh, p.grp, p.loai, p.dot, c.ma_hd, c.ngay_ky, c.thoi_han,
      sum(x.sl_quota * q.don_gia) as tien
    from phu p
    join shared.quota_thau q on q.nam_tai_chinh = p_nam and q.ps = p.ps and q.ma_khach_hang = p.kh
     and q.nhom_san_pham = p.grp and q.loai = p.loai and q.dot = p.dot
    join app_sale.quota_hop_dong x on x.quota_id = q.id
    join app_contract.contract_contracts c on c.ma_hd = x.ma_hd
    group by 1, 2, 3, 4, 5, 6, 7, 8
  ),
  -- Nhiều hợp đồng: lấy hợp đồng có giá trị gắn lớn nhất, hoà thì ký sau (giống dien_dot_cu, nhãn HĐ).
  chon as (
    select distinct on (ps, kh, grp, loai, dot) *
    from l
    order by ps, kh, grp, loai, dot, tien desc nulls last, ngay_ky desc nulls last, ma_hd
  )
  select ps, kh, grp, loai, dot, ma_hd, to_char(ngay_ky, 'YYYY-MM') as thang,
    ((extract(year from thoi_han) * 12 + extract(month from thoi_han))
     - (extract(year from ngay_ky) * 12 + extract(month from ngay_ky)) + 1)::numeric as hl,
    coalesce(thoi_han > ngay_ky
             and to_char(ngay_ky, 'YYYY-MM') <= v_thang
             and (loai = 'cu') = (ngay_ky < v_dau), false) as hop_le
  from chon;
  update _dot_phu_du set hop_le = false where hl > 120;

  select count(*), count(*) filter (where hop_le) into v_phu, v_hop_le from _dot_phu_du;

  with cu as (
    select d.id, to_jsonb(d) as truoc, x.thang, x.hl, x.ma_hd
    from shared.dot_thau d
    join _dot_phu_du x on x.hop_le and x.ps = d.ps and x.kh = d.ma_khach_hang
     and x.grp = d.nhom_san_pham and x.loai = d.loai and x.dot = d.dot
    where d.nam_tai_chinh = p_nam
      and (d.thang_thau, d.thoi_gian) is distinct from (x.thang, x.hl)
  ),
  -- updated_by khác 'tu_dong_hop_dong' để dien_dot_cu_tu_hop_dong không xoá trắng khi mất liên kết.
  sua as (
    update shared.dot_thau d set thang_thau = cu.thang, thoi_gian = cu.hl,
      nguon = 'hop_dong:' || cu.ma_hd, updated_at = now(), updated_by = 'hop_dong_phu_du'
    from cu where d.id = cu.id
    returning d.id, to_jsonb(d) as sau
  )
  insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
  select 'dot_theo_hd_phu_du', 'shared.dot_thau', cu.id, cu.truoc, sua.sau
  from cu join sua on sua.id = cu.id;
  get diagnostics v_sua = row_count;

  return json_build_object('phu_du', v_phu, 'bo_qua', v_phu - v_hop_le, 'sua', v_sua);
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.goi_y_dot_tu_hop_dong(p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS json
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
with thieu as (
  select d.nam_tai_chinh, d.ps, d.ma_khach_hang, d.nhom_san_pham, d.loai, d.dot
  from shared.dot_thau d
  where d.nam_tai_chinh = p_nam
    and d.trang_thai = 'chinh_thuc'
    and d.loai in ('cu', 'chinh', 'bo_sung')
    and (coalesce(d.thang_thau, '') !~ '^\d{4}-\d{2}$'
         or d.thoi_gian is null or d.thoi_gian <> trunc(d.thoi_gian)
         or d.thoi_gian not between 1 and 120)
),
qk as (
  select distinct t.ps, t.ma_khach_hang, t.nhom_san_pham, t.loai, t.dot, q.khoa_sp
  from thieu t
  join app_sale.quota_theo_khoa(p_nam) q
    on q.ps = t.ps and q.ma_khach_hang = t.ma_khach_hang
   and q.nhom_san_pham = t.nhom_san_pham and q.loai = t.loai and q.dot = t.dot
),
so_khoa as (
  select ps, ma_khach_hang, nhom_san_pham, loai, dot, count(*) as n
  from qk group by 1, 2, 3, 4, 5
),
hd as (
  select qk.ps, qk.ma_khach_hang, qk.nhom_san_pham, qk.loai, qk.dot,
    h.so_hd, min(h.ngay_ky) as ngay_ky, max(h.thoi_han) as thoi_han,
    count(distinct qk.khoa_sp) as n_khop
  from qk
  join app_sale.v_hop_dong_dong h on h.ma_kh = qk.ma_khach_hang and h.khoa_sp = qk.khoa_sp
  where h.ngay_ky is not null
    -- thầu cũ (Quota 1.4) = HĐ ký trước năm tài chính (cùng mốc quota_theo_khoa)
    and (qk.loai <> 'cu' or h.ngay_ky < (select shared.dau_nam(p_nam)))
  group by 1, 2, 3, 4, 5, 6
),
chon as (
  select distinct on (ps, ma_khach_hang, nhom_san_pham, loai, dot) *
  from hd
  order by ps, ma_khach_hang, nhom_san_pham, loai, dot, n_khop desc, ngay_ky desc, so_hd
)
select coalesce(json_agg(json_build_object(
  'fy', p_nam, 'ps', c.ps, 'custId', c.ma_khach_hang, 'grp', c.nhom_san_pham,
  'loai', c.loai, 'dot', c.dot,
  'thang', to_char(c.ngay_ky, 'YYYY-MM'),
  'hieuLuc', case when c.thoi_han > c.ngay_ky then
    least(120, greatest(1,
      (extract(year from c.thoi_han) * 12 + extract(month from c.thoi_han))
      - (extract(year from c.ngay_ky) * 12 + extract(month from c.ngay_ky)) + 1))::int end,
  'soHd', c.so_hd, 'ngayKy', c.ngay_ky, 'thoiHan', c.thoi_han,
  'khop', c.n_khop, 'tong', s.n
)), '[]'::json)
from chon c
join so_khoa s using (ps, ma_khach_hang, nhom_san_pham, loai, dot);
$function$;


-- ── 3) Hàm gọi hop_dong_theo_khoa(): truyền ngày đầu năm của đúng năm đang xử lý ──

CREATE OR REPLACE FUNCTION app_sale.chi_tiet_khoa_hop_dong(p_ma_kh text, p_khoa text, p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS json
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
with q as (
  select * from app_sale.quota_theo_khoa(p_nam) q
  where q.ma_khach_hang = p_ma_kh and q.khoa_sp = p_khoa
),
h as (
  select h.*, v.ten_hang_hoa, v.don_gia, v.so_bao_gia, v.so_goi_thau
  from app_sale.hop_dong_theo_khoa(shared.dau_nam(p_nam)) h
  left join app_sale.v_hop_dong_dong v on v.contract_item_id = h.contract_item_id
  where h.ma_kh = p_ma_kh and h.khoa_sp = p_khoa
),
l as (
  select x.* from app_sale.quota_hop_dong x
  where x.khoa_sp = p_khoa
    and (x.quota_id in (select quota_id from q) or x.contract_item_id in (select contract_item_id from h))
)
select json_build_object(
  'quota', (select coalesce(json_agg(json_build_object(
      'quotaId', q.quota_id, 'ps', q.ps, 'loai', q.loai, 'dot', q.dot, 'thang', q.thang_thau,
      'tt', q.tt, 'nhom', q.nhom_san_pham, 'sp', q.san_pham, 'maSp', q.ma_san_pham,
      'maChung', (select string_agg(distinct x.m, ' | ' order by x.m) from (
          select btrim(v.ma_chung) as m from shared.dm_vat_tu v
          where btrim(v.ma_san_pham) = btrim(q.ma_san_pham)
          union
          select btrim(b.ma_chung) from shared.dm_bo_vat_tu b
          where btrim(b.ma_bo_vat_tu) = btrim(q.ma_san_pham)
          union
          select substr(c.nut_hd, 3) from app_sale.canh_sp_bo_sung c
          where c.nut_sp in ('S:' || btrim(q.ma_san_pham), 'B:' || btrim(q.ma_san_pham))
        ) x where coalesce(x.m, '') not in ('', 'Chưa có')),
      'soLuong', q.so_luong, 'donGia', q.don_gia, 'sl', q.sl, 'bung', q.bung,
      'dinhMuc', q.dinh_muc, 'nKhoaBo', q.n_khoa_bo
    ) order by q.ps, q.thang_thau nulls last, q.loai, q.dot), '[]'::json) from q),
  'hopDong', (select coalesce(json_agg(json_build_object(
      'itemId', h.contract_item_id, 'maHd', h.ma_hd, 'soHd', h.so_hd, 'maChung', h.ma_chung,
      'maSp', (select string_agg(distinct x.m, ' | ' order by x.m) from (
          select btrim(v.ma_san_pham) as m from shared.dm_vat_tu v
          where btrim(v.ma_chung) = btrim(h.ma_chung)
          union
          select btrim(b.ma_bo_vat_tu) from shared.dm_bo_vat_tu b
          where btrim(b.ma_chung) = btrim(h.ma_chung)
          union
          select substr(c.nut_sp, 3) from app_sale.canh_sp_bo_sung c
          where c.nut_hd = 'C:' || btrim(h.ma_chung)
        ) x where coalesce(x.m, '') not in ('', 'Chưa có')),
      'ten', h.ten_hang_hoa, 'ps', h.ps, 'ngayKy', h.ngay_ky, 'thoiHan', h.thoi_han,
      'cuaSo', h.cua_so, 'soLuong', h.so_luong, 'conLai', h.sl_con_lai_dau_fy,
      'donGia', h.don_gia, 'thanhTien', h.thanh_tien,
      'soBaoGia', h.so_bao_gia, 'soGoiThau', h.so_goi_thau
    ) order by h.cua_so, h.ngay_ky, h.contract_item_id), '[]'::json) from h),
  'lienKet', (select coalesce(json_agg(json_build_object(
      'id', l.id, 'quotaId', l.quota_id, 'itemId', l.contract_item_id, 'maHd', l.ma_hd,
      'cuaSo', l.cua_so, 'slHd', l.sl_hd, 'slQuota', l.sl_quota, 'cachGan', l.cach_gan,
      'nguoi', l.nguoi_gan, 'luc', l.gan_luc
    ) order by l.id), '[]'::json) from l)
);
$function$;

CREATE OR REPLACE FUNCTION app_sale.du_lieu_khoa_hang_loat(p_khoa jsonb, p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS json
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
with can as materialized (
  select distinct x->>'kh' as kh, x->>'khoa' as khoa from jsonb_array_elements(p_khoa) x
),
q as materialized (
  select c.kh, c.khoa, json_agg(json_build_object(
    'quotaId', q.quota_id, 'ps', q.ps, 'loai', q.loai, 'dot', q.dot, 'tt', q.tt, 'nhom', q.nhom_san_pham,
    'sp', q.san_pham, 'soLuong', q.so_luong, 'donGia', q.don_gia, 'sl', q.sl, 'bung', q.bung
  ) order by q.ps, q.loai, q.dot, q.quota_id) as ds
  from can c join app_sale.quota_theo_khoa(p_nam) q on q.ma_khach_hang = c.kh and q.khoa_sp = c.khoa
  group by 1, 2
),
h as materialized (
  select c.kh, c.khoa, json_agg(json_build_object(
    'itemId', h.contract_item_id, 'maHd', h.ma_hd, 'soHd', h.so_hd, 'ps', h.ps, 'ngayKy', h.ngay_ky,
    'thoiHan', h.thoi_han, 'cuaSo', h.cua_so, 'soLuong', h.so_luong, 'conLai', h.sl_con_lai_dau_fy,
    'donGia', round(h.thanh_tien / nullif(h.so_luong, 0))
  ) order by h.ngay_ky, h.contract_item_id) as ds
  from can c join app_sale.hop_dong_theo_khoa(shared.dau_nam(p_nam)) h on h.ma_kh = c.kh and h.khoa_sp = c.khoa
  where h.cua_so in ('truoc', 'trong')
  group by 1, 2
),
u as materialized (
  select u.ma_kh as kh, u.khoa, json_agg(json_build_object(
    'nguon', u.nguon, 'ps', u.ps, 'nhom', u.nhom, 'bo_vat_tu', u.bo_vat_tu, 'san_pham', u.san_pham,
    'don_gia', u.don_gia)) as ds
  from app_sale.ung_vien_quota_nhieu_khoa(p_khoa, p_nam) u group by 1, 2
)
select coalesce(json_agg(json_build_object('kh', c.kh, 'khoa', c.khoa,
  'quota', coalesce(q.ds, '[]'::json), 'hopDong', coalesce(h.ds, '[]'::json), 'ungVien', coalesce(u.ds, '[]'::json))), '[]'::json)
from can c left join q using (kh, khoa) left join h using (kh, khoa) left join u using (kh, khoa);
$function$;

CREATE OR REPLACE FUNCTION app_sale.ghi_quota_theo_hop_dong(p_viec jsonb, p_tao_dot_cu boolean, p_groups text[], p_nguoi text, p_nam text DEFAULT shared.nam_dang_chay())
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
declare
  v jsonb;
  b text;
  h record;
  uv record;
  dich json;
  src shared.quota_thau;
  cu shared.quota_thau;
  moi shared.quota_thau;
  v_cua text;
  v_loai text;
  v_sl numeric;
  v_gia numeric;
  v_thieu numeric;
  v_dot int;
  v_bung boolean;
  v_het boolean;
  v_kq jsonb := '[]'::jsonb;
  v_moi jsonb := '[]'::jsonb;
  v_sai text;
begin
  -- Các hàm đối chiếu quét toàn bộ HĐ / quota: chỉ chạy một lần cho cả lô.
  drop table if exists _gq_hd, _gq_q, _gq_uv, _gq_thieu;
  create temp table _gq_hd on commit drop as
    select x.* from app_sale.hop_dong_theo_khoa(shared.dau_nam(p_nam)) x
    where (x.ma_kh, x.khoa_sp) in (select e->>'kh', e->>'khoa' from jsonb_array_elements(p_viec) e);
  create temp table _gq_q on commit drop as
    select x.* from app_sale.quota_theo_khoa(p_nam) x
    where (x.ma_khach_hang, x.khoa_sp) in (select e->>'kh', e->>'khoa' from jsonb_array_elements(p_viec) e);
  create temp table _gq_uv on commit drop as
    select x.* from app_sale.ung_vien_quota_nhieu_khoa(
      (select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements(p_viec) e where e->>'viec' = 'them'), p_nam) x;
  create temp table _gq_thieu on commit drop as
    select t.ma_kh, t.khoa_sp, t.cua_so,
      t.sl - coalesce((select sum(q.sl) from _gq_q q where q.ma_khach_hang = t.ma_kh and q.khoa_sp = t.khoa_sp
                       and q.tt = case t.cua_so when 'truoc' then 'cu' else 'on' end), 0) as sl
    from (select x.ma_kh, x.khoa_sp, x.cua_so,
            sum(case x.cua_so when 'truoc' then x.sl_con_lai_dau_fy else x.so_luong end) as sl
          from _gq_hd x where x.cua_so in ('truoc', 'trong') group by 1, 2, 3) t;

  for v in select e from jsonb_array_elements(p_viec) e loop
    begin
      v_loai := v->>'loai';
      v_sl := (v->>'sl')::numeric;
      src := null; cu := null; moi := null; v_het := false;
      if v_loai is null or v_loai not in ('cu', 'chinh', 'bo_sung') then raise exception 'loai_dich_khong_hop_le'; end if;
      if v_sl is null or v_sl <= 0 then raise exception 'sl_khong_hop_le'; end if;
      v_cua := case v_loai when 'cu' then 'truoc' else 'trong' end;

      select * into h from _gq_hd x
      where x.contract_item_id = (v->>'itemId')::int and x.ma_kh = v->>'kh' and x.khoa_sp = v->>'khoa' limit 1;
      if not found then raise exception 'khong_tim_thay_dong_hd'; end if;
      if h.cua_so is distinct from v_cua then
        raise exception '%', case v_cua when 'truoc' then 'hd_khong_ky_truoc_nam' else 'hd_khong_ky_trong_nam' end;
      end if;
      select t.sl into v_thieu from _gq_thieu t
      where t.ma_kh = h.ma_kh and t.khoa_sp = h.khoa_sp and t.cua_so = v_cua;
      if coalesce((v->>'chanVuot')::boolean, false) and v_sl > coalesce(v_thieu, 0) then
        raise exception 'hd_da_du_quota: còn thiếu %', greatest(coalesce(v_thieu, 0), 0);
      end if;

      if v->>'viec' = 'them' then
        b := 'app_them_quota_theo_hd';
        v_gia := round((v->>'donGia')::numeric);
        if v_gia is null or v_gia <= 0 then raise exception 'don_gia_khong_hop_le'; end if;
        if p_groups is not null and not (v->>'nhom' = any (p_groups)) then raise exception 'ngoai_pham_vi_nhom'; end if;
        if v_sl > coalesce(case v_cua when 'truoc' then h.sl_con_lai_dau_fy else h.so_luong end, 0) then
          raise exception 'sl_vuot_hop_dong: tối đa %', coalesce(case v_cua when 'truoc' then h.sl_con_lai_dau_fy else h.so_luong end, 0);
        end if;
        select * into uv from _gq_uv u
        where u.ma_kh = h.ma_kh and u.khoa = h.khoa_sp and u.ps = v->>'ps' and u.nhom = v->>'nhom'
          and u.bo_vat_tu = coalesce(v->>'boVatTu', '') and u.san_pham = v->>'sanPham' limit 1;
        if not found then raise exception 'san_pham_khong_thuoc_khoa'; end if;
        src.nam_tai_chinh := p_nam; src.ps := uv.ps; src.ma_khach_hang := h.ma_kh; src.nhom_san_pham := uv.nhom;
        src.bo_vat_tu := uv.bo_vat_tu; src.san_pham := uv.san_pham; src.don_gia := v_gia;
        src.bu := uv.bu; src.mien := uv.mien; src.khach_hang := uv.khach_hang; src.ma_san_pham := uv.ma_san_pham;
      elsif v->>'viec' = 'chuyen' then
        b := case v_loai when 'cu' then 'app_chuyen_chinh_ve_1_4' else 'app_chuyen_1_4_theo_hd' end;
        select * into src from shared.quota_thau where id = (v->>'quotaId')::bigint for update;
        if not found then raise exception 'khong_tim_thay_quota'; end if;
        if src.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;
        if v_loai = 'cu' and src.loai not in ('chinh', 'bo_sung') then raise exception 'quota_khong_phai_chinh_bo_sung'; end if;
        if v_loai <> 'cu' and src.loai <> 'cu' then raise exception 'quota_khong_phai_1_4'; end if;
        if p_groups is not null and not (src.nhom_san_pham = any (p_groups)) then raise exception 'ngoai_pham_vi_nhom'; end if;
        if v_sl > src.so_luong then raise exception 'sl_vuot_quota: còn %', src.so_luong; end if;
        select bool_or(q.bung) into v_bung from _gq_q q where q.quota_id = src.id and q.khoa_sp = h.khoa_sp;
        if v_bung is null then raise exception 'quota_khong_thuoc_khoa'; end if;
        if v_bung then raise exception 'bo_bung_linh_kien_lam_tay'; end if;
        if h.ma_kh is distinct from src.ma_khach_hang then raise exception 'hd_khac_khach_hang'; end if;
      else
        raise exception 'viec_khong_hop_le';
      end if;

      dich := app_sale.dot_dich_theo_hop_dong(src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham,
        src.bu, src.mien, v_loai, nullif(v->>'dot', '')::int, h.ma_hd, h.ngay_ky, h.thoi_han,
        v->>'thang', nullif(v->>'hieuLuc', '')::numeric, p_tao_dot_cu, b, p_nguoi);
      v_dot := (dich->>'dot')::int;

      -- Dòng đích: cộng vào dòng cùng SP × giá × đợt nếu có, không thì chuyển nguyên dòng hoặc thêm dòng.
      select * into cu from shared.quota_thau q
      where q.nam_tai_chinh = src.nam_tai_chinh and q.ps = src.ps and q.ma_khach_hang = src.ma_khach_hang
        and q.nhom_san_pham = src.nhom_san_pham and q.bo_vat_tu is not distinct from src.bo_vat_tu
        and q.san_pham = src.san_pham and q.don_gia = src.don_gia and q.loai = v_loai and q.dot = v_dot
      for update;
      if cu.id is not null and cu.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;
      if cu.id is null and src.id is not null and src.so_luong = v_sl then
        update shared.quota_thau set loai = v_loai, dot = v_dot, updated_at = now(), updated_by = coalesce(p_nguoi, b)
        where id = src.id returning * into moi;
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        values (b, 'quota_thau', src.id, to_jsonb(src), to_jsonb(moi));
      else
        if cu.id is not null then
          update shared.quota_thau set so_luong = so_luong + v_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
          where id = cu.id returning * into moi;
        else
          insert into shared.quota_thau
            (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu, san_pham, don_gia, loai, dot,
             so_luong, bu, mien, khach_hang, updated_by, trang_thai, nguon, ma_san_pham)
          values (src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham, src.bo_vat_tu, src.san_pham,
                  src.don_gia, v_loai, v_dot, v_sl, src.bu, src.mien, src.khach_hang, coalesce(p_nguoi, b),
                  'chinh_thuc', b, src.ma_san_pham)
          returning * into moi;
        end if;
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        values (b, 'quota_thau', moi.id, case when cu.id is not null then to_jsonb(cu) end, to_jsonb(moi));
        if src.id is not null then
          if src.so_luong = v_sl then
            delete from shared.quota_thau where id = src.id;
            insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
            values (b, 'quota_thau', src.id, to_jsonb(src), null);
          else
            insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
            values (b, 'quota_thau', src.id, to_jsonb(src),
                    to_jsonb(src) || jsonb_build_object('so_luong', src.so_luong - v_sl));
            update shared.quota_thau set so_luong = so_luong - v_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
            where id = src.id;
          end if;
        end if;
      end if;

      -- Trigger gán mã theo tên SP × giá: hai mã trùng tên, trùng giá thì có thể ra mã của khoá khác.
      if src.id is null and moi.ma_san_pham is distinct from src.ma_san_pham and not exists (
        select 1 from _gq_uv u where u.ma_kh = h.ma_kh and u.khoa = h.khoa_sp and u.ma_san_pham = moi.ma_san_pham) then
        raise exception 'quota_khong_khop_khoa: %', moi.ma_san_pham;
      end if;

      if src.id is not null then
        -- Liên kết cũ của dòng nguồn ghi theo cửa sổ cũ; lần gắn tự động sau gắn lại.
        delete from app_sale.quota_hop_dong
        where cua_so = case v_loai when 'cu' then 'trong_nam' else 'quota_1_4' end and quota_id in (src.id, moi.id);
        v_het := not exists (
          select 1 from shared.quota_thau q
          where q.nam_tai_chinh = src.nam_tai_chinh and q.ps = src.ps and q.ma_khach_hang = src.ma_khach_hang
            and q.nhom_san_pham = src.nhom_san_pham and q.loai = src.loai and q.dot = src.dot and q.so_luong > 0);
      end if;
      update _gq_thieu t set sl = t.sl - v_sl
      where t.ma_kh = h.ma_kh and t.khoa_sp = h.khoa_sp and t.cua_so = v_cua;
      v_moi := v_moi || jsonb_build_object('id', moi.id, 'khoa', h.khoa_sp);
      v_kq := v_kq || jsonb_build_array(jsonb_build_object('id', v->'id', 'ok', true, 'quotaId', moi.id,
        'loai', v_loai, 'dot', v_dot, 'thang', dich->>'thang', 'hieuLuc', dich->'hieuLuc',
        'taoDotMoi', dich->'taoDotMoi', 'sl', v_sl, 'loaiNguon', src.loai, 'dotNguon', src.dot, 'dotNguonHetQuota', v_het));
    exception
      when lock_not_available or deadlock_detected or query_canceled then raise;
      when others then
        v_kq := v_kq || jsonb_build_array(jsonb_build_object('id', v->'id', 'ok', false, 'loi', sqlerrm));
    end;
  end loop;

  -- Trigger có thể đổi mã SP theo kế hoạch: quota vừa ghi phải rơi đúng khoá HĐ, sai thì huỷ cả lô
  -- (app gửi lại từng việc để tách đúng việc lỗi).
  if jsonb_array_length(v_moi) > 0 then
    select string_agg(distinct m->>'khoa', ', ') into v_sai
    from jsonb_array_elements(v_moi) m
    join shared.quota_thau t on t.id = (m->>'id')::bigint
    where not exists (
      select 1 from app_sale.quota_theo_khoa(p_nam) q
      where q.quota_id = t.id and q.khoa_sp = m->>'khoa' and not q.bung);
    if v_sai is not null then raise exception 'quota_khong_khop_khoa: %', v_sai; end if;
  end if;
  return v_kq::json;
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.chuyen_quota_theo_hop_dong(p_quota_id bigint, p_contract_item_id integer, p_khoa text, p_sl numeric, p_sl_dich numeric, p_loai_dich text, p_dot_dich integer, p_thang text, p_hieu_luc numeric, p_nguoi text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
declare
  src shared.quota_thau;
  dst shared.quota_thau;
  moi shared.quota_thau;
  d shared.dot_thau;
  h record;
  b text;
  v_bung boolean;
  v_tt text;
  v_thang_hien text;
  v_sl_dich numeric := coalesce(p_sl_dich, p_sl);
  v_dot int;
  v_thang text;
  v_hl numeric;
  v_tao_dot boolean := false;
  v_dich_id bigint;
  v_xoa_lk int;
begin
  if p_loai_dich not in ('chinh', 'bo_sung') then raise exception 'loai_dich_khong_hop_le'; end if;
  if p_sl is null or p_sl <= 0 or v_sl_dich <= 0 then raise exception 'sl_khong_hop_le'; end if;
  v_thang_hien := coalesce((select value #>> '{}' from shared.app_config where key = 'current_month'),
                           to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM'));

  select * into src from shared.quota_thau where id = p_quota_id for update;
  if not found then raise exception 'khong_tim_thay_quota'; end if;
  if src.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;
  if p_sl > src.so_luong then raise exception 'sl_vuot_quota: còn %', src.so_luong; end if;

  select bool_or(q.bung), max(q.tt) into v_bung, v_tt
  from app_sale.quota_theo_khoa(src.nam_tai_chinh) q
  where q.quota_id = src.id and q.khoa_sp = p_khoa;
  if v_bung is null then raise exception 'quota_khong_thuoc_khoa'; end if;
  if v_bung then raise exception 'bo_bung_linh_kien_lam_tay'; end if;
  if v_tt not in ('cu', 'up') then raise exception 'quota_khong_phai_1_4_hay_upcoming'; end if;
  b := case when v_tt = 'cu' then 'app_chuyen_1_4_theo_hd' else 'app_chuyen_up_theo_hd' end;

  select * into h from app_sale.hop_dong_theo_khoa(shared.dau_nam(src.nam_tai_chinh)) x
  where x.contract_item_id = p_contract_item_id and x.khoa_sp = p_khoa limit 1;
  if not found then raise exception 'khong_tim_thay_dong_hd'; end if;
  if h.cua_so is distinct from 'trong' then raise exception 'hd_khong_ky_trong_nam'; end if;
  if h.ma_kh is distinct from src.ma_khach_hang then raise exception 'hd_khac_khach_hang'; end if;

  -- ---- đợt đích ----
  if p_dot_dich is not null then
    select * into d from shared.dot_thau
    where nam_tai_chinh = src.nam_tai_chinh and ps = src.ps and ma_khach_hang = src.ma_khach_hang
      and nhom_san_pham = src.nhom_san_pham and loai = p_loai_dich and dot = p_dot_dich
      and trang_thai = 'chinh_thuc';
    if not found then raise exception 'khong_tim_thay_dot_dich'; end if;
    if coalesce(d.thang_thau, '') !~ '^\d{4}-\d{2}$' or d.thoi_gian is null then
      raise exception 'dot_dich_thieu_thang_hoac_hieu_luc';
    end if;
    -- HĐ đã ký: đợt đích chưa tới tháng thầu thì quota vẫn là upcoming → sai.
    if d.thang_thau > v_thang_hien then raise exception 'dot_dich_chua_toi_thang_thau'; end if;
    if src.loai = p_loai_dich and src.dot = d.dot then raise exception 'dot_dich_trung_dot_nguon'; end if;
    v_dot := d.dot;
    v_thang := d.thang_thau;
    v_hl := d.thoi_gian;
  else
    v_thang := coalesce(nullif(btrim(p_thang), ''), to_char(h.ngay_ky, 'YYYY-MM'));
    v_hl := coalesce(p_hieu_luc,
      case when h.thoi_han > h.ngay_ky then
        (extract(year from h.thoi_han) * 12 + extract(month from h.thoi_han))
        - (extract(year from h.ngay_ky) * 12 + extract(month from h.ngay_ky)) + 1 end);
    if v_thang !~ '^\d{4}-\d{2}$' then raise exception 'thang_khong_hop_le'; end if;
    if v_thang > v_thang_hien then raise exception 'thang_moi_chua_toi: %', v_thang; end if;
    if v_hl is null or v_hl <> trunc(v_hl) or v_hl not between 1 and 120 then
      raise exception 'hieu_luc_khong_hop_le';
    end if;
    select coalesce(max(x.dot), 0) + 1 into v_dot from (
      select dot from shared.dot_thau
      where nam_tai_chinh = src.nam_tai_chinh and ps = src.ps and ma_khach_hang = src.ma_khach_hang
        and nhom_san_pham = src.nhom_san_pham and loai = p_loai_dich
      union all
      select dot from shared.quota_thau
      where nam_tai_chinh = src.nam_tai_chinh and ps = src.ps and ma_khach_hang = src.ma_khach_hang
        and nhom_san_pham = src.nhom_san_pham and loai = p_loai_dich
    ) x;
    insert into shared.dot_thau
      (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, loai, dot, thang_thau, thoi_gian, bu, mien,
       trang_thai, nguon, updated_at, updated_by)
    values (src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham, p_loai_dich, v_dot,
            v_thang, v_hl, src.bu, src.mien, 'chinh_thuc', b, now(), coalesce(p_nguoi, b))
    returning * into d;
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    values (b, 'dot_thau', d.id, null, to_jsonb(d));
    v_tao_dot := true;
  end if;

  -- ---- chuyển SL ----
  select * into dst from shared.quota_thau q
  where q.nam_tai_chinh = src.nam_tai_chinh and q.ps = src.ps and q.ma_khach_hang = src.ma_khach_hang
    and q.nhom_san_pham = src.nhom_san_pham and q.bo_vat_tu is not distinct from src.bo_vat_tu
    and q.san_pham = src.san_pham and q.don_gia = src.don_gia
    and q.loai = p_loai_dich and q.dot = v_dot and q.id <> src.id
  for update;
  if found then
    -- cộng vào dòng đích sẵn có
    update shared.quota_thau set so_luong = so_luong + v_sl_dich, updated_at = now(), updated_by = coalesce(p_nguoi, b)
    where id = dst.id returning * into moi;
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    values (b, 'quota_thau', dst.id, to_jsonb(dst), to_jsonb(moi));
    v_dich_id := dst.id;
    if src.so_luong = p_sl then
      delete from shared.quota_thau where id = src.id;
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values (b, 'quota_thau', src.id, to_jsonb(src), null);
    else
      update shared.quota_thau set so_luong = so_luong - p_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
      where id = src.id returning * into moi;
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values (b, 'quota_thau', src.id, to_jsonb(src), to_jsonb(moi));
    end if;
  elsif src.so_luong = p_sl then
    -- chuyển nguyên dòng (SL đích có thể khác)
    update shared.quota_thau
      set loai = p_loai_dich, dot = v_dot, so_luong = v_sl_dich, updated_at = now(), updated_by = coalesce(p_nguoi, b)
    where id = src.id returning * into moi;
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    values (b, 'quota_thau', src.id, to_jsonb(src), to_jsonb(moi));
    v_dich_id := src.id;
  else
    -- tách dòng
    update shared.quota_thau set so_luong = so_luong - p_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
    where id = src.id returning * into moi;
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    values (b, 'quota_thau', src.id, to_jsonb(src), to_jsonb(moi));
    insert into shared.quota_thau
      (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu, san_pham, don_gia, loai, dot,
       so_luong, bu, mien, khach_hang, updated_by, trang_thai, nguon, ma_san_pham)
    values (src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham, src.bo_vat_tu, src.san_pham,
            src.don_gia, p_loai_dich, v_dot, v_sl_dich, src.bu, src.mien, src.khach_hang, coalesce(p_nguoi, b),
            src.trang_thai, b, src.ma_san_pham)
    returning * into moi;
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    values (b, 'quota_thau', moi.id, null, to_jsonb(moi));
    v_dich_id := moi.id;
  end if;

  delete from app_sale.quota_hop_dong
  where cua_so = 'quota_1_4' and quota_id in (src.id, v_dich_id);
  get diagnostics v_xoa_lk = row_count;

  return json_build_object(
    'nguon', v_tt, 'quotaIdDich', v_dich_id, 'loai', p_loai_dich, 'dot', v_dot, 'thang', v_thang,
    'hieuLuc', v_hl, 'taoDotMoi', v_tao_dot, 'sl', p_sl, 'slDich', v_sl_dich, 'xoaLienKet', v_xoa_lk
  );
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.hop_dong_theo_san_pham(p_items jsonb)
 RETURNS json
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
with it as (
  select (x->>'i')::int as i, btrim(x->>'kh') as kh, btrim(x->>'ps') as ps,
    btrim(x->>'nhom') as nhom, coalesce(btrim(x->>'bvt'), '') as bvt, btrim(x->>'sp') as sp
  from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) x
),
ma as (
  select it.*, m.ma_sp, m.ma_bvt
  from it
  left join lateral (
    select nullif(btrim(st.ma_san_pham), '') as ma_sp, nullif(btrim(st.ma_bo_vat_tu), '') as ma_bvt
    from shared.sale_target st
    where st.ps = it.ps and st.ma_khach_hang = it.kh and st.nhom_san_pham = it.nhom
      and coalesce(btrim(st.bo_vat_tu), '') = it.bvt and btrim(st.san_pham) = it.sp
      and coalesce(st.ngoai_ke_hoach, false) = false
    order by (st.ma_san_pham is null), (st.nam_tai_chinh is distinct from (select shared.nam_dang_chay())), st.id
    limit 1
  ) m on true
),
k as (select nut, khoa from app_sale.v_khoa_so_sanh_sp),
khoa as (
  select ma.*, coalesce(
    (select coalesce(kk.khoa, a.nut_den) from app_sale.khoa_sp_alias a
       left join k kk on kk.nut = a.nut_den
      where (a.ma_kh = ma.kh or a.ma_kh is null)
        and a.nut_tu in ('S:' || ma.ma_sp, 'B:' || ma.ma_sp)
      order by a.ma_kh nulls last limit 1),
    (select kk.khoa from k kk where kk.nut = 'B:' || ma.ma_sp),
    (select kk.khoa from k kk where kk.nut = 'S:' || ma.ma_sp),
    (select kk.khoa from k kk where kk.nut = 'B:' || ma.ma_bvt)
  ) as khoa_sp
  from ma
),
h as (
  select h.ma_kh, h.khoa_sp,
    sum(h.sl_con_lai_dau_fy) filter (where h.cua_so = 'truoc') as h14,
    sum(h.so_luong) filter (where h.cua_so = 'trong') as hfy,
    string_agg(distinct h.so_hd, ' | ') as so_hd
  from app_sale.hop_dong_theo_khoa() h
  where h.ma_kh in (select kh from it)
  group by 1, 2
)
select coalesce(json_agg(json_build_object(
  'i', khoa.i, 'maSp', coalesce(khoa.ma_sp, khoa.ma_bvt), 'khoa', khoa.khoa_sp,
  'h14', h.h14, 'hFy', h.hfy, 'soHd', h.so_hd
)), '[]'::json)
from khoa
left join h on h.ma_kh = khoa.kh and h.khoa_sp = khoa.khoa_sp;
$function$;


-- ── 4) Bản chụp kế hoạch: chụp năm của kỳ, không so hai năm với nhau ──

CREATE OR REPLACE FUNCTION public.chot_ke_hoach(p_ky text, p_nguon text DEFAULT 'thu_cong'::text, p_nguoi text DEFAULT NULL::text, p_ghi_de boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_cur  text;
  v_fy   text;
  v_n    integer;
  v_tong numeric;
BEGIN
  IF p_ky IS NULL OR p_ky !~ '^\d{4}-(0[1-9]|1[0-2])$' THEN
    RAISE EXCEPTION 'chot_ky_sai: kỳ phải dạng YYYY-MM';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('chot_ke_hoach'));

  SELECT value #>> '{}' INTO v_cur FROM shared.app_config WHERE key = 'current_month';
  IF v_cur IS NULL OR v_cur !~ '^\d{4}-\d{2}$' THEN
    RAISE EXCEPTION 'chot_thieu_thang: chưa cấu hình tháng hiện tại';
  END IF;
  -- Năm của kỳ đang chụp: hạn chót tháng 4 có thể tới trước khi admin chuyển năm, lúc đó current_month
  -- còn ở năm cũ. Năm của kỳ chưa có kế hoạch của team thật thì lấy năm của current_month.
  v_fy := shared.nam_tai_chinh_cua_thang(p_ky);
  IF NOT EXISTS (SELECT 1 FROM shared.sale_target s
                 WHERE s.nam_tai_chinh = v_fy AND s.bu IS DISTINCT FROM 'test' AND s.ngoai_ke_hoach IS NOT TRUE) THEN
    v_fy := shared.nam_tai_chinh_cua_thang(v_cur);
  END IF;

  IF EXISTS (SELECT 1 FROM app_sale.ke_hoach_chot_ky WHERE ky = p_ky) THEN
    IF NOT p_ghi_de THEN
      RAISE EXCEPTION 'chot_da_co: kỳ % đã có bản chụp', p_ky;
    END IF;
    DELETE FROM app_sale.ke_hoach_chot_ky WHERE ky = p_ky;
  END IF;

  INSERT INTO app_sale.ke_hoach_chot_ky (ky, nam_tai_chinh, thang_hien_tai, nguon, nguoi)
  VALUES (p_ky, v_fy, v_cur, p_nguon, p_nguoi);

  INSERT INTO app_sale.ke_hoach_chot (
    ky, sale_target_id, nam_tai_chinh, thang_ke_hoach, bu, mien, ps, ma_khach_hang, khach_hang,
    nhom_san_pham, bo_vat_tu, san_pham, ma_san_pham, don_gia, ngoai_ke_hoach,
    sl_ke_hoach_dau_nam, sl_ke_hoach_update, sl_thuc_hien, doanh_thu_thuc_hien, dt_kh_update,
    don_gia_goc
  )
  SELECT
    p_ky, s.id, s.nam_tai_chinh, s.thang_ke_hoach, s.bu, s.mien, s.ps, s.ma_khach_hang, s.khach_hang,
    s.nhom_san_pham, s.bo_vat_tu, s.san_pham, s.ma_san_pham, s.don_gia, s.ngoai_ke_hoach,
    s.sl_ke_hoach_dau_nam, s.sl_ke_hoach_update, s.sl_thuc_hien, s.doanh_thu_thuc_hien,
    CASE
      WHEN s.thang_ke_hoach < v_cur
        OR (s.thang_ke_hoach = v_cur AND coalesce(s.sl_thuc_hien, 0) <> 0)
        THEN coalesce(s.doanh_thu_thuc_hien, 0)
      ELSE coalesce(s.sl_ke_hoach_update, s.sl_ke_hoach_dau_nam, 0) * coalesce(s.don_gia, 0)
    END,
    s.don_gia
  FROM shared.sale_target s
  WHERE s.nam_tai_chinh = v_fy;

  UPDATE app_sale.ke_hoach_chot SET dt_kh_update_goc = dt_kh_update WHERE ky = p_ky;

  SELECT count(*), round(coalesce(sum(dt_kh_update), 0)) INTO v_n, v_tong
  FROM app_sale.ke_hoach_chot WHERE ky = p_ky;

  UPDATE app_sale.ke_hoach_chot_ky SET so_dong = v_n, tong_dt_kh_update = v_tong WHERE ky = p_ky;

  RETURN jsonb_build_object('ky', p_ky, 'nam_tai_chinh', v_fy, 'thang_hien_tai', v_cur,
                            'so_dong', v_n, 'tong_dt_kh_update', v_tong);
END;
$function$;

CREATE OR REPLACE FUNCTION public.so_sanh_chot_ke_hoach(p_a text, p_b text DEFAULT NULL::text, p_loai_admin boolean DEFAULT true, p_loai_thuc_hien boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_fy    text;
  v_cur_a text;
  v_fy_b  text;
  v_cur_b text;
  v_cur   text;
  v_out   jsonb;
BEGIN
  SELECT nam_tai_chinh, thang_hien_tai INTO v_fy, v_cur_a FROM app_sale.ke_hoach_chot_ky WHERE ky = p_a;
  IF v_fy IS NULL THEN
    RAISE EXCEPTION 'chot_khong_co: kỳ % chưa có bản chụp', p_a;
  END IF;
  SELECT value #>> '{}' INTO v_cur FROM shared.app_config WHERE key = 'current_month';
  IF p_b IS NULL THEN
    v_cur_b := v_cur;
  ELSE
    SELECT nam_tai_chinh, thang_hien_tai INTO v_fy_b, v_cur_b FROM app_sale.ke_hoach_chot_ky WHERE ky = p_b;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'chot_khong_co: kỳ % chưa có bản chụp', p_b;
    END IF;
    -- Dòng của hai năm không trùng id: so với nhau sẽ ra "mất hết" và "mới hết".
    IF v_fy_b IS DISTINCT FROM v_fy THEN
      RAISE EXCEPTION 'chot_khac_nam: kỳ % thuộc %, kỳ % thuộc % nên không so sánh được', p_a, v_fy, p_b, v_fy_b;
    END IF;
  END IF;

  WITH a AS (
    SELECT sale_target_id AS id, nam_tai_chinh, thang_ke_hoach, bu, mien, ps, ma_khach_hang,
           khach_hang, nhom_san_pham,
           CASE WHEN p_loai_admin THEN dt_kh_update ELSE dt_kh_update_goc END AS dt,
           coalesce(sl_ke_hoach_update, sl_ke_hoach_dau_nam, 0)
             * coalesce(CASE WHEN p_loai_admin THEN don_gia ELSE don_gia_goc END, 0) AS kh,
           (thang_ke_hoach < v_cur_a
             OR (thang_ke_hoach = v_cur_a AND coalesce(sl_thuc_hien, 0) <> 0)) AS da_th
    FROM app_sale.ke_hoach_chot WHERE ky = p_a
  ),
  b AS (
    SELECT sale_target_id AS id, nam_tai_chinh, thang_ke_hoach, bu, mien, ps, ma_khach_hang,
           khach_hang, nhom_san_pham,
           CASE WHEN p_loai_admin THEN dt_kh_update ELSE dt_kh_update_goc END AS dt,
           coalesce(sl_ke_hoach_update, sl_ke_hoach_dau_nam, 0)
             * coalesce(CASE WHEN p_loai_admin THEN don_gia ELSE don_gia_goc END, 0) AS kh,
           (thang_ke_hoach < v_cur_b
             OR (thang_ke_hoach = v_cur_b AND coalesce(sl_thuc_hien, 0) <> 0)) AS da_th
    FROM app_sale.ke_hoach_chot WHERE p_b IS NOT NULL AND ky = p_b
    UNION ALL
    SELECT s.id, s.nam_tai_chinh, s.thang_ke_hoach, s.bu, s.mien, s.ps, s.ma_khach_hang,
           s.khach_hang, s.nhom_san_pham,
           CASE
             WHEN s.thang_ke_hoach < v_cur_b
               OR (s.thang_ke_hoach = v_cur_b AND coalesce(s.sl_thuc_hien, 0) <> 0)
               THEN coalesce(s.doanh_thu_thuc_hien, 0)
             ELSE coalesce(s.sl_ke_hoach_update, s.sl_ke_hoach_dau_nam, 0) * coalesce(s.don_gia, 0)
           END,
           coalesce(s.sl_ke_hoach_update, s.sl_ke_hoach_dau_nam, 0) * coalesce(s.don_gia, 0),
           (s.thang_ke_hoach < v_cur_b
             OR (s.thang_ke_hoach = v_cur_b AND coalesce(s.sl_thuc_hien, 0) <> 0))
    FROM shared.sale_target s
    WHERE p_b IS NULL AND s.nam_tai_chinh = v_fy
  ),
  ghep AS (
    SELECT a.id AS a_id, b.id AS b_id,
           a.nam_tai_chinh AS a_fy, a.thang_ke_hoach AS a_thang, a.bu AS a_bu, a.mien AS a_mien,
           a.ps AS a_ps, a.ma_khach_hang AS a_kh, a.khach_hang AS a_ten, a.nhom_san_pham AS a_nhom,
           a.dt AS a_dt, a.kh AS a_khv,
           b.nam_tai_chinh AS b_fy, b.thang_ke_hoach AS b_thang, b.bu AS b_bu, b.mien AS b_mien,
           b.ps AS b_ps, b.ma_khach_hang AS b_kh, b.khach_hang AS b_ten, b.nhom_san_pham AS b_nhom,
           b.dt AS b_dt, b.kh AS b_khv,
           p_loai_thuc_hien AND (
             (a.id IS NOT NULL AND b.id IS NOT NULL AND a.da_th AND b.da_th)
             OR (a.id IS NULL AND b.da_th)
             OR (b.id IS NULL AND a.da_th)
           ) AS loai
    FROM a FULL JOIN b ON b.id = a.id
  ),
  hop AS (
    -- Không loại: mỗi bên theo khoá của mình.
    SELECT 'a' AS ben, a_fy AS fy, a_thang AS thang, a_bu AS bu, a_mien AS mien, a_ps AS ps,
           a_kh AS kh, a_ten AS ten, a_nhom AS nhom, a_dt AS dt, a_khv AS khv
    FROM ghep WHERE NOT loai AND a_id IS NOT NULL
    UNION ALL
    SELECT 'b', b_fy, b_thang, b_bu, b_mien, b_ps, b_kh, b_ten, b_nhom, b_dt, b_khv
    FROM ghep WHERE NOT loai AND b_id IS NOT NULL
    -- Loại (cả 2 bên cùng lấy TH): 2 bên nhận TH mới nhất, cùng khoá (ưu tiên bên b) → chênh 0.
    -- KH update thì mỗi bên vẫn giữ của mình (bên không có dòng = 0).
    UNION ALL
    SELECT x.ben, coalesce(g.b_fy, g.a_fy), coalesce(g.b_thang, g.a_thang),
           CASE WHEN g.b_id IS NOT NULL THEN g.b_bu ELSE g.a_bu END,
           CASE WHEN g.b_id IS NOT NULL THEN g.b_mien ELSE g.a_mien END,
           CASE WHEN g.b_id IS NOT NULL THEN g.b_ps ELSE g.a_ps END,
           CASE WHEN g.b_id IS NOT NULL THEN g.b_kh ELSE g.a_kh END,
           CASE WHEN g.b_id IS NOT NULL THEN g.b_ten ELSE g.a_ten END,
           CASE WHEN g.b_id IS NOT NULL THEN g.b_nhom ELSE g.a_nhom END,
           CASE WHEN g.b_id IS NOT NULL THEN g.b_dt ELSE g.a_dt END,
           coalesce(CASE WHEN x.ben = 'a' THEN g.a_khv ELSE g.b_khv END, 0)
    FROM ghep g CROSS JOIN (VALUES ('a'), ('b')) AS x (ben)
    WHERE g.loai
  ),
  g AS (
    SELECT fy, thang, bu, mien, ps, kh, nhom, max(ten) AS ten,
           round(coalesce(sum(dt) FILTER (WHERE ben = 'a'), 0)) AS dt_a,
           round(coalesce(sum(dt) FILTER (WHERE ben = 'b'), 0)) AS dt_b,
           round(coalesce(sum(khv) FILTER (WHERE ben = 'a'), 0)) AS kh_a,
           round(coalesce(sum(khv) FILTER (WHERE ben = 'b'), 0)) AS kh_b
    FROM hop
    GROUP BY fy, thang, bu, mien, ps, kh, nhom
  )
  SELECT coalesce(jsonb_agg(jsonb_build_array(fy, thang, bu, mien, ps, kh, ten, nhom, dt_a, dt_b, kh_a, kh_b)), '[]'::jsonb)
    INTO v_out
  FROM g
  WHERE dt_a <> 0 OR dt_b <> 0 OR kh_a <> 0 OR kh_b <> 0;

  RETURN v_out;
END;
$function$;


-- ── 5) Địa bàn và trụ sở: không đổi kế hoạch, quota của năm đã khoá ──

CREATE OR REPLACE FUNCTION public.upsert_dm_dia_ban(p_rows jsonb, p_bu text, p_mien text, p_ps text, p_groups text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
DECLARE
  v_in   integer;
  v_ids  integer;
  v_okid integer;
  v_ins  integer := 0;
  v_upd  integer := 0;
  v_ids_touched bigint[];
  v_apply jsonb;
  v_dau text := to_char(shared.dau_nam(shared.nam_dang_chay()), 'YYYY-MM');
BEGIN
  CREATE TEMP TABLE _rows ON COMMIT DROP AS
  SELECT nullif(e->>'id', '')::bigint                            AS id,
         btrim(coalesce(e->>'bu', ''))                           AS bu,
         btrim(coalesce(e->>'ma_khach_hang', ''))                AS ma_khach_hang,
         nullif(btrim(coalesce(e->>'khach_hang', '')), '')       AS khach_hang,
         btrim(coalesce(e->>'nhom_san_pham', ''))                AS nhom_san_pham,
         nullif(btrim(coalesce(e->>'mien', '')), '')             AS mien,
         btrim(coalesce(e->>'ps', ''))                           AS ps,
         coalesce((e->>'active')::boolean, true)                 AS active,
         nullif(btrim(coalesce(e->>'tu_thang', '')), '')         AS tu_thang,
         nullif(btrim(coalesce(e->>'den_thang', '')), '')        AS den_thang,
         coalesce(nullif(btrim(coalesce(e->>'ma_khach_hang', '')), ''),
                  btrim(coalesce(e->>'khach_hang', '')))         AS cust_key
  FROM   jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) e;

  SELECT count(*) INTO v_in FROM _rows;
  IF v_in = 0 THEN
    RETURN jsonb_build_object('inserted', 0, 'updated', 0);
  END IF;

  IF EXISTS (SELECT 1 FROM _rows
              WHERE nhom_san_pham = '' OR ps = '' OR coalesce(cust_key, '') = ''
                 OR (id IS NULL AND bu = '')) THEN
    RAISE EXCEPTION 'thieu_du_lieu: bu / khach_hang / nhom_san_pham / ps không được rỗng'
      USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM _rows r
     WHERE (p_bu     IS NOT NULL AND r.id IS NULL AND r.bu <> p_bu)
        OR (p_mien IS NOT NULL AND NOT shared.mien_in(coalesce(r.mien, ''), p_mien))
        OR (p_ps     IS NOT NULL AND r.ps <> p_ps)
        OR (p_groups IS NOT NULL AND NOT (r.nhom_san_pham = ANY(p_groups)))
  ) THEN
    RAISE EXCEPTION 'out_of_scope: dòng ghi vào nằm ngoài phạm vi quyền'
      USING ERRCODE = '42501';
  END IF;

  SELECT count(*), count(d.id) INTO v_ids, v_okid
    FROM _rows r
    LEFT JOIN dm_dia_ban d
           ON d.id = r.id
          AND (p_bu     IS NULL OR d.bu            =     p_bu)
          AND (shared.mien_in(d.mien, p_mien))
          AND (p_ps     IS NULL OR d.ps            =     p_ps)
          AND (p_groups IS NULL OR d.nhom_san_pham = ANY(p_groups))
   WHERE r.id IS NOT NULL;
  IF v_okid <> v_ids THEN
    RAISE EXCEPTION 'out_of_scope: % / % dòng sửa nằm ngoài phạm vi quyền hoặc không còn tồn tại',
                    v_ids - v_okid, v_ids
      USING ERRCODE = '42501';
  END IF;

  BEGIN
    WITH u AS (
      UPDATE dm_dia_ban d SET
        ma_khach_hang = r.ma_khach_hang,
        khach_hang    = coalesce(r.khach_hang, d.khach_hang),
        nhom_san_pham = r.nhom_san_pham,
        mien          = r.mien,
        ps            = r.ps,
        active        = r.active,
        tu_thang      = coalesce(r.tu_thang, d.tu_thang),
        den_thang     = CASE WHEN r.tu_thang IS NULL THEN d.den_thang ELSE r.den_thang END,
        updated_at    = now()
      FROM   _rows r
      WHERE  d.id = r.id
      RETURNING d.id
    ) SELECT count(*) INTO v_upd FROM u;

    WITH i AS (
      INSERT INTO dm_dia_ban (bu, ma_khach_hang, khach_hang, nhom_san_pham, mien, ps,
                              active, tu_thang, den_thang)
      SELECT DISTINCT ON (r.bu, r.cust_key, r.nhom_san_pham, r.ps, coalesce(r.tu_thang, v_dau))
             r.bu, r.ma_khach_hang, r.khach_hang, r.nhom_san_pham, r.mien, r.ps,
             r.active, coalesce(r.tu_thang, v_dau), r.den_thang
      FROM   _rows r
      WHERE  r.id IS NULL
      ORDER  BY r.bu, r.cust_key, r.nhom_san_pham, r.ps, coalesce(r.tu_thang, v_dau)
      ON CONFLICT (bu, cust_key, nhom_san_pham, ps, tu_thang) DO UPDATE SET
        ma_khach_hang = excluded.ma_khach_hang,
        khach_hang    = coalesce(excluded.khach_hang, dm_dia_ban.khach_hang),
        mien          = excluded.mien,
        active        = excluded.active,
        den_thang     = excluded.den_thang,
        updated_at    = now()
      RETURNING id
    ) SELECT count(*) INTO v_ins FROM i;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'dup_dia_ban: địa bàn này đã được khai báo cho PS đó'
      USING ERRCODE = '23505';
  END;

  -- Tự apply cho các bản vừa động vào: 1 chuyến, không cần user bấm nút.
  -- Ambiguous (nhiều PS cho cùng tổ hợp) vẫn bị bỏ qua, số trả về để UI báo.
  SELECT array_agg(DISTINCT d.id)
    INTO v_ids_touched
    FROM dm_dia_ban d
    JOIN (
      -- dòng vừa update
      SELECT d2.id FROM dm_dia_ban d2 JOIN _rows r ON r.id = d2.id
      UNION
      -- dòng vừa insert / bị đè bởi ON CONFLICT (khớp theo khoá + tổ hợp)
      SELECT d3.id FROM dm_dia_ban d3
        JOIN _rows r ON r.id IS NULL
                    AND r.bu = d3.bu
                    AND r.cust_key = d3.cust_key
                    AND r.nhom_san_pham = d3.nhom_san_pham
                    AND r.ps = d3.ps
      -- Và cả tổ hợp CŨ của dòng bị sửa (khi sửa cust_key/nhom → tổ hợp cũ
      -- có thể cần apply lại). Lấy các bản khác của tổ hợp cũ.
      UNION
      SELECT d4.id FROM dm_dia_ban d4
        JOIN dm_dia_ban dOld ON dOld.bu = d4.bu
                            AND dOld.cust_key = d4.cust_key
                            AND dOld.nhom_san_pham = d4.nhom_san_pham
        JOIN _rows r ON r.id = dOld.id
                    AND (r.cust_key <> dOld.cust_key OR r.nhom_san_pham <> dOld.nhom_san_pham)
    ) t ON t.id = d.id;

  IF v_ids_touched IS NOT NULL AND array_length(v_ids_touched, 1) > 0 THEN
    v_apply := public.apply_dia_ban_to_plan(v_ids_touched);
  END IF;

  RETURN jsonb_build_object(
    'inserted',    v_ins,
    'updated',     v_upd,
    'apply',       v_apply,
    'auto_apply',  true
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.apply_dia_ban_to_plan(p_ids bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
declare
  v_upd integer := 0;
  v_amb integer := 0;
  v_cfg integer := 0;
  v_ids bigint[];
  v_gop jsonb := jsonb_build_object('nhom', 0, 'xoa', 0);
begin
  create temp table _cfg on commit drop as
  select d.id, d.bu, d.cust_key, d.nhom_san_pham, d.mien, d.ps,
         d.tu_thang, coalesce(d.den_thang, '9999-12') as het,
         exists (select 1
                   from dm_dia_ban d2
                  where d2.bu            = d.bu
                    and d2.cust_key      = d.cust_key
                    and d2.nhom_san_pham = d.nhom_san_pham
                    and d2.active
                    and d2.ps <> d.ps
                    and d2.tu_thang <= coalesce(d.den_thang, '9999-12')
                    and d.tu_thang  <= coalesce(d2.den_thang, '9999-12')) as chong_lan
  from   dm_dia_ban d
  where  d.id = any(coalesce(p_ids, '{}'::bigint[]))
    and  d.active;

  select count(*) filter (where chong_lan), count(*) filter (where not chong_lan)
    into v_amb, v_cfg
    from _cfg;

  if v_cfg > 0 then
    -- Dời PS có thể dồn dòng của 2 PS về cùng khoá → hoãn ràng buộc trùng,
    -- gộp các dòng vừa dời, rồi kiểm tra lại ngay.
    set constraints shared.uq_sale_target_khoa deferred;

    with u as (
      update sale_target s set
        ps         = c.ps,
        mien       = coalesce(c.mien, s.mien),
        updated_at = now()
      from  (select * from _cfg where not chong_lan) c
      where s.bu            = c.bu
        and s.nhom_san_pham = c.nhom_san_pham
        and coalesce(nullif(btrim(coalesce(s.ma_khach_hang, '')), ''), btrim(s.khach_hang)) = c.cust_key
        and s.thang_ke_hoach between c.tu_thang and c.het
        and not exists (select 1 from shared.nam_tai_chinh n
                         where n.fy = s.nam_tai_chinh and n.trang_thai = 'da_khoa')
        and (s.ps is distinct from c.ps
             or s.mien is distinct from coalesce(c.mien, s.mien))
      returning s.id
    )
    select array_agg(id), count(*) into v_ids, v_upd from u;

    if v_upd > 0 then
      v_gop := shared.gop_dong_trung_sale_target(v_ids);
    end if;

    set constraints shared.uq_sale_target_khoa immediate;
  end if;

  return jsonb_build_object('applied', v_cfg, 'ambiguous', v_amb, 'updated_rows', v_upd,
                            'merged_rows', v_gop->'xoa');
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.chuyen_ke_hoach_tru_so(p_id bigint, p_actor text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '5min'
AS $function$
declare
  m         app_sale.kh_tru_so;
  v_ids     bigint[];
  v_gop     jsonb := jsonb_build_object('nhom', 0, 'xoa', 0);
  v_dot     int := 0;
  v_dot_gop int := 0;
  v_quota   int := 0;
  v_quota_cong  int := 0;
  v_dot_so_moi  int := 0;
  v_dot_moi int;
  v_n       int;
  v_gt      int := 0;
  v_alias   int := 0;
  v_con_lai int := 0;
  d         record;
  q         record;
  v_dich    record;
  v_khoa    text;
begin
  select * into m from app_sale.kh_tru_so where id = p_id;
  if m.id is null then
    raise exception 'khong_ton_tai';
  end if;

  -- Năm đã khoá chỉ xem: không dời kế hoạch / đợt thầu / quota của năm đó sang trụ sở. Dòng ngoài kế
  -- hoạch là số thực hiện, vẫn dời.
  select max(n.fy) into v_khoa
    from shared.nam_tai_chinh n
   where n.trang_thai = 'da_khoa'
     and public.fy_from_thang(coalesce(m.tu_thang, '2000-01')) <= n.fy
     and (m.den_thang is null or public.fy_from_thang(m.den_thang) >= n.fy)
     and (exists (select 1 from shared.sale_target s
                   where s.nam_tai_chinh = n.fy and s.ma_khach_hang = m.ma_kh_con and s.ngoai_ke_hoach is not true
                     and (m.tu_thang is null or s.thang_ke_hoach >= m.tu_thang)
                     and (m.den_thang is null or s.thang_ke_hoach <= m.den_thang))
       or exists (select 1 from shared.dot_thau t where t.nam_tai_chinh = n.fy and t.ma_khach_hang = m.ma_kh_con)
       or exists (select 1 from shared.quota_thau t where t.nam_tai_chinh = n.fy and t.ma_khach_hang = m.ma_kh_con));
  if v_khoa is not null then
    raise exception 'kh_tru_so: chi nhánh % còn kế hoạch hoặc quota ở % đã khoá. Đặt "Từ tháng" từ % trở đi.',
      m.ma_kh_con, v_khoa, to_char(shared.dau_nam(v_khoa) + interval '1 year', 'YYYY-MM') using errcode = '22023';
  end if;

  -- Đổi mã KH có thể tạm trùng khoá với dòng trụ sở đã có; gộp xong mới kiểm.
  set constraints shared.uq_sale_target_khoa deferred;

  -- 4a) Kế hoạch (cả dòng OOP: lần đồng bộ sau tự dựng lại theo mã trụ sở)
  insert into app_sale.kh_tru_so_log (kh_tru_so_id, ma_kh_con, ma_kh_cha, bang, ban_ghi_id, truoc, nguoi)
  select m.id, m.ma_kh_con, m.ma_kh_cha, 'sale_target', s.id, to_jsonb(s), p_actor
    from shared.sale_target s
   where s.ma_khach_hang = m.ma_kh_con
     and (m.tu_thang is null or s.thang_ke_hoach >= m.tu_thang)
     and (m.den_thang is null or s.thang_ke_hoach <= m.den_thang);

  -- Trigger giu_khoa trên sale_target tự kéo đợt thầu / quota theo khoá khi
  -- khoá cũ không còn dòng kế hoạch nào trong năm tài chính.
  with u as (
    update shared.sale_target s
       set ma_khach_hang = m.ma_kh_cha,
           khach_hang    = coalesce(m.ten_kh_cha, s.khach_hang),
           updated_at    = now()
     where s.ma_khach_hang = m.ma_kh_con
       and (m.tu_thang is null or s.thang_ke_hoach >= m.tu_thang)
       and (m.den_thang is null or s.thang_ke_hoach <= m.den_thang)
    returning s.id
  )
  select array_agg(id) into v_ids from u;

  if v_ids is not null then
    v_gop := shared.gop_dong_trung_sale_target(v_ids);
  end if;

  -- 4b) Đợt thầu còn đứng tên chi nhánh (trigger giu_khoa đã chuyển phần không
  --     trùng). Chỉ xét năm tài chính có tháng trong khoảng và PS × nhóm mà chi
  --     nhánh không còn dòng kế hoạch trong năm đó.
  --     Trùng số đợt ở trụ sở:
  --       - cùng tháng thầu + cùng nguồn = cùng một đợt -> bỏ đợt chi nhánh,
  --         quota cùng đợt cộng vào trụ sở ở bước 4c;
  --       - khác (vd đợt thầu cũ theo HĐ khác) -> đánh số đợt mới ở trụ sở,
  --         quota chi nhánh của đợt đó đổi theo số mới.
  for d in
    select t.* from shared.dot_thau t
     where t.ma_khach_hang = m.ma_kh_con
       and public.fy_from_thang(coalesce(m.tu_thang, '2000-01')) <= t.nam_tai_chinh
       and (m.den_thang is null or public.fy_from_thang(m.den_thang) >= t.nam_tai_chinh)
       and not exists (
         select 1 from shared.sale_target s
          where s.nam_tai_chinh = t.nam_tai_chinh and coalesce(s.ps, '') = t.ps
            and s.ma_khach_hang = m.ma_kh_con and coalesce(s.nhom_san_pham, '') = t.nhom_san_pham
            and not coalesce(s.ngoai_ke_hoach, false))
     order by t.nam_tai_chinh, t.ps, t.nhom_san_pham, t.loai, t.dot
  loop
    v_dich := null;
    select * into v_dich from shared.dot_thau x
     where x.nam_tai_chinh = d.nam_tai_chinh and x.ps = d.ps and x.ma_khach_hang = m.ma_kh_cha
       and x.nhom_san_pham = d.nhom_san_pham and x.loai = d.loai and x.dot = d.dot;
    insert into app_sale.kh_tru_so_log (kh_tru_so_id, ma_kh_con, ma_kh_cha, bang, ban_ghi_id, truoc, nguoi)
    values (m.id, m.ma_kh_con, m.ma_kh_cha, 'dot_thau', d.id, to_jsonb(d), p_actor);
    if v_dich.id is null then
      update shared.dot_thau
         set ma_khach_hang = m.ma_kh_cha, updated_at = now(), updated_by = 'tru_so'
       where id = d.id;
      v_dot := v_dot + 1;
    elsif v_dich.thang_thau is not distinct from d.thang_thau
      and v_dich.nguon is not distinct from d.nguon then
      delete from shared.dot_thau where id = d.id;
      v_dot_gop := v_dot_gop + 1;
    else
      -- số mới lớn hơn mọi đợt cùng loại ở cả trụ sở lẫn chi nhánh, để đổi số
      -- quota chi nhánh không đụng khoá duy nhất
      select greatest(coalesce(max(x.dot), 0), d.dot) + 1 into v_dot_moi
        from shared.dot_thau x
       where x.nam_tai_chinh = d.nam_tai_chinh and x.ps = d.ps
         and x.ma_khach_hang in (m.ma_kh_cha, m.ma_kh_con)
         and x.nhom_san_pham = d.nhom_san_pham and x.loai = d.loai;
      select coalesce(max(t.dot), 0) + 1 into v_n
        from shared.quota_thau t
       where t.nam_tai_chinh = d.nam_tai_chinh and t.ps = d.ps
         and t.ma_khach_hang in (m.ma_kh_cha, m.ma_kh_con)
         and t.nhom_san_pham = d.nhom_san_pham and t.loai = d.loai;
      v_dot_moi := greatest(v_dot_moi, v_n);
      update shared.quota_thau t
         set dot = v_dot_moi, updated_at = now(), updated_by = 'tru_so'
       where t.nam_tai_chinh = d.nam_tai_chinh and t.ps = d.ps and t.ma_khach_hang = m.ma_kh_con
         and t.nhom_san_pham = d.nhom_san_pham and t.loai = d.loai and t.dot = d.dot;
      update shared.dot_thau
         set ma_khach_hang = m.ma_kh_cha, dot = v_dot_moi, updated_at = now(), updated_by = 'tru_so'
       where id = d.id;
      v_dot_so_moi := v_dot_so_moi + 1;
    end if;
  end loop;

  -- 4c) Quota còn đứng tên chi nhánh, cùng điều kiện năm × PS × nhóm như 4b.
  --     Trụ sở đã có cùng khoá × loại × đợt -> cộng số lượng vào dòng trụ sở,
  --     chuyển liên kết hợp đồng sang dòng đó rồi xoá dòng chi nhánh.
  --     Không trùng -> chuyen_quota_khoa (tự chép đợt nếu trụ sở chưa có).
  for q in
    select t.* from shared.quota_thau t
     where t.ma_khach_hang = m.ma_kh_con
       and public.fy_from_thang(coalesce(m.tu_thang, '2000-01')) <= t.nam_tai_chinh
       and (m.den_thang is null or public.fy_from_thang(m.den_thang) >= t.nam_tai_chinh)
       and not exists (
         select 1 from shared.sale_target s
          where s.nam_tai_chinh = t.nam_tai_chinh and coalesce(s.ps, '') = t.ps
            and s.ma_khach_hang = m.ma_kh_con and coalesce(s.nhom_san_pham, '') = t.nhom_san_pham
            and not coalesce(s.ngoai_ke_hoach, false))
     order by t.id
  loop
    insert into app_sale.kh_tru_so_log (kh_tru_so_id, ma_kh_con, ma_kh_cha, bang, ban_ghi_id, truoc, nguoi)
    values (m.id, m.ma_kh_con, m.ma_kh_cha, 'quota_thau', q.id, to_jsonb(q), p_actor);
    v_dich := null;
    select * into v_dich from shared.quota_thau x
     where x.nam_tai_chinh = q.nam_tai_chinh and x.ps = q.ps and x.ma_khach_hang = m.ma_kh_cha
       and x.nhom_san_pham = q.nhom_san_pham and x.bo_vat_tu = q.bo_vat_tu
       and x.san_pham = q.san_pham and x.don_gia = q.don_gia
       and x.loai = q.loai and x.dot = q.dot;
    if v_dich.id is null then
      v_quota := v_quota + shared.chuyen_quota_khoa(
        q.nam_tai_chinh, q.ps, m.ma_kh_con, q.nhom_san_pham, q.bo_vat_tu, q.san_pham, q.don_gia,
        q.nam_tai_chinh, q.ps, m.ma_kh_cha, q.nhom_san_pham, q.bo_vat_tu, q.san_pham, q.don_gia,
        null, null, m.ten_kh_cha, 'tru_so');
    else
      update shared.quota_thau
         set so_luong = coalesce(so_luong, 0) + coalesce(q.so_luong, 0),
             updated_at = now(), updated_by = 'tru_so'
       where id = v_dich.id;
      -- liên kết HĐ: cùng dòng HĐ đã gắn ở trụ sở -> cộng SL quota, còn lại chuyển id
      update app_sale.quota_hop_dong a
         set sl_quota = coalesce(a.sl_quota, 0) + coalesce(b.sl_quota, 0)
        from app_sale.quota_hop_dong b
       where a.quota_id = v_dich.id and b.quota_id = q.id
         and a.contract_item_id is not distinct from b.contract_item_id
         and a.khoa_sp is not distinct from b.khoa_sp;
      update app_sale.quota_hop_dong b
         set quota_id = v_dich.id
       where b.quota_id = q.id
         and not exists (select 1 from app_sale.quota_hop_dong a
                          where a.quota_id = v_dich.id
                            and a.contract_item_id is not distinct from b.contract_item_id
                            and a.khoa_sp is not distinct from b.khoa_sp);
      delete from shared.quota_thau where id = q.id;  -- liên kết trùng còn lại xoá theo cascade
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values ('tru_so_cong', 'quota_thau', q.id, to_jsonb(q), jsonb_build_object('vao', v_dich.id));
      v_quota_cong := v_quota_cong + 1;
    end if;
  end loop;

  -- 4d) Giải trình và alias khoá SP (không theo tháng)
  with u as (
    update app_sale.giai_trinh set customer_id = m.ma_kh_cha
     where customer_id = m.ma_kh_con
    returning 1
  ) select count(*) into v_gt from u;

  with u as (
    update app_sale.khoa_sp_alias a set ma_kh = m.ma_kh_cha
     where a.ma_kh = m.ma_kh_con
       and not exists (select 1 from app_sale.khoa_sp_alias b
                        where b.ma_kh = m.ma_kh_cha and b.nut_tu is not distinct from a.nut_tu)
    returning 1
  ) select count(*) into v_alias from u;

  select count(*) into v_con_lai
    from shared.sale_target s
   where s.ma_khach_hang = m.ma_kh_con
     and (m.tu_thang is null or s.thang_ke_hoach >= m.tu_thang)
     and (m.den_thang is null or s.thang_ke_hoach <= m.den_thang);

  return jsonb_build_object(
    'sale_target', coalesce(array_length(v_ids, 1), 0),
    'gop_nhom',    coalesce((v_gop->>'nhom')::int, 0),
    'gop_xoa',     coalesce((v_gop->>'xoa')::int, 0),
    'dot_thau',    v_dot,
    'dot_gop',     v_dot_gop,
    'dot_so_moi',  v_dot_so_moi,
    'quota',       v_quota,
    'quota_cong',  v_quota_cong,
    'giai_trinh',  v_gt,
    'alias',       v_alias,
    'con_lai',     v_con_lai
  );
end;
$function$;


-- ── 6) Tính lại thầu cũ: việc gắn hợp đồng chạy tự động không phải là người sửa tay ──

CREATE OR REPLACE FUNCTION public.chuyen_thau_cu_sang_nam(p_fy_moi text, p_bu text DEFAULT NULL::text, p_xem_truoc boolean DEFAULT true, p_actor text DEFAULT NULL::text, p_thang_nay text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared', 'pg_temp'
 SET statement_timeout TO '5min'
AS $function$
declare
  v_dau  text := '20' || substr(p_fy_moi, 3, 2) || '-04';
  v_tt   text;
  v_nay  text;
  v_giu  integer;
  v_kq   jsonb;
begin
  perform pg_advisory_xact_lock(hashtext('lap_ke_hoach_nam_moi'));
  select trang_thai into v_tt from shared.nam_tai_chinh where fy = p_fy_moi;
  if not coalesce(p_xem_truoc, true) and v_tt is null then
    raise exception 'nam_khong_ton_tai: %', p_fy_moi using errcode = '22023';
  end if;
  if v_tt = 'da_khoa' then
    raise exception 'nam_da_khoa: %', p_fy_moi using errcode = '22023';
  end if;
  -- Năm mới đã chạy: chỉ tính lại trong tháng đầu (hoá đơn tháng cuối năm cũ về muộn). Muộn hơn thì
  -- PS có thể đã đổi giữa năm, ghi lại theo PS tháng đầu sẽ đưa quota về người cũ.
  v_nay := coalesce(p_thang_nay, (select value #>> '{}' from shared.app_config where key = 'current_month'));
  if v_tt = 'dang_chay' and v_nay > v_dau then
    raise exception 'het_han_tinh_lai: chỉ tính lại thầu cũ của % trong tháng đầu năm', p_fy_moi using errcode = '22023';
  end if;

  drop table if exists pg_temp._ct;
  create temp table _ct on commit drop as
  select t.*, coalesce(d.ps, t.ps) as ps_moi, coalesce(d.mien, t.mien) as mien_moi, t.don_gia as gia_moi,
         case when t.thang_thau >= v_dau and t.loai <> 'cu' then t.loai else 'cu' end as loai_moi,
         case when t.thang_thau >= v_dau and t.loai <> 'cu' then 'chuyen_nam_moi'
              when t.het = '9999-12' then 'chuyen_nam_kh'
              else 'chuyen_nam' end as nguon_moi,
         false as giu
  from   app_sale.thau_con_lai_sang_nam(p_fy_moi, p_bu, v_nay) t
  left join app_sale.dia_ban_tai_thang(v_dau) d
    on   d.bu = t.bu and d.nhom_san_pham = t.nhom_san_pham
   and   d.cust_key = coalesce(nullif(btrim(t.ma_khach_hang), ''), btrim(t.khach_hang))
  where  t.het >= v_dau and t.con_lai > 0;

  -- CTTM & CTUT đổi giá theo danh mục: quota đi theo giá mới của sản phẩm, nếu không sẽ thành quota
  -- "ở mức giá khác" và không được tính vào dòng kế hoạch.
  update _ct t set gia_moi = g.gia
  from  (select s.ps, s.ma_khach_hang, s.nhom_san_pham, s.bo_vat_tu, s.san_pham,
                min(s.don_gia) as gia, array_agg(distinct s.don_gia) as ds
         from   shared.sale_target s
         where  s.nam_tai_chinh = p_fy_moi and s.bu = 'cttm' and s.ngoai_ke_hoach is not true
         group by 1, 2, 3, 4, 5) g
  where  t.bu = 'cttm' and g.ps = t.ps_moi and g.ma_khach_hang = t.ma_khach_hang
    and  g.nhom_san_pham = t.nhom_san_pham and coalesce(g.bo_vat_tu, '') = t.bo_vat_tu
    and  g.san_pham = t.san_pham and cardinality(g.ds) = 1 and g.gia <> t.don_gia;

  -- Nhóm đã có người sửa thầu cũ của năm mới.
  update _ct t set giu = true
  where exists (
    select 1 from (
      select ps, ma_khach_hang, nhom_san_pham, loai, nguon, updated_by from shared.quota_thau where nam_tai_chinh = p_fy_moi
      union all
      select ps, ma_khach_hang, nhom_san_pham, loai, nguon, updated_by from shared.dot_thau where nam_tai_chinh = p_fy_moi
    ) e
    where e.ps = t.ps_moi and e.ma_khach_hang = t.ma_khach_hang and e.nhom_san_pham = t.nhom_san_pham
      and (e.loai = 'cu' or e.nguon like 'chuyen_nam%')
      and not (coalesce(e.nguon, '') like 'chuyen_nam%'
               and coalesce(e.updated_by, '') in ('chuyen_nam', 'giu_khoa', 'gan_theo_ma'))
      -- Cron gan-quota-hop-dong điền tháng / hiệu lực theo hợp đồng.
      and coalesce(e.updated_by, '') not in ('tu_dong_hop_dong', 'hop_dong_phu_du'))
  -- Quota đã được gắn hợp đồng bằng tay: xoá quota sẽ mất liên kết đó.
  or exists (
    select 1 from app_sale.quota_hop_dong l
    join   shared.quota_thau q on q.id = l.quota_id and q.nam_tai_chinh = p_fy_moi
    where  l.cach_gan = 'tay' and q.ps = t.ps_moi and q.ma_khach_hang = t.ma_khach_hang
      and  q.nhom_san_pham = t.nhom_san_pham);
  select count(distinct (ps_moi, ma_khach_hang, nhom_san_pham)) into v_giu from _ct where giu;

  select jsonb_build_object(
    'xem_truoc', coalesce(p_xem_truoc, true),
    'so_dong', count(*) filter (where not giu),
    'so_nhom', count(distinct (ps_moi, ma_khach_hang, nhom_san_pham)) filter (where not giu),
    'tong_tien', coalesce(round(sum(con_lai * gia_moi) filter (where not giu)), 0),
    'khong_han', count(*) filter (where not giu and nguon_moi = 'chuyen_nam_kh'),
    'nhom_giu_nguyen', v_giu)
  into v_kq from _ct;
  if coalesce(p_xem_truoc, true) then return v_kq; end if;

  drop table if exists pg_temp._xoa;
  create temp table _xoa on commit drop as
  select q.id, q.ps, q.ma_khach_hang, q.nhom_san_pham, q.loai, q.dot
  from   shared.quota_thau q
  where  q.nam_tai_chinh = p_fy_moi and q.nguon like 'chuyen_nam%'
    and  case when p_bu is null then q.bu is distinct from 'test' else q.bu = p_bu end
    and  not exists (select 1 from _ct t where t.giu and t.ps_moi = q.ps
                       and t.ma_khach_hang = q.ma_khach_hang and t.nhom_san_pham = q.nhom_san_pham)
    and  coalesce(q.updated_by, '') in ('chuyen_nam', 'giu_khoa', 'gan_theo_ma');
  delete from shared.quota_thau q using _xoa x where q.id = x.id;
  -- Đợt không còn quota: đợt lần trước đã chuyển, kể cả đợt cron đã điền lại theo hợp đồng.
  delete from shared.dot_thau d
  where  d.nam_tai_chinh = p_fy_moi
    and  case when p_bu is null then d.bu is distinct from 'test' else d.bu = p_bu end
    and  (d.nguon like 'chuyen_nam%' and coalesce(d.updated_by, '') in ('chuyen_nam', 'giu_khoa', 'gan_theo_ma')
          or d.updated_by in ('tu_dong_hop_dong', 'hop_dong_phu_du')
             and exists (select 1 from _xoa x where x.ps = d.ps and x.ma_khach_hang = d.ma_khach_hang
                           and x.nhom_san_pham = d.nhom_san_pham and x.loai = d.loai and x.dot = d.dot))
    and  not exists (select 1 from shared.quota_thau q
                     where q.nam_tai_chinh = p_fy_moi and q.ps = d.ps and q.ma_khach_hang = d.ma_khach_hang
                       and q.nhom_san_pham = d.nhom_san_pham and q.loai = d.loai and q.dot = d.dot);

  -- Đánh số đợt trong nhóm mới: theo tháng thầu, đợt không hạn sau cùng; đợt chính / bổ sung nối tiếp
  -- các đợt người dùng đã nhập cho năm mới.
  drop table if exists pg_temp._ct2;
  create temp table _ct2 on commit drop as
  select t.*,
         dense_rank() over (partition by t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.loai_moi
                            order by (t.nguon_moi = 'chuyen_nam_kh'), t.thang_thau nulls last, t.het, t.loai, t.dot, t.ps)::int
         + coalesce((select max(d.dot) from shared.dot_thau d
                     where t.loai_moi <> 'cu' and d.nam_tai_chinh = p_fy_moi and d.ps = t.ps_moi
                       and d.ma_khach_hang = t.ma_khach_hang and d.nhom_san_pham = t.nhom_san_pham
                       and d.loai = t.loai_moi), 0) as dot_moi
  from   _ct t where not t.giu;

  insert into shared.dot_thau (nam_tai_chinh, bu, mien, ps, ma_khach_hang, nhom_san_pham, loai, dot,
                               thang_thau, thoi_gian, updated_by, trang_thai, nguon)
  select p_fy_moi, min(t.bu), min(t.mien_moi), t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.loai_moi, t.dot_moi,
         min(t.thang_thau),
         -- Hạn cố định: hiệu lực đếm từ tháng thầu tới đúng tháng hết hạn (get_quota_thau trả co_hd).
         case when min(t.nguon_moi) = 'chuyen_nam'
              then (left(min(t.het), 4)::int * 12 + right(min(t.het), 2)::int)
                   - (left(min(t.thang_thau), 4)::int * 12 + right(min(t.thang_thau), 2)::int) + 1
              else min(t.thoi_gian) end,
         'chuyen_nam', 'chinh_thuc', min(t.nguon_moi)
  from   _ct2 t
  group by t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.loai_moi, t.dot_moi;

  insert into shared.quota_thau (nam_tai_chinh, bu, mien, ps, ma_khach_hang, khach_hang, nhom_san_pham,
                                 bo_vat_tu, san_pham, don_gia, loai, dot, so_luong, updated_by, trang_thai, nguon)
  select p_fy_moi, min(t.bu), min(t.mien_moi), t.ps_moi, t.ma_khach_hang, min(t.khach_hang), t.nhom_san_pham,
         t.bo_vat_tu, t.san_pham, t.gia_moi, t.loai_moi, t.dot_moi, sum(t.con_lai), 'chuyen_nam', 'chinh_thuc', 'chuyen_nam'
  from   _ct2 t
  group by t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.bo_vat_tu, t.san_pham, t.gia_moi, t.loai_moi, t.dot_moi;

  return v_kq;
end;
$function$;


commit;

notify pgrst, 'reload schema';
