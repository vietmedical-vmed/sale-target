-- ════════════════════════════════════════════════════════════════════════
-- PHIẾU SV LẤY TỪ app_order.sv + FILE NGÀNH HÀNG ƯU TIÊN
--
-- 1) app_sale.phieu_su_dung không còn nạp bằng phieu_su_dung_pipeline.py.
--    Hàm app_sale.lam_moi_phieu_su_dung() dựng lại bảng từ app_order.sv
--    (nạp hằng ngày bằng pipeline_sv.py), chỉ cho khách khai trong
--    chia_ps_pham_vi. Nhận diện bộ giống classify() của script cũ, nhưng đọc
--    danh mục trong DB (shared.dm_vat_tu, shared.dm_bo_vat_tu_mapping) và đổi
--    tên PS ngắn sang tên đầy đủ qua shared.dm_ps.
--    public.cap_nhat_thuc_hien() gọi hàm này trước khi map hóa đơn.
--    Đã đối chiếu 30/11/2026: dữ liệu T4–T8 dựng lại khớp 100% bảng cũ
--    (2015 dòng: PS, nhóm, bộ, số HĐ ghi trên phiếu, số lượng).
--
-- 2) Thứ tự chia trong hoa_don_bovattu_chia đổi thành (theo từng tài liệu + nhóm):
--   1. số tiền ngành hàng (chia_ps_so_tien), trên TOÀN BỘ hóa đơn,
--      tỷ lệ theo tiền, áp đều các dòng của tài liệu           -> 'so_tien'
--      (khai vượt tổng HĐ thì co lại cho vừa)
--   2. phiếu SV (v_chia_ps) trên phần còn lại; phiếu của tháng sử dụng
--      đã có file ngành hàng bị bỏ (file đã thay phiếu tháng đó)  -> 'chia'
--   3. phần vẫn còn lại: tỷ lệ tạm (nếu có)                    -> 'tam'
--      hoặc giữ PS đứng tên                                     -> 'goc' / 'con_lai'
--    Tổng so_luong / tong_gia_ban theo id dòng hóa đơn giữ nguyên.
--
-- Rollback: supabase/rollbacks/20261130100000_phieu_sv_tu_app_order_sv_ROLLBACK.sql
-- Sao lưu trước khi đổi: backup.phieu_su_dung_20261130,
--                        backup.hoa_don_bovattu_chia_20261130 (các phạm vi chia).
-- ════════════════════════════════════════════════════════════════════════

-- Số phiếu Bravo lặp giữa chi nhánh/khách (vd SV.22.0526.0322 có ở BV0342 và
-- BV0378) -> khoá phải có mã khách.
alter table app_sale.phieu_su_dung
  drop constraint if exists phieu_su_dung_so_phieu_ma_vat_tu_key;
alter table app_sale.phieu_su_dung
  drop constraint if exists phieu_su_dung_so_phieu_ma_kh_ma_vat_tu_key;
alter table app_sale.phieu_su_dung
  add constraint phieu_su_dung_so_phieu_ma_kh_ma_vat_tu_key unique (so_phieu, ma_kh, ma_vat_tu);

comment on table app_sale.phieu_su_dung is
  'Phiếu sử dụng vật tư (SV), cấp dòng vật tư, chỉ cho khách trong chia_ps_pham_vi. Dựng lại từ app_order.sv bằng app_sale.lam_moi_phieu_su_dung() (cap_nhat_thuc_hien gọi). bo_vat_tu: bộ nhận diện cho cả phiếu (null nếu không ra bộ). so_tai_lieu_ghi: số hóa đơn ghi trong nội dung phiếu.';

