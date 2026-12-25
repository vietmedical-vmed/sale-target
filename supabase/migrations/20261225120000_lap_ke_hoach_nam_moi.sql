-- Lập kế hoạch năm mới (B1, bước 3): sao chép khách hàng và sản phẩm sang năm sau, tính thầu cũ
-- còn lại, mở / khoá nhập SL đầu năm theo team.
--
-- QUYẾT ĐỊNH (2026-12-25)
--   - Năm mới lấy danh sách KH × SP của tháng cuối năm cũ, SL đầu năm = 0. Không lấy sản phẩm bán
--     ngoài kế hoạch.
--   - Đơn giá = giá tháng cuối năm cũ; CTTM & CTUT theo danh mục vật tư (như khi thêm sản phẩm).
--   - Quota 1.4 của năm mới = quota còn hiệu lực − đã bán − kế hoạch tới hết năm cũ. Đầu tháng 4
--     chạy lại chuyen_thau_cu_sang_nam: lúc đó mọi tháng đã có số bán thật.
--   - Năm "dang_lap": mọi vai trò sửa được nhập SL đầu năm trong phạm vi của mình, tới khi admin
--     khoá team (bu_da_khoa). Kiểm quyền ở edge function.
--   - Chuyển năm do admin bấm, từ ngày đầu của năm mới (giờ VN); không có lịch tự chuyển.
--
-- THAY ĐỔI
--   1. shared.nam_tai_chinh.bu_da_khoa          (cột mới)
--   2. app_sale.thau_con_lai_sang_nam           (mới, chỉ đọc) phần còn lại của từng dòng quota
--   3. public.chuyen_thau_cu_sang_nam           (mới) ghi phần còn lại thành quota của năm mới
--   4. public.lap_ke_hoach_nam_moi              (mới) tạo năm + dòng kế hoạch, rồi gọi hàm 3
--   5. public.khoa_sl_dau_nam                   (mới)
--   6. public.chuyen_sang_nam_moi               (mới) năm cũ da_khoa, năm mới dang_chay
--   7. public.get_quota_thau                    co_hd = true cho thầu cũ chuyển năm có hạn cố định
--
-- Chạy migration không tạo năm mới và không sửa dòng dữ liệu nào. Hoàn tác: supabase/rollbacks/.
begin;

-- ── 1) Team đã khoá nhập SL đầu năm ───────────────────────────────────────
alter table shared.nam_tai_chinh add column if not exists bu_da_khoa text[] not null default '{}';
comment on column shared.nam_tai_chinh.bu_da_khoa is
  'Team đã khoá nhập SL đầu năm (khi trang_thai = dang_lap). Sau khi khoá chỉ manager và admin sửa.';

-- PS phụ trách ở tháng p_thang theo địa bàn; so_ps <> 1 thì ps = null (thiếu hoặc chồng lấn).
create or replace function app_sale.dia_ban_tai_thang(p_thang text)
returns table (bu text, cust_key text, nhom_san_pham text, so_ps integer, ps text, mien text)
language sql
stable
set search_path to 'shared', 'public', 'pg_temp'
as $function$
  select d.bu, d.cust_key, d.nhom_san_pham, count(distinct d.ps)::int,
         case when count(distinct d.ps) = 1 then min(d.ps) end,
         case when count(distinct d.ps) = 1 then min(d.mien) end
  from   shared.dm_dia_ban d
  where  d.active
    and  d.tu_thang <= p_thang
    and  coalesce(d.den_thang, '9999-12') >= p_thang
  group by 1, 2, 3;
$function$;

-- ── 2) Phần còn lại của từng dòng quota khi sang năm mới ──────────────────
-- Cùng luật chia với quotaHetHanChuaBan (src/lib/quota.js): SL từng tháng trừ vào đợt còn hiệu lực,
-- đợt hết hạn sớm nhất trước. Khác một điểm: trừ cả các tháng chưa tới, bằng kế hoạch (tháng đã qua
-- = đã bán; tháng hiện tại = số lớn hơn giữa đã bán và kế hoạch; tháng sau = KH update, chưa có thì
-- SL đầu năm). p_thang_nay thay cho tháng hiện tại đã cấu hình. Hàng bán ngoài kế hoạch và bán ở mức giá khác không trừ, như màn Chi tiết.
create or replace function app_sale.thau_con_lai_sang_nam(
  p_fy_moi text, p_bu text default null, p_thang_nay text default null)
returns table (
  bu text, mien text, ps text, ma_khach_hang text, khach_hang text, nhom_san_pham text,
  bo_vat_tu text, san_pham text, don_gia numeric, loai text, dot integer,
  thang_thau text, thoi_gian numeric, co_hd boolean, het text, so_luong numeric, con_lai numeric
)
language plpgsql
security definer
set search_path to 'shared', 'public', 'pg_temp'
as $function$
#variable_conflict use_column
declare
  v_dau     text := '20' || substr(p_fy_moi, 3, 2) || '-04';
  v_fy_cu   text;
  v_dau_cu  text;
  v_nay     text;
  v_khoa    integer;
  v_con     numeric := 0;
  v_lay     numeric;
  b         record;
  x         record;
