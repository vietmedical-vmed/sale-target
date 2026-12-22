-- Xử lý hàng loạt cho bước quota ↔ hợp đồng: "Thêm quota" và "Đổi loại" nhiều việc một lần.
--   app_sale.du_lieu_khoa_hang_loat    dữ liệu để app lập bảng đề xuất (chỉ đọc)
--   app_sale.ghi_quota_theo_hop_dong   ghi một lô, mỗi việc một savepoint, trả kết quả từng việc
-- 2 hàm 1 việc (20261222100000) chuyển sang gọi chung phần ghi. dot_dich_theo_hop_dong dùng lại đợt
-- đã gắn đúng HĐ cho cả thầu chính / bổ sung, để nhiều SP của một HĐ không thành nhiều đợt.
-- Rollback: supabase/rollbacks/20261222110000_kt_xu_ly_hang_loat_ROLLBACK.sql

-- ---------- đợt đích theo HĐ ----------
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
  if p_dot is null then
    -- Đợt đã gắn đúng HĐ này: nhiều SP của một HĐ dồn về một đợt, không tạo mỗi SP một đợt.
    select t.dot into v_dot from shared.dot_thau t
    where t.nam_tai_chinh = p_nam and t.ps = p_ps and t.ma_khach_hang = p_kh
      and t.nhom_san_pham = p_nhom and t.loai = p_loai and t.trang_thai = 'chinh_thuc'
      and (p_loai = 'cu' or (t.thang_thau ~ '^\d{4}-\d{2}$' and t.thang_thau <= v_hien and t.thoi_gian > 0))
      and (t.nguon = 'hop_dong:' || p_ma_hd or exists (
        select 1 from shared.quota_thau q join app_sale.quota_hop_dong l on l.quota_id = q.id
        where q.nam_tai_chinh = p_nam and q.ps = p_ps and q.ma_khach_hang = p_kh
          and q.nhom_san_pham = p_nhom and q.loai = p_loai and q.dot = t.dot and l.ma_hd = p_ma_hd))
    order by (t.nguon = 'hop_dong:' || p_ma_hd) desc nulls last, t.dot limit 1;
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
          'hop_dong:' || p_ma_hd, now(), coalesce(p_nguoi, p_buoc))
  returning * into d;
  insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
  values (p_buoc, 'dot_thau', d.id, null, to_jsonb(d));
  return json_build_object('dot', d.dot, 'thang', d.thang_thau, 'hieuLuc', d.thoi_gian, 'taoDotMoi', true);
end;
$function$;

-- ---------- ứng viên sản phẩm cho nhiều khoá ----------
create or replace function app_sale.ung_vien_quota_nhieu_khoa(p_khoa jsonb, p_nam text default 'FY26')
returns table(ma_kh text, khoa text, nguon text, ps text, nhom text, bo_vat_tu text, san_pham text,
              ma_san_pham text, don_gia numeric, bu text, mien text, khach_hang text)
