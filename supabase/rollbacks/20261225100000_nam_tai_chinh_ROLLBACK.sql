-- Rollback 20261225100000_nam_tai_chinh. API không thấy bảng thì coi FY26 là năm đang chạy,
-- nên CHỈ chạy khi app còn ở FY26 (chưa chuyển sang FY27).
drop table if exists shared.nam_tai_chinh;
notify pgrst, 'reload schema';
