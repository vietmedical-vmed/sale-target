-- ROLLBACK 20261130100000_phieu_sv_tu_app_order_sv.sql
-- Định nghĩa lấy từ DB live ngay trước khi deploy (30/11/2026).
-- Trả lại: phiếu SV nạp bằng script, phiếu chia TRƯỚC số tiền ngành hàng.
-- Sau khi chạy: select public.cap_nhat_thuc_hien();

CREATE OR REPLACE FUNCTION public.cap_nhat_thuc_hien()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared', 'app_sale'
 SET statement_timeout TO '5min'
AS $function$
declare
  v_map    jsonb;
  v_thang  text[];
begin
  v_map := public.map_hoadon_to_sale_target();
  perform public.refresh_bao_cao_sale();

  select array_agg(distinct thang_ke_hoach order by thang_ke_hoach)
    into v_thang from hoa_don_actual;

  return v_map
       || jsonb_build_object('refreshed_bao_cao', true,
                             'thang_trong_hoa_don', to_jsonb(coalesce(v_thang, '{}'::text[])));
end;
$function$;

create or replace view app_sale.v_chia_ps as
 WITH hd AS (
         SELECT h.ma_kh,
            h.nhom_san_pham,
            h.ngay_tai_lieu,
            h.so_tai_lieu,
            COALESCE(NULLIF(btrim(h.ma_vat_tu), ''::text), h.bo_vat_tu) AS khoa,
            sum(h.so_luong) AS sl,
            pv.tu_ngay
           FROM (app_sale.hoa_don_bovattu_hieu_luc h
             JOIN app_sale.chia_ps_pham_vi pv ON (((pv.ma_kh = h.ma_kh) AND (pv.nhom_san_pham = h.nhom_san_pham))))
          GROUP BY h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu, COALESCE(NULLIF(btrim(h.ma_vat_tu), ''::text), h.bo_vat_tu), pv.tu_ngay
         HAVING (sum(h.so_luong) > (0)::numeric)
        ), sv AS (
         SELECT p.ma_kh,
            p.nhom_san_pham,
            p.so_phieu,
            p.ngay,
            p.ten_ps,
            p.so_tai_lieu_ghi,
                CASE
                    WHEN (pv.don_vi = 'bo'::text) THEN p.bo_vat_tu
                    ELSE p.ma_vat_tu
                END AS khoa,
                CASE
                    WHEN (pv.don_vi = 'bo'::text) THEN (1)::numeric
                    ELSE sum(p.so_luong)
                END AS sl
           FROM (app_sale.phieu_su_dung p
             JOIN app_sale.chia_ps_pham_vi pv ON (((pv.ma_kh = p.ma_kh) AND (pv.nhom_san_pham = p.nhom_san_pham))))
          WHERE ((pv.don_vi = 'vat_tu'::text) OR (p.bo_vat_tu IS NOT NULL))
          GROUP BY p.ma_kh, p.nhom_san_pham, p.so_phieu, p.ngay, p.ten_ps, p.so_tai_lieu_ghi,
                CASE
                    WHEN (pv.don_vi = 'bo'::text) THEN p.bo_vat_tu
                    ELSE p.ma_vat_tu
                END, pv.don_vi
         HAVING ((pv.don_vi = 'bo'::text) OR (sum(p.so_luong) > (0)::numeric))
        ), gan AS (
         SELECT s.ma_kh,
            s.nhom_san_pham,
            s.so_phieu,
            s.ngay,
            s.ten_ps,
            s.so_tai_lieu_ghi,
            s.khoa,
            s.sl,
            h.ngay_tai_lieu,
            h.so_tai_lieu,
            h.sl AS h_sl
           FROM (sv s
             JOIN LATERAL ( SELECT h_1.ma_kh,
                    h_1.nhom_san_pham,
                    h_1.ngay_tai_lieu,
                    h_1.so_tai_lieu,
                    h_1.khoa,
                    h_1.sl,
                    h_1.tu_ngay
                   FROM hd h_1
                  WHERE ((h_1.ma_kh = s.ma_kh) AND (h_1.nhom_san_pham = s.nhom_san_pham) AND (h_1.khoa = s.khoa) AND (h_1.so_tai_lieu = s.so_tai_lieu_ghi) AND ((h_1.ngay_tai_lieu >= (s.ngay - 366)) AND (h_1.ngay_tai_lieu <= (s.ngay + 31))))
                  ORDER BY (abs((h_1.ngay_tai_lieu - s.ngay)))
                 LIMIT 1) h ON (true))
        ), gan_cum AS (
         SELECT g.ma_kh,
            g.nhom_san_pham,
            g.so_phieu,
            g.ngay,
            g.ten_ps,
            g.so_tai_lieu_ghi,
            g.khoa,
            g.sl,
            g.ngay_tai_lieu,
            g.so_tai_lieu,
            g.h_sl,
            (sum(g.sl) OVER (PARTITION BY g.ma_kh, g.nhom_san_pham, g.ngay_tai_lieu, g.so_tai_lieu, g.khoa ORDER BY g.ngay, g.so_phieu) - g.sl) AS c0
           FROM gan g
        ), b1 AS (
         SELECT gan_cum.ma_kh,
            gan_cum.nhom_san_pham,
            gan_cum.ngay_tai_lieu,
            gan_cum.so_tai_lieu,
            gan_cum.khoa,
            gan_cum.ten_ps,
            gan_cum.so_phieu,
            gan_cum.ngay,
            (LEAST((gan_cum.c0 + gan_cum.sl), gan_cum.h_sl) - gan_cum.c0) AS sl
           FROM gan_cum
          WHERE (gan_cum.c0 < gan_cum.h_sl)
        ), sv_con AS (
         SELECT s.ma_kh,
            s.nhom_san_pham,
            s.khoa,
            s.so_phieu,
            s.ngay,
            s.ten_ps,
            (s.sl - COALESCE(sum(b.sl), (0)::numeric)) AS sl
           FROM (sv s
             LEFT JOIN b1 b ON (((b.ma_kh = s.ma_kh) AND (b.nhom_san_pham = s.nhom_san_pham) AND (b.khoa = s.khoa) AND (b.so_phieu = s.so_phieu))))
          GROUP BY s.ma_kh, s.nhom_san_pham, s.khoa, s.so_phieu, s.ngay, s.ten_ps, s.sl
         HAVING ((s.sl - COALESCE(sum(b.sl), (0)::numeric)) > (0)::numeric)
        ), hd_con AS (
         SELECT h.ma_kh,
            h.nhom_san_pham,
            h.khoa,
            h.ngay_tai_lieu,
            h.so_tai_lieu,
            (h.sl - COALESCE(sum(b.sl), (0)::numeric)) AS sl
           FROM (hd h
             LEFT JOIN b1 b ON (((b.ma_kh = h.ma_kh) AND (b.nhom_san_pham = h.nhom_san_pham) AND (b.khoa = h.khoa) AND (b.ngay_tai_lieu = h.ngay_tai_lieu) AND (b.so_tai_lieu = h.so_tai_lieu))))
          WHERE (h.ngay_tai_lieu >= h.tu_ngay)
          GROUP BY h.ma_kh, h.nhom_san_pham, h.khoa, h.ngay_tai_lieu, h.so_tai_lieu, h.sl
         HAVING ((h.sl - COALESCE(sum(b.sl), (0)::numeric)) > (0)::numeric)
        ), sv_cum AS (
         SELECT s.ma_kh,
            s.nhom_san_pham,
            s.khoa,
            s.so_phieu,
            s.ngay,
            s.ten_ps,
            s.sl,
            sum(s.sl) OVER (PARTITION BY s.ma_kh, s.nhom_san_pham, s.khoa ORDER BY s.ngay, s.so_phieu) AS c1
           FROM sv_con s
        ), hd_cum AS (
         SELECT h.ma_kh,
            h.nhom_san_pham,
            h.khoa,
            h.ngay_tai_lieu,
            h.so_tai_lieu,
            h.sl,
            sum(h.sl) OVER (PARTITION BY h.ma_kh, h.nhom_san_pham, h.khoa ORDER BY h.ngay_tai_lieu, h.so_tai_lieu) AS c1
           FROM hd_con h
        ), b2 AS (
         SELECT h.ma_kh,
            h.nhom_san_pham,
            h.ngay_tai_lieu,
            h.so_tai_lieu,
            h.khoa,
            s.ten_ps,
            s.so_phieu,
            s.ngay,
            (LEAST(h.c1, s.c1) - GREATEST((h.c1 - h.sl), (s.c1 - s.sl))) AS sl
           FROM (hd_cum h
             JOIN sv_cum s ON (((s.ma_kh = h.ma_kh) AND (s.nhom_san_pham = h.nhom_san_pham) AND (s.khoa = h.khoa) AND ((s.c1 - s.sl) < h.c1) AND ((h.c1 - h.sl) < s.c1))))
        )
 SELECT b1.ma_kh,
    b1.nhom_san_pham,
    b1.ngay_tai_lieu,
    b1.so_tai_lieu,
    b1.khoa,
    b1.ten_ps,
    b1.so_phieu,
    b1.ngay AS ngay_phieu,
    b1.sl,
    'so_hd'::text AS buoc
   FROM b1
