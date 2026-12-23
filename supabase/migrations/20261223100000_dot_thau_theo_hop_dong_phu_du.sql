-- Đợt thầu (cũ / chính / bổ sung) đã có hợp đồng phủ hết mọi sản phẩm có quota thì tháng thầu và
-- hiệu lực tự lấy theo hợp đồng (user chốt 23/12): tháng = tháng ký, hiệu lực = tháng ký → tháng hết
-- hạn, tính cả hai đầu. Ghi đè cả giá trị nhập tay. Chạy trong app_sale.chay_gan_quota_hop_dong
-- (cron 01:30 + nút admin). Mỗi lần đổi ghi app_sale.quota_chuan_hoa_log, buoc 'dot_theo_hd_phu_du'.
--
-- Bỏ qua (giữ giá trị cũ, app vẫn cho sửa tay): hợp đồng thiếu ngày hoặc hạn không sau ngày ký, hiệu
-- lực quá 120 tháng, tháng ký sau tháng hiện tại, ngày ký sai cửa sổ của loại thầu.
create or replace function app_sale.dong_bo_dot_theo_hop_dong(
  p_nam text default 'FY26',
  p_fy_start date default date '2026-04-01'
)
returns json
language plpgsql
set search_path = shared, app_sale, pg_temp
set statement_timeout = '60s'
as $function$
declare
  v_phu int;
  v_hop_le int;
  v_sua int;
  v_thang text := coalesce((select value #>> '{}' from shared.app_config where key = 'current_month'),
                           to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM'));
begin
  drop table if exists _dot_phu_du;
  create temp table _dot_phu_du on commit drop as
  with phu as (
    select q.ps, q.ma_khach_hang as kh, q.nhom_san_pham as grp, q.loai, q.dot
    from shared.quota_thau q
    where q.nam_tai_chinh = p_nam and q.so_luong > 0 and q.trang_thai = 'chinh_thuc'
      and q.bu is distinct from 'test'
    group by 1, 2, 3, 4, 5
    having bool_and(exists (select 1 from app_sale.quota_hop_dong x where x.quota_id = q.id))
  ),
  l as (
    select p.ps, p.kh, p.grp, p.loai, p.dot, c.ma_hd, c.ngay_ky, c.thoi_han,
      sum(x.sl_quota * q.don_gia) as tien
    from phu p
    join shared.quota_thau q on q.nam_tai_chinh = p_nam and q.ps = p.ps and q.ma_khach_hang = p.kh
     and q.nhom_san_pham = p.grp and q.loai = p.loai and q.dot = p.dot
    join app_sale.quota_hop_dong x on x.quota_id = q.id
    join app_contract.contract_contracts c on c.ma_hd = x.ma_hd
    group by 1, 2, 3, 4, 5, 6, 7, 8
  ),
  -- Nhiều hợp đồng: lấy hợp đồng có giá trị gắn lớn nhất, hoà thì ký sau (giống dien_dot_cu, nhãn HĐ).
  chon as (
    select distinct on (ps, kh, grp, loai, dot) *
    from l
    order by ps, kh, grp, loai, dot, tien desc nulls last, ngay_ky desc nulls last, ma_hd
  )
  select ps, kh, grp, loai, dot, ma_hd, to_char(ngay_ky, 'YYYY-MM') as thang,
    ((extract(year from thoi_han) * 12 + extract(month from thoi_han))
     - (extract(year from ngay_ky) * 12 + extract(month from ngay_ky)) + 1)::numeric as hl,
    coalesce(thoi_han > ngay_ky
             and to_char(ngay_ky, 'YYYY-MM') <= v_thang
             and (loai = 'cu') = (ngay_ky < p_fy_start), false) as hop_le
  from chon;
  update _dot_phu_du set hop_le = false where hl > 120;

  select count(*), count(*) filter (where hop_le) into v_phu, v_hop_le from _dot_phu_du;

  with cu as (
    select d.id, to_jsonb(d) as truoc, x.thang, x.hl, x.ma_hd
    from shared.dot_thau d
    join _dot_phu_du x on x.hop_le and x.ps = d.ps and x.kh = d.ma_khach_hang
     and x.grp = d.nhom_san_pham and x.loai = d.loai and x.dot = d.dot
    where d.nam_tai_chinh = p_nam
      and (d.thang_thau, d.thoi_gian) is distinct from (x.thang, x.hl)
  ),
  -- updated_by khác 'tu_dong_hop_dong' để dien_dot_cu_tu_hop_dong không xoá trắng khi mất liên kết.
  sua as (
    update shared.dot_thau d set thang_thau = cu.thang, thoi_gian = cu.hl,
      nguon = 'hop_dong:' || cu.ma_hd, updated_at = now(), updated_by = 'hop_dong_phu_du'
    from cu where d.id = cu.id
    returning d.id, to_jsonb(d) as sau
  )
  insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
  select 'dot_theo_hd_phu_du', 'shared.dot_thau', cu.id, cu.truoc, sua.sau
  from cu join sua on sua.id = cu.id;
  get diagnostics v_sua = row_count;

  return json_build_object('phu_du', v_phu, 'bo_qua', v_phu - v_hop_le, 'sua', v_sua);
end;
$function$;
revoke all on function app_sale.dong_bo_dot_theo_hop_dong(text, date) from public, anon, authenticated;

create or replace function app_sale.chay_gan_quota_hop_dong(p_actor text default 'cron'::text)
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
as $function$
declare
  v jsonb;
begin
  if not pg_try_advisory_xact_lock(hashtext('app_sale.gan_quota_hop_dong')) then
    return json_build_object('dang_chay', true);
  end if;
  -- Gắn lại liên kết → tách thầu cũ theo HĐ cho nhóm mới đủ điều kiện → điền tháng / HL đợt thầu cũ
  -- → đợt nào HĐ phủ hết sản phẩm thì tháng / HL lấy theo HĐ.
  v := app_sale.gan_quota_hop_dong_tu_dong()::jsonb
       || jsonb_build_object('tach_cu', app_sale.tach_dot_cu_theo_hop_dong()::jsonb);
  v := v || jsonb_build_object('dot_cu', app_sale.dien_dot_cu_tu_hop_dong()::jsonb);
  v := v || jsonb_build_object('dot_phu_du', app_sale.dong_bo_dot_theo_hop_dong()::jsonb)
       || jsonb_build_object('luc', now(), 'nguoi', p_actor);
  insert into shared.app_config (key, value, updated_at)
  values ('gan_quota_hop_dong_lan_cuoi', v, now())
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
  return v::json;
end;
$function$;
