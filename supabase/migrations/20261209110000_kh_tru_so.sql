-- ════════════════════════════════════════════════════════════════════════
-- GỘP MÃ KH CHI NHÁNH VỀ TRỤ SỞ
--
-- Bối cảnh: một bệnh viện có nhiều chi nhánh, mỗi chi nhánh một mã KH, hóa đơn
-- xuất theo mã chi nhánh. Sale chỉ lập và chỉ muốn xem kế hoạch ở trụ sở chính.
--
-- Cách làm:
--   * app_sale.kh_tru_so: khai báo cặp mã con (chi nhánh) -> mã cha (trụ sở),
--     có hiệu lực theo tháng (tu_thang / den_thang dạng 'YYYY-MM', null = không
--     giới hạn). Chỉ khai báo chủ động, không gộp theo tên (các BV Vinmec là
--     bệnh viện riêng dù tên có chữ "chi nhánh").
--   * Hóa đơn thô (hoa_don_bovattu) giữ nguyên mã chi nhánh. Luồng chia PS,
--     phiếu SV, số tiền ngành hàng, loại trừ hóa đơn vẫn khai theo mã trên hóa
--     đơn. Ánh xạ áp SAU bước chia, ở view hoa_don_actual_theo_ma, nên
--     map_hoadon_to_sale_target / OOP / báo cáo thấy mã trụ sở.
--   * Hợp đồng thầu: v_hop_dong_dong trả mã trụ sở (ma_kh_goc giữ mã trên HĐ)
--     để liên kết quota ↔ hợp đồng và tab Kiểm tra thông tin thầu khớp được.
--   * app_sale.chuyen_ke_hoach_tru_so: chuyển dòng kế hoạch (sale_target), đợt
--     thầu, quota, giải trình, alias khoá SP đang đứng tên chi nhánh sang trụ
--     sở, rồi gộp dòng trùng khoá. Ghi lại bản trước vào kh_tru_so_log.
--   * Không đụng: hoa_don_bovattu, ke_hoach_chot* (bản chụp là lịch sử),
--     shared.dm_dia_ban (app khác cũng đọc) — địa bàn trụ sở admin tự khai.
--
-- Xoá ánh xạ KHÔNG tự tách kế hoạch về chi nhánh (dữ liệu đã gộp); bản trước
-- nằm trong kh_tru_so_log nếu cần dựng lại.
-- Đổi cấu hình xong phải chạy "Đồng bộ thực hiện" (cap_nhat_thuc_hien).
-- Không có dòng ánh xạ nào -> kết quả y hệt trước.
-- ════════════════════════════════════════════════════════════════════════

-- 1) Bảng ánh xạ ------------------------------------------------------------
create table if not exists app_sale.kh_tru_so (
  id          bigint generated always as identity primary key,
  ma_kh_con   text not null,
  ma_kh_cha   text not null,
  ten_kh_cha  text,          -- tên trụ sở theo dm_khach_hang, ghi lúc lưu
  tu_thang    text,          -- 'YYYY-MM', null = từ đầu
  den_thang   text,          -- 'YYYY-MM', null = còn hiệu lực
  ghi_chu     text,
  created_by  text,
  created_at  timestamptz not null default now(),
  updated_by  text,
  updated_at  timestamptz not null default now(),
  constraint kh_tru_so_khac_ma check (ma_kh_con <> ma_kh_cha),
  constraint kh_tru_so_tu_thang check (tu_thang is null or tu_thang ~ '^\d{4}-(0[1-9]|1[0-2])$'),
  constraint kh_tru_so_den_thang check (den_thang is null or den_thang ~ '^\d{4}-(0[1-9]|1[0-2])$'),
  constraint kh_tru_so_khoang check (tu_thang is null or den_thang is null or tu_thang <= den_thang)
);

create index if not exists idx_kh_tru_so_con on app_sale.kh_tru_so (ma_kh_con);
create index if not exists idx_kh_tru_so_cha on app_sale.kh_tru_so (ma_kh_cha);

comment on table app_sale.kh_tru_so is
  'Mã KH chi nhánh (con) gộp về trụ sở (cha) theo khoảng tháng. Áp ở hoa_don_actual_theo_ma và v_hop_dong_dong; hóa đơn thô giữ mã chi nhánh. Đổi xong phải chạy cap_nhat_thuc_hien.';

