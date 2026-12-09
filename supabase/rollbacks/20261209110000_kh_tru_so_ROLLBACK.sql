-- Rollback 20261209110000_kh_tru_so: bỏ ánh xạ chi nhánh -> trụ sở ở luồng thực hiện và
-- dòng hợp đồng, trả tim_hoa_don về bản trước, xoá RPC + bảng ánh xạ.
--
-- Cột ma_kh_goc ở cuối 2 view được GIỮ (= mã gốc) vì CREATE OR REPLACE không bỏ được cột
-- và hoa_don_actual / v_actual_ngoai_ke_hoach phụ thuộc view; giá trị giống hệt mã KH.
--
-- KHÔNG tự trả dữ liệu đã chuyển (sale_target, dot_thau, quota_thau, giai_trinh,
-- khoa_sp_alias): bản trước của từng dòng nằm trong app_sale.kh_tru_so_log (giữ lại bảng
-- này). Sau rollback chạy "Đồng bộ thực hiện".
BEGIN;

create or replace view app_sale.hoa_don_actual_theo_ma as
with ps_map as (
  select distinct on (lower(btrim(dm_ps.ten_ps)))
         lower(btrim(dm_ps.ten_ps)) as k,
         dm_ps.ps,
         dm_ps.area,
         dm_ps.bu
    from shared.dm_ps
   order by lower(btrim(dm_ps.ten_ps)), (dm_ps.trang_thai = 'Active'::text) desc
), vt_map as (
  select distinct on (v.ma_bravo) v.ma_bravo, v.ma_san_pham
    from shared.dm_vat_tu v
   where v.ma_bravo is not null
     and nullif(btrim(v.ma_san_pham), '') is not null
   order by v.ma_bravo, v.id
), base as (
  select h.thang as thang_ke_hoach,
         coalesce(d.ps, h.ten_ps) as ps,
         h.ma_kh as ma_khach_hang,
         h.bo_vat_tu,
         h.san_pham,
         vt.ma_san_pham,
         h.so_luong,
         h.tong_gia_ban,
         d.area as mien,
         coalesce(d.bu, nullif(btrim(h.bu), ''::text)) as bu,
         h.nhom_san_pham,
         h.ten_kh as khach_hang
    from app_sale.hoa_don_bovattu_chia h
    left join ps_map d on d.k = lower(btrim(h.ten_ps))
    left join vt_map vt on vt.ma_bravo = h.ma_vat_tu
)
select thang_ke_hoach,
       max(mien) as mien,
       ps,
       ma_khach_hang,
       max(khach_hang) as khach_hang,
       max(bu) as bu,
       max(nhom_san_pham) as nhom_san_pham,
       bo_vat_tu,
       san_pham,
       ma_san_pham,
       sum(so_luong) as sl_thuc_hien,
       sum(tong_gia_ban) / nullif(sum(so_luong), 0::numeric) as don_gia,
       sum(tong_gia_ban) as doanh_thu_thuc_hien,
       ma_khach_hang as ma_kh_goc
  from base
 group by thang_ke_hoach, ps, ma_khach_hang, bo_vat_tu, san_pham, ma_san_pham;

create or replace view app_sale.v_hop_dong_dong as
with k as (
  select v_khoa_so_sanh_sp.nut, v_khoa_so_sanh_sp.khoa
    from app_sale.v_khoa_so_sanh_sp
), ncc as (
  select distinct on (btrim(v.ma_ncc)) btrim(v.ma_ncc) as ma_ncc, k.khoa
    from shared.dm_vat_tu v
    join k on k.nut = ('S:'::text || btrim(v.ma_san_pham))
   where coalesce(btrim(v.ma_ncc), ''::text) <> all (array[''::text, 'Chưa có'::text])
   order by btrim(v.ma_ncc), k.khoa
), ps as (
  select distinct on (dm_ps.ten_ps) dm_ps.ten_ps, dm_ps.ps
    from shared.dm_ps
   order by dm_ps.ten_ps, (dm_ps.trang_thai = 'Active'::text) desc, dm_ps.ps
)
select i.id as contract_item_id,
       c.ma_hd, c.so_hd, c.ngay_ky, c.thoi_han, c.khay, c.mien,
       c.ma_kh, c.ten_kh, c.ten_ps, ps.ps,
       c.so_bao_gia, c.so_goi_thau, c.is_ngoai_khoa,
       i.ma_chung, i.ma_ncc, i.ten_hang_hoa, i.so_luong, i.don_gia,
       i.so_luong * i.don_gia as thanh_tien,
       coalesce(kc.khoa, ncc.khoa) as khoa_sp,
       case
         when kc.khoa is not null then 'ma_chung'::text
         when ncc.khoa is not null then 'ma_ncc'::text
         else null::text
       end as nguon_map,
       c.ma_kh as ma_kh_goc
  from app_contract.contract_items i
  join app_contract.contract_contracts c using (ma_hd)
  left join k kc on kc.nut = ('C:'::text || btrim(i.ma_chung))
  left join ncc on kc.khoa is null and ncc.ma_ncc = btrim(i.ma_ncc)
  left join ps on ps.ten_ps = c.ten_ps;

create or replace function public.tim_hoa_don(p_q text, p_limit integer default 50)
returns jsonb
language sql
stable
security definer
set search_path to 'public', 'app_sale'
as $$
  with q as (select btrim(coalesce(p_q, '')) as s)
  select coalesce(jsonb_agg(to_jsonb(r) order by r.ngay_tai_lieu desc, r.so_tai_lieu), '[]'::jsonb)
    from (
      select b.so_tai_lieu, b.ngay_tai_lieu,
             max(b.thang)  as thang,
             max(b.ma_kh)  as ma_kh,
             max(b.ten_kh) as ten_kh,
             string_agg(distinct b.ten_ps, ', ')        as ten_ps,
             string_agg(distinct b.nhom_san_pham, ', ') as nhom_san_pham,
             count(*)            as so_dong,
             sum(b.so_luong)     as so_luong,
             sum(b.tong_gia_ban) as doanh_thu,
             coalesce(bool_or(x.dang_loai_tru), false) as dang_loai_tru,
             bool_or(x.id is not null)                 as da_khai_bao
        from app_sale.hoa_don_bovattu b
        cross join q
        left join app_sale.hoa_don_loai_tru x
          on x.so_tai_lieu = b.so_tai_lieu and x.ngay_tai_lieu = b.ngay_tai_lieu
       where length(q.s) >= 2
         and (b.so_tai_lieu ilike q.s || '%'
              or b.so_hd    ilike '%' || q.s || '%'
              or b.ma_kh    ilike q.s
              or b.ten_kh   ilike '%' || q.s || '%')
       group by b.so_tai_lieu, b.ngay_tai_lieu
       order by b.ngay_tai_lieu desc, b.so_tai_lieu
       limit greatest(1, least(coalesce(p_limit, 50), 200))
    ) r;
$$;
revoke all on function public.tim_hoa_don(text, integer) from public, anon, authenticated;
grant execute on function public.tim_hoa_don(text, integer) to service_role;

drop function if exists public.get_kh_tru_so();
drop function if exists public.luu_kh_tru_so(bigint, text, text, text, text, text, text);
drop function if exists public.chuyen_kh_tru_so(bigint, text);
drop function if exists public.xoa_kh_tru_so(bigint);
drop function if exists app_sale.chuyen_ke_hoach_tru_so(bigint, text);
drop table if exists app_sale.kh_tru_so;
drop function if exists app_sale.kh_tru_so_kiem_tra();

COMMIT;