UNION ALL
 SELECT b2.ma_kh,
    b2.nhom_san_pham,
    b2.ngay_tai_lieu,
    b2.so_tai_lieu,
    b2.khoa,
    b2.ten_ps,
    b2.so_phieu,
    b2.ngay AS ngay_phieu,
    b2.sl,
    'fifo'::text AS buoc
   FROM b2;

create or replace view app_sale.hoa_don_bovattu_chia as
 WITH a AS (
         SELECT v_chia_ps.ma_kh,
            v_chia_ps.nhom_san_pham,
            v_chia_ps.ngay_tai_lieu,
            v_chia_ps.so_tai_lieu,
            v_chia_ps.khoa,
            v_chia_ps.ten_ps,
            sum(v_chia_ps.sl) AS sl
           FROM app_sale.v_chia_ps
          GROUP BY v_chia_ps.ma_kh, v_chia_ps.nhom_san_pham, v_chia_ps.ngay_tai_lieu, v_chia_ps.so_tai_lieu, v_chia_ps.khoa, v_chia_ps.ten_ps
        ), k AS (
         SELECT h.ma_kh,
            h.nhom_san_pham,
            h.ngay_tai_lieu,
            h.so_tai_lieu,
            COALESCE(NULLIF(btrim(h.ma_vat_tu), ''::text), h.bo_vat_tu) AS khoa,
            sum(h.so_luong) AS q,
            max(t.tot) AS tot
           FROM (app_sale.hoa_don_bovattu_hieu_luc h
             JOIN ( SELECT a.ma_kh,
                    a.nhom_san_pham,
                    a.ngay_tai_lieu,
                    a.so_tai_lieu,
                    a.khoa,
                    sum(a.sl) AS tot
                   FROM a
                  GROUP BY a.ma_kh, a.nhom_san_pham, a.ngay_tai_lieu, a.so_tai_lieu, a.khoa) t ON (((t.ma_kh = h.ma_kh) AND (t.nhom_san_pham = h.nhom_san_pham) AND (t.ngay_tai_lieu = h.ngay_tai_lieu) AND (t.so_tai_lieu = h.so_tai_lieu) AND (t.khoa = COALESCE(NULLIF(btrim(h.ma_vat_tu), ''::text), h.bo_vat_tu)))))
          GROUP BY h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu, COALESCE(NULLIF(btrim(h.ma_vat_tu), ''::text), h.bo_vat_tu)
        ), tl AS (
         SELECT chia_ps_ty_le_tam.ma_kh,
            chia_ps_ty_le_tam.nhom_san_pham,
            chia_ps_ty_le_tam.ten_ps,
            (chia_ps_ty_le_tam.ty_le / sum(chia_ps_ty_le_tam.ty_le) OVER (PARTITION BY chia_ps_ty_le_tam.ma_kh, chia_ps_ty_le_tam.nhom_san_pham)) AS ty_le
           FROM app_sale.chia_ps_ty_le_tam
        ), st AS (
         SELECT chia_ps_so_tien.ma_kh,
            chia_ps_so_tien.nhom_san_pham,
            chia_ps_so_tien.ngay_tai_lieu,
            chia_ps_so_tien.so_tai_lieu,
            chia_ps_so_tien.ten_ps,
            sum(chia_ps_so_tien.so_tien) AS a_ps
           FROM app_sale.chia_ps_so_tien
          GROUP BY chia_ps_so_tien.ma_kh, chia_ps_so_tien.nhom_san_pham, chia_ps_so_tien.ngay_tai_lieu, chia_ps_so_tien.so_tai_lieu, chia_ps_so_tien.ten_ps
        ), h0 AS (
         SELECT h.id,
            h.thang,
            h.nam,
            h.ngay_tai_lieu,
            h.so_tai_lieu,
            h.so_hd,
            h.so_eo,
            h.ma_kh,
            h.ten_kh,
            h.bu,
            h.nhom_san_pham,
            h.bo_vat_tu,
            h.san_pham,
            h.ma_vat_tu,
            h.ten_vat_tu,
            h.don_vi,
            h.so_luong,
            h.tong_gia_ban,
            h.do_phu,
            h.nghi_van,
            h.bo_thay_the,
            h.num_items,
            h.item_codes,
            h.ten_ps,
            h.ma_bo_phan,
            h.ten_bo_phan,
            h.ma_nhan_vien,
            h.ten_nhan_vien,
            h.created_at,
            h.ma_hd,
            h.ma_chung,
            h.ma_san_pham,
            h.ma_ho_san_pham,
            h.ten_ho_san_pham,
            k.q,
            k.tot,
                CASE
                    WHEN (k.q IS NULL) THEN (1)::numeric
                    ELSE ((k.q - k.tot) / k.q)
                END AS rf,
            COALESCE(((h.ngay_tai_lieu >= pv.tu_ngay) AND (EXISTS ( SELECT 1
                   FROM app_sale.chia_ps_ty_le_tam t
                  WHERE ((t.ma_kh = h.ma_kh) AND (t.nhom_san_pham = h.nhom_san_pham))))), false) AS tam
           FROM ((app_sale.hoa_don_bovattu_hieu_luc h
             LEFT JOIN k ON (((k.ma_kh = h.ma_kh) AND (k.nhom_san_pham = h.nhom_san_pham) AND (k.ngay_tai_lieu = h.ngay_tai_lieu) AND (k.so_tai_lieu = h.so_tai_lieu) AND (k.khoa = COALESCE(NULLIF(btrim(h.ma_vat_tu), ''::text), h.bo_vat_tu)))))
             LEFT JOIN app_sale.chia_ps_pham_vi pv ON (((pv.ma_kh = h.ma_kh) AND (pv.nhom_san_pham = h.nhom_san_pham))))
        ), doc AS (
         SELECT d.ma_kh,
            d.nhom_san_pham,
            d.ngay_tai_lieu,
            d.so_tai_lieu,
            d.a,
            r.r
           FROM (( SELECT st.ma_kh,
                    st.nhom_san_pham,
                    st.ngay_tai_lieu,
                    st.so_tai_lieu,
                    sum(st.a_ps) AS a
                   FROM st
                  GROUP BY st.ma_kh, st.nhom_san_pham, st.ngay_tai_lieu, st.so_tai_lieu) d
             JOIN ( SELECT h0.ma_kh,
                    h0.nhom_san_pham,
                    h0.ngay_tai_lieu,
                    h0.so_tai_lieu,
                    sum((h0.tong_gia_ban * h0.rf)) AS r
                   FROM h0
                  GROUP BY h0.ma_kh, h0.nhom_san_pham, h0.ngay_tai_lieu, h0.so_tai_lieu) r ON (((r.ma_kh = d.ma_kh) AND (r.nhom_san_pham = d.nhom_san_pham) AND (r.ngay_tai_lieu = d.ngay_tai_lieu) AND (r.so_tai_lieu = d.so_tai_lieu))))
          WHERE ((r.r > (0)::numeric) AND (d.a > (0)::numeric))
        ), h AS (
         SELECT h0.id,
            h0.thang,
            h0.nam,
            h0.ngay_tai_lieu,
            h0.so_tai_lieu,
            h0.so_hd,
            h0.so_eo,
            h0.ma_kh,
            h0.ten_kh,
            h0.bu,
            h0.nhom_san_pham,
            h0.bo_vat_tu,
            h0.san_pham,
            h0.ma_vat_tu,
            h0.ten_vat_tu,
            h0.don_vi,
            h0.so_luong,
            h0.tong_gia_ban,
            h0.do_phu,
            h0.nghi_van,
            h0.bo_thay_the,
            h0.num_items,
            h0.item_codes,
            h0.ten_ps,
            h0.ma_bo_phan,
            h0.ten_bo_phan,
            h0.ma_nhan_vien,
            h0.ten_nhan_vien,
            h0.created_at,
            h0.ma_hd,
            h0.ma_chung,
            h0.ma_san_pham,
            h0.ma_ho_san_pham,
            h0.ten_ho_san_pham,
            h0.q,
            h0.tot,
            h0.rf,
            h0.tam,
            doc.a,
            GREATEST(doc.r, doc.a) AS den,
            (h0.rf * COALESCE((GREATEST((doc.r - doc.a), (0)::numeric) / GREATEST(doc.r, doc.a)), (1)::numeric)) AS rest_f
           FROM (h0
             LEFT JOIN doc ON (((doc.ma_kh = h0.ma_kh) AND (doc.nhom_san_pham = h0.nhom_san_pham) AND (doc.ngay_tai_lieu = h0.ngay_tai_lieu) AND (doc.so_tai_lieu = h0.so_tai_lieu))))
        )
 SELECT h.id,
    h.thang,
    h.ngay_tai_lieu,
    h.so_tai_lieu,
    h.so_eo,
    h.ma_kh,
    h.ten_kh,
    h.bu,
    h.nhom_san_pham,
    h.bo_vat_tu,
    h.san_pham,
    h.ma_vat_tu,
    h.ten_ps,
    h.so_luong,
    h.tong_gia_ban,
    'goc'::text AS chia
   FROM h
  WHERE ((h.q IS NULL) AND (h.a IS NULL) AND (NOT h.tam))