alter table app_sale.kh_tru_so enable row level security;
revoke all on app_sale.kh_tru_so from public, anon, authenticated;
grant select, insert, update, delete on app_sale.kh_tru_so to service_role;

-- Kiểm tra: một mã con không có 2 khoảng chồng nhau, và không có chuỗi nhiều
-- tầng (mã cha không được là mã con, mã con không được là mã cha). Chồng khoảng
-- sẽ làm nhân đôi dòng hóa đơn ở view, nên chặn ở bảng chứ không chỉ ở RPC.
create or replace function app_sale.kh_tru_so_kiem_tra()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.ma_kh_con := btrim(new.ma_kh_con);
  new.ma_kh_cha := btrim(new.ma_kh_cha);
  new.tu_thang  := nullif(btrim(coalesce(new.tu_thang, '')), '');
  new.den_thang := nullif(btrim(coalesce(new.den_thang, '')), '');

  if new.ma_kh_con = '' or new.ma_kh_cha = '' then
    raise exception 'kh_tru_so: thiếu mã chi nhánh hoặc mã trụ sở' using errcode = '22023';
  end if;

  if exists (
    select 1 from app_sale.kh_tru_so x
     where x.ma_kh_con = new.ma_kh_con
       and x.id is distinct from new.id
       and coalesce(x.tu_thang, '0000-00') <= coalesce(new.den_thang, '9999-99')
       and coalesce(new.tu_thang, '0000-00') <= coalesce(x.den_thang, '9999-99')
  ) then
    raise exception 'kh_tru_so: mã % đã gộp về trụ sở khác trong khoảng tháng này', new.ma_kh_con
      using errcode = '23P01';
  end if;

  if exists (select 1 from app_sale.kh_tru_so x
              where x.ma_kh_con = new.ma_kh_cha and x.id is distinct from new.id) then
    raise exception 'kh_tru_so: % đang là chi nhánh của mã khác, không làm trụ sở được', new.ma_kh_cha
      using errcode = '23514';
  end if;

  if exists (select 1 from app_sale.kh_tru_so x
              where x.ma_kh_cha = new.ma_kh_con and x.id is distinct from new.id) then
    raise exception 'kh_tru_so: % đang là trụ sở của mã khác, không làm chi nhánh được', new.ma_kh_con
      using errcode = '23514';
  end if;

  return new;
end;
$$;

drop trigger if exists trg_kh_tru_so_kiem_tra on app_sale.kh_tru_so;
create trigger trg_kh_tru_so_kiem_tra
  before insert or update on app_sale.kh_tru_so
  for each row execute function app_sale.kh_tru_so_kiem_tra();

-- Bản trước của mọi dòng bị chuyển (để dựng lại nếu cần)
create table if not exists app_sale.kh_tru_so_log (
  id            bigint generated always as identity primary key,
  kh_tru_so_id  bigint,
  ma_kh_con     text,
  ma_kh_cha     text,
  bang          text not null,
  ban_ghi_id    bigint,
  truoc         jsonb,
  nguoi         text,
  luc           timestamptz not null default now()
);
create index if not exists idx_kh_tru_so_log_cap on app_sale.kh_tru_so_log (ma_kh_con, ma_kh_cha);

alter table app_sale.kh_tru_so_log enable row level security;
revoke all on app_sale.kh_tru_so_log from public, anon, authenticated;
grant select, insert on app_sale.kh_tru_so_log to service_role;

