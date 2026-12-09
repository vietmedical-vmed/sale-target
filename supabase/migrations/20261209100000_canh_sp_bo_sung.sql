-- Cặp nối mã SP ↔ mã chung HĐ bổ sung, giữ ngoài danh mục dùng chung (09/12/2026).
--
-- Vì sao: shared.dm_vat_tu / dm_bo_vat_tu bị nạp lại toàn bộ khi danh mục cập nhật. 69 dòng V2
-- (20261118140000_v2_lech_ma) chèn vào danh mục đã mất, nên các khoá như BV0414 2703vis ↔
-- MC.UO.CT1.051 không còn liên kết HĐ và bước tách thầu cũ dời quota về đợt "chưa khớp HĐ".
--
-- 1. Bảng app_sale.canh_sp_bo_sung (nut_sp 'S:'/'B:', nut_hd 'C:'): nạp lại 31 cặp có mã SP từ log
--    V2 (bỏ 38 dòng CCDC 'Chưa có' — không tạo cặp nối).
-- 2. app_sale.v_khoa_so_sanh_sp đọc thêm bảng này. Danh mục thắng: cặp bổ sung chỉ có hiệu lực
--    khi mã chung chưa có trong danh mục (dm_vat_tu với mã SP thật, hoặc dm_bo_vat_tu).
-- 3. app_sale.v_canh_sp_bo_sung_kiem_tra: trạng thái từng cặp so với danh mục hiện tại —
--    hieu_luc / thua (danh mục đã có đúng cặp) / xung_dot (danh mục gán mã chung cho SP khác) /
--    mo_coi (mã SP không còn trong danh mục lẫn quota).
-- 4. app_sale.chi_tiet_khoa_hop_dong: cột mã chung / mã SP trong popup đọc thêm bảng này.
-- 5. app_sale.tach_dot_cu_theo_hop_dong: bỏ qua nhóm đã từng tách (người dùng dồn tay về đợt 1).
-- Không có trigger trên danh mục (user chốt 09/12). Rollback:
-- supabase/rollbacks/20261209100000_canh_sp_bo_sung_ROLLBACK.sql
BEGIN;

create table if not exists app_sale.canh_sp_bo_sung (
  id bigint generated always as identity primary key,
  nut_sp text not null check (nut_sp ~ '^[SB]:.+'),
  nut_hd text not null check (nut_hd ~ '^C:.+'),
  ghi_chu text,
  nguon text not null default 'tay',
  tao_luc timestamptz not null default now(),
  tao_boi text,
  unique (nut_sp, nut_hd)
);
create index if not exists canh_sp_bo_sung_nut_hd on app_sale.canh_sp_bo_sung (nut_hd);
alter table app_sale.canh_sp_bo_sung enable row level security;
revoke all on app_sale.canh_sp_bo_sung from public, anon, authenticated;
grant select, insert, update, delete on app_sale.canh_sp_bo_sung to service_role;

insert into app_sale.canh_sp_bo_sung (nut_sp, nut_hd, ghi_chu, nguon, tao_boi)
select distinct
  case when l.bang = 'dm_bo_vat_tu' then 'B:' || btrim(l.sau->>'ma_bo_vat_tu')
       else 'S:' || btrim(l.sau->>'ma_san_pham') end,
  'C:' || btrim(l.sau->>'ma_chung'),
  'V2 18/11: ' || coalesce(l.sau->>'ten_vat_tu', l.sau->>'bo_vat_tu', ''),
  'v2_lech_ma_20261118', 'migration'
from app_sale.quota_chuan_hoa_log l
where l.buoc = 'v2_lech_ma_20261118' and l.bang in ('dm_vat_tu', 'dm_bo_vat_tu') and l.truoc is null
  and coalesce(btrim(coalesce(l.sau->>'ma_san_pham', l.sau->>'ma_bo_vat_tu')), '') not in ('', 'Chưa có')
  and coalesce(btrim(l.sau->>'ma_chung'), '') not in ('', 'Chưa có')
on conflict (nut_sp, nut_hd) do nothing;