language sql
stable
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
with can as materialized (
  select distinct x->>'kh' as ma_kh, x->>'khoa' as khoa from jsonb_array_elements(p_khoa) x
),
k as materialized (select v.nut, v.khoa from app_sale.v_khoa_so_sanh_sp v),
nut as materialized (
  -- Bỏ mã có cặp nối mã (riêng KH trước, chung sau) trỏ sang khoá khác: quota_theo_khoa đếm vào khoá kia.
  select c.ma_kh, c.khoa, k.nut
  from can c join k on k.khoa = c.khoa
  left join lateral (
    select coalesce(k2.khoa, a.nut_den) as khoa
    from app_sale.khoa_sp_alias a left join k k2 on k2.nut = a.nut_den
    where a.nut_tu = k.nut and (a.ma_kh = c.ma_kh or a.ma_kh is null)
    order by a.ma_kh nulls last limit 1
  ) al on true
  where left(k.nut, 2) in ('S:', 'B:') and coalesce(al.khoa, c.khoa) = c.khoa
  union
  select c.ma_kh, c.khoa, a.nut_tu
  from app_sale.khoa_sp_alias a left join k on k.nut = a.nut_den
  join can c on c.khoa = coalesce(k.khoa, a.nut_den) and (a.ma_kh = c.ma_kh or a.ma_kh is null)
  where left(a.nut_tu, 2) in ('S:', 'B:')
),
st as materialized (
  select s.ma_khach_hang as ma_kh, s.ps, s.nhom_san_pham as nhom, coalesce(s.bo_vat_tu, '') as bo_vat_tu,
    s.san_pham, btrim(s.ma_san_pham) as ma, coalesce(s.don_gia, 0) as don_gia,
    min(s.bu) as bu, min(s.mien) as mien, min(s.khach_hang) as khach_hang
  from shared.sale_target s
  where s.nam_tai_chinh = p_nam and s.ma_khach_hang in (select ma_kh from can) and s.bu is distinct from 'test'
  group by 1, 2, 3, 4, 5, 6, 7
),
nhom_ps as (
  select st.ma_kh, st.ps, st.nhom, min(st.bu) as bu, min(st.mien) as mien, min(st.khach_hang) as khach_hang
  from st group by 1, 2, 3
),
kh as materialized (
  select distinct nut.khoa, st.* from st
  join nut on nut.ma_kh = st.ma_kh and nut.nut in ('S:' || st.ma, 'B:' || st.ma)
),
dm as (
  select distinct nut.ma_kh, nut.khoa, btrim(m.nhom_san_pham) as nhom, m.bo_vat_tu, m.san_pham, btrim(m.ma_san_pham) as ma
  from shared.dm_bo_vat_tu_mapping m join nut on nut.nut = 'S:' || btrim(m.ma_san_pham)
  where m.bo_vat_tu like 'Vật tư riêng lẻ%'
  union
  select nut.ma_kh, nut.khoa, btrim(b.nhom_san_pham), b.bo_vat_tu, b.bo_vat_tu, btrim(b.ma_bo_vat_tu)
  from shared.dm_bo_vat_tu b join nut on nut.nut = 'B:' || btrim(b.ma_bo_vat_tu)
  union
  select nut.ma_kh, nut.khoa, btrim(v.nhom_san_pham), 'Vật tư riêng lẻ - ' || btrim(v.nhom_san_pham), v.san_pham, btrim(v.ma_san_pham)
  from shared.dm_vat_tu v join nut on nut.nut = 'S:' || btrim(v.ma_san_pham)
  where not exists (
    select 1 from shared.dm_bo_vat_tu_mapping m
    where btrim(m.ma_san_pham) = btrim(v.ma_san_pham) and btrim(m.nhom_san_pham) = btrim(v.nhom_san_pham)
      and m.bo_vat_tu like 'Vật tư riêng lẻ%')
)
select kh.ma_kh, kh.khoa, 'ke_hoach', kh.ps, kh.nhom, kh.bo_vat_tu, kh.san_pham, kh.ma, kh.don_gia, kh.bu, kh.mien, kh.khach_hang
from kh
union all
select dm.ma_kh, dm.khoa, 'danh_muc', n.ps, n.nhom, dm.bo_vat_tu, dm.san_pham, dm.ma, null, n.bu, n.mien, n.khach_hang
from dm join nhom_ps n on n.ma_kh = dm.ma_kh and n.nhom = dm.nhom
where coalesce(dm.san_pham, '') <> ''
  and not exists (
    select 1 from kh where kh.ma_kh = dm.ma_kh and kh.khoa = dm.khoa and kh.ps = n.ps and kh.nhom = n.nhom
      and kh.bo_vat_tu = dm.bo_vat_tu and kh.san_pham = dm.san_pham)
order by 1, 2, 3 desc, 4, 5, 7, 9;
$function$;

-- Bản 1 khoá (popup chi tiết) gọi bản nhiều khoá.
create or replace function app_sale.ung_vien_quota_theo_khoa(
  p_ma_kh text, p_khoa text, p_nam text default 'FY26')