begin
  if p_fy_moi !~ '^FY[0-9]{2}$' then
    raise exception 'nam_khong_hop_le: %', p_fy_moi using errcode = '22023';
  end if;
  v_dau_cu := to_char(to_date(v_dau, 'YYYY-MM') - interval '12 months', 'YYYY-MM');
  v_fy_cu  := shared.nam_tai_chinh_cua_thang(v_dau_cu);
  v_nay := coalesce(p_thang_nay, (select value #>> '{}' from shared.app_config where key = 'current_month'));
  if v_nay is null or v_nay !~ '^\d{4}-\d{2}$' then
    raise exception 'thieu_thang_hien_tai: chưa cấu hình tháng hiện tại' using errcode = '22023';
  end if;

  drop table if exists pg_temp._tcl;
  create temp table _tcl on commit drop as
  select t.*, t.so_luong as suc_chua, 0::numeric as dung,
         dense_rank() over (order by t.ps, t.ma_khach_hang, t.nhom_san_pham, t.bo_vat_tu, t.san_pham, t.don_gia)::int as khoa
  from (
    select q.bu, q.mien, q.ps, q.ma_khach_hang, q.khach_hang, q.nhom_san_pham, q.bo_vat_tu, q.san_pham,
           q.don_gia, q.loai, q.dot, d.thang_thau, d.thoi_gian, lk.dot is not null as co_hd,
           case
             -- Thầu cũ chưa khớp HĐ: app coi như không hết hạn.
             when q.loai = 'cu' and lk.dot is null then '9999-12'
             else coalesce(shared.het_han_dot(d.thang_thau, d.thoi_gian, lk.dot is not null),
                           case when q.loai = 'cu' then '9999-12' end)
           end as het,
           q.so_luong
    from   shared.quota_thau q
    left join shared.dot_thau d
      on d.nam_tai_chinh = q.nam_tai_chinh and d.ps = q.ps and d.ma_khach_hang = q.ma_khach_hang
     and d.nhom_san_pham = q.nhom_san_pham and d.loai = q.loai and d.dot = q.dot
    left join app_sale.v_dot_lien_ket_hop_dong lk
      on lk.nam_tai_chinh = q.nam_tai_chinh and lk.ps = q.ps and lk.ma_khach_hang = q.ma_khach_hang
     and lk.nhom_san_pham = q.nhom_san_pham and lk.loai = q.loai and lk.dot = q.dot
    where  q.nam_tai_chinh = v_fy_cu
      and  q.trang_thai = 'chinh_thuc'
      and  q.so_luong > 0
      and  case when p_bu is null then q.bu is distinct from 'test' else q.bu = p_bu end
  ) t;
  create index on _tcl (khoa);

  -- Đợt chính / bổ sung bắt đầu trước năm cũ: phần thời gian trước đó coi như đã bán.
  update _tcl t set suc_chua = round(t.so_luong * greatest(0, least(1,
           ((left(t.het, 4)::int * 12 + right(t.het, 2)::int)
            - (left(v_dau_cu, 4)::int * 12 + right(v_dau_cu, 2)::int) + 1) / trunc(t.thoi_gian))))
   where t.loai <> 'cu' and t.thang_thau < v_dau_cu and t.het is not null;

  for b in
    select k.khoa, s.thang_ke_hoach as thang,
           sum(case
                 when s.thang_ke_hoach < v_nay then coalesce(s.sl_thuc_hien, 0)
                 when s.thang_ke_hoach = v_nay then greatest(coalesce(s.sl_thuc_hien, 0),
                                                            coalesce(s.sl_ke_hoach_update, s.sl_ke_hoach_dau_nam, 0))
                 else coalesce(s.sl_ke_hoach_update, s.sl_ke_hoach_dau_nam, 0)
               end) as sl
    from  (select distinct khoa, ps, ma_khach_hang, nhom_san_pham, bo_vat_tu, san_pham, don_gia from _tcl) k
    join   shared.sale_target s
      on   s.ps = k.ps and coalesce(s.ma_khach_hang, '') = k.ma_khach_hang
     and   coalesce(s.nhom_san_pham, '') = k.nhom_san_pham and coalesce(s.bo_vat_tu, '') = k.bo_vat_tu
     and   coalesce(s.san_pham, '') = k.san_pham and coalesce(s.don_gia, 0) = k.don_gia
    where  s.nam_tai_chinh = v_fy_cu and s.ngoai_ke_hoach is not true
    group by 1, 2
    order by 1, 2
  loop
    if v_khoa is distinct from b.khoa then
      v_khoa := b.khoa;
      v_con  := 0;
    end if;
    -- Tháng âm (hàng trả lại) trừ vào tháng sau; phần vượt quota của tháng trước thì bỏ.
    v_con := least(v_con, 0) + b.sl;
    if v_con <= 0 then continue; end if;
    for x in
      select t.ctid as dong, t.suc_chua - t.dung as cho
      from   _tcl t
      where  t.khoa = b.khoa and t.het >= b.thang and t.suc_chua > t.dung
        and  (t.loai = 'cu' or t.thang_thau <= b.thang)
      order by t.het, t.loai desc, t.dot
    loop
      exit when v_con <= 0;
      v_lay := least(v_con, x.cho);
      update _tcl t set dung = t.dung + v_lay where t.ctid = x.dong;
      v_con := v_con - v_lay;
    end loop;
  end loop;

  return query
    select t.bu, t.mien, t.ps, t.ma_khach_hang, t.khach_hang, t.nhom_san_pham, t.bo_vat_tu, t.san_pham,
           t.don_gia, t.loai, t.dot, t.thang_thau, t.thoi_gian, t.co_hd, t.het, t.so_luong,
           t.suc_chua - t.dung
    from   _tcl t;
end;
$function$;

-- ── 3) Ghi thầu cũ còn lại sang năm mới ───────────────────────────────────
-- Đợt còn hiệu lực ở đầu năm mới thành thầu cũ ('cu'), giữ đúng tháng hết hạn; đợt có tháng thầu từ
-- năm mới trở đi giữ nguyên loại. Năm cũ không đổi. Chạy lại được: thay phần đã chuyển lần trước,
-- trừ nhóm (PS × KH × nhóm SP) có người sửa tay thầu cũ thì giữ nguyên và báo lại.
create or replace function public.chuyen_thau_cu_sang_nam(
  p_fy_moi text, p_bu text default null, p_xem_truoc boolean default true, p_actor text default null,
  p_thang_nay text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'shared', 'pg_temp'
set statement_timeout to '5min'
as $function$
declare
  v_dau  text := '20' || substr(p_fy_moi, 3, 2) || '-04';
  v_tt   text;
  v_nay  text;
  v_giu  integer;
  v_kq   jsonb;
begin
  perform pg_advisory_xact_lock(hashtext('lap_ke_hoach_nam_moi'));
  select trang_thai into v_tt from shared.nam_tai_chinh where fy = p_fy_moi;
  if not coalesce(p_xem_truoc, true) and v_tt is null then
    raise exception 'nam_khong_ton_tai: %', p_fy_moi using errcode = '22023';
  end if;
  if v_tt = 'da_khoa' then
    raise exception 'nam_da_khoa: %', p_fy_moi using errcode = '22023';
  end if;
  -- Năm mới đã chạy: chỉ tính lại trong tháng đầu (hoá đơn tháng cuối năm cũ về muộn). Muộn hơn thì
  -- PS có thể đã đổi giữa năm, ghi lại theo PS tháng đầu sẽ đưa quota về người cũ.
  v_nay := coalesce(p_thang_nay, (select value #>> '{}' from shared.app_config where key = 'current_month'));
  if v_tt = 'dang_chay' and v_nay > v_dau then
    raise exception 'het_han_tinh_lai: chỉ tính lại thầu cũ của % trong tháng đầu năm', p_fy_moi using errcode = '22023';
  end if;

  drop table if exists pg_temp._ct;
  create temp table _ct on commit drop as
  select t.*, coalesce(d.ps, t.ps) as ps_moi, coalesce(d.mien, t.mien) as mien_moi, t.don_gia as gia_moi,
         case when t.thang_thau >= v_dau and t.loai <> 'cu' then t.loai else 'cu' end as loai_moi,
         case when t.thang_thau >= v_dau and t.loai <> 'cu' then 'chuyen_nam_moi'
              when t.het = '9999-12' then 'chuyen_nam_kh'
              else 'chuyen_nam' end as nguon_moi,
         false as giu
  from   app_sale.thau_con_lai_sang_nam(p_fy_moi, p_bu, v_nay) t
  left join app_sale.dia_ban_tai_thang(v_dau) d
    on   d.bu = t.bu and d.nhom_san_pham = t.nhom_san_pham
   and   d.cust_key = coalesce(nullif(btrim(t.ma_khach_hang), ''), btrim(t.khach_hang))
  where  t.het >= v_dau and t.con_lai > 0;

  -- CTTM & CTUT đổi giá theo danh mục: quota đi theo giá mới của sản phẩm, nếu không sẽ thành quota
  -- "ở mức giá khác" và không được tính vào dòng kế hoạch.
  update _ct t set gia_moi = g.gia
  from  (select s.ps, s.ma_khach_hang, s.nhom_san_pham, s.bo_vat_tu, s.san_pham,
                min(s.don_gia) as gia, array_agg(distinct s.don_gia) as ds
         from   shared.sale_target s
         where  s.nam_tai_chinh = p_fy_moi and s.bu = 'cttm' and s.ngoai_ke_hoach is not true
         group by 1, 2, 3, 4, 5) g
  where  t.bu = 'cttm' and g.ps = t.ps_moi and g.ma_khach_hang = t.ma_khach_hang
    and  g.nhom_san_pham = t.nhom_san_pham and coalesce(g.bo_vat_tu, '') = t.bo_vat_tu
    and  g.san_pham = t.san_pham and cardinality(g.ds) = 1 and g.gia <> t.don_gia;

  -- Nhóm đã có người sửa thầu cũ của năm mới.
  update _ct t set giu = true
  where exists (
    select 1 from (
      select ps, ma_khach_hang, nhom_san_pham, loai, nguon, updated_by from shared.quota_thau where nam_tai_chinh = p_fy_moi
      union all
      select ps, ma_khach_hang, nhom_san_pham, loai, nguon, updated_by from shared.dot_thau where nam_tai_chinh = p_fy_moi
    ) e
    where e.ps = t.ps_moi and e.ma_khach_hang = t.ma_khach_hang and e.nhom_san_pham = t.nhom_san_pham
      and (e.loai = 'cu' or e.nguon like 'chuyen_nam%')
      and not (coalesce(e.nguon, '') like 'chuyen_nam%'
               and coalesce(e.updated_by, '') in ('chuyen_nam', 'giu_khoa', 'gan_theo_ma')));
  select count(distinct (ps_moi, ma_khach_hang, nhom_san_pham)) into v_giu from _ct where giu;

  select jsonb_build_object(
    'xem_truoc', coalesce(p_xem_truoc, true),
    'so_dong', count(*) filter (where not giu),
    'so_nhom', count(distinct (ps_moi, ma_khach_hang, nhom_san_pham)) filter (where not giu),
    'tong_tien', coalesce(round(sum(con_lai * gia_moi) filter (where not giu)), 0),
    'khong_han', count(*) filter (where not giu and nguon_moi = 'chuyen_nam_kh'),
    'nhom_giu_nguyen', v_giu)
  into v_kq from _ct;
  if coalesce(p_xem_truoc, true) then return v_kq; end if;

  delete from shared.quota_thau q
  where  q.nam_tai_chinh = p_fy_moi and q.nguon like 'chuyen_nam%'
    and  case when p_bu is null then q.bu is distinct from 'test' else q.bu = p_bu end
    and  not exists (select 1 from _ct t where t.giu and t.ps_moi = q.ps
                       and t.ma_khach_hang = q.ma_khach_hang and t.nhom_san_pham = q.nhom_san_pham)
    and  coalesce(q.updated_by, '') in ('chuyen_nam', 'giu_khoa', 'gan_theo_ma');
  delete from shared.dot_thau d
  where  d.nam_tai_chinh = p_fy_moi and d.nguon like 'chuyen_nam%'
    and  case when p_bu is null then d.bu is distinct from 'test' else d.bu = p_bu end
    and  coalesce(d.updated_by, '') in ('chuyen_nam', 'giu_khoa', 'gan_theo_ma')
    and  not exists (select 1 from shared.quota_thau q
                     where q.nam_tai_chinh = p_fy_moi and q.ps = d.ps and q.ma_khach_hang = d.ma_khach_hang
                       and q.nhom_san_pham = d.nhom_san_pham and q.loai = d.loai and q.dot = d.dot);

  -- Đánh số đợt trong nhóm mới: theo tháng thầu, đợt không hạn sau cùng; đợt chính / bổ sung nối tiếp
  -- các đợt người dùng đã nhập cho năm mới.
  drop table if exists pg_temp._ct2;
  create temp table _ct2 on commit drop as
  select t.*,
         dense_rank() over (partition by t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.loai_moi
                            order by (t.nguon_moi = 'chuyen_nam_kh'), t.thang_thau nulls last, t.het, t.loai, t.dot, t.ps)::int
         + coalesce((select max(d.dot) from shared.dot_thau d
                     where t.loai_moi <> 'cu' and d.nam_tai_chinh = p_fy_moi and d.ps = t.ps_moi
                       and d.ma_khach_hang = t.ma_khach_hang and d.nhom_san_pham = t.nhom_san_pham
                       and d.loai = t.loai_moi), 0) as dot_moi
  from   _ct t where not t.giu;

  insert into shared.dot_thau (nam_tai_chinh, bu, mien, ps, ma_khach_hang, nhom_san_pham, loai, dot,
                               thang_thau, thoi_gian, updated_by, trang_thai, nguon)
  select p_fy_moi, min(t.bu), min(t.mien_moi), t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.loai_moi, t.dot_moi,
         min(t.thang_thau),
         -- Hạn cố định: hiệu lực đếm từ tháng thầu tới đúng tháng hết hạn (get_quota_thau trả co_hd).
         case when min(t.nguon_moi) = 'chuyen_nam'
              then (left(min(t.het), 4)::int * 12 + right(min(t.het), 2)::int)
                   - (left(min(t.thang_thau), 4)::int * 12 + right(min(t.thang_thau), 2)::int) + 1
              else min(t.thoi_gian) end,
         'chuyen_nam', 'chinh_thuc', min(t.nguon_moi)
  from   _ct2 t
  group by t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.loai_moi, t.dot_moi;

  insert into shared.quota_thau (nam_tai_chinh, bu, mien, ps, ma_khach_hang, khach_hang, nhom_san_pham,
                                 bo_vat_tu, san_pham, don_gia, loai, dot, so_luong, updated_by, trang_thai, nguon)
  select p_fy_moi, min(t.bu), min(t.mien_moi), t.ps_moi, t.ma_khach_hang, min(t.khach_hang), t.nhom_san_pham,
         t.bo_vat_tu, t.san_pham, t.gia_moi, t.loai_moi, t.dot_moi, sum(t.con_lai), 'chuyen_nam', 'chinh_thuc', 'chuyen_nam'
  from   _ct2 t
  group by t.ps_moi, t.ma_khach_hang, t.nhom_san_pham, t.bo_vat_tu, t.san_pham, t.gia_moi, t.loai_moi, t.dot_moi;

  return v_kq;
end;
$function$;

-- ── 4) Tạo kế hoạch năm mới ───────────────────────────────────────────────
-- Chạy lại được: chỉ thêm sản phẩm chưa có ở năm mới (so theo KH × nhóm × bộ × SP × mã, bỏ qua PS và
-- giá), không đụng tới dòng đã có.
create or replace function public.lap_ke_hoach_nam_moi(
  p_fy_moi text, p_bu text default null, p_xem_truoc boolean default true,
  p_bo_rong boolean default false, p_actor text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'shared', 'pg_temp'
set statement_timeout to '5min'
as $function$
declare
  v_dau    text := '20' || substr(p_fy_moi, 3, 2) || '-04';
  v_cuoi   text;
  v_fy_cu  text;
  v_tt     text;
  v_dong   integer := 0;
  v_kq     jsonb;
begin
  if p_fy_moi !~ '^FY[0-9]{2}$' then
    raise exception 'nam_khong_hop_le: %', p_fy_moi using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtext('lap_ke_hoach_nam_moi'));
  v_cuoi  := to_char(to_date(v_dau, 'YYYY-MM') - interval '1 month', 'YYYY-MM');
  v_fy_cu := shared.nam_tai_chinh_cua_thang(v_cuoi);
  if not exists (select 1 from shared.nam_tai_chinh where fy = v_fy_cu and trang_thai = 'dang_chay') then
    raise exception 'nam_khong_hop_le: chỉ lập được năm liền sau năm đang chạy' using errcode = '22023';
  end if;
  select trang_thai into v_tt from shared.nam_tai_chinh where fy = p_fy_moi;
  if v_tt is not null and v_tt <> 'dang_lap' then
    raise exception 'nam_da_mo: % không còn ở trạng thái đang lập', p_fy_moi using errcode = '22023';
  end if;

  drop table if exists pg_temp._lap;
  create temp table _lap on commit drop as
  with ten as (  -- danh mục giá CTTM & CTUT, cùng thứ tự tra với giaDanhMuc trong edge function
    select san_pham as k, min(don_gia_thau_moi) as g from shared.dm_vat_tu
    where bu_code = 'cttm' and don_gia_thau_moi > 0 and san_pham is not null
    group by 1 having count(distinct don_gia_thau_moi) = 1
  ), ma as (
    select btrim(ma_san_pham) as k, min(don_gia_thau_moi) as g from shared.dm_vat_tu
    where bu_code = 'cttm' and don_gia_thau_moi > 0 and coalesce(btrim(ma_san_pham), '') not in ('', 'Chưa có')
    group by 1 having count(distinct don_gia_thau_moi) = 1
  ), ten_thuong as (
    select lower(btrim(san_pham)) as k, min(don_gia_thau_moi) as g from shared.dm_vat_tu
    where bu_code = 'cttm' and don_gia_thau_moi > 0 and san_pham is not null
    group by 1 having count(distinct don_gia_thau_moi) = 1
  )
  select distinct on (s.bu, coalesce(d.ps, s.ps), s.ma_khach_hang, s.khach_hang_khoa, s.nhom_san_pham, s.bo_vat_tu, s.san_pham, s.ma_san_pham, gia.moi)
         s.bu, coalesce(d.ps, s.ps) as ps, coalesce(d.mien, s.mien) as mien, s.ma_khach_hang, s.khach_hang, s.cust_key,
         s.nhom_san_pham, s.nhom_ref, s.bo_vat_tu, s.ma_bo_vat_tu, s.san_pham, s.ma_san_pham, s.ma_chung,
         gia.moi as don_gia, gia.moi is distinct from round(s.don_gia) as doi_gia,
         coalesce(d.so_ps, 0) as so_ps,
         false as da_co, false as rong
  from  (select t.*, coalesce(nullif(btrim(coalesce(t.ma_khach_hang, '')), ''), btrim(t.khach_hang)) as cust_key,
                case when nullif(btrim(coalesce(t.ma_khach_hang, '')), '') is null then t.khach_hang end as khach_hang_khoa
         from shared.sale_target t
         where t.nam_tai_chinh = v_fy_cu and t.thang_ke_hoach = v_cuoi and t.ngoai_ke_hoach is not true
           and case when p_bu is null then t.bu is distinct from 'test' else t.bu = p_bu end) s
  left join app_sale.dia_ban_tai_thang(v_dau) d
    on   d.bu = s.bu and d.cust_key = s.cust_key and d.nhom_san_pham = s.nhom_san_pham
  left join ten        on s.bu = 'cttm' and ten.k = s.san_pham
  left join ma         on s.bu = 'cttm' and ma.k = btrim(s.ma_san_pham)
  left join ten_thuong on s.bu = 'cttm' and ten_thuong.k = lower(btrim(s.san_pham))
  cross join lateral (select round(coalesce(ten.g, ma.g, ten_thuong.g, s.don_gia)) as moi) gia
  order by s.bu, coalesce(d.ps, s.ps), s.ma_khach_hang, s.khach_hang_khoa, s.nhom_san_pham, s.bo_vat_tu, s.san_pham, s.ma_san_pham, gia.moi, s.id;

  update _lap l set da_co = true
  where exists (select 1 from shared.sale_target s
                where s.nam_tai_chinh = p_fy_moi and s.thang_ke_hoach = v_dau and s.ngoai_ke_hoach is not true
                  and s.bu = l.bu and s.ma_khach_hang is not distinct from l.ma_khach_hang
                  and (nullif(btrim(coalesce(l.ma_khach_hang, '')), '') is not null or s.khach_hang is not distinct from l.khach_hang)
                  and s.nhom_san_pham is not distinct from l.nhom_san_pham and s.bo_vat_tu is not distinct from l.bo_vat_tu
                  and s.san_pham is not distinct from l.san_pham and s.ma_san_pham is not distinct from l.ma_san_pham);

  -- Sản phẩm rỗng: cả năm cũ không có kế hoạch, không bán, và không còn quota.
  update _lap l set rong = true
  where not exists (
          select 1 from shared.sale_target s
          where s.nam_tai_chinh = v_fy_cu and s.ngoai_ke_hoach is not true and s.bu = l.bu
            and s.ma_khach_hang is not distinct from l.ma_khach_hang and s.nhom_san_pham is not distinct from l.nhom_san_pham
            and s.bo_vat_tu is not distinct from l.bo_vat_tu and s.san_pham is not distinct from l.san_pham
            and (coalesce(s.sl_ke_hoach_dau_nam, 0) <> 0 or coalesce(s.sl_ke_hoach_update, 0) <> 0 or coalesce(s.sl_thuc_hien, 0) <> 0))
    and not exists (
          select 1 from shared.quota_thau q
          where q.nam_tai_chinh = v_fy_cu and q.so_luong > 0
            and q.ma_khach_hang = coalesce(l.ma_khach_hang, '') and q.nhom_san_pham = coalesce(l.nhom_san_pham, '')
            and q.bo_vat_tu = coalesce(l.bo_vat_tu, '') and q.san_pham = coalesce(l.san_pham, ''));

  select jsonb_build_object(
    'xem_truoc', coalesce(p_xem_truoc, true), 'fy', p_fy_moi, 'fy_cu', v_fy_cu,
    'san_pham', count(*) filter (where them),
    'khach_hang', count(distinct (bu, cust_key)) filter (where them),
    'da_co', count(*) filter (where da_co),
    'rong', count(*) filter (where rong and not da_co),
    'doi_gia', count(*) filter (where them and doi_gia),
    'thieu_gia', count(*) filter (where them and coalesce(don_gia, 0) = 0),
    'nhom_thieu_dia_ban', count(distinct (bu, cust_key, nhom_san_pham)) filter (where them and so_ps = 0),
    'nhom_nhieu_ps', count(distinct (bu, cust_key, nhom_san_pham)) filter (where them and so_ps > 1),
    'ps_nghi', coalesce((select jsonb_agg(distinct l2.ps) from _lap l2
                         where not l2.da_co and not (coalesce(p_bo_rong, false) and l2.rong)
                           and not exists (select 1 from shared.dm_ps p where p.ps = l2.ps and lower(p.trang_thai) = 'active')), '[]'::jsonb),
    'theo_team', coalesce((select jsonb_agg(jsonb_build_object('bu', b.bu, 'san_pham', b.n, 'khach_hang', b.kh) order by b.bu)
                           from (select l3.bu, count(*) n, count(distinct l3.cust_key) kh from _lap l3
                                 where not l3.da_co and not (coalesce(p_bo_rong, false) and l3.rong) group by 1) b), '[]'::jsonb))
  into v_kq
  from (select l.*, not l.da_co and not (coalesce(p_bo_rong, false) and l.rong) as them from _lap l) l;

  if not coalesce(p_xem_truoc, true) then
    insert into shared.nam_tai_chinh (fy, trang_thai) values (p_fy_moi, 'dang_lap') on conflict (fy) do nothing;
    insert into shared.sale_target (
      nam_tai_chinh, thang_ke_hoach, bu, mien, ps, khach_hang, ma_khach_hang, nhom_san_pham, nhom_ref,
      bo_vat_tu, ma_bo_vat_tu, san_pham, ma_san_pham, ma_chung, don_gia,
      sl_ke_hoach_dau_nam, doanh_thu_kh_dau_nam, sl_thuc_hien, ngoai_ke_hoach)
    select p_fy_moi, to_char(to_date(v_dau, 'YYYY-MM') + make_interval(months => m), 'YYYY-MM'),
           l.bu, l.mien, l.ps, l.khach_hang, l.ma_khach_hang, l.nhom_san_pham, l.nhom_ref,
           l.bo_vat_tu, l.ma_bo_vat_tu, l.san_pham, l.ma_san_pham, l.ma_chung, l.don_gia,
           0, 0, 0, false
    from   _lap l cross join generate_series(0, 11) m
    where  not l.da_co and not (coalesce(p_bo_rong, false) and l.rong);
    get diagnostics v_dong = row_count;
  end if;

  -- Quota sau dòng kế hoạch: trigger của quota_thau tra mã sản phẩm theo dòng kế hoạch cùng năm.
  return v_kq || jsonb_build_object(
    'dong_da_ghi', v_dong,
    'thau', public.chuyen_thau_cu_sang_nam(p_fy_moi, p_bu, p_xem_truoc, p_actor));
end;
$function$;

-- ── 5) Khoá / mở nhập SL đầu năm của một team ─────────────────────────────
create or replace function public.khoa_sl_dau_nam(p_fy text, p_bu text, p_khoa boolean)
returns text[]
language plpgsql
security definer
set search_path to 'public', 'shared', 'pg_temp'
as $function$
declare
  v_ds text[];
begin
  if not exists (select 1 from shared.dm_bu where bu_code = p_bu) then
    raise exception 'team_khong_hop_le: %', p_bu using errcode = '22023';
  end if;
  update shared.nam_tai_chinh n
     set bu_da_khoa = case when p_khoa then array(select distinct e from unnest(n.bu_da_khoa || p_bu) e order by 1)
                           else array_remove(n.bu_da_khoa, p_bu) end,
         updated_at = now()
   where n.fy = p_fy and n.trang_thai = 'dang_lap'
  returning n.bu_da_khoa into v_ds;
  if not found then
    raise exception 'nam_khong_dang_lap: %', p_fy using errcode = '22023';
  end if;
  return v_ds;
end;
$function$;

-- ── 6) Chuyển sang năm mới ────────────────────────────────────────────────
-- Một transaction: tháng hiện tại = tháng đầu năm mới, tính lại thầu cũ theo số bán thật, năm cũ
-- thành da_khoa, năm mới thành dang_chay. Đồng bộ thực hiện ghi theo tháng của hoá đơn nên hoá đơn
-- năm cũ về muộn vẫn vào năm cũ sau khi khoá.
create or replace function public.chuyen_sang_nam_moi(
  p_fy_moi text, p_xem_truoc boolean default true, p_actor text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'shared', 'pg_temp'
set statement_timeout to '5min'
as $function$
declare
  v_dau    text := '20' || substr(p_fy_moi, 3, 2) || '-04';
  v_ngay   date;
  v_fy_cu  text;
  v_kq     jsonb;
begin
  if p_fy_moi !~ '^FY[0-9]{2}$' then
    raise exception 'nam_khong_hop_le: %', p_fy_moi using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtext('lap_ke_hoach_nam_moi'));
  v_ngay  := to_date(v_dau, 'YYYY-MM');
  v_fy_cu := shared.nam_tai_chinh_cua_thang(to_char(v_ngay - 1, 'YYYY-MM'));
  if not exists (select 1 from shared.nam_tai_chinh where fy = p_fy_moi and trang_thai = 'dang_lap')
     or not exists (select 1 from shared.nam_tai_chinh where fy = v_fy_cu and trang_thai = 'dang_chay') then
    raise exception 'nam_khong_hop_le: chỉ chuyển được từ năm đang chạy sang năm liền sau đang lập' using errcode = '22023';
  end if;

  with sp as (
    select s.bu, s.ps, s.ma_khach_hang, s.khach_hang, s.nhom_san_pham, s.bo_vat_tu, s.san_pham, s.ma_san_pham, s.don_gia,
           sum(coalesce(s.sl_ke_hoach_dau_nam, 0)) as sl,
           sum(coalesce(s.sl_ke_hoach_dau_nam, 0) * coalesce(s.don_gia, 0)) as dt
    from   shared.sale_target s
    where  s.nam_tai_chinh = p_fy_moi and s.ngoai_ke_hoach is not true and s.bu is distinct from 'test'
    group by 1, 2, 3, 4, 5, 6, 7, 8, 9
  ), t as (
    select sp.bu, count(*) as n, count(*) filter (where sp.sl = 0) as trong, round(sum(sp.dt)) as dt
    from   sp group by 1
  )
  select jsonb_build_object(
    'xem_truoc', coalesce(p_xem_truoc, true), 'fy', p_fy_moi, 'fy_cu', v_fy_cu,
    'toi_ngay', (now() at time zone 'Asia/Ho_Chi_Minh')::date >= v_ngay,
    'hoa_don_moi_nhat', (select max(h.ngay_tai_lieu)::text from app_sale.hoa_don_bovattu h),
    'san_pham', coalesce(sum(t.n), 0),
    'chua_nhap', coalesce(sum(t.trong), 0),
    'theo_team', coalesce(jsonb_agg(jsonb_build_object('bu', t.bu, 'san_pham', t.n, 'chua_nhap', t.trong, 'dt', t.dt)
                                    order by t.bu), '[]'::jsonb),
    'nhom_thieu_dia_ban', (
      select count(*) from (
        select distinct sp.bu, coalesce(nullif(btrim(sp.ma_khach_hang), ''), btrim(sp.khach_hang)) as ck, sp.nhom_san_pham from sp
        except
        select d.bu, d.cust_key, d.nhom_san_pham from app_sale.dia_ban_tai_thang(v_dau) d) x))
  into v_kq from t;

  if (v_kq->>'san_pham')::int = 0 then
    raise exception 'nam_chua_co_ke_hoach: % chưa có kế hoạch của team thật', p_fy_moi using errcode = '22023';
  end if;
  if coalesce(p_xem_truoc, true) then
    return v_kq || jsonb_build_object('thau',
      public.chuyen_thau_cu_sang_nam(p_fy_moi, null, true, p_actor, v_dau));
  end if;
  if not (v_kq->>'toi_ngay')::boolean then
    raise exception 'chua_toi_ngay: chỉ chuyển sang % được từ ngày %', p_fy_moi, to_char(v_ngay, 'DD/MM/YYYY') using errcode = '22023';
  end if;

  update shared.app_config set value = to_jsonb(v_dau), updated_at = now() where key = 'current_month';
  v_kq := v_kq || jsonb_build_object('thau', public.chuyen_thau_cu_sang_nam(p_fy_moi, null, false, p_actor, v_dau));
  -- Năm cũ trước: chỉ được có một năm dang_chay.
  update shared.nam_tai_chinh set trang_thai = 'da_khoa',   updated_at = now() where fy = v_fy_cu;
  update shared.nam_tai_chinh set trang_thai = 'dang_chay', updated_at = now() where fy = p_fy_moi;
  return v_kq;
end;
$function$;

-- ── 7) Thầu cũ chuyển năm có hạn cố định ──────────────────────────────────
-- co_hd = true: hết hạn = tháng thầu + hiệu lực − 1, và quota định mức lấy theo phần hiệu lực còn lại.
CREATE OR REPLACE FUNCTION public.get_quota_thau(p_fy text, p_bu text, p_mien text, p_ps text, p_groups text[])
 RETURNS TABLE(kind text, fy text, ps text, cust_id text, grp text, mset text, prod text, price numeric, loai text, dot integer, thang text, thoi_gian numeric, qty numeric, co_hd boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'shared'
AS $function$
  SELECT * FROM (
    SELECT 'dot'::text AS kind, d.nam_tai_chinh, d.ps, d.ma_khach_hang, d.nhom_san_pham,
           NULL::text, NULL::text, NULL::numeric, d.loai, d.dot, d.thang_thau, d.thoi_gian, NULL::numeric,
           EXISTS (SELECT 1 FROM app_sale.v_dot_lien_ket_hop_dong lk
                   WHERE lk.nam_tai_chinh = d.nam_tai_chinh AND lk.ps = d.ps
                     AND lk.ma_khach_hang = d.ma_khach_hang AND lk.nhom_san_pham = d.nhom_san_pham
                     AND lk.loai = d.loai AND lk.dot = d.dot)
           OR (d.loai = 'cu' AND d.nguon = 'chuyen_nam')
    FROM   shared.dot_thau d
    WHERE  (p_fy     IS NULL OR d.nam_tai_chinh = p_fy)
      AND  (p_bu     IS NULL OR d.bu            =     p_bu)
      AND  (shared.mien_in(d.mien, p_mien))
      AND  (p_ps     IS NULL OR d.ps            =     p_ps)
      AND  (p_groups IS NULL OR d.nhom_san_pham = ANY(p_groups))
      AND  (p_bu IS NOT NULL OR d.bu IS NULL OR d.bu <> 'test')
      AND  d.trang_thai = 'chinh_thuc'
    UNION ALL
    SELECT 'quota'::text, q.nam_tai_chinh, q.ps, q.ma_khach_hang, q.nhom_san_pham,
           q.bo_vat_tu, q.san_pham, q.don_gia, q.loai, q.dot, NULL::text, NULL::numeric, q.so_luong,
           NULL::boolean
    FROM   shared.quota_thau q
    WHERE  (p_fy     IS NULL OR q.nam_tai_chinh = p_fy)
      AND  (p_bu     IS NULL OR q.bu            =     p_bu)
      AND  (shared.mien_in(q.mien, p_mien))
      AND  (p_ps     IS NULL OR q.ps            =     p_ps)
      AND  (p_groups IS NULL OR q.nhom_san_pham = ANY(p_groups))
      AND  (p_bu IS NOT NULL OR q.bu IS NULL OR q.bu <> 'test')
      AND  q.trang_thai = 'chinh_thuc'
  ) t
  ORDER BY 1, 2, 3, 4, 5, 6, 7, 8, 9, 10;
$function$;

-- Chỉ edge function (service_role) gọi.
revoke all on function app_sale.dia_ban_tai_thang(text) from public, anon, authenticated;
grant execute on function app_sale.dia_ban_tai_thang(text) to service_role;
revoke all on function app_sale.thau_con_lai_sang_nam(text, text, text) from public, anon, authenticated;
grant execute on function app_sale.thau_con_lai_sang_nam(text, text, text) to service_role;
revoke all on function public.chuyen_thau_cu_sang_nam(text, text, boolean, text, text) from public, anon, authenticated;
grant execute on function public.chuyen_thau_cu_sang_nam(text, text, boolean, text, text) to service_role;
revoke all on function public.lap_ke_hoach_nam_moi(text, text, boolean, boolean, text) from public, anon, authenticated;
grant execute on function public.lap_ke_hoach_nam_moi(text, text, boolean, boolean, text) to service_role;
revoke all on function public.chuyen_sang_nam_moi(text, boolean, text) from public, anon, authenticated;
grant execute on function public.chuyen_sang_nam_moi(text, boolean, text) to service_role;
revoke all on function public.khoa_sl_dau_nam(text, text, boolean) from public, anon, authenticated;
grant execute on function public.khoa_sl_dau_nam(text, text, boolean) to service_role;

commit;

notify pgrst, 'reload schema';
