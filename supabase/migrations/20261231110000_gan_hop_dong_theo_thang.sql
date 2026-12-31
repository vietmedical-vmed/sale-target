-- Hai lỗi còn lại ở Thầu cũ 2 của BV1432, nhóm Cột sống Ulrich.
--
-- 1. Hàm gắn chỉ nhận khi TỔNG số lượng của khoá KH × SP khớp, nên CS 9102-02 (quota 2 = HĐ 06625 còn 2) không
--    gắn vì HĐ 01 còn thêm 12 chưa có quota. Thêm lượt hai: khoá lệch tổng thì gắn riêng từng tháng có
--    SL quota (tháng thầu) = SL hợp đồng (tháng ký). quy_tac = 'khop_thang_*'.
-- 2. Bốn dòng quota nằm ở đợt cũ 2 (HĐ 06625, 05/2025) nhưng chỉ HĐ 01 (12/2025, đợt cũ 1) còn đúng số lượng:
--    lần tách 07/12 để chúng ở đợt "chưa khớp HĐ", sau đó đợt này được điền tháng 05/2025. Chuyển về đợt 1.
begin;

CREATE OR REPLACE FUNCTION app_sale.gan_quota_hop_dong_tu_dong(p_nam text DEFAULT shared.nam_dang_chay(), p_fy_start date DEFAULT NULL::date, p_thang text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
AS $function$
declare
  v_xoa int;
  v_them int;
  v_kq json;
  v_tay jsonb;
begin
  delete from app_sale.quota_hop_dong l
  using shared.quota_thau q
  where q.id = l.quota_id and q.nam_tai_chinh = p_nam and l.cach_gan = 'tu_dong';
  get diagnostics v_xoa = row_count;
  v_tay := app_sale.noi_lai_lien_ket_tay(p_nam, p_fy_start, p_thang);

  -- Đối chiếu một lần cho cả hai cửa sổ. Ba bảng tạm có thống kê (analyze) để phép ghép
  -- quota × hợp đồng dùng khoá: ước lượng 1 dòng của CTE làm nó lặp lại toàn bộ hs cho từng dòng qs.
  drop table if exists pg_temp._gan_khop;
  drop table if exists pg_temp._gan_qs;
  drop table if exists pg_temp._gan_hs;
  create temp table _gan_khop on commit drop as
  select d.ma_khach_hang, d.khoa_sp, v.cua_so, ''::text as thang
  from shared.doi_chieu_quota_hop_dong(p_nam, p_fy_start, p_thang) d
  cross join lateral (values ('quota_1_4'::text, d.kq_quota_1_4), ('trong_nam', d.kq_trong_fy)) v(cua_so, kq)
  where v.kq = 'Khớp';

  -- Tổng cả khoá lệch nhưng riêng một tháng khớp (SL quota các đợt có tháng thầu M = SL hợp đồng ký tháng M):
  -- gắn riêng tháng đó, phần còn lại để trống. thang = '' là khớp cả khoá.
  insert into pg_temp._gan_khop (ma_khach_hang, khoa_sp, cua_so, thang)
  with q as (
    select x.ma_khach_hang, x.khoa_sp, case x.tt when 'cu' then 'quota_1_4' else 'trong_nam' end as cua_so,
      x.thang_thau as thang, sum(x.sl) as sl
    from app_sale.quota_theo_khoa(p_nam, p_fy_start, p_thang) x
    where x.tt in ('cu', 'on') and x.sl > 0 and x.thang_thau is not null
      and not exists (select 1 from app_sale.quota_hop_dong t where t.cach_gan = 'tay' and t.quota_id = x.quota_id)
    group by 1, 2, 3, 4
  ),
  h as (
    select x.ma_kh, x.khoa_sp, case x.cua_so when 'truoc' then 'quota_1_4' else 'trong_nam' end as cua_so,
      to_char(x.ngay_ky, 'YYYY-MM') as thang,
      sum(case x.cua_so when 'truoc' then x.sl_con_lai_dau_fy else x.so_luong end) as sl
    from app_sale.hop_dong_theo_khoa(coalesce(p_fy_start, shared.dau_nam(p_nam)), p_thang) x
    where not exists (select 1 from app_sale.quota_hop_dong t
                      where t.cach_gan = 'tay' and t.contract_item_id = x.contract_item_id)
    group by 1, 2, 3, 4
  )
  select q.ma_khach_hang, q.khoa_sp, q.cua_so, q.thang
  from q
  join h on h.ma_kh = q.ma_khach_hang and h.khoa_sp = q.khoa_sp and h.cua_so = q.cua_so
   and h.thang = q.thang and h.sl = q.sl
  where not exists (select 1 from pg_temp._gan_khop k where k.ma_khach_hang = q.ma_khach_hang
                    and k.khoa_sp = q.khoa_sp and k.cua_so = q.cua_so);
  analyze pg_temp._gan_khop;

  -- Hai bên phải xếp theo ngày trước, PS sau: ten_ps trên HĐ hay là SO / admin nên không so được với PS của quota.
  create temp table _gan_qs on commit drop as
  with tay_q as (select distinct quota_id from app_sale.quota_hop_dong where cach_gan = 'tay'),
  qs as (
    select q.quota_id, q.ma_khach_hang, q.khoa_sp, kh.cua_so, kh.thang, q.sl, q.dinh_muc, q.n_khoa_bo,
      sum(q.sl) over w as e
    from app_sale.quota_theo_khoa(p_nam, p_fy_start, p_thang) q
    join pg_temp._gan_khop kh on kh.ma_khach_hang = q.ma_khach_hang and kh.khoa_sp = q.khoa_sp
     and kh.cua_so = case when q.tt = 'cu' then 'quota_1_4' when q.tt = 'on' then 'trong_nam' end
     and kh.thang in ('', q.thang_thau)
    where q.quota_id not in (select quota_id from tay_q)
      and q.sl > 0
    window w as (partition by q.ma_khach_hang, q.khoa_sp, kh.cua_so, kh.thang
                 order by q.thang_thau nulls last, q.ps nulls last, q.loai, q.dot, q.quota_id
                 rows unbounded preceding)
  )
  select * from qs;
  analyze pg_temp._gan_qs;

  create temp table _gan_hs on commit drop as
  with tay_h as (select distinct contract_item_id from app_sale.quota_hop_dong where cach_gan = 'tay'),
  hs as (
    select h.contract_item_id, h.ma_hd, h.ma_kh, h.khoa_sp, kh.cua_so, kh.thang,
      case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end as sl,
      sum(case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end) over w as e
    from app_sale.hop_dong_theo_khoa(coalesce(p_fy_start, shared.dau_nam(p_nam)), p_thang) h
    join pg_temp._gan_khop kh on kh.ma_khach_hang = h.ma_kh and kh.khoa_sp = h.khoa_sp
     and kh.cua_so = case h.cua_so when 'truoc' then 'quota_1_4' when 'trong' then 'trong_nam' end
     and kh.thang in ('', to_char(h.ngay_ky, 'YYYY-MM'))
    where h.contract_item_id not in (select contract_item_id from tay_h)
      and case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end > 0
    window w as (partition by h.ma_kh, h.khoa_sp, kh.cua_so, kh.thang
                 order by h.ngay_ky, h.ps nulls last, h.ma_hd, h.contract_item_id
                 rows unbounded preceding)
  )
  select * from hs;
  analyze pg_temp._gan_hs;

  with cat as (
    select qs.quota_id, hs.contract_item_id, hs.ma_hd, qs.khoa_sp, qs.cua_so, qs.thang,
      least(qs.e, hs.e) - greatest(qs.e - qs.sl, hs.e - hs.sl) as sl_hd,
      qs.dinh_muc, qs.n_khoa_bo
    from pg_temp._gan_qs qs
    join pg_temp._gan_hs hs on hs.ma_kh = qs.ma_khach_hang and hs.khoa_sp = qs.khoa_sp and hs.cua_so = qs.cua_so
     and hs.thang = qs.thang
     and hs.e - hs.sl < qs.e and qs.e - qs.sl < hs.e
  )
  insert into app_sale.quota_hop_dong
    (quota_id, contract_item_id, ma_hd, khoa_sp, cua_so, sl_hd, sl_quota, cach_gan, quy_tac, nguoi_gan)
  select quota_id, contract_item_id, ma_hd, khoa_sp, cua_so, sl_hd,
    sl_hd / dinh_muc / n_khoa_bo, 'tu_dong', case when thang = '' then 'khop_sl_' else 'khop_thang_' end || cua_so, 'gan_quota_hop_dong_tu_dong'
  from cat
  where sl_hd > 0;
  get diagnostics v_them = row_count;

  select json_build_object(
    'xoa_tu_dong', v_xoa,
    'them', v_them,
    'tay_noi_lai', v_tay->'noi_lai',
    'tay_mo_coi', v_tay->'mo_coi',
    'so_dong_quota_co_lien_ket', (select count(distinct l.quota_id) from app_sale.quota_hop_dong l
                                  join shared.quota_thau q on q.id = l.quota_id where q.nam_tai_chinh = p_nam),
    'so_dong_hd_co_lien_ket', (select count(distinct l.contract_item_id) from app_sale.quota_hop_dong l
                               join shared.quota_thau q on q.id = l.quota_id where q.nam_tai_chinh = p_nam)
  ) into v_kq;
  return v_kq;
end;
$function$;

with cu as (
  select q.id, q.dot, q.so_luong from shared.quota_thau q
  where q.nam_tai_chinh = 'FY26' and q.ma_khach_hang = 'BV1432' and q.nhom_san_pham = 'Cột sống Ulrich'
    and q.loai = 'cu' and q.dot = 2 and q.trang_thai = 'chinh_thuc'
    and (q.ma_san_pham, q.so_luong) in (('CS 330x', 2), ('CS 3810', 6), ('CS 820x', 29), ('CS 6604-010', 10))
),
sua as (
  update shared.quota_thau q set dot = 1, updated_at = now(), updated_by = 'chuyen_dot_cu_20261231'
  from cu where q.id = cu.id
  returning q.id
)
insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
select 'chuyen_dot_cu_20261231', 'shared.quota_thau', cu.id,
  jsonb_build_object('dot', cu.dot, 'so_luong', cu.so_luong), jsonb_build_object('dot', 1, 'so_luong', cu.so_luong)
from cu join sua on sua.id = cu.id;

do $$
begin
  if (select count(*) from app_sale.quota_chuan_hoa_log where buoc = 'chuyen_dot_cu_20261231') <> 4 then
    raise exception 'Cần chuyển đúng 4 dòng quota';
  end if;
end $$;

do $$
declare v jsonb;
begin
  v := app_sale.chay_gan_quota_hop_dong('gan_theo_thang_20261231')::jsonb;
  if v ? 'dang_chay' then raise exception 'Đang có lượt gắn quota khác chạy, thử lại sau'; end if;
end $$;

commit;