-- 2) Thực hiện từ hóa đơn: áp ánh xạ sau bước chia PS ----------------------
--    Thân view giữ như bản live (20261123100000), chỉ đổi mã/tên KH và thêm
--    cột ma_kh_goc ở cuối (mã trên hóa đơn, để xem chi tiết theo chi nhánh).
create or replace view app_sale.hoa_don_actual_theo_ma as
with ps_map as (
  select distinct on (lower(btrim(dm_ps.ten_ps)))
         lower(btrim(dm_ps.ten_ps)) as k,
         dm_ps.ps,
         dm_ps.area,
         dm_ps.bu
    from shared.dm_ps
   order by lower(btrim(dm_ps.ten_ps)), (dm_ps.trang_thai = 'Active'::text) desc
), vt_map as (
  select distinct on (v.ma_bravo) v.ma_bravo, v.ma_san_pham
    from shared.dm_vat_tu v
   where v.ma_bravo is not null
     and nullif(btrim(v.ma_san_pham), '') is not null
   order by v.ma_bravo, v.id
), base as (
  select h.thang as thang_ke_hoach,
         coalesce(d.ps, h.ten_ps) as ps,
         coalesce(g.ma_kh_cha, h.ma_kh) as ma_khach_hang,
         h.bo_vat_tu,
         h.san_pham,
         vt.ma_san_pham,
         h.so_luong,
         h.tong_gia_ban,
         d.area as mien,
         coalesce(d.bu, nullif(btrim(h.bu), ''::text)) as bu,
         h.nhom_san_pham,
         coalesce(g.ten_kh_cha, h.ten_kh) as khach_hang,
         h.ma_kh as ma_kh_goc
    from app_sale.hoa_don_bovattu_chia h
    left join ps_map d on d.k = lower(btrim(h.ten_ps))
    left join vt_map vt on vt.ma_bravo = h.ma_vat_tu
    left join app_sale.kh_tru_so g
      on g.ma_kh_con = h.ma_kh
     and (g.tu_thang is null or h.thang >= g.tu_thang)
     and (g.den_thang is null or h.thang <= g.den_thang)
)
select thang_ke_hoach,
       max(mien) as mien,
       ps,
       ma_khach_hang,
       max(khach_hang) as khach_hang,
       max(bu) as bu,
       max(nhom_san_pham) as nhom_san_pham,
       bo_vat_tu,
       san_pham,
       ma_san_pham,
       sum(so_luong) as sl_thuc_hien,
       sum(tong_gia_ban) / nullif(sum(so_luong), 0::numeric) as don_gia,
       sum(tong_gia_ban) as doanh_thu_thuc_hien,
       ma_kh_goc
  from base
 group by thang_ke_hoach, ps, ma_khach_hang, bo_vat_tu, san_pham, ma_san_pham, ma_kh_goc;

revoke all on app_sale.hoa_don_actual_theo_ma from public, anon, authenticated;
grant select on app_sale.hoa_don_actual_theo_ma to service_role;

-- 3) Dòng hợp đồng thầu: mã trụ sở cho liên kết quota ----------------------
--    Hợp đồng có hiệu lực nhiều tháng: lấy ánh xạ có khoảng chồng với
--    [ngày ký, thời hạn], ưu tiên khoảng bắt đầu muộn nhất.
create or replace view app_sale.v_hop_dong_dong as
with k as (
  select v_khoa_so_sanh_sp.nut, v_khoa_so_sanh_sp.khoa
    from app_sale.v_khoa_so_sanh_sp
), ncc as (
  select distinct on (btrim(v.ma_ncc)) btrim(v.ma_ncc) as ma_ncc, k.khoa
    from shared.dm_vat_tu v
    join k on k.nut = ('S:'::text || btrim(v.ma_san_pham))
   where coalesce(btrim(v.ma_ncc), ''::text) <> all (array[''::text, 'Chưa có'::text])
   order by btrim(v.ma_ncc), k.khoa
), ps as (
  select distinct on (dm_ps.ten_ps) dm_ps.ten_ps, dm_ps.ps
    from shared.dm_ps
   order by dm_ps.ten_ps, (dm_ps.trang_thai = 'Active'::text) desc, dm_ps.ps
)
select i.id as contract_item_id,
       c.ma_hd,
       c.so_hd,
       c.ngay_ky,
       c.thoi_han,
       c.khay,
       c.mien,
       coalesce(g.ma_kh_cha, c.ma_kh) as ma_kh,
       coalesce(g.ten_kh_cha, c.ten_kh) as ten_kh,
       c.ten_ps,
       ps.ps,
       c.so_bao_gia,
       c.so_goi_thau,
       c.is_ngoai_khoa,
       i.ma_chung,
       i.ma_ncc,
       i.ten_hang_hoa,
       i.so_luong,
       i.don_gia,
       i.so_luong * i.don_gia as thanh_tien,
       coalesce(kc.khoa, ncc.khoa) as khoa_sp,
       case
         when kc.khoa is not null then 'ma_chung'::text
         when ncc.khoa is not null then 'ma_ncc'::text
         else null::text
       end as nguon_map,
       c.ma_kh as ma_kh_goc
  from app_contract.contract_items i
  join app_contract.contract_contracts c using (ma_hd)
  left join k kc on kc.nut = ('C:'::text || btrim(i.ma_chung))
  left join ncc on kc.khoa is null and ncc.ma_ncc = btrim(i.ma_ncc)
  left join ps on ps.ten_ps = c.ten_ps
  left join lateral (
    select g.ma_kh_cha, g.ten_kh_cha
      from app_sale.kh_tru_so g
     where g.ma_kh_con = c.ma_kh
       and (g.den_thang is null or g.den_thang >= to_char(c.ngay_ky, 'YYYY-MM'))
       and (g.tu_thang is null or c.thoi_han is null or g.tu_thang <= to_char(c.thoi_han, 'YYYY-MM'))
     order by g.tu_thang desc nulls last
     limit 1
  ) g on true;

