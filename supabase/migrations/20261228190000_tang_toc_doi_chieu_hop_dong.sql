-- Tăng tốc tab "Kiểm tra thông tin thầu" (B14, phần còn lại). Chỉ đổi 2 hàm đọc, kết quả giữ nguyên,
-- không sửa dòng dữ liệu nào. Chạy lại nhiều lần được.
--   hop_dong_theo_san_pham : đọc sale_target một lần thay vì dò lại cho từng sản phẩm.
--   goi_y_dot_tu_hop_dong  : tính danh sách hợp đồng một lần thay vì mỗi khoá một lần.
-- Gỡ: supabase/rollbacks/20261228190000_tang_toc_doi_chieu_hop_dong_ROLLBACK.sql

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
-- Mã SP lấy từ dòng kế hoạch cùng khoá: quét sale_target một lần rồi ghép, thay vì dò lại cho từng sản phẩm.
sp as (
  select distinct on (st.ps, st.ma_khach_hang, st.nhom_san_pham, coalesce(btrim(st.bo_vat_tu), ''), btrim(st.san_pham))
    st.ps, st.ma_khach_hang as kh, st.nhom_san_pham as nhom,
    coalesce(btrim(st.bo_vat_tu), '') as bvt, btrim(st.san_pham) as sp,
    nullif(btrim(st.ma_san_pham), '') as ma_sp, nullif(btrim(st.ma_bo_vat_tu), '') as ma_bvt
  from shared.sale_target st
  where coalesce(st.ngoai_ke_hoach, false) = false
    and (st.ps, st.ma_khach_hang, st.nhom_san_pham, coalesce(btrim(st.bo_vat_tu), ''), btrim(st.san_pham))
        in (select it.ps, it.kh, it.nhom, it.bvt, it.sp from it)
  order by st.ps, st.ma_khach_hang, st.nhom_san_pham, coalesce(btrim(st.bo_vat_tu), ''), btrim(st.san_pham),
    (st.ma_san_pham is null), (st.nam_tai_chinh is distinct from (select shared.nam_dang_chay())), st.id
),
ma as (
  select it.*, sp.ma_sp, sp.ma_bvt
  from it
  left join sp on sp.ps = it.ps and sp.kh = it.kh and sp.nhom = it.nhom and sp.bvt = it.bvt and sp.sp = it.sp
),
k as (select nut, khoa from app_sale.v_khoa_so_sanh_sp),
alias as (
  select a.ma_kh, a.nut_tu, coalesce(k.khoa, a.nut_den) as khoa
  from app_sale.khoa_sp_alias a left join k on k.nut = a.nut_den
),
khoa as (
  select ma.*, coalesce(
    (select a.khoa from alias a
      where (a.ma_kh = ma.kh or a.ma_kh is null)
        and a.nut_tu in ('S:' || ma.ma_sp, 'B:' || ma.ma_sp)
      order by a.ma_kh nulls last limit 1),
    kb.khoa, ks.khoa, kbo.khoa) as khoa_sp
  from ma
  left join k kb on kb.nut = 'B:' || ma.ma_sp
  left join k ks on ks.nut = 'S:' || ma.ma_sp
  left join k kbo on kbo.nut = 'B:' || ma.ma_bvt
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
-- Tính danh sách hợp đồng một lần rồi mới ghép; ghép thẳng với view thì view chạy lại cho từng khoá trong qk.
dong as materialized (
  select ma_kh, khoa_sp, so_hd, ngay_ky, thoi_han
  from app_sale.v_hop_dong_dong
  where ngay_ky is not null
),
hd as (
  select qk.ps, qk.ma_khach_hang, qk.nhom_san_pham, qk.loai, qk.dot,
    h.so_hd, min(h.ngay_ky) as ngay_ky, max(h.thoi_han) as thoi_han,
    count(distinct qk.khoa_sp) as n_khop
  from qk
  join dong h on h.ma_kh = qk.ma_khach_hang and h.khoa_sp = qk.khoa_sp
  -- thầu cũ (Quota 1.4) = HĐ ký trước năm tài chính (cùng mốc quota_theo_khoa)
  where (qk.loai <> 'cu' or h.ngay_ky < (select shared.dau_nam(p_nam)))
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
