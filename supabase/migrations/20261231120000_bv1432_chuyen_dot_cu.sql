-- BV1432: đưa 3 dòng thầu cũ về đợt đúng tháng ký của hợp đồng đang gắn.
--   Khớp UOC, Miếng ghép mâm chày (1): HĐ 06025 ký 05/2025, đợt cũ 1 (12/2025) → đợt cũ 2 (05/2025).
--   BXMCS, Hệ thống trộn (7) + Xi măng cột sống (7): HĐ 01 ký 12/2025, đợt cũ 1 (05/2025, admin nhập) → đợt cũ 2 mới.
-- Dòng dot_thau của đợt BXMCS mới do dien_dot_cu_tu_hop_dong tự tạo theo HĐ trong lượt gắn bên dưới.
begin;

with cu as (
  select q.id, q.dot, q.so_luong from shared.quota_thau q
  where q.nam_tai_chinh = 'FY26' and q.ma_khach_hang = 'BV1432' and q.loai = 'cu' and q.dot = 1
    and q.trang_thai = 'chinh_thuc'
    and (q.nhom_san_pham, q.ma_san_pham, q.so_luong) in
      (('Khớp UOC', '2803-52x', 1), ('BXMCS', 'VCEM_110190', 7), ('BXMCS', '01-0350', 7))
),
sua as (
  update shared.quota_thau q set dot = 2, updated_at = now(), updated_by = 'chuyen_dot_cu_bv1432_20261231'
  from cu where q.id = cu.id
  returning q.id
)
insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
select 'chuyen_dot_cu_bv1432_20261231', 'shared.quota_thau', cu.id,
  jsonb_build_object('dot', cu.dot, 'so_luong', cu.so_luong), jsonb_build_object('dot', 2, 'so_luong', cu.so_luong)
from cu join sua on sua.id = cu.id;

do $$
begin
  if (select count(*) from app_sale.quota_chuan_hoa_log where buoc = 'chuyen_dot_cu_bv1432_20261231') <> 3 then
    raise exception 'Cần chuyển đúng 3 dòng quota';
  end if;
end $$;

do $$
declare v jsonb;
begin
  v := app_sale.chay_gan_quota_hop_dong('bv1432_chuyen_dot_cu')::jsonb;
  if v ? 'dang_chay' then raise exception 'Đang có lượt gắn quota khác chạy, thử lại sau'; end if;
end $$;

commit;