returns table(nguon text, ps text, nhom text, bo_vat_tu text, san_pham text, ma_san_pham text,
              don_gia numeric, bu text, mien text, khach_hang text)
language sql
stable
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
  select u.nguon, u.ps, u.nhom, u.bo_vat_tu, u.san_pham, u.ma_san_pham, u.don_gia, u.bu, u.mien, u.khach_hang
  from app_sale.ung_vien_quota_nhieu_khoa(
    jsonb_build_array(jsonb_build_object('kh', p_ma_kh, 'khoa', p_khoa)), p_nam) u;
$function$;

-- ---------- dữ liệu để lập đề xuất ----------
-- p_khoa: [{kh, khoa}]. Trả 1 phần tử / khoá: dòng quota, dòng HĐ còn trong 2 cửa sổ, sản phẩm ứng viên.
create or replace function app_sale.du_lieu_khoa_hang_loat(p_khoa jsonb, p_nam text default 'FY26')
returns json
language sql
stable
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
with can as materialized (
  select distinct x->>'kh' as kh, x->>'khoa' as khoa from jsonb_array_elements(p_khoa) x
),
q as materialized (
  select c.kh, c.khoa, json_agg(json_build_object(
    'quotaId', q.quota_id, 'ps', q.ps, 'loai', q.loai, 'dot', q.dot, 'tt', q.tt, 'nhom', q.nhom_san_pham,
    'sp', q.san_pham, 'soLuong', q.so_luong, 'donGia', q.don_gia, 'sl', q.sl, 'bung', q.bung
  ) order by q.ps, q.loai, q.dot, q.quota_id) as ds
  from can c join app_sale.quota_theo_khoa(p_nam) q on q.ma_khach_hang = c.kh and q.khoa_sp = c.khoa
  group by 1, 2
),
h as materialized (
  select c.kh, c.khoa, json_agg(json_build_object(
    'itemId', h.contract_item_id, 'maHd', h.ma_hd, 'soHd', h.so_hd, 'ps', h.ps, 'ngayKy', h.ngay_ky,
    'thoiHan', h.thoi_han, 'cuaSo', h.cua_so, 'soLuong', h.so_luong, 'conLai', h.sl_con_lai_dau_fy,
    'donGia', round(h.thanh_tien / nullif(h.so_luong, 0))
  ) order by h.ngay_ky, h.contract_item_id) as ds
  from can c join app_sale.hop_dong_theo_khoa() h on h.ma_kh = c.kh and h.khoa_sp = c.khoa
  where h.cua_so in ('truoc', 'trong')
  group by 1, 2
),
u as materialized (
  select u.ma_kh as kh, u.khoa, json_agg(json_build_object(
    'nguon', u.nguon, 'ps', u.ps, 'nhom', u.nhom, 'bo_vat_tu', u.bo_vat_tu, 'san_pham', u.san_pham,
    'don_gia', u.don_gia)) as ds
  from app_sale.ung_vien_quota_nhieu_khoa(p_khoa, p_nam) u group by 1, 2
)
select coalesce(json_agg(json_build_object('kh', c.kh, 'khoa', c.khoa,
  'quota', coalesce(q.ds, '[]'::json), 'hopDong', coalesce(h.ds, '[]'::json), 'ungVien', coalesce(u.ds, '[]'::json))), '[]'::json)
from can c left join q using (kh, khoa) left join h using (kh, khoa) left join u using (kh, khoa);
$function$;

