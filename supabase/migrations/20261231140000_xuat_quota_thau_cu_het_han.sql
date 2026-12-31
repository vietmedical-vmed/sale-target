-- File "Xuất quota thầu toàn bộ": thầu cũ cũng xét hạn (user chốt 31/12/2026).
-- Trước đây view bỏ tháng thầu / hiệu lực của thầu cũ và ghi mọi dòng là "On hand".
-- Nay thầu cũ hiện tháng thầu, hiệu lực, hết hạn = tháng thầu + hiệu lực − 1 (không cộng 3 tháng,
-- kể cả đợt chưa khớp hợp đồng), quá hạn thì trạng thái "Hết hiệu lực". Thiếu tháng / hiệu lực
-- vẫn là "On hand". Cùng quy tắc với quotaHetHanChuaBan ở src/lib/quota.js.
-- Chỉ thay view, không đổi dữ liệu; tên, thứ tự cột và quyền giữ nguyên.
-- Rollback: supabase/rollbacks/20261231140000_xuat_quota_thau_cu_het_han_ROLLBACK.sql

begin;

create or replace view app_sale.v_quota_thau_xuat as
 WITH cur AS (
         SELECT app_config.value #>> '{}'::text[] AS thang
           FROM shared.app_config
          WHERE app_config.key = 'current_month'::text
        ), ke_hoach AS (
         SELECT sale_target.nam_tai_chinh,
            sale_target.ps,
            sale_target.ma_khach_hang,
            sale_target.nhom_san_pham,
            sale_target.bo_vat_tu,
            sale_target.san_pham,
            sale_target.don_gia,
            sale_target.ma_san_pham
           FROM shared.sale_target
          WHERE sale_target.nam_tai_chinh IS NOT NULL AND NOT COALESCE(sale_target.ngoai_ke_hoach, false)
        ), kh_gia AS (
         SELECT DISTINCT ke_hoach.nam_tai_chinh,
            ke_hoach.ps,
            COALESCE(ke_hoach.ma_khach_hang, ''::text) AS ma_khach_hang,
            COALESCE(ke_hoach.nhom_san_pham, ''::text) AS nhom_san_pham,
            COALESCE(ke_hoach.bo_vat_tu, ''::text) AS bo_vat_tu,
            COALESCE(ke_hoach.san_pham, ''::text) AS san_pham,
            COALESCE(ke_hoach.don_gia, 0::numeric) AS don_gia
           FROM ke_hoach
        ), kh_sp AS (
         SELECT DISTINCT kh_gia.nam_tai_chinh,
            kh_gia.ps,
            kh_gia.ma_khach_hang,
            kh_gia.nhom_san_pham,
            kh_gia.bo_vat_tu,
            kh_gia.san_pham
           FROM kh_gia
        ), kh_ten AS (
         SELECT DISTINCT ke_hoach.nam_tai_chinh,
            ke_hoach.ps,
            COALESCE(ke_hoach.ma_khach_hang, ''::text) AS ma_khach_hang,
            shared.ten_sp_chuan(ke_hoach.san_pham) AS ten
           FROM ke_hoach
        ), kh_ma AS (
         SELECT DISTINCT ke_hoach.nam_tai_chinh,
            ke_hoach.ps,
            COALESCE(ke_hoach.ma_khach_hang, ''::text) AS ma_khach_hang,
            shared.ma_sp_hop_le(ke_hoach.ma_san_pham) AS ma
           FROM ke_hoach
          WHERE shared.ma_sp_hop_le(ke_hoach.ma_san_pham) IS NOT NULL
        ), kh_kh_ten AS (
         SELECT DISTINCT ke_hoach.nam_tai_chinh,
            COALESCE(ke_hoach.ma_khach_hang, ''::text) AS ma_khach_hang,
            shared.ten_sp_chuan(ke_hoach.san_pham) AS ten
           FROM ke_hoach
        ), kh_kh_ma AS (
         SELECT DISTINCT ke_hoach.nam_tai_chinh,
            COALESCE(ke_hoach.ma_khach_hang, ''::text) AS ma_khach_hang,
            shared.ma_sp_hop_le(ke_hoach.ma_san_pham) AS ma
           FROM ke_hoach
          WHERE shared.ma_sp_hop_le(ke_hoach.ma_san_pham) IS NOT NULL
        ), moi AS (
         SELECT q.nam_tai_chinh,
            q.bu,
            q.mien,
            q.ps,
            q.ma_khach_hang,
            q.khach_hang,
            q.nhom_san_pham,
            q.bo_vat_tu,
            q.san_pham,
            q.don_gia,
            q.loai,
            q.dot,
            d.thang_thau,
            q.so_luong,
            'quota_thau'::text AS nguon,
                CASE
                    WHEN q.trang_thai = 'cho_duyet'::text THEN 'Chờ duyệt (chưa hiện trên app)'::text
                    WHEN g.san_pham IS NOT NULL THEN NULL::text
                    WHEN p.san_pham IS NOT NULL THEN 'Mức giá không còn trên kế hoạch'::text
                    WHEN t.ten IS NOT NULL THEN 'Khớp tên - khác nhóm / BVT / cách viết'::text
                    WHEN m.ma IS NOT NULL THEN 'Khác tên - khớp mã'::text
                    WHEN kt.ten IS NOT NULL OR km.ma IS NOT NULL THEN 'SP còn ở KH nhưng PS khác'::text
                    ELSE 'Khác tên - khác mã (SP không còn trên kế hoạch)'::text
                END AS canh_bao,
            d.thoi_gian AS hieu_luc,
            lk.loai IS NOT NULL AS co_hd
           FROM shared.quota_thau q
             LEFT JOIN shared.dot_thau d ON d.nam_tai_chinh = q.nam_tai_chinh AND d.ps = q.ps AND d.ma_khach_hang = q.ma_khach_hang AND d.nhom_san_pham = q.nhom_san_pham AND d.loai = q.loai AND d.dot = q.dot
             LEFT JOIN app_sale.v_dot_lien_ket_hop_dong lk ON lk.nam_tai_chinh = q.nam_tai_chinh AND lk.ps = q.ps AND lk.ma_khach_hang = q.ma_khach_hang AND lk.nhom_san_pham = q.nhom_san_pham AND lk.loai = q.loai AND lk.dot = q.dot
             LEFT JOIN kh_gia g ON g.nam_tai_chinh = q.nam_tai_chinh AND g.ps = q.ps AND g.ma_khach_hang = q.ma_khach_hang AND g.nhom_san_pham = q.nhom_san_pham AND g.bo_vat_tu = q.bo_vat_tu AND g.san_pham = q.san_pham AND g.don_gia = q.don_gia
             LEFT JOIN kh_sp p ON p.nam_tai_chinh = q.nam_tai_chinh AND p.ps = q.ps AND p.ma_khach_hang = q.ma_khach_hang AND p.nhom_san_pham = q.nhom_san_pham AND p.bo_vat_tu = q.bo_vat_tu AND p.san_pham = q.san_pham
             LEFT JOIN kh_ten t ON t.nam_tai_chinh = q.nam_tai_chinh AND t.ps = q.ps AND t.ma_khach_hang = q.ma_khach_hang AND t.ten = shared.ten_sp_chuan(q.san_pham)
             LEFT JOIN kh_ma m ON m.nam_tai_chinh = q.nam_tai_chinh AND m.ps = q.ps AND m.ma_khach_hang = q.ma_khach_hang AND m.ma = q.ma_san_pham
             LEFT JOIN kh_kh_ten kt ON kt.nam_tai_chinh = q.nam_tai_chinh AND kt.ma_khach_hang = q.ma_khach_hang AND kt.ten = shared.ten_sp_chuan(q.san_pham)
             LEFT JOIN kh_kh_ma km ON km.nam_tai_chinh = q.nam_tai_chinh AND km.ma_khach_hang = q.ma_khach_hang AND km.ma = q.ma_san_pham
          WHERE q.so_luong <> 0::numeric
        )
 SELECT row_number() OVER (ORDER BY u.nam_tai_chinh, u.bu, u.ps, u.ma_khach_hang, u.nhom_san_pham, u.bo_vat_tu, u.san_pham, u.don_gia, u.loai, u.dot, u.thang_thau, u.nguon) AS stt,
    u.nam_tai_chinh,
    u.bu,
    u.mien,
    u.ps,
    u.ma_khach_hang,
    u.khach_hang,
    u.nhom_san_pham,
    u.bo_vat_tu,
    u.san_pham,
    u.don_gia,
    u.loai,
    u.dot,
    u.thang_thau,
    u.so_luong,
    u.nguon,
        CASE
            WHEN u.bu = 'test'::text THEN 'Dữ liệu demo (BU test)'::text
            ELSE u.canh_bao
        END AS canh_bao,
    u.so_luong * u.don_gia AS thanh_tien,
        CASE
            WHEN u.loai = 'cu'::text THEN
            CASE
                WHEN shared.het_han_dot(u.thang_thau, u.hieu_luc, true) < cur.thang THEN 'Hết hiệu lực'::text
                ELSE 'On hand'::text
            END
            WHEN u.thang_thau IS NULL OR u.hieu_luc IS NULL OR u.hieu_luc <= 0::numeric OR u.thang_thau > cur.thang THEN 'Upcoming'::text
            WHEN shared.het_han_dot(u.thang_thau, u.hieu_luc, u.co_hd) < cur.thang THEN 'Hết hiệu lực'::text
            ELSE 'On hand'::text
        END AS trang_thai,
    u.hieu_luc,
    shared.het_han_dot(u.thang_thau, u.hieu_luc, u.co_hd OR u.loai = 'cu'::text) AS het_han
   FROM moi u
     LEFT JOIN cur ON true;

commit;