-- 1) Hàm dựng lại phiếu ------------------------------------------------------
create or replace function app_sale.lam_moi_phieu_su_dung()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  delete from app_sale.phieu_su_dung where true;

  insert into app_sale.phieu_su_dung
    (so_phieu, ngay, ngay_mo, ma_kh, ten_kh, ten_ps, nhom_san_pham, bo_vat_tu,
     ma_vat_tu, ten_vat_tu, so_luong, so_tai_lieu_ghi, noi_dung, ten_file)
  with pv as (
    select ma_kh, min(tu_ngay) as tu_ngay from app_sale.chia_ps_pham_vi group by ma_kh
  ), vt as (
    select distinct on (btrim(ma_bravo)) btrim(ma_bravo) as ma, nhom_san_pham as nhom,
           btrim(san_pham) as san_pham
      from shared.dm_vat_tu
     where ma_bravo is not null
     order by btrim(ma_bravo), id
  ), ps as (
    select distinct on (ps) ps, ten_ps
      from shared.dm_ps
     where ps is not null and ten_ps is not null
     order by ps, (trang_thai is distinct from 'Active'), ten_ps
  ), d as (   -- dòng phiếu, gộp theo (phiếu, khách, mã vật tư)
    select s.sv_no as so_phieu, s.customer_id as ma_kh, btrim(s.item_code) as ma_vat_tu,
           min(s.doc_date) as ngay, max(s.customer_name) as ten_kh, max(s.ps) as ps,
           max(s.item_name) as ten_vat_tu, sum(s.quantity) as so_luong,
           max(regexp_replace(s.noi_dung_sv, '\s+', ' ', 'g')) as noi_dung
      from app_order.sv s
      join pv on pv.ma_kh = s.customer_id
     where s.doc_date >= pv.tu_ngay
       and s.sv_no is not null
       and nullif(btrim(s.item_code), '') is not null
     group by 1, 2, 3
  ), di as (
    select d.*, vt.nhom as nhom_item, vt.san_pham
      from d left join vt on vt.ma = d.ma_vat_tu
  ), ph as (  -- nhóm của phiếu = nhóm có nhiều dòng nhất
    select distinct on (so_phieu, ma_kh) so_phieu, ma_kh, nhom_item as nhom
      from di
     where nhom_item is not null
     group by so_phieu, ma_kh, nhom_item
     order by so_phieu, ma_kh, count(*) desc, nhom_item
  ), km as (
    select nhom_san_pham as nhom, btrim(bo_vat_tu) as bo, btrim(san_pham) as san_pham,
           coalesce(nullif(btrim(nhom_thay_the), ''), btrim(san_pham)) as slot,
           (btrim(bo_vat_tu) like 'Vật tư riêng lẻ%' or btrim(bo_vat_tu) like 'Dịch vụ khác%') as solo
      from shared.dm_bo_vat_tu_mapping
     where bo_vat_tu is not null and san_pham is not null
  ), loose as (  -- sản phẩm bán lẻ được (bộ giả "Vật tư riêng lẻ" / "Dịch vụ khác")
    select distinct nhom, san_pham from km where solo
  ), kit_n as (
    select nhom, bo, count(distinct slot) as n_slot from km where not solo group by 1, 2
  ), hit as (    -- mỗi (phiếu, bộ, vị trí) có sản phẩm khớp
    select p.so_phieu, p.ma_kh, k.bo, k.slot,
           bool_and(l.san_pham is not null) as slot_le
      from ph p
      join km k on k.nhom = p.nhom and not k.solo
      join (select distinct so_phieu, ma_kh, san_pham from di where san_pham is not null) x
        on x.so_phieu = p.so_phieu and x.ma_kh = p.ma_kh and x.san_pham = k.san_pham
      left join loose l on l.nhom = p.nhom and l.san_pham = k.san_pham
     group by 1, 2, 3, 4
  ), kit_hit as (
    select h.so_phieu, h.ma_kh, h.bo, count(*) as hit, bool_and(h.slot_le) as le, n.n_slot
      from hit h
      join ph p using (so_phieu, ma_kh)
      join kit_n n on n.nhom = p.nhom and n.bo = h.bo
     group by 1, 2, 3, n.n_slot
  ), best as (   -- >= 2 vị trí khớp, hoặc 1 vị trí là sản phẩm không bán lẻ
    select distinct on (so_phieu, ma_kh) so_phieu, ma_kh, bo
      from kit_hit
     where hit >= 2 or (hit = 1 and not le)
     order by so_phieu, ma_kh, hit desc, hit::numeric / n_slot desc, bo
  ), ra as (
    select di.so_phieu, di.ngay, di.ma_kh, di.ten_kh,
           coalesce(ps.ten_ps, di.ps) as ten_ps,
           case when b.bo is not null then ph.nhom else di.nhom_item end as nhom_san_pham,
           b.bo as bo_vat_tu, di.ma_vat_tu, di.ten_vat_tu, di.so_luong,
           upper((regexp_match(di.noi_dung,
             '(?:h[oóoá]a\s*đ[oơ]n|hđ)\s*(?:số)?\s*[:#]?\s*([A-Z0-9]{2,})', 'i'))[1]) as so_tai_lieu_ghi,
           di.noi_dung
      from di
      left join ph using (so_phieu, ma_kh)
      left join best b using (so_phieu, ma_kh)
      left join ps on ps.ps = di.ps
  )
  select r.so_phieu, r.ngay, null, r.ma_kh, r.ten_kh, r.ten_ps, r.nhom_san_pham, r.bo_vat_tu,
         r.ma_vat_tu, r.ten_vat_tu, r.so_luong, r.so_tai_lieu_ghi, r.noi_dung, 'app_order.sv'
    from ra r
   where r.ten_ps is not null
     and exists (select 1 from app_sale.chia_ps_pham_vi p
                  where p.ma_kh = r.ma_kh and p.nhom_san_pham = r.nhom_san_pham);

  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