UNION ALL
 SELECT h.id,
    h.thang,
    h.ngay_tai_lieu,
    h.so_tai_lieu,
    h.so_eo,
    h.ma_kh,
    h.ten_kh,
    h.bu,
    h.nhom_san_pham,
    h.bo_vat_tu,
    h.san_pham,
    h.ma_vat_tu,
    a.ten_ps,
    ((h.so_luong * a.sl) / h.q) AS so_luong,
    ((h.tong_gia_ban * a.sl) / h.q) AS tong_gia_ban,
    'chia'::text AS chia
   FROM (h
     JOIN a ON (((a.ma_kh = h.ma_kh) AND (a.nhom_san_pham = h.nhom_san_pham) AND (a.ngay_tai_lieu = h.ngay_tai_lieu) AND (a.so_tai_lieu = h.so_tai_lieu) AND (a.khoa = COALESCE(NULLIF(btrim(h.ma_vat_tu), ''::text), h.bo_vat_tu)))))
  WHERE (h.q IS NOT NULL)
UNION ALL
 SELECT h.id,
    h.thang,
    h.ngay_tai_lieu,
    h.so_tai_lieu,
    h.so_eo,
    h.ma_kh,
    h.ten_kh,
    h.bu,
    h.nhom_san_pham,
    h.bo_vat_tu,
    h.san_pham,
    h.ma_vat_tu,
    st.ten_ps,
    (((h.so_luong * h.rf) * st.a_ps) / h.den) AS so_luong,
    (((h.tong_gia_ban * h.rf) * st.a_ps) / h.den) AS tong_gia_ban,
    'so_tien'::text AS chia
   FROM (h
     JOIN st ON (((st.ma_kh = h.ma_kh) AND (st.nhom_san_pham = h.nhom_san_pham) AND (st.ngay_tai_lieu = h.ngay_tai_lieu) AND (st.so_tai_lieu = h.so_tai_lieu))))
  WHERE ((h.a IS NOT NULL) AND (h.rf > (0)::numeric) AND (st.a_ps > (0)::numeric))
