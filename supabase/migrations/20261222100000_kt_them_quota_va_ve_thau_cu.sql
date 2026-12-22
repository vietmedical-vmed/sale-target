-- Tab "Kiểm tra thông tin thầu", bước quota ↔ hợp đồng: 2 thao tác còn thiếu.
-- 1. "Có HĐ, thiếu quota": thêm quota theo dòng HĐ
--      app_sale.ung_vien_quota_theo_khoa  sản phẩm (kế hoạch / danh mục) ứng với khoá HĐ của 1 KH
--      app_sale.them_quota_theo_hop_dong  ghi quota vào đợt theo HĐ
-- 2. "Nhầm loại 1.4 ↔ chính": chiều còn thiếu, thầu chính / bổ sung → thầu cũ (HĐ ký trước năm TC)
--      app_sale.chuyen_quota_ve_thau_cu   (chiều 1.4 → chính đã có: chuyen_quota_theo_hop_dong)
-- Dùng chung app_sale.dot_dich_theo_hop_dong để chọn / tạo đợt đích.
-- Mọi thay đổi ghi app_sale.quota_chuan_hoa_log (buoc 'app_them_quota_theo_hd', 'app_chuyen_chinh_ve_1_4').
-- Rollback: supabase/rollbacks/20261222100000_kt_them_quota_va_ve_thau_cu_ROLLBACK.sql

-- ---------- đợt đích theo HĐ ----------
-- p_dot có giá trị: đợt có sẵn. Để trống: thầu cũ dùng lại đợt đã gắn đúng HĐ này nếu có, còn lại
-- tạo đợt mới (tháng = tháng ký, HL = tháng ký tới tháng hết hạn, tính cả hai đầu).
-- Thầu cũ đợt 2 trở đi chỉ admin được tạo (p_tao_dot_cu), như bảng nhập quota.
create or replace function app_sale.dot_dich_theo_hop_dong(
  p_nam text, p_ps text, p_kh text, p_nhom text, p_bu text, p_mien text, p_loai text, p_dot integer,
  p_ma_hd text, p_ngay_ky date, p_thoi_han date, p_thang text, p_hieu_luc numeric,
  p_tao_dot_cu boolean, p_buoc text, p_nguoi text)
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
as $function$
declare
  d shared.dot_thau;
  v_hien text;
  v_dot int;
  v_thang text;
  v_hl numeric;