comment on function app_sale.lam_moi_phieu_su_dung() is
  'Dựng lại app_sale.phieu_su_dung từ app_order.sv cho các cặp khách + nhóm trong chia_ps_pham_vi. Trả số dòng.';

revoke all on function app_sale.lam_moi_phieu_su_dung() from public, anon, authenticated;
grant execute on function app_sale.lam_moi_phieu_su_dung() to service_role;

-- 2) Ghép phiếu: chỉ trên phần hóa đơn còn lại sau số tiền ngành hàng ---------
create or replace view app_sale.v_chia_ps as
with st as (   -- số tiền ngành hàng theo tài liệu
  select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, sum(so_tien) as a
    from app_sale.chia_ps_so_tien
   group by 1, 2, 3, 4
), st_thang as (  -- tháng sử dụng đã có file ngành hàng
  select distinct ma_kh, nhom_san_pham, thang_su_dung from app_sale.chia_ps_so_tien
), doc as (    -- phần tài liệu còn lại sau số tiền (g)
  select h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu,
         greatest(sum(h.tong_gia_ban) - st.a, 0) / greatest(sum(h.tong_gia_ban), st.a) as g
    from app_sale.hoa_don_bovattu_hieu_luc h
    join st on st.ma_kh = h.ma_kh and st.nhom_san_pham = h.nhom_san_pham
           and st.ngay_tai_lieu = h.ngay_tai_lieu and st.so_tai_lieu = h.so_tai_lieu
   where st.a > 0
   group by h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu, st.a
  having sum(h.tong_gia_ban) > 0
), hd as (
  select h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu,
         coalesce(nullif(btrim(h.ma_vat_tu), ''), h.bo_vat_tu) as khoa,
         sum(h.so_luong) * coalesce(max(doc.g), 1) as sl,
         pv.tu_ngay
    from app_sale.hoa_don_bovattu_hieu_luc h
    join app_sale.chia_ps_pham_vi pv
      on pv.ma_kh = h.ma_kh and pv.nhom_san_pham = h.nhom_san_pham
    left join doc
      on doc.ma_kh = h.ma_kh and doc.nhom_san_pham = h.nhom_san_pham
     and doc.ngay_tai_lieu = h.ngay_tai_lieu and doc.so_tai_lieu = h.so_tai_lieu
   group by h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu,
            coalesce(nullif(btrim(h.ma_vat_tu), ''), h.bo_vat_tu), pv.tu_ngay
  having sum(h.so_luong) * coalesce(max(doc.g), 1) > 0
), sv as (
  select p.ma_kh, p.nhom_san_pham, p.so_phieu, p.ngay, p.ten_ps, p.so_tai_lieu_ghi,
         case when pv.don_vi = 'bo' then p.bo_vat_tu else p.ma_vat_tu end as khoa,
         case when pv.don_vi = 'bo' then 1::numeric else sum(p.so_luong) end as sl
    from app_sale.phieu_su_dung p
    join app_sale.chia_ps_pham_vi pv
      on pv.ma_kh = p.ma_kh and pv.nhom_san_pham = p.nhom_san_pham
   where (pv.don_vi = 'vat_tu' or p.bo_vat_tu is not null)
     and not exists (select 1 from st_thang t
                      where t.ma_kh = p.ma_kh and t.nhom_san_pham = p.nhom_san_pham
                        and t.thang_su_dung = to_char(p.ngay, 'YYYY-MM'))
   group by p.ma_kh, p.nhom_san_pham, p.so_phieu, p.ngay, p.ten_ps, p.so_tai_lieu_ghi,
            case when pv.don_vi = 'bo' then p.bo_vat_tu else p.ma_vat_tu end, pv.don_vi
  having pv.don_vi = 'bo' or sum(p.so_luong) > 0
), gan as (
  select s.ma_kh, s.nhom_san_pham, s.so_phieu, s.ngay, s.ten_ps, s.so_tai_lieu_ghi,
         s.khoa, s.sl, h.ngay_tai_lieu, h.so_tai_lieu, h.sl as h_sl
    from sv s
    join lateral (
      select h_1.ngay_tai_lieu, h_1.so_tai_lieu, h_1.sl
        from hd h_1
       where h_1.ma_kh = s.ma_kh and h_1.nhom_san_pham = s.nhom_san_pham
         and h_1.khoa = s.khoa and h_1.so_tai_lieu = s.so_tai_lieu_ghi
         and h_1.ngay_tai_lieu >= s.ngay - 366 and h_1.ngay_tai_lieu <= s.ngay + 31
       order by abs(h_1.ngay_tai_lieu - s.ngay)
       limit 1
    ) h on true
), gan_cum as (
  select g.*,
         sum(g.sl) over (partition by g.ma_kh, g.nhom_san_pham, g.ngay_tai_lieu, g.so_tai_lieu, g.khoa
                         order by g.ngay, g.so_phieu) - g.sl as c0
    from gan g
), b1 as (
  select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, khoa, ten_ps, so_phieu, ngay,
         least(c0 + sl, h_sl) - c0 as sl
    from gan_cum
   where c0 < h_sl
), sv_con as (
  select s.ma_kh, s.nhom_san_pham, s.khoa, s.so_phieu, s.ngay, s.ten_ps,
         s.sl - coalesce(sum(b.sl), 0) as sl
    from sv s
    left join b1 b
      on b.ma_kh = s.ma_kh and b.nhom_san_pham = s.nhom_san_pham
     and b.khoa = s.khoa and b.so_phieu = s.so_phieu
   group by s.ma_kh, s.nhom_san_pham, s.khoa, s.so_phieu, s.ngay, s.ten_ps, s.sl
  having s.sl - coalesce(sum(b.sl), 0) > 0
), hd_con as (
  select h.ma_kh, h.nhom_san_pham, h.khoa, h.ngay_tai_lieu, h.so_tai_lieu,
         h.sl - coalesce(sum(b.sl), 0) as sl
    from hd h
    left join b1 b
      on b.ma_kh = h.ma_kh and b.nhom_san_pham = h.nhom_san_pham and b.khoa = h.khoa
     and b.ngay_tai_lieu = h.ngay_tai_lieu and b.so_tai_lieu = h.so_tai_lieu
   where h.ngay_tai_lieu >= h.tu_ngay
   group by h.ma_kh, h.nhom_san_pham, h.khoa, h.ngay_tai_lieu, h.so_tai_lieu, h.sl
  having h.sl - coalesce(sum(b.sl), 0) > 0
), sv_cum as (
  select s.*,
         sum(s.sl) over (partition by s.ma_kh, s.nhom_san_pham, s.khoa order by s.ngay, s.so_phieu) as c1
    from sv_con s
), hd_cum as (
  select h.*,
         sum(h.sl) over (partition by h.ma_kh, h.nhom_san_pham, h.khoa
                         order by h.ngay_tai_lieu, h.so_tai_lieu) as c1
    from hd_con h
), b2 as (
  select h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu, h.khoa,
         s.ten_ps, s.so_phieu, s.ngay,
         least(h.c1, s.c1) - greatest(h.c1 - h.sl, s.c1 - s.sl) as sl
    from hd_cum h
    join sv_cum s
      on s.ma_kh = h.ma_kh and s.nhom_san_pham = h.nhom_san_pham and s.khoa = h.khoa
     and s.c1 - s.sl < h.c1 and h.c1 - h.sl < s.c1
)
select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, khoa, ten_ps, so_phieu,
       ngay as ngay_phieu, sl, 'so_hd'::text as buoc
  from b1