-- 4) Chuyển kế hoạch / quota đang đứng tên chi nhánh sang trụ sở -----------
create or replace function app_sale.chuyen_ke_hoach_tru_so(p_id bigint, p_actor text)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5min'
as $$
declare
  m         app_sale.kh_tru_so;
  v_ids     bigint[];
  v_gop     jsonb := jsonb_build_object('nhom', 0, 'xoa', 0);
  v_dot     int := 0;
  v_dot_gop int := 0;
  v_quota   int := 0;
  v_quota_cong  int := 0;
  v_dot_so_moi  int := 0;
  v_dot_moi int;
  v_n       int;
  v_gt      int := 0;
  v_alias   int := 0;
  v_con_lai int := 0;
  d         record;
  q         record;
  v_dich    record;
begin
  select * into m from app_sale.kh_tru_so where id = p_id;
  if m.id is null then
    raise exception 'khong_ton_tai';
  end if;

  -- Đổi mã KH có thể tạm trùng khoá với dòng trụ sở đã có; gộp xong mới kiểm.
  set constraints shared.uq_sale_target_khoa deferred;

  -- 4a) Kế hoạch (cả dòng OOP: lần đồng bộ sau tự dựng lại theo mã trụ sở)
  insert into app_sale.kh_tru_so_log (kh_tru_so_id, ma_kh_con, ma_kh_cha, bang, ban_ghi_id, truoc, nguoi)
  select m.id, m.ma_kh_con, m.ma_kh_cha, 'sale_target', s.id, to_jsonb(s), p_actor
    from shared.sale_target s
   where s.ma_khach_hang = m.ma_kh_con
     and (m.tu_thang is null or s.thang_ke_hoach >= m.tu_thang)
     and (m.den_thang is null or s.thang_ke_hoach <= m.den_thang);

  -- Trigger giu_khoa trên sale_target tự kéo đợt thầu / quota theo khoá khi
  -- khoá cũ không còn dòng kế hoạch nào trong năm tài chính.
  with u as (
    update shared.sale_target s
       set ma_khach_hang = m.ma_kh_cha,
           khach_hang    = coalesce(m.ten_kh_cha, s.khach_hang),
           updated_at    = now()
     where s.ma_khach_hang = m.ma_kh_con
       and (m.tu_thang is null or s.thang_ke_hoach >= m.tu_thang)
       and (m.den_thang is null or s.thang_ke_hoach <= m.den_thang)
    returning s.id
  )
  select array_agg(id) into v_ids from u;

  if v_ids is not null then
    v_gop := shared.gop_dong_trung_sale_target(v_ids);
  end if;

  -- 4b) Đợt thầu còn đứng tên chi nhánh (trigger giu_khoa đã chuyển phần không
  --     trùng). Chỉ xét năm tài chính có tháng trong khoảng và PS × nhóm mà chi
  --     nhánh không còn dòng kế hoạch trong năm đó.
  --     Trùng số đợt ở trụ sở:
  --       - cùng tháng thầu + cùng nguồn = cùng một đợt -> bỏ đợt chi nhánh,
  --         quota cùng đợt cộng vào trụ sở ở bước 4c;
  --       - khác (vd đợt thầu cũ theo HĐ khác) -> đánh số đợt mới ở trụ sở,
  --         quota chi nhánh của đợt đó đổi theo số mới.
  for d in
    select t.* from shared.dot_thau t
     where t.ma_khach_hang = m.ma_kh_con
       and public.fy_from_thang(coalesce(m.tu_thang, '2000-01')) <= t.nam_tai_chinh
       and (m.den_thang is null or public.fy_from_thang(m.den_thang) >= t.nam_tai_chinh)
       and not exists (
         select 1 from shared.sale_target s
          where s.nam_tai_chinh = t.nam_tai_chinh and coalesce(s.ps, '') = t.ps
            and s.ma_khach_hang = m.ma_kh_con and coalesce(s.nhom_san_pham, '') = t.nhom_san_pham
            and not coalesce(s.ngoai_ke_hoach, false))
     order by t.nam_tai_chinh, t.ps, t.nhom_san_pham, t.loai, t.dot
  loop
    v_dich := null;
    select * into v_dich from shared.dot_thau x
     where x.nam_tai_chinh = d.nam_tai_chinh and x.ps = d.ps and x.ma_khach_hang = m.ma_kh_cha
       and x.nhom_san_pham = d.nhom_san_pham and x.loai = d.loai and x.dot = d.dot;
    insert into app_sale.kh_tru_so_log (kh_tru_so_id, ma_kh_con, ma_kh_cha, bang, ban_ghi_id, truoc, nguoi)
    values (m.id, m.ma_kh_con, m.ma_kh_cha, 'dot_thau', d.id, to_jsonb(d), p_actor);
    if v_dich.id is null then
      update shared.dot_thau
         set ma_khach_hang = m.ma_kh_cha, updated_at = now(), updated_by = 'tru_so'
       where id = d.id;
      v_dot := v_dot + 1;
    elsif v_dich.thang_thau is not distinct from d.thang_thau
      and v_dich.nguon is not distinct from d.nguon then
      delete from shared.dot_thau where id = d.id;
      v_dot_gop := v_dot_gop + 1;
    else
      -- số mới lớn hơn mọi đợt cùng loại ở cả trụ sở lẫn chi nhánh, để đổi số
      -- quota chi nhánh không đụng khoá duy nhất
      select greatest(coalesce(max(x.dot), 0), d.dot) + 1 into v_dot_moi
        from shared.dot_thau x
       where x.nam_tai_chinh = d.nam_tai_chinh and x.ps = d.ps
         and x.ma_khach_hang in (m.ma_kh_cha, m.ma_kh_con)
         and x.nhom_san_pham = d.nhom_san_pham and x.loai = d.loai;
      select coalesce(max(t.dot), 0) + 1 into v_n
        from shared.quota_thau t
       where t.nam_tai_chinh = d.nam_tai_chinh and t.ps = d.ps
         and t.ma_khach_hang in (m.ma_kh_cha, m.ma_kh_con)
         and t.nhom_san_pham = d.nhom_san_pham and t.loai = d.loai;
      v_dot_moi := greatest(v_dot_moi, v_n);
      update shared.quota_thau t
         set dot = v_dot_moi, updated_at = now(), updated_by = 'tru_so'
       where t.nam_tai_chinh = d.nam_tai_chinh and t.ps = d.ps and t.ma_khach_hang = m.ma_kh_con
         and t.nhom_san_pham = d.nhom_san_pham and t.loai = d.loai and t.dot = d.dot;
      update shared.dot_thau
         set ma_khach_hang = m.ma_kh_cha, dot = v_dot_moi, updated_at = now(), updated_by = 'tru_so'
       where id = d.id;
      v_dot_so_moi := v_dot_so_moi + 1;
    end if;
  end loop;

  -- 4c) Quota còn đứng tên chi nhánh, cùng điều kiện năm × PS × nhóm như 4b.
  --     Trụ sở đã có cùng khoá × loại × đợt -> cộng số lượng vào dòng trụ sở,
  --     chuyển liên kết hợp đồng sang dòng đó rồi xoá dòng chi nhánh.
  --     Không trùng -> chuyen_quota_khoa (tự chép đợt nếu trụ sở chưa có).
  for q in
    select t.* from shared.quota_thau t
     where t.ma_khach_hang = m.ma_kh_con
       and public.fy_from_thang(coalesce(m.tu_thang, '2000-01')) <= t.nam_tai_chinh
       and (m.den_thang is null or public.fy_from_thang(m.den_thang) >= t.nam_tai_chinh)
       and not exists (
         select 1 from shared.sale_target s
          where s.nam_tai_chinh = t.nam_tai_chinh and coalesce(s.ps, '') = t.ps
            and s.ma_khach_hang = m.ma_kh_con and coalesce(s.nhom_san_pham, '') = t.nhom_san_pham
            and not coalesce(s.ngoai_ke_hoach, false))
     order by t.id
  loop
    insert into app_sale.kh_tru_so_log (kh_tru_so_id, ma_kh_con, ma_kh_cha, bang, ban_ghi_id, truoc, nguoi)
    values (m.id, m.ma_kh_con, m.ma_kh_cha, 'quota_thau', q.id, to_jsonb(q), p_actor);
    v_dich := null;
    select * into v_dich from shared.quota_thau x
     where x.nam_tai_chinh = q.nam_tai_chinh and x.ps = q.ps and x.ma_khach_hang = m.ma_kh_cha
       and x.nhom_san_pham = q.nhom_san_pham and x.bo_vat_tu = q.bo_vat_tu
       and x.san_pham = q.san_pham and x.don_gia = q.don_gia
       and x.loai = q.loai and x.dot = q.dot;
    if v_dich.id is null then
      v_quota := v_quota + shared.chuyen_quota_khoa(
        q.nam_tai_chinh, q.ps, m.ma_kh_con, q.nhom_san_pham, q.bo_vat_tu, q.san_pham, q.don_gia,
        q.nam_tai_chinh, q.ps, m.ma_kh_cha, q.nhom_san_pham, q.bo_vat_tu, q.san_pham, q.don_gia,
        null, null, m.ten_kh_cha, 'tru_so');
    else
      update shared.quota_thau
         set so_luong = coalesce(so_luong, 0) + coalesce(q.so_luong, 0),
             updated_at = now(), updated_by = 'tru_so'
       where id = v_dich.id;
      -- liên kết HĐ: cùng dòng HĐ đã gắn ở trụ sở -> cộng SL quota, còn lại chuyển id
      update app_sale.quota_hop_dong a
         set sl_quota = coalesce(a.sl_quota, 0) + coalesce(b.sl_quota, 0)
        from app_sale.quota_hop_dong b
       where a.quota_id = v_dich.id and b.quota_id = q.id
         and a.contract_item_id is not distinct from b.contract_item_id
         and a.khoa_sp is not distinct from b.khoa_sp;
      update app_sale.quota_hop_dong b
         set quota_id = v_dich.id
       where b.quota_id = q.id
         and not exists (select 1 from app_sale.quota_hop_dong a
                          where a.quota_id = v_dich.id
                            and a.contract_item_id is not distinct from b.contract_item_id
                            and a.khoa_sp is not distinct from b.khoa_sp);
      delete from shared.quota_thau where id = q.id;  -- liên kết trùng còn lại xoá theo cascade
      insert into app_sale.quota_chuan_hoa_log (buoc, bang, ban_ghi_id, truoc, sau)
      values ('tru_so_cong', 'quota_thau', q.id, to_jsonb(q), jsonb_build_object('vao', v_dich.id));
      v_quota_cong := v_quota_cong + 1;
    end if;
  end loop;

  -- 4d) Giải trình và alias khoá SP (không theo tháng)
  with u as (
    update app_sale.giai_trinh set customer_id = m.ma_kh_cha
     where customer_id = m.ma_kh_con
    returning 1
  ) select count(*) into v_gt from u;

  with u as (
    update app_sale.khoa_sp_alias a set ma_kh = m.ma_kh_cha
     where a.ma_kh = m.ma_kh_con
       and not exists (select 1 from app_sale.khoa_sp_alias b
                        where b.ma_kh = m.ma_kh_cha and b.nut_tu is not distinct from a.nut_tu)
    returning 1
  ) select count(*) into v_alias from u;

  select count(*) into v_con_lai
    from shared.sale_target s
   where s.ma_khach_hang = m.ma_kh_con
     and (m.tu_thang is null or s.thang_ke_hoach >= m.tu_thang)
     and (m.den_thang is null or s.thang_ke_hoach <= m.den_thang);

  return jsonb_build_object(
    'sale_target', coalesce(array_length(v_ids, 1), 0),
    'gop_nhom',    coalesce((v_gop->>'nhom')::int, 0),
    'gop_xoa',     coalesce((v_gop->>'xoa')::int, 0),
    'dot_thau',    v_dot,
    'dot_gop',     v_dot_gop,
    'dot_so_moi',  v_dot_so_moi,
    'quota',       v_quota,
    'quota_cong',  v_quota_cong,
    'giai_trinh',  v_gt,
    'alias',       v_alias,
    'con_lai',     v_con_lai
  );