-- ---------- ghi nhiều việc ----------
-- p_viec: mảng, mỗi phần tử
--   {id, viec:'them',   kh, khoa, itemId, ps, nhom, boVatTu, sanPham, donGia, loai, sl, dot?, thang?, hieuLuc?, chanVuot?}
--   {id, viec:'chuyen', kh, khoa, itemId, quotaId, loai (đích), sl, dot?, thang?, hieuLuc?, chanVuot?}
-- Mỗi việc là một savepoint: việc lỗi không ghi gì và không ảnh hưởng việc khác. chanVuot = true: từ chối
-- khi SL lớn hơn phần HĐ còn thiếu quota của cửa sổ (đề xuất đã cũ, hoặc bấm ghi 2 lần).
create or replace function app_sale.ghi_quota_theo_hop_dong(
  p_viec jsonb, p_tao_dot_cu boolean, p_groups text[], p_nguoi text, p_nam text default 'FY26')
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
declare
  v jsonb;
  b text;
  h record;
  uv record;
  dich json;
  src shared.quota_thau;
  cu shared.quota_thau;
  moi shared.quota_thau;
  v_cua text;
  v_loai text;
  v_sl numeric;
  v_gia numeric;
  v_thieu numeric;
  v_dot int;
  v_bung boolean;
  v_het boolean;
  v_kq jsonb := '[]'::jsonb;
  v_moi jsonb := '[]'::jsonb;
  v_sai text;