union all
select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, khoa, ten_ps, so_phieu,
       ngay as ngay_phieu, sl, 'fifo'::text as buoc
  from b2;

-- 3) Hóa đơn sau chia: số tiền trước, phiếu sau --------------------------------
create or replace view app_sale.hoa_don_bovattu_chia as
with a as (
  select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, khoa, ten_ps, sum(sl) as sl
    from app_sale.v_chia_ps
   group by 1, 2, 3, 4, 5, 6
), k as (   -- tổng SL hóa đơn + tổng đã chia theo phiếu, theo từng khoá có phiếu
  select h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu,
         coalesce(nullif(btrim(h.ma_vat_tu), ''), h.bo_vat_tu) as khoa,
         sum(h.so_luong) as q, max(t.tot) as tot
    from app_sale.hoa_don_bovattu_hieu_luc h
    join (select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, khoa, sum(sl) as tot
            from a group by 1, 2, 3, 4, 5) t
      on t.ma_kh = h.ma_kh and t.nhom_san_pham = h.nhom_san_pham
     and t.ngay_tai_lieu = h.ngay_tai_lieu and t.so_tai_lieu = h.so_tai_lieu
     and t.khoa = coalesce(nullif(btrim(h.ma_vat_tu), ''), h.bo_vat_tu)
   group by h.ma_kh, h.nhom_san_pham, h.ngay_tai_lieu, h.so_tai_lieu,
            coalesce(nullif(btrim(h.ma_vat_tu), ''), h.bo_vat_tu)
), tl as (
  select ma_kh, nhom_san_pham, ten_ps,
         ty_le / sum(ty_le) over (partition by ma_kh, nhom_san_pham) as ty_le
    from app_sale.chia_ps_ty_le_tam
), st as (
  select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, ten_ps, sum(so_tien) as a_ps
    from app_sale.chia_ps_so_tien
   group by 1, 2, 3, 4, 5
), doc as (  -- tài liệu có số tiền: a = tổng khai, r = tổng hóa đơn
  select d.ma_kh, d.nhom_san_pham, d.ngay_tai_lieu, d.so_tai_lieu, d.a, r.r
    from (select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, sum(a_ps) as a
            from st group by 1, 2, 3, 4) d
    join (select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, sum(tong_gia_ban) as r
            from app_sale.hoa_don_bovattu_hieu_luc group by 1, 2, 3, 4) r
      on r.ma_kh = d.ma_kh and r.nhom_san_pham = d.nhom_san_pham
     and r.ngay_tai_lieu = d.ngay_tai_lieu and r.so_tai_lieu = d.so_tai_lieu
   where r.r > 0 and d.a > 0
), h as (
  select h.id, h.thang, h.ngay_tai_lieu, h.so_tai_lieu, h.so_eo, h.ma_kh, h.ten_kh, h.bu,
         h.nhom_san_pham, h.bo_vat_tu, h.san_pham, h.ma_vat_tu, h.ten_ps,
         h.so_luong, h.tong_gia_ban,
         k.q, k.tot, doc.a,
         greatest(doc.r, doc.a) as den,
         -- phần còn lại sau số tiền (g) rồi sau phiếu
         greatest(coalesce(greatest(doc.r - doc.a, 0) / greatest(doc.r, doc.a), 1)
                  - coalesce(k.tot / k.q, 0), 0) as rest_f,
         coalesce(h.ngay_tai_lieu >= pv.tu_ngay
                  and exists (select 1 from app_sale.chia_ps_ty_le_tam t
                               where t.ma_kh = h.ma_kh and t.nhom_san_pham = h.nhom_san_pham),
                  false) as tam
    from app_sale.hoa_don_bovattu_hieu_luc h
    left join k
      on k.ma_kh = h.ma_kh and k.nhom_san_pham = h.nhom_san_pham
     and k.ngay_tai_lieu = h.ngay_tai_lieu and k.so_tai_lieu = h.so_tai_lieu
     and k.khoa = coalesce(nullif(btrim(h.ma_vat_tu), ''), h.bo_vat_tu)
    left join doc
      on doc.ma_kh = h.ma_kh and doc.nhom_san_pham = h.nhom_san_pham
     and doc.ngay_tai_lieu = h.ngay_tai_lieu and doc.so_tai_lieu = h.so_tai_lieu
    left join app_sale.chia_ps_pham_vi pv
      on pv.ma_kh = h.ma_kh and pv.nhom_san_pham = h.nhom_san_pham
)
select h.id, h.thang, h.ngay_tai_lieu, h.so_tai_lieu, h.so_eo, h.ma_kh, h.ten_kh, h.bu,
       h.nhom_san_pham, h.bo_vat_tu, h.san_pham, h.ma_vat_tu, h.ten_ps,
       h.so_luong, h.tong_gia_ban, 'goc'::text as chia
  from h
 where h.q is null and h.a is null and not h.tam
