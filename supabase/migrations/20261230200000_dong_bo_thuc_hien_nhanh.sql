-- "Đồng bộ thực hiện" chạy nhanh hơn, kết quả giữ nguyên.
--
-- Trước: 65-70 giây mỗi lượt, gần hết ở bước thêm dòng ngoài kế hoạch (khoảng 6.200 dòng):
--   1. ghép mã sản phẩm chính bằng join: quét lại toàn bộ hoá đơn cho từng dòng;
--   2. tra shared.dm_vat_tu theo tên sản phẩm: quét cả bảng cho từng dòng.
-- Sau: lấy mã chính ngay trong bước gộp hoá đơn, và thêm index cho câu tra danh mục.
--
-- Chỉ thay hàm và thêm index, không đổi dữ liệu. Chạy lại nhiều lần được. Không cần deploy.
-- Rollback: supabase/rollbacks/20261230200000_dong_bo_thuc_hien_nhanh_ROLLBACK.sql
begin;

create index if not exists idx_dm_vat_tu_san_pham_thuong
  on shared.dm_vat_tu (lower(btrim(san_pham)), ma_san_pham);

CREATE OR REPLACE FUNCTION public.map_hoadon_to_sale_target()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared', 'app_sale'
 SET statement_timeout TO '5min'
AS $function$
declare
  v_months    text[];
  v_zeroed    int := 0;
  v_set       int := 0;
  v_matched   int := 0;
  v_total     int := 0;
  v_theo_ma   int := 0;
  v_deleted   int := 0;
  v_inserted  int := 0;