begin
  v_hien := coalesce((select value #>> '{}' from shared.app_config where key = 'current_month'),
                     to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM'));
  if p_dot is null and p_loai = 'cu' then
    select x.dot into v_dot from (
      select t.dot from shared.dot_thau t
      where t.nam_tai_chinh = p_nam and t.ps = p_ps and t.ma_khach_hang = p_kh
        and t.nhom_san_pham = p_nhom and t.loai = 'cu' and t.trang_thai = 'chinh_thuc'
        and t.nguon = 'hop_dong:' || p_ma_hd
      union
      select q.dot from shared.quota_thau q join app_sale.quota_hop_dong l on l.quota_id = q.id
      where q.nam_tai_chinh = p_nam and q.ps = p_ps and q.ma_khach_hang = p_kh
        and q.nhom_san_pham = p_nhom and q.loai = 'cu' and l.ma_hd = p_ma_hd
    ) x order by x.dot limit 1;
  else
    v_dot := p_dot;
  end if;

  if v_dot is not null then
    select * into d from shared.dot_thau t
    where t.nam_tai_chinh = p_nam and t.ps = p_ps and t.ma_khach_hang = p_kh
      and t.nhom_san_pham = p_nhom and t.loai = p_loai and t.dot = v_dot and t.trang_thai = 'chinh_thuc';
    if found then
      if p_loai <> 'cu' then
        if coalesce(d.thang_thau, '') !~ '^\d{4}-\d{2}$' or d.thoi_gian is null then
          raise exception 'dot_dich_thieu_thang_hoac_hieu_luc';
        end if;
        if d.thang_thau > v_hien then raise exception 'dot_dich_chua_toi_thang_thau'; end if;
      end if;
      return json_build_object('dot', d.dot, 'thang', d.thang_thau, 'hieuLuc', d.thoi_gian, 'taoDotMoi', false);
    end if;
    if p_dot is not null then raise exception 'khong_tim_thay_dot_dich'; end if;
  end if;

  v_thang := coalesce(nullif(btrim(p_thang), ''), to_char(p_ngay_ky, 'YYYY-MM'));
  v_hl := coalesce(p_hieu_luc,
    case when p_thoi_han > p_ngay_ky then
      (extract(year from p_thoi_han) * 12 + extract(month from p_thoi_han))
      - (extract(year from p_ngay_ky) * 12 + extract(month from p_ngay_ky)) + 1 end);
  if coalesce(v_thang, '') !~ '^\d{4}-(0[1-9]|1[0-2])$' then raise exception 'thang_khong_hop_le'; end if;
  if v_thang > v_hien then raise exception 'thang_moi_chua_toi: %', v_thang; end if;
  if v_hl is null or v_hl <> trunc(v_hl) or v_hl not between 1 and 120 then
    raise exception 'hieu_luc_khong_hop_le';
  end if;
  select coalesce(max(x.dot), 0) + 1 into v_dot from (
    select t.dot from shared.dot_thau t
    where t.nam_tai_chinh = p_nam and t.ps = p_ps and t.ma_khach_hang = p_kh
      and t.nhom_san_pham = p_nhom and t.loai = p_loai
    union all
    select q.dot from shared.quota_thau q
    where q.nam_tai_chinh = p_nam and q.ps = p_ps and q.ma_khach_hang = p_kh
      and q.nhom_san_pham = p_nhom and q.loai = p_loai
  ) x;
  if p_loai = 'cu' and v_dot > 1 and not coalesce(p_tao_dot_cu, false) then
    raise exception 'chi_admin_them_dot_cu';
  end if;
  -- updated_by = người thao tác: job tự điền đợt thầu cũ giữ nguyên tháng / HL này.
  insert into shared.dot_thau
    (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, loai, dot, thang_thau, thoi_gian, bu, mien,
     trang_thai, nguon, updated_at, updated_by)
  values (p_nam, p_ps, p_kh, p_nhom, p_loai, v_dot, v_thang, v_hl, p_bu, p_mien, 'chinh_thuc',
          case when p_loai = 'cu' then 'hop_dong:' || p_ma_hd else p_buoc end, now(), coalesce(p_nguoi, p_buoc))
  returning * into d;
  insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
  values (p_buoc, 'dot_thau', d.id, null, to_jsonb(d));
  return json_build_object('dot', d.dot, 'thang', d.thang_thau, 'hieuLuc', d.thoi_gian, 'taoDotMoi', true);
end;
$function$;

-- ---------- ứng viên sản phẩm ----------
-- Chỉ PS × nhóm SP đang có kế hoạch ở KH (quota nhóm khác không hiện được trên lưới).
-- nguon 'ke_hoach': sản phẩm có dòng kế hoạch, kèm đơn giá kế hoạch.
-- nguon 'danh_muc': chưa có kế hoạch, lấy tên / bộ từ danh mục; đơn giá người dùng chọn.
create or replace function app_sale.ung_vien_quota_theo_khoa(
  p_ma_kh text, p_khoa text, p_nam text default 'FY26')
returns table(nguon text, ps text, nhom text, bo_vat_tu text, san_pham text, ma_san_pham text,
              don_gia numeric, bu text, mien text, khach_hang text)
language sql
stable
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
with k as materialized (select v.nut, v.khoa from app_sale.v_khoa_so_sanh_sp v),
nut as (
  select k.nut from k where k.khoa = p_khoa and left(k.nut, 2) in ('S:', 'B:')
  union
  select a.nut_tu from app_sale.khoa_sp_alias a left join k on k.nut = a.nut_den
  where (a.ma_kh = p_ma_kh or a.ma_kh is null) and coalesce(k.khoa, a.nut_den) = p_khoa
    and left(a.nut_tu, 2) in ('S:', 'B:')
),
st as materialized (
  select s.ps, s.nhom_san_pham as nhom, coalesce(s.bo_vat_tu, '') as bo_vat_tu, s.san_pham,
    btrim(s.ma_san_pham) as ma, coalesce(s.don_gia, 0) as don_gia,
    min(s.bu) as bu, min(s.mien) as mien, min(s.khach_hang) as khach_hang
  from shared.sale_target s
  where s.nam_tai_chinh = p_nam and s.ma_khach_hang = p_ma_kh and s.bu is distinct from 'test'
  group by 1, 2, 3, 4, 5, 6
),
nhom_ps as (
  select st.ps, st.nhom, min(st.bu) as bu, min(st.mien) as mien, min(st.khach_hang) as khach_hang
  from st group by 1, 2
),
kh as (
  select st.* from st
  where exists (select 1 from nut where nut.nut in ('S:' || st.ma, 'B:' || st.ma))
),
dm as (
  select distinct btrim(m.nhom_san_pham) as nhom, m.bo_vat_tu, m.san_pham, btrim(m.ma_san_pham) as ma
  from shared.dm_bo_vat_tu_mapping m join nut on nut.nut = 'S:' || btrim(m.ma_san_pham)
  where m.bo_vat_tu like 'Vật tư riêng lẻ%'
  union
  select btrim(b.nhom_san_pham), b.bo_vat_tu, b.bo_vat_tu, btrim(b.ma_bo_vat_tu)
  from shared.dm_bo_vat_tu b join nut on nut.nut = 'B:' || btrim(b.ma_bo_vat_tu)
  union
  select btrim(v.nhom_san_pham), 'Vật tư riêng lẻ - ' || btrim(v.nhom_san_pham), v.san_pham, btrim(v.ma_san_pham)
  from shared.dm_vat_tu v join nut on nut.nut = 'S:' || btrim(v.ma_san_pham)
  where not exists (
    select 1 from shared.dm_bo_vat_tu_mapping m
    where btrim(m.ma_san_pham) = btrim(v.ma_san_pham) and btrim(m.nhom_san_pham) = btrim(v.nhom_san_pham)
      and m.bo_vat_tu like 'Vật tư riêng lẻ%')
)
select 'ke_hoach', kh.ps, kh.nhom, kh.bo_vat_tu, kh.san_pham, kh.ma, kh.don_gia, kh.bu, kh.mien, kh.khach_hang
from kh
union all
select 'danh_muc', n.ps, n.nhom, dm.bo_vat_tu, dm.san_pham, dm.ma, null, n.bu, n.mien, n.khach_hang
from dm join nhom_ps n on n.nhom = dm.nhom
where coalesce(dm.san_pham, '') <> ''
  and not exists (
    select 1 from kh where kh.ps = n.ps and kh.nhom = n.nhom and kh.bo_vat_tu = dm.bo_vat_tu
      and kh.san_pham = dm.san_pham)
order by 1 desc, 2, 3, 5, 7;
$function$;

-- ---------- thêm quota theo dòng HĐ ----------
create or replace function app_sale.them_quota_theo_hop_dong(
  p_contract_item_id integer, p_khoa text, p_ps text, p_nhom text, p_bo_vat_tu text, p_san_pham text,
  p_don_gia numeric, p_sl numeric, p_loai text, p_dot integer, p_thang text, p_hieu_luc numeric,
  p_tao_dot_cu boolean, p_groups text[], p_nguoi text, p_nam text default 'FY26')
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
declare
  b constant text := 'app_them_quota_theo_hd';
  h record;
  uv record;
  dich json;
  cu shared.quota_thau;
  moi shared.quota_thau;
  v_gia numeric := round(p_don_gia);
  v_max numeric;
begin
  if p_loai is null or p_loai not in ('cu', 'chinh', 'bo_sung') then raise exception 'loai_dich_khong_hop_le'; end if;
  if p_sl is null or p_sl <= 0 then raise exception 'sl_khong_hop_le'; end if;
  if v_gia is null or v_gia <= 0 then raise exception 'don_gia_khong_hop_le'; end if;
  if p_groups is not null and not (p_nhom = any (p_groups)) then raise exception 'ngoai_pham_vi_nhom'; end if;

  select * into h from app_sale.hop_dong_theo_khoa() x
  where x.contract_item_id = p_contract_item_id and x.khoa_sp = p_khoa limit 1;
  if not found then raise exception 'khong_tim_thay_dong_hd'; end if;
  if h.cua_so = 'truoc' and p_loai <> 'cu' then raise exception 'hd_khong_ky_trong_nam'; end if;
  if h.cua_so = 'trong' and p_loai = 'cu' then raise exception 'hd_khong_ky_truoc_nam'; end if;
  if h.cua_so is null then raise exception 'hd_ngoai_cua_so'; end if;
  v_max := case when h.cua_so = 'truoc' then h.sl_con_lai_dau_fy else h.so_luong end;
  if p_sl > coalesce(v_max, 0) then raise exception 'sl_vuot_hop_dong: tối đa %', coalesce(v_max, 0); end if;

  select * into uv from app_sale.ung_vien_quota_theo_khoa(h.ma_kh, p_khoa, p_nam) u
  where u.ps = p_ps and u.nhom = p_nhom and u.bo_vat_tu = p_bo_vat_tu and u.san_pham = p_san_pham limit 1;
  if not found then raise exception 'san_pham_khong_thuoc_khoa'; end if;

  dich := app_sale.dot_dich_theo_hop_dong(p_nam, p_ps, h.ma_kh, p_nhom, uv.bu, uv.mien, p_loai, p_dot,
    h.ma_hd, h.ngay_ky, h.thoi_han, p_thang, p_hieu_luc, p_tao_dot_cu, b, p_nguoi);

  select * into cu from shared.quota_thau q
  where q.nam_tai_chinh = p_nam and q.ps = p_ps and q.ma_khach_hang = h.ma_kh and q.nhom_san_pham = p_nhom
    and q.bo_vat_tu = p_bo_vat_tu and q.san_pham = p_san_pham and q.don_gia = v_gia
    and q.loai = p_loai and q.dot = (dich->>'dot')::int
  for update;
  if found then
    if cu.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;
    update shared.quota_thau set so_luong = so_luong + p_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
    where id = cu.id returning * into moi;
  else
    insert into shared.quota_thau
      (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu, san_pham, don_gia, loai, dot,
       so_luong, bu, mien, khach_hang, updated_by, trang_thai, nguon, ma_san_pham)
    values (p_nam, p_ps, h.ma_kh, p_nhom, p_bo_vat_tu, p_san_pham, v_gia, p_loai, (dich->>'dot')::int,
            p_sl, uv.bu, uv.mien, uv.khach_hang, coalesce(p_nguoi, b), 'chinh_thuc', b, uv.ma_san_pham)
    returning * into moi;
  end if;
  insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
  values (b, 'quota_thau', moi.id, case when cu.id is not null then to_jsonb(cu) end, to_jsonb(moi));

  -- Trigger có thể đổi mã SP theo kế hoạch; quota vừa ghi phải rơi đúng khoá HĐ, không thì huỷ cả lần ghi.
  if not exists (
    select 1 from app_sale.quota_theo_khoa(p_nam) q
    where q.quota_id = moi.id and q.khoa_sp = p_khoa and not q.bung) then
    raise exception 'quota_khong_khop_khoa';
  end if;
  return json_build_object('quotaId', moi.id, 'loai', p_loai, 'dot', (dich->>'dot')::int, 'thang', dich->>'thang',
    'hieuLuc', (dich->>'hieuLuc')::numeric, 'taoDotMoi', (dich->>'taoDotMoi')::boolean,
    'sl', p_sl, 'congVaoDongCu', cu.id is not null);
end;
$function$;

-- ---------- thầu chính / bổ sung → thầu cũ ----------
-- Tổng quota giữ nguyên, chỉ đổi loại. HĐ phải ký trước năm TC và còn hiệu lực đầu năm.
create or replace function app_sale.chuyen_quota_ve_thau_cu(
  p_quota_id bigint, p_contract_item_id integer, p_khoa text, p_sl numeric, p_dot integer,
  p_thang text, p_hieu_luc numeric, p_tao_dot_cu boolean, p_groups text[], p_nguoi text)
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
declare
  b constant text := 'app_chuyen_chinh_ve_1_4';
  src shared.quota_thau;
  dst shared.quota_thau;
  moi shared.quota_thau;
  h record;
  dich json;
  v_dot int;
  v_bung boolean;
  v_dich_id bigint;
  v_rong boolean;
begin
  if p_sl is null or p_sl <= 0 then raise exception 'sl_khong_hop_le'; end if;
  select * into src from shared.quota_thau where id = p_quota_id for update;
  if not found then raise exception 'khong_tim_thay_quota'; end if;
  if src.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;
  if src.loai not in ('chinh', 'bo_sung') then raise exception 'quota_khong_phai_chinh_bo_sung'; end if;
  if p_groups is not null and not (src.nhom_san_pham = any (p_groups)) then raise exception 'ngoai_pham_vi_nhom'; end if;
  if p_sl > src.so_luong then raise exception 'sl_vuot_quota: còn %', src.so_luong; end if;

  select bool_or(q.bung) into v_bung from app_sale.quota_theo_khoa(src.nam_tai_chinh) q
  where q.quota_id = src.id and q.khoa_sp = p_khoa;
  if v_bung is null then raise exception 'quota_khong_thuoc_khoa'; end if;
  if v_bung then raise exception 'bo_bung_linh_kien_lam_tay'; end if;

  select * into h from app_sale.hop_dong_theo_khoa() x
  where x.contract_item_id = p_contract_item_id and x.khoa_sp = p_khoa limit 1;
  if not found then raise exception 'khong_tim_thay_dong_hd'; end if;
  if h.cua_so is distinct from 'truoc' then raise exception 'hd_khong_ky_truoc_nam'; end if;
  if h.ma_kh is distinct from src.ma_khach_hang then raise exception 'hd_khac_khach_hang'; end if;

  dich := app_sale.dot_dich_theo_hop_dong(src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham,
    src.bu, src.mien, 'cu', p_dot, h.ma_hd, h.ngay_ky, h.thoi_han, p_thang, p_hieu_luc, p_tao_dot_cu, b, p_nguoi);
  v_dot := (dich->>'dot')::int;

  select * into dst from shared.quota_thau q
  where q.nam_tai_chinh = src.nam_tai_chinh and q.ps = src.ps and q.ma_khach_hang = src.ma_khach_hang
    and q.nhom_san_pham = src.nhom_san_pham and q.bo_vat_tu is not distinct from src.bo_vat_tu
    and q.san_pham = src.san_pham and q.don_gia = src.don_gia and q.loai = 'cu' and q.dot = v_dot
  for update;
  if found and dst.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;

  if dst.id is null and src.so_luong = p_sl then
    update shared.quota_thau set loai = 'cu', dot = v_dot, updated_at = now(), updated_by = coalesce(p_nguoi, b)
    where id = src.id returning * into moi;
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    values (b, 'quota_thau', src.id, to_jsonb(src), to_jsonb(moi));
    v_dich_id := src.id;
  else
    if dst.id is not null then
      update shared.quota_thau set so_luong = so_luong + p_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
      where id = dst.id returning * into moi;
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values (b, 'quota_thau', dst.id, to_jsonb(dst), to_jsonb(moi));
    else
      insert into shared.quota_thau
        (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu, san_pham, don_gia, loai, dot,
         so_luong, bu, mien, khach_hang, updated_by, trang_thai, nguon, ma_san_pham)
      values (src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham, src.bo_vat_tu, src.san_pham,
              src.don_gia, 'cu', v_dot, p_sl, src.bu, src.mien, src.khach_hang, coalesce(p_nguoi, b),
              src.trang_thai, b, src.ma_san_pham)
      returning * into moi;
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values (b, 'quota_thau', moi.id, null, to_jsonb(moi));
    end if;
    v_dich_id := moi.id;
    if src.so_luong = p_sl then
      delete from shared.quota_thau where id = src.id;
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values (b, 'quota_thau', src.id, to_jsonb(src), null);
    else
      update shared.quota_thau set so_luong = so_luong - p_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
      where id = src.id returning * into moi;
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values (b, 'quota_thau', src.id, to_jsonb(src), to_jsonb(moi));
    end if;
  end if;

  -- Liên kết cũ của dòng nguồn ghi theo cửa sổ trong năm, không còn đúng; lần gắn tự động sau gắn lại.
  delete from app_sale.quota_hop_dong where cua_so = 'trong_nam' and quota_id in (src.id, v_dich_id);
  v_rong := not exists (
    select 1 from shared.quota_thau q
    where q.nam_tai_chinh = src.nam_tai_chinh and q.ps = src.ps and q.ma_khach_hang = src.ma_khach_hang
      and q.nhom_san_pham = src.nhom_san_pham and q.loai = src.loai and q.dot = src.dot and q.so_luong > 0);
  return json_build_object('quotaIdDich', v_dich_id, 'dot', v_dot, 'thang', dich->>'thang',
    'hieuLuc', (dich->>'hieuLuc')::numeric, 'taoDotMoi', (dich->>'taoDotMoi')::boolean, 'sl', p_sl,
    'loaiNguon', src.loai, 'dotNguon', src.dot, 'dotNguonHetQuota', v_rong);
end;
$function$;

revoke all on function app_sale.dot_dich_theo_hop_dong(text, text, text, text, text, text, text, integer, text, date, date, text, numeric, boolean, text, text) from public, anon, authenticated;
revoke all on function app_sale.ung_vien_quota_theo_khoa(text, text, text) from public, anon, authenticated;
revoke all on function app_sale.them_quota_theo_hop_dong(integer, text, text, text, text, text, numeric, numeric, text, integer, text, numeric, boolean, text[], text, text) from public, anon, authenticated;
revoke all on function app_sale.chuyen_quota_ve_thau_cu(bigint, integer, text, numeric, integer, text, numeric, boolean, text[], text) from public, anon, authenticated;
grant execute on function app_sale.dot_dich_theo_hop_dong(text, text, text, text, text, text, text, integer, text, date, date, text, numeric, boolean, text, text) to service_role;
grant execute on function app_sale.ung_vien_quota_theo_khoa(text, text, text) to service_role;
grant execute on function app_sale.them_quota_theo_hop_dong(integer, text, text, text, text, text, numeric, numeric, text, integer, text, numeric, boolean, text[], text, text) to service_role;
grant execute on function app_sale.chuyen_quota_ve_thau_cu(bigint, integer, text, numeric, integer, text, numeric, boolean, text[], text) to service_role;