union all
select h.id, h.thang, h.ngay_tai_lieu, h.so_tai_lieu, h.so_eo, h.ma_kh, h.ten_kh, h.bu,
       h.nhom_san_pham, h.bo_vat_tu, h.san_pham, h.ma_vat_tu, st.ten_ps,
       h.so_luong * st.a_ps / h.den, h.tong_gia_ban * st.a_ps / h.den, 'so_tien'::text
  from h
  join st
    on st.ma_kh = h.ma_kh and st.nhom_san_pham = h.nhom_san_pham
   and st.ngay_tai_lieu = h.ngay_tai_lieu and st.so_tai_lieu = h.so_tai_lieu
 where h.a is not null and st.a_ps > 0
union all
select h.id, h.thang, h.ngay_tai_lieu, h.so_tai_lieu, h.so_eo, h.ma_kh, h.ten_kh, h.bu,
       h.nhom_san_pham, h.bo_vat_tu, h.san_pham, h.ma_vat_tu, a.ten_ps,
       h.so_luong * a.sl / h.q, h.tong_gia_ban * a.sl / h.q, 'chia'::text
  from h
  join a
    on a.ma_kh = h.ma_kh and a.nhom_san_pham = h.nhom_san_pham
   and a.ngay_tai_lieu = h.ngay_tai_lieu and a.so_tai_lieu = h.so_tai_lieu
   and a.khoa = coalesce(nullif(btrim(h.ma_vat_tu), ''), h.bo_vat_tu)
 where h.q is not null
