-- Nối lại liên kết gắn tay sau khi nạp lại hợp đồng (B14).
-- Mỗi lần nạp, app_contract.contract_items bị xoá hết rồi thêm lại nên mọi dòng có id mới. Liên kết tự động
-- được gắn lại từ đầu, còn liên kết tay vẫn giữ id cũ: thành mồ côi mà vẫn chặn quota đó được gắn tự động.
--   noi_lai_lien_ket_tay       : (mới) trỏ liên kết tay mồ côi sang dòng cùng hợp đồng, cùng sản phẩm.
--   gan_quota_hop_dong_tu_dong : gọi hàm trên trước khi gắn; trả thêm tay_noi_lai, tay_mo_coi.
-- Chạy file này chưa sửa dòng dữ liệu nào; liên kết được nối ở lần gắn kế tiếp (cron 01:30 hằng đêm).

begin;

-- Sản phẩm so theo khoá HIỆN TẠI của quota (khoá đại diện đổi khi danh mục đổi mã); quota bung nhiều khoá thì
-- giữ khoá đã gắn. Dòng HĐ phải còn đủ SL sau khi trừ các liên kết tay khác; ưu tiên dòng có SL đúng bằng SL gắn.
-- Không có dòng nào đủ điều kiện thì để nguyên, người dùng tự gỡ hoặc gắn lại.
create or replace function app_sale.noi_lai_lien_ket_tay(
  p_nam text default shared.nam_dang_chay(), p_fy_start date default null, p_thang text default null)
returns jsonb
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
as $function$
declare
  l record;
  v_khoa text;
  v_item int;
  v_noi int := 0;
  v_con int := 0;
begin
  drop table if exists pg_temp._tay_mc;
  create temp table _tay_mc on commit drop as
  select x.id, x.quota_id, x.ma_hd, x.khoa_sp, x.sl_hd
  from app_sale.quota_hop_dong x
  join shared.quota_thau q on q.id = x.quota_id
  where x.cach_gan = 'tay' and q.nam_tai_chinh = p_nam
    and not exists (select 1 from app_contract.contract_items i where i.id = x.contract_item_id);
  if not exists (select 1 from pg_temp._tay_mc) then
    return jsonb_build_object('noi_lai', 0, 'mo_coi', 0);
  end if;

  drop table if exists pg_temp._tay_hd;
  create temp table _tay_hd on commit drop as
  select v.contract_item_id, v.ma_hd, v.khoa_sp, v.so_luong
  from app_sale.v_hop_dong_dong v
  where v.ma_hd in (select m.ma_hd from pg_temp._tay_mc m) and v.khoa_sp is not null;

  drop table if exists pg_temp._tay_qk;
  create temp table _tay_qk on commit drop as
  select distinct k.quota_id, k.khoa_sp
  from app_sale.quota_theo_khoa(p_nam, p_fy_start, p_thang) k
  where k.quota_id in (select m.quota_id from pg_temp._tay_mc m);

  for l in select * from pg_temp._tay_mc order by id loop
    select case when bool_or(k.khoa_sp = l.khoa_sp) then l.khoa_sp when count(*) = 1 then min(k.khoa_sp) end
      into v_khoa from pg_temp._tay_qk k where k.quota_id = l.quota_id;

    select h.contract_item_id into v_item
    from pg_temp._tay_hd h
    where h.ma_hd = l.ma_hd and h.khoa_sp = v_khoa
      and h.so_luong - coalesce((select sum(t.sl_hd) from app_sale.quota_hop_dong t
                                 where t.cach_gan = 'tay' and t.contract_item_id = h.contract_item_id), 0) >= l.sl_hd
      and not exists (select 1 from app_sale.quota_hop_dong t
                      where t.quota_id = l.quota_id and t.contract_item_id = h.contract_item_id and t.khoa_sp = v_khoa)
    order by h.so_luong = l.sl_hd desc, h.so_luong, h.contract_item_id
    limit 1;

    if v_item is null then
      v_con := v_con + 1;
    else
      update app_sale.quota_hop_dong set contract_item_id = v_item, khoa_sp = v_khoa where id = l.id;
      v_noi := v_noi + 1;
    end if;
  end loop;
  return jsonb_build_object('noi_lai', v_noi, 'mo_coi', v_con);
end;
$function$;

revoke all on function app_sale.noi_lai_lien_ket_tay(text, date, text) from public, anon, authenticated;
grant execute on function app_sale.noi_lai_lien_ket_tay(text, date, text) to service_role; -- nút gắn lại trên app gọi bằng service_role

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
                 order by q.ps nulls last, q.thang_thau nulls last, q.loai, q.dot, q.quota_id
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
                 order by h.ps nulls last, h.ngay_ky, h.ma_hd, h.contract_item_id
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

notify pgrst, 'reload schema';

commit;

-- Kiểm tra: 1 hàm mới, anon và authenticated không gọi được, hàm gắn đã gọi hàm mới.
select to_regprocedure('app_sale.noi_lai_lien_ket_tay(text,date,text)') is not null as co_ham,
       has_function_privilege('anon', 'app_sale.noi_lai_lien_ket_tay(text,date,text)', 'execute') as anon,
       has_function_privilege('authenticated', 'app_sale.noi_lai_lien_ket_tay(text,date,text)', 'execute') as authenticated,
       has_function_privilege('service_role', 'app_sale.noi_lai_lien_ket_tay(text,date,text)', 'execute') as service_role,
       pg_get_functiondef('app_sale.gan_quota_hop_dong_tu_dong(text,date,text)'::regprocedure) like '%noi_lai_lien_ket_tay%' as da_goi;