UNION ALL
 SELECT h.id,
    h.thang,
    h.ngay_tai_lieu,
    h.so_tai_lieu,
    h.so_eo,
    h.ma_kh,
    h.ten_kh,
    h.bu,
    h.nhom_san_pham,
    h.bo_vat_tu,
    h.san_pham,
    h.ma_vat_tu,
    h.ten_ps,
    (h.so_luong * h.rest_f) AS so_luong,
    (h.tong_gia_ban * h.rest_f) AS tong_gia_ban,
    'con_lai'::text AS chia
   FROM h
  WHERE ((NOT h.tam) AND (h.rest_f > (0)::numeric) AND ((h.q IS NOT NULL) OR (h.a IS NOT NULL)))
UNION ALL
 SELECT h.id,
    h.thang,
    h.ngay_tai_lieu,
    h.so_tai_lieu,
    h.so_eo,
    h.ma_kh,
    h.ten_kh,
    h.bu,
    h.nhom_san_pham,
    h.bo_vat_tu,
    h.san_pham,
    h.ma_vat_tu,
    tl.ten_ps,
    ((h.so_luong * h.rest_f) * tl.ty_le) AS so_luong,
    ((h.tong_gia_ban * h.rest_f) * tl.ty_le) AS tong_gia_ban,
    'tam'::text AS chia
   FROM (h
     JOIN tl ON (((tl.ma_kh = h.ma_kh) AND (tl.nhom_san_pham = h.nhom_san_pham))))
  WHERE (h.tam AND (h.rest_f > (0)::numeric));

