-- Danh sách năm tài chính của Sale Target và năm đang chạy (B1, bước 1).
-- FYyy = tháng 4 năm yy → tháng 3 năm sau, 12 tháng suy từ mã năm (shared.nam_tai_chinh_cua_thang).
-- Edge function sale_target-api đọc bảng này thay cho 12 tháng FY26 viết cứng trong mã; chưa có
-- bảng thì API tự coi FY26 là năm đang chạy, nên chạy migration trước hay sau khi deploy đều được.
-- Chỉ thêm bảng mới, không đụng dữ liệu đang có. Hoàn tác: supabase/rollbacks/.

create table if not exists shared.nam_tai_chinh (
  fy         text primary key check (fy ~ '^FY[0-9]{2}$'),
  trang_thai text not null check (trang_thai in ('dang_lap', 'dang_chay', 'da_khoa')),
  updated_at timestamptz not null default now()
);

comment on table shared.nam_tai_chinh is
  'Năm tài chính của Sale Target: dang_lap = đang lập kế hoạch, dang_chay = năm mặc định của app, da_khoa = chỉ xem.';

-- Nhiều nhất một năm đang chạy.
create unique index if not exists uq_nam_tai_chinh_dang_chay
  on shared.nam_tai_chinh (trang_thai) where trang_thai = 'dang_chay';

-- Chỉ edge function (service_role) đọc và ghi.
alter table shared.nam_tai_chinh enable row level security;
revoke all on shared.nam_tai_chinh from public, anon, authenticated;
grant select, insert, update, delete on shared.nam_tai_chinh to service_role;

insert into shared.nam_tai_chinh (fy, trang_thai) values ('FY26', 'dang_chay')
on conflict (fy) do nothing;

notify pgrst, 'reload schema';