end;
$$;

revoke all on function app_sale.chuyen_ke_hoach_tru_so(bigint, text) from public, anon, authenticated;
grant execute on function app_sale.chuyen_ke_hoach_tru_so(bigint, text) to service_role;

-- 5) RPC cho app (edge function gọi bằng service_role) -----------------------

-- Danh sách ánh xạ + số liệu kiểm tra
create or replace function public.get_kh_tru_so()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(r) order by r.ma_kh_cha, r.ma_kh_con, r.tu_thang nulls first), '[]'::jsonb)
    from (
      select g.id, g.ma_kh_con, g.ma_kh_cha, g.tu_thang, g.den_thang, g.ghi_chu,
             coalesce(nullif(btrim(kc.customer_alias), ''), kc.customer_name) as ten_con,
             coalesce(nullif(btrim(kp.customer_alias), ''), kp.customer_name, g.ten_kh_cha) as ten_cha,
             -- dòng kế hoạch còn đứng tên chi nhánh trong khoảng (nên = 0)
             (select count(*) from shared.sale_target s
               where s.ma_khach_hang = g.ma_kh_con
                 and not coalesce(s.ngoai_ke_hoach, false)
                 and (g.tu_thang is null or s.thang_ke_hoach >= g.tu_thang)
                 and (g.den_thang is null or s.thang_ke_hoach <= g.den_thang)) as so_dong_con_lai,
             -- doanh thu hóa đơn chi nhánh trong khoảng (đang tính vào trụ sở)
             (select sum(h.tong_gia_ban) from app_sale.hoa_don_bovattu h
               where h.ma_kh = g.ma_kh_con
                 and (g.tu_thang is null or h.thang >= g.tu_thang)
                 and (g.den_thang is null or h.thang <= g.den_thang)) as doanh_thu_hd,
             g.created_by, g.created_at, g.updated_by, g.updated_at
        from app_sale.kh_tru_so g
        left join shared.dm_khach_hang kc on kc.customer_id = g.ma_kh_con
        left join shared.dm_khach_hang kp on kp.customer_id = g.ma_kh_cha
    ) r;