begin
  -- Các hàm đối chiếu quét toàn bộ HĐ / quota: chỉ chạy một lần cho cả lô.
  drop table if exists _gq_hd, _gq_q, _gq_uv, _gq_thieu;
  create temp table _gq_hd on commit drop as
    select x.* from app_sale.hop_dong_theo_khoa() x
    where (x.ma_kh, x.khoa_sp) in (select e->>'kh', e->>'khoa' from jsonb_array_elements(p_viec) e);
  create temp table _gq_q on commit drop as
    select x.* from app_sale.quota_theo_khoa(p_nam) x
    where (x.ma_khach_hang, x.khoa_sp) in (select e->>'kh', e->>'khoa' from jsonb_array_elements(p_viec) e);
  create temp table _gq_uv on commit drop as
    select x.* from app_sale.ung_vien_quota_nhieu_khoa(
      (select coalesce(jsonb_agg(e), '[]'::jsonb) from jsonb_array_elements(p_viec) e where e->>'viec' = 'them'), p_nam) x;
  create temp table _gq_thieu on commit drop as
    select t.ma_kh, t.khoa_sp, t.cua_so,
      t.sl - coalesce((select sum(q.sl) from _gq_q q where q.ma_khach_hang = t.ma_kh and q.khoa_sp = t.khoa_sp
                       and q.tt = case t.cua_so when 'truoc' then 'cu' else 'on' end), 0) as sl
    from (select x.ma_kh, x.khoa_sp, x.cua_so,
            sum(case x.cua_so when 'truoc' then x.sl_con_lai_dau_fy else x.so_luong end) as sl
          from _gq_hd x where x.cua_so in ('truoc', 'trong') group by 1, 2, 3) t;

  for v in select e from jsonb_array_elements(p_viec) e loop
    begin
      v_loai := v->>'loai';
      v_sl := (v->>'sl')::numeric;
      src := null; cu := null; moi := null; v_het := false;
      if v_loai is null or v_loai not in ('cu', 'chinh', 'bo_sung') then raise exception 'loai_dich_khong_hop_le'; end if;
      if v_sl is null or v_sl <= 0 then raise exception 'sl_khong_hop_le'; end if;
      v_cua := case v_loai when 'cu' then 'truoc' else 'trong' end;

      select * into h from _gq_hd x
      where x.contract_item_id = (v->>'itemId')::int and x.ma_kh = v->>'kh' and x.khoa_sp = v->>'khoa' limit 1;
      if not found then raise exception 'khong_tim_thay_dong_hd'; end if;
      if h.cua_so is distinct from v_cua then
        raise exception '%', case v_cua when 'truoc' then 'hd_khong_ky_truoc_nam' else 'hd_khong_ky_trong_nam' end;
      end if;
      select t.sl into v_thieu from _gq_thieu t
      where t.ma_kh = h.ma_kh and t.khoa_sp = h.khoa_sp and t.cua_so = v_cua;
      if coalesce((v->>'chanVuot')::boolean, false) and v_sl > coalesce(v_thieu, 0) then
        raise exception 'hd_da_du_quota: còn thiếu %', greatest(coalesce(v_thieu, 0), 0);
      end if;

      if v->>'viec' = 'them' then
        b := 'app_them_quota_theo_hd';
        v_gia := round((v->>'donGia')::numeric);
        if v_gia is null or v_gia <= 0 then raise exception 'don_gia_khong_hop_le'; end if;
        if p_groups is not null and not (v->>'nhom' = any (p_groups)) then raise exception 'ngoai_pham_vi_nhom'; end if;
        if v_sl > coalesce(case v_cua when 'truoc' then h.sl_con_lai_dau_fy else h.so_luong end, 0) then
          raise exception 'sl_vuot_hop_dong: tối đa %', coalesce(case v_cua when 'truoc' then h.sl_con_lai_dau_fy else h.so_luong end, 0);
        end if;
        select * into uv from _gq_uv u
        where u.ma_kh = h.ma_kh and u.khoa = h.khoa_sp and u.ps = v->>'ps' and u.nhom = v->>'nhom'
          and u.bo_vat_tu = coalesce(v->>'boVatTu', '') and u.san_pham = v->>'sanPham' limit 1;
        if not found then raise exception 'san_pham_khong_thuoc_khoa'; end if;
        src.nam_tai_chinh := p_nam; src.ps := uv.ps; src.ma_khach_hang := h.ma_kh; src.nhom_san_pham := uv.nhom;
        src.bo_vat_tu := uv.bo_vat_tu; src.san_pham := uv.san_pham; src.don_gia := v_gia;
        src.bu := uv.bu; src.mien := uv.mien; src.khach_hang := uv.khach_hang; src.ma_san_pham := uv.ma_san_pham;
      elsif v->>'viec' = 'chuyen' then
        b := case v_loai when 'cu' then 'app_chuyen_chinh_ve_1_4' else 'app_chuyen_1_4_theo_hd' end;
        select * into src from shared.quota_thau where id = (v->>'quotaId')::bigint for update;
        if not found then raise exception 'khong_tim_thay_quota'; end if;
        if src.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;
        if v_loai = 'cu' and src.loai not in ('chinh', 'bo_sung') then raise exception 'quota_khong_phai_chinh_bo_sung'; end if;
        if v_loai <> 'cu' and src.loai <> 'cu' then raise exception 'quota_khong_phai_1_4'; end if;
        if p_groups is not null and not (src.nhom_san_pham = any (p_groups)) then raise exception 'ngoai_pham_vi_nhom'; end if;
        if v_sl > src.so_luong then raise exception 'sl_vuot_quota: còn %', src.so_luong; end if;
        select bool_or(q.bung) into v_bung from _gq_q q where q.quota_id = src.id and q.khoa_sp = h.khoa_sp;
        if v_bung is null then raise exception 'quota_khong_thuoc_khoa'; end if;
        if v_bung then raise exception 'bo_bung_linh_kien_lam_tay'; end if;
        if h.ma_kh is distinct from src.ma_khach_hang then raise exception 'hd_khac_khach_hang'; end if;
      else
        raise exception 'viec_khong_hop_le';
      end if;

      dich := app_sale.dot_dich_theo_hop_dong(src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham,
        src.bu, src.mien, v_loai, nullif(v->>'dot', '')::int, h.ma_hd, h.ngay_ky, h.thoi_han,
        v->>'thang', nullif(v->>'hieuLuc', '')::numeric, p_tao_dot_cu, b, p_nguoi);
      v_dot := (dich->>'dot')::int;

      -- Dòng đích: cộng vào dòng cùng SP × giá × đợt nếu có, không thì chuyển nguyên dòng hoặc thêm dòng.
      select * into cu from shared.quota_thau q
      where q.nam_tai_chinh = src.nam_tai_chinh and q.ps = src.ps and q.ma_khach_hang = src.ma_khach_hang
        and q.nhom_san_pham = src.nhom_san_pham and q.bo_vat_tu is not distinct from src.bo_vat_tu
        and q.san_pham = src.san_pham and q.don_gia = src.don_gia and q.loai = v_loai and q.dot = v_dot
      for update;
      if cu.id is not null and cu.trang_thai <> 'chinh_thuc' then raise exception 'quota_chua_chinh_thuc'; end if;
      if cu.id is null and src.id is not null and src.so_luong = v_sl then
        update shared.quota_thau set loai = v_loai, dot = v_dot, updated_at = now(), updated_by = coalesce(p_nguoi, b)
        where id = src.id returning * into moi;
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        values (b, 'quota_thau', src.id, to_jsonb(src), to_jsonb(moi));
      else
        if cu.id is not null then
          update shared.quota_thau set so_luong = so_luong + v_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
          where id = cu.id returning * into moi;
        else
          insert into shared.quota_thau
            (nam_tai_chinh, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu, san_pham, don_gia, loai, dot,
             so_luong, bu, mien, khach_hang, updated_by, trang_thai, nguon, ma_san_pham)
          values (src.nam_tai_chinh, src.ps, src.ma_khach_hang, src.nhom_san_pham, src.bo_vat_tu, src.san_pham,
                  src.don_gia, v_loai, v_dot, v_sl, src.bu, src.mien, src.khach_hang, coalesce(p_nguoi, b),
                  'chinh_thuc', b, src.ma_san_pham)
          returning * into moi;
        end if;
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        values (b, 'quota_thau', moi.id, case when cu.id is not null then to_jsonb(cu) end, to_jsonb(moi));
        if src.id is not null then
          if src.so_luong = v_sl then
            delete from shared.quota_thau where id = src.id;
            insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
            values (b, 'quota_thau', src.id, to_jsonb(src), null);
          else
            insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
            values (b, 'quota_thau', src.id, to_jsonb(src),
                    to_jsonb(src) || jsonb_build_object('so_luong', src.so_luong - v_sl));
            update shared.quota_thau set so_luong = so_luong - v_sl, updated_at = now(), updated_by = coalesce(p_nguoi, b)
            where id = src.id;
          end if;
        end if;
      end if;

      -- Trigger gán mã theo tên SP × giá: hai mã trùng tên, trùng giá thì có thể ra mã của khoá khác.
      if src.id is null and moi.ma_san_pham is distinct from src.ma_san_pham and not exists (
        select 1 from _gq_uv u where u.ma_kh = h.ma_kh and u.khoa = h.khoa_sp and u.ma_san_pham = moi.ma_san_pham) then
        raise exception 'quota_khong_khop_khoa: %', moi.ma_san_pham;
      end if;

      if src.id is not null then
        -- Liên kết cũ của dòng nguồn ghi theo cửa sổ cũ; lần gắn tự động sau gắn lại.
        delete from app_sale.quota_hop_dong
        where cua_so = case v_loai when 'cu' then 'trong_nam' else 'quota_1_4' end and quota_id in (src.id, moi.id);
        v_het := not exists (
          select 1 from shared.quota_thau q
          where q.nam_tai_chinh = src.nam_tai_chinh and q.ps = src.ps and q.ma_khach_hang = src.ma_khach_hang
            and q.nhom_san_pham = src.nhom_san_pham and q.loai = src.loai and q.dot = src.dot and q.so_luong > 0);
      end if;
      update _gq_thieu t set sl = t.sl - v_sl
      where t.ma_kh = h.ma_kh and t.khoa_sp = h.khoa_sp and t.cua_so = v_cua;
      v_moi := v_moi || jsonb_build_object('id', moi.id, 'khoa', h.khoa_sp);
      v_kq := v_kq || jsonb_build_array(jsonb_build_object('id', v->'id', 'ok', true, 'quotaId', moi.id,
        'loai', v_loai, 'dot', v_dot, 'thang', dich->>'thang', 'hieuLuc', dich->'hieuLuc',
        'taoDotMoi', dich->'taoDotMoi', 'sl', v_sl, 'loaiNguon', src.loai, 'dotNguon', src.dot, 'dotNguonHetQuota', v_het));
    exception
      when lock_not_available or deadlock_detected or query_canceled then raise;
      when others then
        v_kq := v_kq || jsonb_build_array(jsonb_build_object('id', v->'id', 'ok', false, 'loi', sqlerrm));
    end;
  end loop;

  -- Trigger có thể đổi mã SP theo kế hoạch: quota vừa ghi phải rơi đúng khoá HĐ, sai thì huỷ cả lô
  -- (app gửi lại từng việc để tách đúng việc lỗi).
  if jsonb_array_length(v_moi) > 0 then
    select string_agg(distinct m->>'khoa', ', ') into v_sai
    from jsonb_array_elements(v_moi) m
    join shared.quota_thau t on t.id = (m->>'id')::bigint
    where not exists (
      select 1 from app_sale.quota_theo_khoa(p_nam) q
      where q.quota_id = t.id and q.khoa_sp = m->>'khoa' and not q.bung);
    if v_sai is not null then raise exception 'quota_khong_khop_khoa: %', v_sai; end if;
  end if;
  return v_kq::json;