create or replace view app_sale.v_khoa_so_sanh_sp as
with recursive canh(a, b) as (
  select 'S:' || trim(ma_san_pham), 'C:' || trim(ma_chung)
  from shared.dm_vat_tu
  where coalesce(trim(ma_san_pham), '') not in ('', 'Chưa có')
    and coalesce(trim(ma_chung), '') not in ('', 'Chưa có')
  union
  select 'B:' || trim(ma_bo_vat_tu), 'C:' || trim(ma_chung)
  from shared.dm_bo_vat_tu
  where coalesce(trim(ma_bo_vat_tu), '') not in ('', 'Chưa có')
    and coalesce(trim(ma_chung), '') not in ('', 'Chưa có')
  union
  select 'S:' || trim(m.ma_san_pham), 'T:' || m.ma_bo_vat_tu || '|' || m.nhom_thay_the
  from shared.dm_bo_vat_tu_mapping m
  join shared.dm_bo_vat_tu b using (ma_bo_vat_tu)
  where coalesce(trim(b.ma_chung), '') in ('', 'Chưa có')
    and nullif(trim(m.nhom_thay_the), '') is not null
    and coalesce(trim(m.ma_san_pham), '') not in ('', 'Chưa có')
  union
  -- cặp bổ sung (ngoài danh mục): chỉ khi danh mục chưa có mã chung này
  select c.nut_sp, c.nut_hd
  from app_sale.canh_sp_bo_sung c
  where not exists (
      select 1 from shared.dm_vat_tu v
      where trim(v.ma_chung) = substr(c.nut_hd, 3)
        and coalesce(trim(v.ma_san_pham), '') not in ('', 'Chưa có'))
    and not exists (
      select 1 from shared.dm_bo_vat_tu b
      where trim(b.ma_chung) = substr(c.nut_hd, 3)
        and coalesce(trim(b.ma_bo_vat_tu), '') not in ('', 'Chưa có'))
),
g(a, b) as (
  select a, b from canh
  union
  select b, a from canh
),
r(nut, toi) as (
  select a, a from g
  union
  select r.nut, g.b from r join g on g.a = r.toi
)
select nut, min(toi) as khoa
from r
group by nut;

create or replace view app_sale.v_canh_sp_bo_sung_kiem_tra as
with c as (
  select c.*, substr(c.nut_sp, 1, 1) as loai_sp, substr(c.nut_sp, 3) as ma_sp, substr(c.nut_hd, 3) as ma_chung
  from app_sale.canh_sp_bo_sung c
),
dm as (
  select c.id,
    (select string_agg(distinct x.sp, ' | ' order by x.sp) from (
       select 'S:' || trim(v.ma_san_pham) as sp from shared.dm_vat_tu v
       where trim(v.ma_chung) = c.ma_chung and coalesce(trim(v.ma_san_pham), '') not in ('', 'Chưa có')
       union
       select 'B:' || trim(b.ma_bo_vat_tu) from shared.dm_bo_vat_tu b
       where trim(b.ma_chung) = c.ma_chung and coalesce(trim(b.ma_bo_vat_tu), '') not in ('', 'Chưa có')
     ) x) as danh_muc_sp,
    case when c.loai_sp = 'S' then exists (select 1 from shared.dm_vat_tu v where trim(v.ma_san_pham) = c.ma_sp)
         else exists (select 1 from shared.dm_bo_vat_tu b where trim(b.ma_bo_vat_tu) = c.ma_sp) end as sp_trong_danh_muc,
    exists (select 1 from shared.quota_thau q where trim(q.ma_san_pham) = c.ma_sp) as sp_trong_quota,
    exists (select 1 from app_contract.contract_items i where trim(i.ma_chung) = c.ma_chung) as ma_chung_trong_hd
  from c
)
select c.id, c.nut_sp, c.nut_hd, c.ma_sp, c.ma_chung, c.ghi_chu, c.nguon, c.tao_luc, c.tao_boi,
  dm.danh_muc_sp, dm.sp_trong_danh_muc, dm.sp_trong_quota, dm.ma_chung_trong_hd,
  case
    when dm.danh_muc_sp is not null and c.nut_sp = any (string_to_array(dm.danh_muc_sp, ' | ')) then 'thua'
    when dm.danh_muc_sp is not null then 'xung_dot'
    when not dm.sp_trong_danh_muc and not dm.sp_trong_quota then 'mo_coi'
    else 'hieu_luc'
  end as trang_thai
from c join dm on dm.id = c.id;
revoke all on app_sale.v_canh_sp_bo_sung_kiem_tra from public, anon, authenticated;
grant select on app_sale.v_canh_sp_bo_sung_kiem_tra to service_role;