$$;

-- Thêm / sửa ánh xạ, rồi chuyển kế hoạch đang đứng tên chi nhánh sang trụ sở.
-- p_id null = thêm mới.
create or replace function public.luu_kh_tru_so(
  p_id        bigint,
  p_con       text,
  p_cha       text,
  p_tu_thang  text,
  p_den_thang text,
  p_ghi_chu   text,
  p_actor     text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '5min'
as $$
declare
  v_con text := btrim(coalesce(p_con, ''));
  v_cha text := btrim(coalesce(p_cha, ''));
  v_ten text;
  v_row app_sale.kh_tru_so;
  v_chuyen jsonb;
begin
  if v_con = '' or v_cha = '' then
    raise exception 'kh_tru_so: thiếu mã chi nhánh hoặc mã trụ sở' using errcode = '22023';
  end if;

  select customer_name into v_ten from shared.dm_khach_hang where customer_id = v_cha;
  if v_ten is null then
    raise exception 'kh_tru_so: mã trụ sở % không có trong danh mục khách hàng', v_cha
      using errcode = '02000';
  end if;

  -- một admin sửa một lúc; khoá bảng để kiểm tra chồng khoảng không bị chen
  lock table app_sale.kh_tru_so in share row exclusive mode;

  if p_id is null then
    insert into app_sale.kh_tru_so
           (ma_kh_con, ma_kh_cha, ten_kh_cha, tu_thang, den_thang, ghi_chu, created_by, updated_by)
    values (v_con, v_cha, v_ten, p_tu_thang, p_den_thang,
            nullif(btrim(coalesce(p_ghi_chu, '')), ''), p_actor, p_actor)
    returning * into v_row;
  else
    update app_sale.kh_tru_so
       set ma_kh_con = v_con, ma_kh_cha = v_cha, ten_kh_cha = v_ten,
           tu_thang = p_tu_thang, den_thang = p_den_thang,
           ghi_chu = nullif(btrim(coalesce(p_ghi_chu, '')), ''),
           updated_by = p_actor, updated_at = now()
     where id = p_id
    returning * into v_row;
    if v_row.id is null then
      raise exception 'khong_ton_tai';
    end if;
  end if;

  v_chuyen := app_sale.chuyen_ke_hoach_tru_so(v_row.id, p_actor);
  return jsonb_build_object('row', to_jsonb(v_row), 'chuyen', v_chuyen);
end;
$$;

-- Chạy lại bước chuyển (khi có dòng kế hoạch mới lỡ đứng tên chi nhánh)
create or replace function public.chuyen_kh_tru_so(p_id bigint, p_actor text)
returns jsonb
language sql
security definer
set search_path = ''
set statement_timeout = '5min'
as $$
  select app_sale.chuyen_ke_hoach_tru_so(p_id, p_actor);
$$;

-- Xoá ánh xạ: hóa đơn chi nhánh tính lại theo mã chi nhánh từ lần đồng bộ sau.
-- Kế hoạch đã gộp ở trụ sở giữ nguyên (bản trước nằm trong kh_tru_so_log).
create or replace function public.xoa_kh_tru_so(p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row app_sale.kh_tru_so;
begin
  delete from app_sale.kh_tru_so where id = p_id returning * into v_row;
  if v_row.id is null then
    raise exception 'khong_ton_tai';
  end if;
  return to_jsonb(v_row);
end;
$$;

revoke all on function public.get_kh_tru_so()                                        from public, anon, authenticated;
revoke all on function public.luu_kh_tru_so(bigint, text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.chuyen_kh_tru_so(bigint, text)                          from public, anon, authenticated;
revoke all on function public.xoa_kh_tru_so(bigint)                                   from public, anon, authenticated;
grant execute on function public.get_kh_tru_so()                                        to service_role;
grant execute on function public.luu_kh_tru_so(bigint, text, text, text, text, text, text) to service_role;
grant execute on function public.chuyen_kh_tru_so(bigint, text)                          to service_role;
grant execute on function public.xoa_kh_tru_so(bigint)                                   to service_role;

-- 6) Tìm hóa đơn: gõ mã trụ sở cũng ra hóa đơn của chi nhánh ----------------
create or replace function public.tim_hoa_don(p_q text, p_limit integer default 50)
returns jsonb
language sql
stable
security definer
set search_path to 'public', 'app_sale'
as $$
  with q as (select btrim(coalesce(p_q, '')) as s)
  select coalesce(jsonb_agg(to_jsonb(r) order by r.ngay_tai_lieu desc, r.so_tai_lieu), '[]'::jsonb)
    from (
      select b.so_tai_lieu, b.ngay_tai_lieu,
             max(b.thang)  as thang,
             max(b.ma_kh)  as ma_kh,
             max(b.ten_kh) as ten_kh,
             string_agg(distinct b.ten_ps, ', ')        as ten_ps,
             string_agg(distinct b.nhom_san_pham, ', ') as nhom_san_pham,
             count(*)            as so_dong,
             sum(b.so_luong)     as so_luong,
             sum(b.tong_gia_ban) as doanh_thu,
             coalesce(bool_or(x.dang_loai_tru), false) as dang_loai_tru,
             bool_or(x.id is not null)                 as da_khai_bao
        from app_sale.hoa_don_bovattu b
        cross join q
        left join app_sale.hoa_don_loai_tru x
          on x.so_tai_lieu = b.so_tai_lieu and x.ngay_tai_lieu = b.ngay_tai_lieu
       where length(q.s) >= 2
         and (b.so_tai_lieu ilike q.s || '%'
              or b.so_hd    ilike '%' || q.s || '%'
              or b.ma_kh    ilike q.s
              or b.ten_kh   ilike '%' || q.s || '%'
              or b.ma_kh in (select g.ma_kh_con from app_sale.kh_tru_so g where g.ma_kh_cha ilike q.s))
       group by b.so_tai_lieu, b.ngay_tai_lieu
       order by b.ngay_tai_lieu desc, b.so_tai_lieu
       limit greatest(1, least(coalesce(p_limit, 50), 200))
    ) r;
$$;

revoke all on function public.tim_hoa_don(text, integer) from public, anon, authenticated;
grant execute on function public.tim_hoa_don(text, integer) to service_role;
