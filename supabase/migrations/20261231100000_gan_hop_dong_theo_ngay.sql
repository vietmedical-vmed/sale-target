-- Sửa thứ tự gắn quota ↔ hợp đồng tự động. Bản cũ xếp cả hai bên theo PS trước rồi mới tới ngày; tên PS
-- trên hợp đồng thường là SO / admin nên hợp đồng ký sau có thể đứng trước, làm một hợp đồng dính nhiều đợt
-- (BV1432 Cột sống Ulrich, BV0295 NSTQ - Applied). Bản mới: quota theo tháng thầu, hợp đồng theo ngày ký, PS sau.
--
-- Liên kết sai còn làm dong_bo_dot_theo_hop_dong ghi đè tháng / hiệu lực của 3 đợt bổ sung. Trả về giá trị
-- trước lần ghi đè (log 'dot_theo_hd_phu_du') rồi mới gắn lại, vì cùng tháng thì thứ tự đúng không khôi phục được.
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
  select d.ma_khach_hang, d.khoa_sp, v.cua_so
  from shared.doi_chieu_quota_hop_dong(p_nam, p_fy_start, p_thang) d
  cross join lateral (values ('quota_1_4'::text, d.kq_quota_1_4), ('trong_nam', d.kq_trong_fy)) v(cua_so, kq)
  where v.kq = 'Khớp';
  analyze pg_temp._gan_khop;

  -- Hai bên phải xếp theo ngày trước, PS sau: ten_ps trên HĐ hay là SO / admin nên không so được với PS của quota.
  create temp table _gan_qs on commit drop as
  with tay_q as (select distinct quota_id from app_sale.quota_hop_dong where cach_gan = 'tay'),
  qs as (
    select q.quota_id, q.ma_khach_hang, q.khoa_sp, kh.cua_so, q.sl, q.dinh_muc, q.n_khoa_bo,
      sum(q.sl) over w as e
    from app_sale.quota_theo_khoa(p_nam, p_fy_start, p_thang) q
    join pg_temp._gan_khop kh on kh.ma_khach_hang = q.ma_khach_hang and kh.khoa_sp = q.khoa_sp
     and kh.cua_so = case when q.tt = 'cu' then 'quota_1_4' when q.tt = 'on' then 'trong_nam' end
    where q.quota_id not in (select quota_id from tay_q)
      and q.sl > 0
    window w as (partition by q.ma_khach_hang, q.khoa_sp, kh.cua_so
                 order by q.thang_thau nulls last, q.ps nulls last, q.loai, q.dot, q.quota_id
                 rows unbounded preceding)
  )
  select * from qs;
  analyze pg_temp._gan_qs;

  create temp table _gan_hs on commit drop as
  with tay_h as (select distinct contract_item_id from app_sale.quota_hop_dong where cach_gan = 'tay'),
  hs as (
    select h.contract_item_id, h.ma_hd, h.ma_kh, h.khoa_sp, kh.cua_so,
      case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end as sl,
      sum(case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end) over w as e
    from app_sale.hop_dong_theo_khoa(coalesce(p_fy_start, shared.dau_nam(p_nam)), p_thang) h
    join pg_temp._gan_khop kh on kh.ma_khach_hang = h.ma_kh and kh.khoa_sp = h.khoa_sp
     and kh.cua_so = case h.cua_so when 'truoc' then 'quota_1_4' when 'trong' then 'trong_nam' end
    where h.contract_item_id not in (select contract_item_id from tay_h)
      and case when kh.cua_so = 'quota_1_4' then h.sl_con_lai_dau_fy else h.so_luong end > 0
    window w as (partition by h.ma_kh, h.khoa_sp, kh.cua_so
                 order by h.ngay_ky, h.ps nulls last, h.ma_hd, h.contract_item_id
                 rows unbounded preceding)
  )
  select * from hs;
  analyze pg_temp._gan_hs;

  with cat as (
    select qs.quota_id, hs.contract_item_id, hs.ma_hd, qs.khoa_sp, qs.cua_so,
      least(qs.e, hs.e) - greatest(qs.e - qs.sl, hs.e - hs.sl) as sl_hd,
      qs.dinh_muc, qs.n_khoa_bo
    from pg_temp._gan_qs qs
    join pg_temp._gan_hs hs on hs.ma_kh = qs.ma_khach_hang and hs.khoa_sp = qs.khoa_sp and hs.cua_so = qs.cua_so
     and hs.e - hs.sl < qs.e and qs.e - qs.sl < hs.e
  )
  insert into app_sale.quota_hop_dong
    (quota_id, contract_item_id, ma_hd, khoa_sp, cua_so, sl_hd, sl_quota, cach_gan, quy_tac, nguoi_gan)
  select quota_id, contract_item_id, ma_hd, khoa_sp, cua_so, sl_hd,
    sl_hd / dinh_muc / n_khoa_bo, 'tu_dong', 'khop_sl_' || cua_so, 'gan_quota_hop_dong_tu_dong'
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
  select d.id, to_jsonb(d) as truoc, l.truoc as goc
  from (values ('BV1432', 'Cột sống Ulrich', 2), ('BV1432', 'Cột sống Ulrich', 3), ('BV0295', 'NSTQ - Applied', 1))
    as x(kh, grp, dot)
  join shared.dot_thau d on d.nam_tai_chinh = 'FY26' and d.ma_khach_hang = x.kh and d.nhom_san_pham = x.grp
   and d.loai = 'bo_sung' and d.dot = x.dot and d.updated_by = 'hop_dong_phu_du'
  cross join lateral (
    select g.truoc from app_sale.quota_chuan_hoa_log g
    where g.buoc = 'dot_theo_hd_phu_du' and g.bang = 'shared.dot_thau' and g.ban_ghi_id = d.id
    order by g.id desc limit 1
  ) l
),
sua as (
  update shared.dot_thau d set thang_thau = cu.goc->>'thang_thau', thoi_gian = (cu.goc->>'thoi_gian')::numeric,
    nguon = cu.goc->>'nguon', updated_by = cu.goc->>'updated_by', updated_at = now()
  from cu where d.id = cu.id
  returning d.id, to_jsonb(d) as sau
)
insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
select 'tra_thang_dot_20261231', 'shared.dot_thau', cu.id, cu.truoc, sua.sau
from cu join sua on sua.id = cu.id;

do $$
begin
  if (select count(*) from app_sale.quota_chuan_hoa_log where buoc = 'tra_thang_dot_20261231') <> 3 then
    raise exception 'Cần trả tháng đúng 3 đợt';
  end if;
end $$;

do $$
declare v jsonb;
begin
  v := app_sale.chay_gan_quota_hop_dong('sua_thu_tu_gan_20261231')::jsonb;
  if v ? 'dang_chay' then raise exception 'Đang có lượt gắn quota khác chạy, thử lại sau'; end if;
end $$;

commit;