CREATE OR REPLACE FUNCTION app_sale.chi_tiet_khoa_hop_dong(p_ma_kh text, p_khoa text, p_nam text DEFAULT 'FY26'::text)
 RETURNS json
 LANGUAGE sql
 STABLE
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
with q as (
  select * from app_sale.quota_theo_khoa(p_nam) q
  where q.ma_khach_hang = p_ma_kh and q.khoa_sp = p_khoa
),
h as (
  select h.*, v.ten_hang_hoa, v.don_gia, v.so_bao_gia, v.so_goi_thau
  from app_sale.hop_dong_theo_khoa() h
  left join app_sale.v_hop_dong_dong v on v.contract_item_id = h.contract_item_id
  where h.ma_kh = p_ma_kh and h.khoa_sp = p_khoa
),
l as (
  select x.* from app_sale.quota_hop_dong x
  where x.khoa_sp = p_khoa
    and (x.quota_id in (select quota_id from q) or x.contract_item_id in (select contract_item_id from h))
)
select json_build_object(
  'quota', (select coalesce(json_agg(json_build_object(
      'quotaId', q.quota_id, 'ps', q.ps, 'loai', q.loai, 'dot', q.dot, 'thang', q.thang_thau,
      'tt', q.tt, 'nhom', q.nhom_san_pham, 'sp', q.san_pham, 'maSp', q.ma_san_pham,
      'maChung', (select string_agg(distinct x.m, ' | ' order by x.m) from (
          select btrim(v.ma_chung) as m from shared.dm_vat_tu v
          where btrim(v.ma_san_pham) = btrim(q.ma_san_pham)
          union
          select btrim(b.ma_chung) from shared.dm_bo_vat_tu b
          where btrim(b.ma_bo_vat_tu) = btrim(q.ma_san_pham)
          union
          select substr(c.nut_hd, 3) from app_sale.canh_sp_bo_sung c
          where c.nut_sp in ('S:' || btrim(q.ma_san_pham), 'B:' || btrim(q.ma_san_pham))
        ) x where coalesce(x.m, '') not in ('', 'Chưa có')),
      'soLuong', q.so_luong, 'donGia', q.don_gia, 'sl', q.sl, 'bung', q.bung,
      'dinhMuc', q.dinh_muc, 'nKhoaBo', q.n_khoa_bo
    ) order by q.ps, q.thang_thau nulls last, q.loai, q.dot), '[]'::json) from q),
  'hopDong', (select coalesce(json_agg(json_build_object(
      'itemId', h.contract_item_id, 'maHd', h.ma_hd, 'soHd', h.so_hd, 'maChung', h.ma_chung,
      'maSp', (select string_agg(distinct x.m, ' | ' order by x.m) from (
          select btrim(v.ma_san_pham) as m from shared.dm_vat_tu v
          where btrim(v.ma_chung) = btrim(h.ma_chung)
          union
          select btrim(b.ma_bo_vat_tu) from shared.dm_bo_vat_tu b
          where btrim(b.ma_chung) = btrim(h.ma_chung)
          union
          select substr(c.nut_sp, 3) from app_sale.canh_sp_bo_sung c
          where c.nut_hd = 'C:' || btrim(h.ma_chung)
        ) x where coalesce(x.m, '') not in ('', 'Chưa có')),
      'ten', h.ten_hang_hoa, 'ps', h.ps, 'ngayKy', h.ngay_ky, 'thoiHan', h.thoi_han,
      'cuaSo', h.cua_so, 'soLuong', h.so_luong, 'conLai', h.sl_con_lai_dau_fy,
      'donGia', h.don_gia, 'thanhTien', h.thanh_tien,
      'soBaoGia', h.so_bao_gia, 'soGoiThau', h.so_goi_thau
    ) order by h.cua_so, h.ngay_ky, h.contract_item_id), '[]'::json) from h),
  'lienKet', (select coalesce(json_agg(json_build_object(
      'id', l.id, 'quotaId', l.quota_id, 'itemId', l.contract_item_id, 'maHd', l.ma_hd,
      'cuaSo', l.cua_so, 'slHd', l.sl_hd, 'slQuota', l.sl_quota, 'cachGan', l.cach_gan,
      'nguoi', l.nguoi_gan, 'luc', l.gan_luc
    ) order by l.id), '[]'::json) from l)
);
$function$;