union all
select h.id, h.thang, h.ngay_tai_lieu, h.so_tai_lieu, h.so_eo, h.ma_kh, h.ten_kh, h.bu,
       h.nhom_san_pham, h.bo_vat_tu, h.san_pham, h.ma_vat_tu, h.ten_ps,
       h.so_luong * h.rest_f, h.tong_gia_ban * h.rest_f, 'con_lai'::text
  from h
 where not h.tam and h.rest_f > 0 and (h.q is not null or h.a is not null)
union all
select h.id, h.thang, h.ngay_tai_lieu, h.so_tai_lieu, h.so_eo, h.ma_kh, h.ten_kh, h.bu,
       h.nhom_san_pham, h.bo_vat_tu, h.san_pham, h.ma_vat_tu, tl.ten_ps,
       h.so_luong * h.rest_f * tl.ty_le, h.tong_gia_ban * h.rest_f * tl.ty_le, 'tam'::text
  from h
  join tl on tl.ma_kh = h.ma_kh and tl.nhom_san_pham = h.nhom_san_pham
 where h.tam and h.rest_f > 0;

-- 4) Đối chiếu số tiền: giờ chia trên toàn bộ HĐ, chỉ vượt khi khai > tổng HĐ --
create or replace view app_sale.v_chia_ps_so_tien_doi_chieu as
with st as (
  select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu, sum(so_tien) as tien_khai,
         string_agg(distinct thang_su_dung, ', ' order by thang_su_dung) as thang_su_dung
    from app_sale.chia_ps_so_tien
   group by 1, 2, 3, 4
),
hd as (
  select ma_kh, nhom_san_pham, ngay_tai_lieu, so_tai_lieu,
         sum(tong_gia_ban) as tong_hd,
         sum(tong_gia_ban) filter (where chia = 'chia') as theo_phieu
    from app_sale.hoa_don_bovattu_chia
   group by 1, 2, 3, 4
)
select st.ma_kh, st.nhom_san_pham, st.ngay_tai_lieu, st.so_tai_lieu, st.thang_su_dung,
       hd.tong_hd,
       coalesce(hd.theo_phieu, 0)              as theo_phieu,
       hd.tong_hd                              as con_lai_sau_phieu,
       st.tien_khai,
       st.tien_khai - hd.tong_hd               as vuot,
       case when hd.tong_hd is null then 'khong_thay_hd'
            when st.tien_khai > hd.tong_hd + 1 then 'vuot_con_lai'
            else 'ok' end                      as trang_thai
  from st
  left join hd
    on hd.ma_kh = st.ma_kh and hd.nhom_san_pham = st.nhom_san_pham
   and hd.ngay_tai_lieu = st.ngay_tai_lieu and hd.so_tai_lieu = st.so_tai_lieu;