create or replace view app_sale.v_chia_ps_so_tien_doi_chieu as
 WITH st AS (
         SELECT chia_ps_so_tien.ma_kh,
            chia_ps_so_tien.nhom_san_pham,
            chia_ps_so_tien.ngay_tai_lieu,
            chia_ps_so_tien.so_tai_lieu,
            sum(chia_ps_so_tien.so_tien) AS tien_khai,
            string_agg(DISTINCT chia_ps_so_tien.thang_su_dung, ', '::text ORDER BY chia_ps_so_tien.thang_su_dung) AS thang_su_dung
           FROM app_sale.chia_ps_so_tien
          GROUP BY chia_ps_so_tien.ma_kh, chia_ps_so_tien.nhom_san_pham, chia_ps_so_tien.ngay_tai_lieu, chia_ps_so_tien.so_tai_lieu
        ), hd AS (
         SELECT hoa_don_bovattu_chia.ma_kh,
            hoa_don_bovattu_chia.nhom_san_pham,
            hoa_don_bovattu_chia.ngay_tai_lieu,
            hoa_don_bovattu_chia.so_tai_lieu,
            sum(hoa_don_bovattu_chia.tong_gia_ban) AS tong_hd,
            sum(hoa_don_bovattu_chia.tong_gia_ban) FILTER (WHERE (hoa_don_bovattu_chia.chia = 'chia'::text)) AS theo_phieu
           FROM app_sale.hoa_don_bovattu_chia
          GROUP BY hoa_don_bovattu_chia.ma_kh, hoa_don_bovattu_chia.nhom_san_pham, hoa_don_bovattu_chia.ngay_tai_lieu, hoa_don_bovattu_chia.so_tai_lieu
        )
 SELECT st.ma_kh,
    st.nhom_san_pham,
    st.ngay_tai_lieu,
    st.so_tai_lieu,
    st.thang_su_dung,
    hd.tong_hd,
    COALESCE(hd.theo_phieu, (0)::numeric) AS theo_phieu,
    (hd.tong_hd - COALESCE(hd.theo_phieu, (0)::numeric)) AS con_lai_sau_phieu,
    st.tien_khai,
    (st.tien_khai - (hd.tong_hd - COALESCE(hd.theo_phieu, (0)::numeric))) AS vuot,
        CASE
            WHEN (hd.tong_hd IS NULL) THEN 'khong_thay_hd'::text
            WHEN (st.tien_khai > ((hd.tong_hd - COALESCE(hd.theo_phieu, (0)::numeric)) + (1)::numeric)) THEN 'vuot_con_lai'::text
            ELSE 'ok'::text
        END AS trang_thai
   FROM (st
     LEFT JOIN hd ON (((hd.ma_kh = st.ma_kh) AND (hd.nhom_san_pham = st.nhom_san_pham) AND (hd.ngay_tai_lieu = st.ngay_tai_lieu) AND (hd.so_tai_lieu = st.so_tai_lieu))));