CREATE OR REPLACE FUNCTION app_sale.tach_dot_cu_theo_hop_dong(p_nam text DEFAULT 'FY26'::text, p_buoc text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
AS $function$
declare
  v_buoc text := coalesce(p_buoc, 'tach_dot_cu_' || to_char(now() at time zone 'Asia/Ho_Chi_Minh', 'YYYYMMDD'));
  g record;
  p record;
  v_nhom int := 0;
  v_dong_moi int := 0;
  v_dot_moi int := 0;
  v_id bigint;
  v_n_hd int;
  v_co_con boolean;
begin
  for g in
    with q as (
      select q.* from shared.quota_thau q
      where q.nam_tai_chinh = p_nam and q.loai = 'cu' and q.trang_thai = 'chinh_thuc'
    ), nhom as (
      select q.nam_tai_chinh, q.ps, q.ma_khach_hang, q.nhom_san_pham,
        min(q.bu) as bu, min(q.mien) as mien, max(q.dot) as max_dot,
        sum(q.so_luong) as sl
      from q group by 1, 2, 3, 4
    )
    select n.* from nhom n
    where n.max_dot = 1 and n.sl > 0
      and not exists (
        select 1 from shared.dot_thau d
        where d.nam_tai_chinh = n.nam_tai_chinh and d.ps = n.ps and d.ma_khach_hang = n.ma_khach_hang
          and d.nhom_san_pham = n.nhom_san_pham and d.loai = 'cu'
          and (d.dot <> 1 or d.updated_by is distinct from 'tu_dong_hop_dong'))
      -- Nhóm đã tách một lần mà nay toàn bộ quota lại ở đợt 1 là do người dùng dồn tay:
      -- giữ nguyên, không tách lại (09/12/2026).
      and not exists (
        select 1 from app_sale.quota_chuan_hoa_log l
        where l.buoc like 'tach\_dot\_cu\_%' and l.bang = 'shared.dot_thau' and l.truoc is not null
          and l.truoc->>'nam_tai_chinh' = n.nam_tai_chinh and l.truoc->>'ps' = n.ps
          and l.truoc->>'ma_khach_hang' = n.ma_khach_hang and l.truoc->>'nhom_san_pham' = n.nhom_san_pham)
  loop
    -- Phần của từng HĐ trên từng dòng quota: SL gắn làm tròn, cộng dồn theo thứ tự ký không vượt SL quota.
    drop table if exists _tach;
    create temp table _tach on commit drop as
    with q as (
      select q.id, q.so_luong from shared.quota_thau q
      where q.nam_tai_chinh = g.nam_tai_chinh and q.ps = g.ps and q.ma_khach_hang = g.ma_khach_hang
        and q.nhom_san_pham = g.nhom_san_pham and q.loai = 'cu' and q.trang_thai = 'chinh_thuc'
        and q.so_luong > 0
    ), lk as (
      select x.quota_id, x.ma_hd, c.ngay_ky, c.thoi_han, round(sum(x.sl_quota)) as sl
      from app_sale.quota_hop_dong x
      join q on q.id = x.quota_id
      join app_contract.contract_contracts c on c.ma_hd = x.ma_hd
      where x.cua_so = 'quota_1_4' and c.ngay_ky is not null
      group by 1, 2, 3, 4
    ), cap as (
      select lk.*, q.so_luong,
        greatest(0, least(lk.sl, q.so_luong - coalesce(sum(lk.sl) over (
          partition by lk.quota_id order by lk.ngay_ky, lk.ma_hd
          rows between unbounded preceding and 1 preceding), 0))) as phan
      from lk join q on q.id = lk.quota_id
    )
    select quota_id, ma_hd, ngay_ky, thoi_han, phan from cap where phan > 0
    union all
    select q.id, null, null, null, q.so_luong - coalesce((select sum(c.phan) from cap c where c.quota_id = q.id), 0)
    from q
    where q.so_luong - coalesce((select sum(c.phan) from cap c where c.quota_id = q.id), 0) > 0;

    select count(distinct ma_hd), bool_or(ma_hd is null) into v_n_hd, v_co_con from _tach;
    v_co_con := coalesce(v_co_con, false);
    continue when v_n_hd = 0 or (v_n_hd = 1 and not v_co_con);

    -- Số đợt: HĐ theo ngày ký, phần chưa gắn sau cùng.
    alter table _tach add column dot int;
    update _tach t set dot = s.rn
    from (select ma_hd, row_number() over (order by min(ngay_ky), ma_hd) as rn
          from _tach where ma_hd is not null group by ma_hd) s
    where t.ma_hd = s.ma_hd;
    update _tach set dot = v_n_hd + 1 where ma_hd is null;

    -- Dòng quota: phần có đợt nhỏ nhất giữ dòng gốc, phần khác thành dòng mới; liên kết đi theo HĐ.
    for p in
      select t.*, row_number() over (partition by t.quota_id order by t.dot) as thu_tu
      from _tach t order by t.quota_id, t.dot
    loop
      if p.thu_tu = 1 then
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        select v_buoc, 'shared.quota_thau', q.id,
          jsonb_build_object('dot', q.dot, 'so_luong', q.so_luong),
          jsonb_build_object('dot', p.dot, 'so_luong', p.phan)
        from shared.quota_thau q where q.id = p.quota_id;
        update shared.quota_thau set dot = p.dot, so_luong = p.phan, updated_at = now()
        where id = p.quota_id;
        v_id := p.quota_id;
      else
        insert into shared.quota_thau
          (nam_tai_chinh, bu, mien, ps, ma_khach_hang, khach_hang, nhom_san_pham, bo_vat_tu, san_pham,
           don_gia, loai, dot, so_luong, updated_by, trang_thai, nguon, ma_san_pham)
        select nam_tai_chinh, bu, mien, ps, ma_khach_hang, khach_hang, nhom_san_pham, bo_vat_tu, san_pham,
           don_gia, loai, p.dot, p.phan, updated_by, trang_thai, nguon, ma_san_pham
        from shared.quota_thau where id = p.quota_id
        returning id into v_id;
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        values (v_buoc, 'shared.quota_thau', v_id, null,
                jsonb_build_object('goc', p.quota_id, 'dot', p.dot, 'so_luong', p.phan));
        v_dong_moi := v_dong_moi + 1;
      end if;
      if p.ma_hd is not null and v_id <> p.quota_id then
        insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
        select v_buoc, 'app_sale.quota_hop_dong', x.id,
          jsonb_build_object('quota_id', x.quota_id), jsonb_build_object('quota_id', v_id)
        from app_sale.quota_hop_dong x where x.quota_id = p.quota_id and x.ma_hd = p.ma_hd;
        update app_sale.quota_hop_dong set quota_id = v_id
        where quota_id = p.quota_id and ma_hd = p.ma_hd;
      end if;
    end loop;

    -- Dòng đợt thầu cũ: thay đợt 1 cũ bằng 1 đợt / HĐ (tháng = tháng ký, HL tính cả tháng ký và
    -- tháng hết hạn) + đợt chưa khớp HĐ để trống tháng / hiệu lực.
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    select v_buoc, 'shared.dot_thau', d.id, to_jsonb(d), null
    from shared.dot_thau d
    where d.nam_tai_chinh = g.nam_tai_chinh and d.ps = g.ps and d.ma_khach_hang = g.ma_khach_hang
      and d.nhom_san_pham = g.nhom_san_pham and d.loai = 'cu';
    delete from shared.dot_thau d
    where d.nam_tai_chinh = g.nam_tai_chinh and d.ps = g.ps and d.ma_khach_hang = g.ma_khach_hang
      and d.nhom_san_pham = g.nhom_san_pham and d.loai = 'cu';

    with dots as (
      select dot, min(ma_hd) as ma_hd, min(ngay_ky) as ngay_ky, max(thoi_han) as thoi_han
      from _tach group by dot
    ), moi as (
      insert into shared.dot_thau
        (nam_tai_chinh, bu, mien, ps, ma_khach_hang, nhom_san_pham, loai, dot, thang_thau, thoi_gian,
         trang_thai, nguon, updated_at, updated_by)
      select g.nam_tai_chinh, g.bu, g.mien, g.ps, g.ma_khach_hang, g.nhom_san_pham, 'cu', d.dot,
        case when d.ma_hd is not null then to_char(d.ngay_ky, 'YYYY-MM') end,
        case when d.ma_hd is not null and d.thoi_han > d.ngay_ky then
          least(120, greatest(1,
            (extract(year from d.thoi_han) * 12 + extract(month from d.thoi_han))
            - (extract(year from d.ngay_ky) * 12 + extract(month from d.ngay_ky)) + 1))::numeric end,
        'chinh_thuc', case when d.ma_hd is not null then 'hop_dong:' || d.ma_hd end,
        now(), 'tu_dong_hop_dong'
      from dots d
      returning id, dot
    )
    insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
    select v_buoc, 'shared.dot_thau', m.id, null, jsonb_build_object('dot', m.dot)
    from moi m;
    get diagnostics v_id = row_count;
    v_dot_moi := v_dot_moi + v_id;
    v_nhom := v_nhom + 1;
  end loop;

  return json_build_object('nhom', v_nhom, 'dong_quota_moi', v_dong_moi, 'dot_moi', v_dot_moi, 'buoc', v_buoc);
end;
$function$;

revoke all on function app_sale.chi_tiet_khoa_hop_dong(text, text, text) from public, anon, authenticated;
revoke all on function app_sale.tach_dot_cu_theo_hop_dong(text, text) from public, anon, authenticated;

COMMIT;
