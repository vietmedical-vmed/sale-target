-- Rollback 20261225120000_lap_ke_hoach_nam_moi: bỏ các hàm mới, trả get_quota_thau về bản đang chạy
-- ngày 25/12/2026. KHÔNG xoá năm mới, dòng kế hoạch và quota đã tạo.
-- Muốn xoá FY27 khi chưa ai nhập, chạy riêng theo thứ tự:
--   delete from shared.quota_thau  where nam_tai_chinh = 'FY27';
--   delete from shared.dot_thau    where nam_tai_chinh = 'FY27';
--   delete from shared.sale_target where nam_tai_chinh = 'FY27';
--   delete from shared.nam_tai_chinh where fy = 'FY27' and trang_thai = 'dang_lap';
-- Lỡ chuyển năm và muốn quay lại FY26, chạy riêng trong một transaction theo thứ tự:
--   update shared.nam_tai_chinh set trang_thai = 'dang_lap'  where fy = 'FY27';
--   update shared.nam_tai_chinh set trang_thai = 'dang_chay' where fy = 'FY26';
--   update shared.app_config set value = '"2027-03"' where key = 'current_month';
-- Sau đó người dùng bấm Reload.
begin;

drop function if exists public.khoa_sl_dau_nam(text, text, boolean);
drop function if exists public.lap_ke_hoach_nam_moi(text, text, boolean, boolean, text);
drop function if exists public.chuyen_thau_cu_sang_nam(text, text, boolean, text, text);
drop function if exists public.chuyen_sang_nam_moi(text, boolean, text);
drop function if exists app_sale.thau_con_lai_sang_nam(text, text, text);
drop function if exists app_sale.dia_ban_tai_thang(text);
alter table shared.nam_tai_chinh drop column if exists bu_da_khoa;

CREATE OR REPLACE FUNCTION public.get_quota_thau(p_fy text, p_bu text, p_mien text, p_ps text, p_groups text[])
 RETURNS TABLE(kind text, fy text, ps text, cust_id text, grp text, mset text, prod text, price numeric, loai text, dot integer, thang text, thoi_gian numeric, qty numeric, co_hd boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
  SELECT * FROM (
    SELECT 'dot'::text AS kind, d.nam_tai_chinh, d.ps, d.ma_khach_hang, d.nhom_san_pham,
           NULL::text, NULL::text, NULL::numeric, d.loai, d.dot, d.thang_thau, d.thoi_gian, NULL::numeric,
           EXISTS (SELECT 1 FROM app_sale.v_dot_lien_ket_hop_dong lk
                   WHERE lk.nam_tai_chinh = d.nam_tai_chinh AND lk.ps = d.ps
                     AND lk.ma_khach_hang = d.ma_khach_hang AND lk.nhom_san_pham = d.nhom_san_pham
                     AND lk.loai = d.loai AND lk.dot = d.dot)
    FROM   shared.dot_thau d
    WHERE  (p_fy     IS NULL OR d.nam_tai_chinh = p_fy)
      AND  (p_bu     IS NULL OR d.bu            =     p_bu)
      AND  (shared.mien_in(d.mien, p_mien))
      AND  (p_ps     IS NULL OR d.ps            =     p_ps)
      AND  (p_groups IS NULL OR d.nhom_san_pham = ANY(p_groups))
      AND  (p_bu IS NOT NULL OR d.bu IS NULL OR d.bu <> 'test')
      AND  d.trang_thai = 'chinh_thuc'
    UNION ALL
    SELECT 'quota'::text, q.nam_tai_chinh, q.ps, q.ma_khach_hang, q.nhom_san_pham,
           q.bo_vat_tu, q.san_pham, q.don_gia, q.loai, q.dot, NULL::text, NULL::numeric, q.so_luong,
           NULL::boolean
    FROM   shared.quota_thau q
    WHERE  (p_fy     IS NULL OR q.nam_tai_chinh = p_fy)
      AND  (p_bu     IS NULL OR q.bu            =     p_bu)
      AND  (shared.mien_in(q.mien, p_mien))
      AND  (p_ps     IS NULL OR q.ps            =     p_ps)
      AND  (p_groups IS NULL OR q.nhom_san_pham = ANY(p_groups))
      AND  (p_bu IS NOT NULL OR q.bu IS NULL OR q.bu <> 'test')
      AND  q.trang_thai = 'chinh_thuc'
  ) t
  ORDER BY 1, 2, 3, 4, 5, 6, 7, 8, 9, 10;
$function$;

commit;

notify pgrst, 'reload schema';