comment on view app_sale.v_chia_ps_so_tien_doi_chieu is 'Mỗi hóa đơn có số tiền ngành hàng: tổng HĐ, phần đã chia theo phiếu SV, phần còn lại, tiền khai. vuot_con_lai = khai nhiều hơn phần còn lại (đã co lại theo tỷ lệ).';

-- Dữ liệu phiếu cũ (2015 dòng T4–T8)
delete from app_sale.phieu_su_dung where true;
insert into app_sale.phieu_su_dung
  (so_phieu, ngay, ngay_mo, ma_kh, ten_kh, ten_ps, nhom_san_pham, bo_vat_tu, ma_vat_tu,
   ten_vat_tu, so_luong, so_tai_lieu_ghi, noi_dung, ten_file, created_at)
select so_phieu, ngay, ngay_mo, ma_kh, ten_kh, ten_ps, nhom_san_pham, bo_vat_tu, ma_vat_tu,
       ten_vat_tu, so_luong, so_tai_lieu_ghi, noi_dung, ten_file, created_at
  from backup.phieu_su_dung_20261130;

alter table app_sale.phieu_su_dung drop constraint if exists phieu_su_dung_so_phieu_ma_kh_ma_vat_tu_key;
alter table app_sale.phieu_su_dung add constraint phieu_su_dung_so_phieu_ma_vat_tu_key unique (so_phieu, ma_vat_tu);
comment on table app_sale.phieu_su_dung is 'Phiếu sử dụng vật tư (SV) từ Bravo, cấp dòng vật tư. bo_vat_tu: bộ nhận diện cho cả phiếu (null nếu không ra bộ). so_tai_lieu_ghi: số hóa đơn ghi trong Nội dung phiếu (nếu có).';

drop function if exists app_sale.lam_moi_phieu_su_dung();
