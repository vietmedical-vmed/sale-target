-- Gỡ 20261228190000_tang_toc_doi_chieu_hop_dong: trả 2 hàm về bản trước 28/12/2026.

begin;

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

commit;