comment on view app_sale.v_chia_ps_so_tien_doi_chieu is
  'Mỗi hóa đơn có số tiền ngành hàng (chia TRƯỚC phiếu SV, trên toàn bộ HĐ): tổng HĐ, tiền khai, vuot = khai - tổng HĐ. theo_phieu = phần phiếu SV chia trên phần HĐ còn lại sau số tiền. con_lai_sau_phieu giữ tên cũ, nay = tổng HĐ (phần số tiền được chia).';

-- 5) Đồng bộ thực hiện dựng lại phiếu trước -----------------------------------
create or replace function public.cap_nhat_thuc_hien()
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'shared', 'app_sale'
 set statement_timeout to '5min'
as $function$
declare
  v_map    jsonb;
  v_thang  text[];
  v_phieu  integer;
begin
  v_phieu := app_sale.lam_moi_phieu_su_dung();
  v_map := public.map_hoadon_to_sale_target();
  perform public.refresh_bao_cao_sale();

  select array_agg(distinct thang_ke_hoach order by thang_ke_hoach)
    into v_thang from hoa_don_actual;

  return v_map
       || jsonb_build_object('refreshed_bao_cao', true,
                             'phieu_su_dung', v_phieu,
                             'thang_trong_hoa_don', to_jsonb(coalesce(v_thang, '{}'::text[])));
end;
$function$;