end;
$function$;

-- ---------- bản 1 việc (popup chi tiết) dùng chung phần ghi ----------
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
  r jsonb;
begin
  r := app_sale.ghi_quota_theo_hop_dong(jsonb_build_array(jsonb_build_object(
    'viec', 'them', 'khoa', p_khoa, 'itemId', p_contract_item_id, 'ps', p_ps, 'nhom', p_nhom,
    'kh', (select v.ma_kh from app_sale.v_hop_dong_dong v where v.contract_item_id = p_contract_item_id limit 1),
    'boVatTu', p_bo_vat_tu, 'sanPham', p_san_pham, 'donGia', p_don_gia, 'sl', p_sl, 'loai', p_loai,
    'dot', p_dot, 'thang', p_thang, 'hieuLuc', p_hieu_luc)), p_tao_dot_cu, p_groups, p_nguoi, p_nam)::jsonb -> 0;
  if not (r->>'ok')::boolean then raise exception '%', r->>'loi'; end if;
  return r::json;
end;
$function$;

create or replace function app_sale.chuyen_quota_ve_thau_cu(
  p_quota_id bigint, p_contract_item_id integer, p_khoa text, p_sl numeric, p_dot integer,
  p_thang text, p_hieu_luc numeric, p_tao_dot_cu boolean, p_groups text[], p_nguoi text)
