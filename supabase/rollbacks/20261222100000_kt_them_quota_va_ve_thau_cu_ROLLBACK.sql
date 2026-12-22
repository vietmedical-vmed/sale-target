-- Rollback 20261222100000: bỏ 4 hàm mới. Quota / đợt đã ghi qua 2 thao tác vẫn giữ; muốn hoàn dữ liệu
-- thì đọc app_sale.quota_chuan_hoa_log (buoc 'app_them_quota_theo_hd', 'app_chuyen_chinh_ve_1_4').
drop function if exists app_sale.them_quota_theo_hop_dong(integer, text, text, text, text, text, numeric, numeric, text, integer, text, numeric, boolean, text[], text, text);
drop function if exists app_sale.chuyen_quota_ve_thau_cu(bigint, integer, text, numeric, integer, text, numeric, boolean, text[], text);
drop function if exists app_sale.ung_vien_quota_theo_khoa(text, text, text);
drop function if exists app_sale.dot_dich_theo_hop_dong(text, text, text, text, text, text, text, integer, text, date, date, text, numeric, boolean, text, text);