begin
  -- Hoá đơn sau chia PS, tách theo mã SP; đọc view một lần.
  create temp table _hd on commit drop as
  select h.*,
         regexp_replace(lower(btrim(h.ps)), '\s+', ' ', 'g')            as ps_n,
         regexp_replace(lower(btrim(h.ma_khach_hang)), '\s+', ' ', 'g') as kh_n,
         regexp_replace(lower(btrim(h.bo_vat_tu)), '\s+', ' ', 'g')     as bo_n,
         regexp_replace(lower(btrim(h.san_pham)), '\s+', ' ', 'g')      as sp_n,
         nullif(lower(btrim(h.ma_san_pham)), '')                        as ma_n
    from hoa_don_actual_theo_ma h;

  select array_agg(distinct thang_ke_hoach) into v_months from _hd;
  if v_months is null then
    return jsonb_build_object('months', 0, 'zeroed', 0, 'set_rows', 0,
                              'matched_keys', 0, 'total_keys', 0, 'unmatched_keys', 0,
                              'matched_by_code', 0, 'oop_deleted', 0, 'oop_inserted', 0);
  end if;

  update sale_target
     set sl_thuc_hien = 0, doanh_thu_thuc_hien = 0, updated_at = now()
   where thang_ke_hoach = any(v_months)
     and coalesce(ngoai_ke_hoach, false) = false
     and (sl_thuc_hien is distinct from 0
          or doanh_thu_thuc_hien is distinct from 0);
  get diagnostics v_zeroed = row_count;

  -- Mỗi (khoá, mã) tìm 1 dòng kế hoạch: cùng mã trước, không có thì dòng giá gần nhất.
  create temp table _agg on commit drop as
  with a as (
    select thang_ke_hoach, ps_n, kh_n, bo_n, sp_n, ma_n,
           sum(sl_thuc_hien)        as sl,
           sum(doanh_thu_thuc_hien) as dt,
           -- Mã null (dòng bộ, không có mã vật tư): không so giá, giữ cách cũ là dòng id nhỏ nhất.
           case when ma_n is not null
                then sum(doanh_thu_thuc_hien) / nullif(sum(sl_thuc_hien), 0) end as gia_hd
      from _hd
     group by 1, 2, 3, 4, 5, 6
  )
  select a.*, coalesce(t_ma.id, t_gia.id) as target_id, (t_ma.id is not null) as theo_ma
    from a
    left join lateral (
      select s.id from sale_target s
       where a.ma_n is not null
         and s.thang_ke_hoach                = a.thang_ke_hoach
         and coalesce(s.ngoai_ke_hoach, false) = false
         and regexp_replace(lower(btrim(s.ps)), '\s+', ' ', 'g')            = a.ps_n
         and regexp_replace(lower(btrim(s.ma_khach_hang)), '\s+', ' ', 'g') = a.kh_n
         and regexp_replace(lower(btrim(s.bo_vat_tu)), '\s+', ' ', 'g')     = a.bo_n
         and regexp_replace(lower(btrim(s.san_pham)), '\s+', ' ', 'g')      = a.sp_n
         and lower(btrim(s.ma_san_pham)) = a.ma_n
       order by s.id
       limit 1
    ) t_ma on true
    left join lateral (
      select s.id from sale_target s
       where t_ma.id is null
         and s.thang_ke_hoach                = a.thang_ke_hoach
         and coalesce(s.ngoai_ke_hoach, false) = false
         and regexp_replace(lower(btrim(s.ps)), '\s+', ' ', 'g')            = a.ps_n
         and regexp_replace(lower(btrim(s.ma_khach_hang)), '\s+', ' ', 'g') = a.kh_n
         and regexp_replace(lower(btrim(s.bo_vat_tu)), '\s+', ' ', 'g')     = a.bo_n
         and regexp_replace(lower(btrim(s.san_pham)), '\s+', ' ', 'g')      = a.sp_n
       order by abs(s.don_gia - a.gia_hd) nulls last, s.id
       limit 1
    ) t_gia on true;

  update sale_target s
     set sl_thuc_hien = x.sl,
         doanh_thu_thuc_hien = x.dt,
         updated_at = now()
    from (select target_id, sum(sl) as sl, sum(dt) as dt
            from _agg
           where target_id is not null
           group by target_id) x
   where x.target_id = s.id;
  get diagnostics v_set = row_count;

  delete from sale_target
   where thang_ke_hoach = any(v_months)
     and ngoai_ke_hoach = true;
  get diagnostics v_deleted = row_count;

  -- OOP: khoá không có dòng kế hoạch nào, một dòng mỗi khoá như cũ.
  with agg_oop as (
    select distinct a.thang_ke_hoach, a.ps_n, a.kh_n, a.bo_n, a.sp_n
      from _agg a
     where a.target_id is null
  ),
  ha as (
    select thang_ke_hoach, ps, ma_khach_hang, bo_vat_tu, san_pham,
           max(ps_n) as ps_n, max(kh_n) as kh_n, max(bo_n) as bo_n, max(sp_n) as sp_n,
           max(mien)          as mien,
           max(khach_hang)    as khach_hang,
           max(bu)            as bu,
           max(nhom_san_pham) as nhom_san_pham,
           sum(sl_thuc_hien)  as sl,
           sum(doanh_thu_thuc_hien) as dt,
           sum(doanh_thu_thuc_hien)::numeric / nullif(sum(sl_thuc_hien),0)::numeric as don_gia,
           -- Mã chính của khoá = mã có SL lớn nhất. Lấy ngay lúc gộp: ghép bằng join thì
           -- planner đoán 1 dòng và quét lại toàn bộ hoá đơn cho từng khoá.
           (array_agg(ma_san_pham order by sl_thuc_hien desc nulls last, ma_san_pham)
              filter (where ma_n is not null))[1] as ma_chinh
      from _hd
     group by 1,2,3,4,5
  )
  insert into sale_target
    (nam_tai_chinh,
     thang_ke_hoach, mien, ps, ma_khach_hang, khach_hang, bu, nhom_san_pham,
     bo_vat_tu, san_pham, ma_bo_vat_tu, ma_san_pham,
     sl_thuc_hien, doanh_thu_thuc_hien, don_gia,
     ngoai_ke_hoach, updated_at)
  select public.fy_from_thang(ha.thang_ke_hoach),
         ha.thang_ke_hoach, ha.mien, ha.ps, ha.ma_khach_hang, ha.khach_hang,
         coalesce(dps.bu_code, ha.bu) as bu,
         ha.nhom_san_pham, ha.bo_vat_tu, ha.san_pham,
         dbvt.ma_bo_vat_tu,
         coalesce(ha.ma_chinh, dvt.ma_san_pham, dbvt_sp.ma_bo_vat_tu) as ma_san_pham,
         ha.sl, ha.dt, ha.don_gia, true, now()
    from ha
    join agg_oop o
      on o.thang_ke_hoach = ha.thang_ke_hoach
     and o.ps_n = ha.ps_n
     and o.kh_n = ha.kh_n
     and o.bo_n = ha.bo_n
     and o.sp_n = ha.sp_n
    left join lateral (
      select bu_code from shared.dm_ps
       where lower(btrim(ps)) = lower(btrim(ha.ps))
       order by (trang_thai = 'Active') desc
       limit 1
    ) dps on true
    left join lateral (
      select ma_bo_vat_tu from shared.dm_bo_vat_tu
       where lower(btrim(bo_vat_tu)) = lower(btrim(ha.bo_vat_tu))
       limit 1
    ) dbvt on true
    left join lateral (
      select ma_san_pham from shared.dm_vat_tu
       where lower(btrim(san_pham)) = lower(btrim(ha.san_pham))
       order by ma_san_pham
       limit 1
    ) dvt on true
    left join lateral (
      select ma_bo_vat_tu from shared.dm_bo_vat_tu
       where lower(btrim(bo_vat_tu)) = lower(btrim(ha.san_pham))
       limit 1
    ) dbvt_sp on true;
  get diagnostics v_inserted = row_count;

  select count(*), count(*) filter (where target_id is not null), count(*) filter (where theo_ma)
    into v_total, v_matched, v_theo_ma
    from _agg;

  return jsonb_build_object(
    'months',          array_length(v_months, 1),
    'zeroed',          v_zeroed,
    'set_rows',        v_set,
    'matched_keys',    v_matched,
    'total_keys',      v_total,
    'unmatched_keys',  v_total - v_matched,
    'matched_by_code', v_theo_ma,
    'oop_deleted',     v_deleted,
    'oop_inserted',    v_inserted
  );
end;
$function$;

commit;