returns json
language plpgsql
set search_path to 'shared', 'app_sale', 'pg_temp'
set statement_timeout to '60s'
as $function$
declare
  r jsonb;
  q shared.quota_thau;
begin
  select * into q from shared.quota_thau where id = p_quota_id;
  if not found then raise exception 'khong_tim_thay_quota'; end if;
  r := app_sale.ghi_quota_theo_hop_dong(jsonb_build_array(jsonb_build_object(
    'viec', 'chuyen', 'kh', q.ma_khach_hang, 'khoa', p_khoa, 'itemId', p_contract_item_id, 'quotaId', p_quota_id,
    'loai', 'cu', 'sl', p_sl, 'dot', p_dot, 'thang', p_thang, 'hieuLuc', p_hieu_luc)),
    p_tao_dot_cu, p_groups, p_nguoi, q.nam_tai_chinh)::jsonb -> 0;
  if not (r->>'ok')::boolean then raise exception '%', r->>'loi'; end if;
  return r::json;
end;
$function$;

revoke all on function app_sale.ung_vien_quota_nhieu_khoa(jsonb, text) from public, anon, authenticated;
revoke all on function app_sale.du_lieu_khoa_hang_loat(jsonb, text) from public, anon, authenticated;
revoke all on function app_sale.ghi_quota_theo_hop_dong(jsonb, boolean, text[], text, text) from public, anon, authenticated;
grant execute on function app_sale.ung_vien_quota_nhieu_khoa(jsonb, text) to service_role;
grant execute on function app_sale.du_lieu_khoa_hang_loat(jsonb, text) to service_role;
grant execute on function app_sale.ghi_quota_theo_hop_dong(jsonb, boolean, text[], text, text) to service_role;
