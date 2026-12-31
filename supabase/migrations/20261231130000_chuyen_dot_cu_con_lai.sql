-- Đưa các dòng thầu cũ còn lại về đợt đúng tháng ký của hợp đồng đang gắn (6 KH; BV1432 đã sửa ở 20261231120000).
--   BV0074 NSK Arthrex: đợt cũ 4 vốn 11/2025, 8 tháng (HĐ 113) bị ghi đè thành 12/2025 ngày 23/12 → trả lại;
--     Vít neo Suturetak nhỏ (HĐ HD2500204307, 12/2025) chuyển về đợt cũ 2.
--   BV0104 Khớp UOC: Chuôi thẳng nối dài PSA về đợt cũ 2 (01/2026).
--   BV0031, BV0105, BV0328, BV0625 (BXMCS, Cột sống Ulrich): chưa có đợt đúng tháng → đợt mới theo HĐ.
--     Phải tạo đợt kèm tháng TRƯỚC khi gắn: đợt không có tháng bị xếp cuối nên gắn chéo hợp đồng (BV0105).
--     Các đợt admin nhập tay giữ nguyên.
begin;

with x(id, kh, sp, sl, tu, den) as (
  values
    (8022, 'BV0031', 'AR-7206', 24, 1, 4),
    (8702, 'BV0074', 'AR-1322BCNF', 46, 4, 2),
    (7811, 'BV0104', '2703 thang', 20, 1, 2),
    (8669, 'BV0105', 'AR-9811', 2, 2, 3),
    (5767, 'BV0328', 'LF1937', 10, 1, 2),
    (2024, 'BV0625', 'BI.VER1', 10, 1, 2),
    (2050, 'BV0625', 'CS 8012-480', 15, 1, 2),
    (4749, 'BV0625', 'CS 3808-300', 7, 1, 2)
),
sua as (
  update shared.quota_thau q set dot = x.den, updated_at = now(), updated_by = 'chuyen_dot_cu_con_lai_20261231'
  from x
  where q.id = x.id and q.nam_tai_chinh = 'FY26' and q.loai = 'cu' and q.ma_khach_hang = x.kh
    and q.ma_san_pham = x.sp and q.so_luong = x.sl and q.dot = x.tu
  returning q.id
)
insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
select 'chuyen_dot_cu_con_lai_20261231', 'shared.quota_thau', x.id,
  jsonb_build_object('dot', x.tu, 'so_luong', x.sl), jsonb_build_object('dot', x.den, 'so_luong', x.sl)
from x join sua on sua.id = x.id;

-- Đợt mới: tháng = tháng ký, hiệu lực = tháng ký → tháng hết hạn, tính cả hai đầu.
insert into shared.dot_thau
  (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, loai, dot, thang_thau, thoi_gian,
   bu, mien, trang_thai, nguon, updated_at, updated_by)
select distinct q.nam_tai_chinh, q.ps, q.ma_khach_hang, q.nhom_san_pham, 'cu', q.dot, to_char(c.ngay_ky, 'YYYY-MM'),
  ((extract(year from c.thoi_han) * 12 + extract(month from c.thoi_han))
   - (extract(year from c.ngay_ky) * 12 + extract(month from c.ngay_ky)) + 1)::numeric,
  q.bu, q.mien, 'chinh_thuc', 'hop_dong:' || c.ma_hd, now(), 'tu_dong_hop_dong'
from (values
    (8022, 'HD2600039074_2602261556'),
    (8669, 'HD-HMSG-VC-1124-0888'),
    (5767, 'HD2600028364_2602050035'),
    (2024, '00326/HĐ/BVTBNA-VINAMED'),
    (2050, '00326/HĐ/BVTBNA-VINAMED')
  ) as x(id, so_hd)
join shared.quota_thau q on q.id = x.id
join app_contract.contract_contracts c on c.so_hd = x.so_hd and c.ma_kh = q.ma_khach_hang;

with cu as (
  select d.id, to_jsonb(d) as truoc from shared.dot_thau d
  where d.nam_tai_chinh = 'FY26' and d.ma_khach_hang = 'BV0074' and d.nhom_san_pham = 'NSK Arthrex'
    and d.loai = 'cu' and d.dot = 4 and d.updated_by = 'hop_dong_phu_du' and d.thang_thau = '2025-12'
),
sua as (
  update shared.dot_thau d set thang_thau = '2025-11', thoi_gian = 8, nguon = null, updated_by = 'admin', updated_at = now()
  from cu where d.id = cu.id
  returning d.id, to_jsonb(d) as sau
)
insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
select 'chuyen_dot_cu_con_lai_20261231', 'shared.dot_thau', cu.id, cu.truoc, sua.sau
from cu join sua on sua.id = cu.id;

do $$
begin
  if (select count(*) from app_sale.quota_chuan_hoa_log where buoc = 'chuyen_dot_cu_con_lai_20261231') <> 9 then
    raise exception 'Cần đổi đúng 8 dòng quota và 1 đợt';
  end if;
  if (select count(*) from shared.dot_thau where updated_at = now() and updated_by = 'tu_dong_hop_dong') <> 5 then
    raise exception 'Cần tạo đúng 5 đợt mới';
  end if;
end $$;

do $$
declare v jsonb;
begin
  v := app_sale.chay_gan_quota_hop_dong('chuyen_dot_cu_con_lai')::jsonb;
  if v ? 'dang_chay' then raise exception 'Đang có lượt gắn quota khác chạy, thử lại sau'; end if;
end $$;

commit;
