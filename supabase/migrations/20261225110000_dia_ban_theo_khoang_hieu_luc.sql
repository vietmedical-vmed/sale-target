-- Địa bàn chỉ ghi vào kế hoạch trong khoảng hiệu lực, và gia hạn hàng loạt (B1, bước 2).
--
-- VÌ SAO
--   Từ 2026-08-07 apply_dia_ban_to_plan ghi PS cho MỌI tháng của tổ hợp (BU × KH × ngành hàng).
--   Khi có kế hoạch FY27, đổi PS cho năm mới sẽ đổi luôn PS của FY26 và FY25. Yêu cầu
--   2026-12-25 thay yêu cầu 2026-08-07: chỉ ghi các tháng trong [tu_thang, den_thang].
--
-- THAY ĐỔI
--   1. apply_dia_ban_to_plan   chỉ ghi tháng trong khoảng; "nhiều PS" tính theo THỜI GIAN giao nhau
--                              (PS A đến 03/2027 rồi PS B từ 04/2027 không phải chồng lấn).
--   2. dep_dia_ban_chong_lan   chỉ xoá bản giao thời gian với PS đang hiệu lực. Bản cũ xoá mọi bản
--                              khác PS, tức xoá luôn người phụ trách năm sau.
--   3. chuyen_dia_ban          bỏ kiểm khoảng trống: đóng và mở liền mạch không tạo khoảng trống,
--                              còn khoảng trống có sẵn (dòng FY25) làm lệnh chuyển luôn bị huỷ.
--   4. delete_dm_dia_ban       chỉ chặn khi tháng thiếu nằm trong khoảng của bản vừa xoá (cùng lý do).
--   5. chuyen_dia_ban_hang_loat (mới)  đổi PS từ một tháng cho nhiều bản, một giao dịch, rồi áp.
--   6. gia_han_dia_ban          (mới)  kéo dài den_thang cho nhiều bản, có chế độ xem trước.
--
-- Migration chỉ đổi hàm, không sửa dòng dữ liệu nào. Hoàn tác: supabase/rollbacks/.
begin;

-- ── 1) Áp địa bàn vào kế hoạch ───────────────────────────────────────────
create or replace function public.apply_dia_ban_to_plan(p_ids bigint[])
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'shared'
as $function$
declare
  v_upd integer := 0;
  v_amb integer := 0;
  v_cfg integer := 0;
  v_ids bigint[];
  v_gop jsonb := jsonb_build_object('nhom', 0, 'xoa', 0);
begin
  create temp table _cfg on commit drop as
  select d.id, d.bu, d.cust_key, d.nhom_san_pham, d.mien, d.ps,
         d.tu_thang, coalesce(d.den_thang, '9999-12') as het,
         exists (select 1
                   from dm_dia_ban d2
                  where d2.bu            = d.bu
                    and d2.cust_key      = d.cust_key
                    and d2.nhom_san_pham = d.nhom_san_pham
                    and d2.active
                    and d2.ps <> d.ps
                    and d2.tu_thang <= coalesce(d.den_thang, '9999-12')
                    and d.tu_thang  <= coalesce(d2.den_thang, '9999-12')) as chong_lan
  from   dm_dia_ban d
  where  d.id = any(coalesce(p_ids, '{}'::bigint[]))
    and  d.active;

  select count(*) filter (where chong_lan), count(*) filter (where not chong_lan)
    into v_amb, v_cfg
    from _cfg;

  if v_cfg > 0 then
    -- Dời PS có thể dồn dòng của 2 PS về cùng khoá → hoãn ràng buộc trùng,
    -- gộp các dòng vừa dời, rồi kiểm tra lại ngay.
    set constraints shared.uq_sale_target_khoa deferred;

    with u as (
      update sale_target s set
        ps         = c.ps,
        mien       = coalesce(c.mien, s.mien),
        updated_at = now()
      from  (select * from _cfg where not chong_lan) c
      where s.bu            = c.bu
        and s.nhom_san_pham = c.nhom_san_pham
        and coalesce(nullif(btrim(coalesce(s.ma_khach_hang, '')), ''), btrim(s.khach_hang)) = c.cust_key
        and s.thang_ke_hoach between c.tu_thang and c.het
        and (s.ps is distinct from c.ps
             or s.mien is distinct from coalesce(c.mien, s.mien))
      returning s.id
    )
    select array_agg(id), count(*) into v_ids, v_upd from u;

    if v_upd > 0 then
      v_gop := shared.gop_dong_trung_sale_target(v_ids);
    end if;

    set constraints shared.uq_sale_target_khoa immediate;
  end if;

  return jsonb_build_object('applied', v_cfg, 'ambiguous', v_amb, 'updated_rows', v_upd,
                            'merged_rows', v_gop->'xoa');
end;
$function$;

comment on function public.apply_dia_ban_to_plan(bigint[]) is
  'Ghi PS/Miền từ dm_dia_ban xuống sale_target cho các tháng trong [tu_thang, den_thang] của từng bản. Bản giao thời gian với bản của PS khác thì bỏ qua và đếm ở ambiguous.';

-- ── 2) Dọn chồng lấn ─────────────────────────────────────────────────────
create or replace function public.dep_dia_ban_chong_lan(p_thang text)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'shared'
as $function$
declare
  v_deleted   int := 0;
  v_resolved  int := 0;
  v_amb_list  jsonb := '[]'::jsonb;
  v_apply     jsonb;
  v_keep_ids  bigint[];
begin
  if p_thang is null or p_thang !~ '^[0-9]{4}-[0-9]{2}$' then
    raise exception 'thang_khong_hop_le: tháng phải dạng YYYY-MM' using errcode = '22023';
  end if;

  -- Tổ hợp có ít nhất 2 bản khác PS GIAO THỜI GIAN, kèm số PS đang hiệu lực tại p_thang.
  -- eff_ps chỉ dùng khi n_eff_ps = 1.
  create temp table _tup on commit drop as
  select d.bu, d.cust_key, d.nhom_san_pham,
         count(distinct d.ps) as n_ps,
         count(distinct d.ps) filter (where d.tu_thang <= p_thang
                                        and coalesce(d.den_thang, '9999-12') >= p_thang) as n_eff_ps,
         min(d.ps) filter (where d.tu_thang <= p_thang
                             and coalesce(d.den_thang, '9999-12') >= p_thang) as eff_ps,
         max(d.khach_hang) as khach_hang
    from dm_dia_ban d
   where d.active
     and exists (select 1
                   from dm_dia_ban a
                   join dm_dia_ban b
                     on b.bu = a.bu and b.cust_key = a.cust_key and b.nhom_san_pham = a.nhom_san_pham
                    and b.active and b.ps <> a.ps
                    and a.tu_thang <= coalesce(b.den_thang, '9999-12')
                    and b.tu_thang <= coalesce(a.den_thang, '9999-12')
                  where a.active
                    and a.bu = d.bu and a.cust_key = d.cust_key and a.nhom_san_pham = d.nhom_san_pham)
   group by d.bu, d.cust_key, d.nhom_san_pham;

  select coalesce(jsonb_agg(jsonb_build_object(
           'bu', bu, 'cust_key', cust_key, 'khach_hang', khach_hang,
           'nhom_san_pham', nhom_san_pham, 'n_ps', n_ps, 'n_eff_ps', n_eff_ps)), '[]'::jsonb)
    into v_amb_list
    from _tup where n_eff_ps <> 1;

  -- Tổ hợp có đúng 1 PS hiệu lực tại tháng đó: xoá bản của PS khác giao thời gian với PS này.
  -- Bản nối tiếp (năm trước / năm sau) được giữ.
  with del as (
    delete from dm_dia_ban d
    using _tup t
    where t.n_eff_ps = 1
      and d.bu            = t.bu
      and d.cust_key      = t.cust_key
      and d.nhom_san_pham = t.nhom_san_pham
      and d.active
      and d.ps           <> t.eff_ps
      and exists (select 1 from dm_dia_ban e
                   where e.bu = d.bu and e.cust_key = d.cust_key and e.nhom_san_pham = d.nhom_san_pham
                     and e.active and e.ps = t.eff_ps
                     and e.tu_thang <= coalesce(d.den_thang, '9999-12')
                     and d.tu_thang <= coalesce(e.den_thang, '9999-12'))
    returning d.id
  )
  select count(*) into v_deleted from del;

  select count(*) into v_resolved from _tup where n_eff_ps = 1;

  select array_agg(d.id) into v_keep_ids
    from dm_dia_ban d
    join _tup t on t.n_eff_ps = 1
               and t.bu            = d.bu
               and t.cust_key      = d.cust_key
               and t.nhom_san_pham = d.nhom_san_pham;

  if v_keep_ids is not null then
    v_apply := public.apply_dia_ban_to_plan(v_keep_ids);
  end if;

  return jsonb_build_object('resolved', v_resolved, 'deleted', v_deleted,
                            'ambiguous', v_amb_list, 'apply', v_apply);
end;
$function$;

comment on function public.dep_dia_ban_chong_lan(text) is
  'Dọn tổ hợp có nhiều PS giao thời gian: nếu đúng 1 PS hiệu lực tại p_thang thì xoá bản của PS khác giao với PS đó rồi áp lại; ngược lại trả về danh sách để người dùng xử lý. Bản nối tiếp thời gian được giữ.';

-- ── 3) Chuyển PS từ một tháng (một bản) ──────────────────────────────────
create or replace function public.chuyen_dia_ban(
  p_id bigint, p_ps_moi text, p_mien text, p_tu_thang text,
  p_bu text, p_mien_scope text, p_ps_scope text, p_groups text[])
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'shared', 'app_sale'
as $function$
declare
  d      dm_dia_ban;
  v_new  bigint;
  v_dong text;
begin
  select * into d from dm_dia_ban where id = p_id for update;
  if not found then
    raise exception 'khong_ton_tai: không còn bản khai báo này' using errcode = '02000';
  end if;
  if (p_bu         is not null and d.bu            <>     p_bu)
  or (p_mien_scope is not null and not shared.mien_in(d.mien, p_mien_scope))
  or (p_ps_scope   is not null and d.ps            <>     p_ps_scope)
  or (p_groups     is not null and not (d.nhom_san_pham = any(p_groups))) then
    raise exception 'out_of_scope: bản khai báo nằm ngoài phạm vi quyền' using errcode = '42501';
  end if;

  if coalesce(btrim(p_ps_moi), '') = '' then
    raise exception 'thieu_du_lieu: chưa chọn PS mới' using errcode = '22023';
  end if;
  if p_tu_thang is null or p_tu_thang !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'thang_khong_hop_le: tháng phải dạng YYYY-MM' using errcode = '22023';
  end if;
  -- Phải nằm TRONG khoảng của bản cũ và không phải tháng bắt đầu của nó (chuyển
  -- ngay từ tháng đầu = sửa sai, dùng đường sửa để không tạo bản rỗng).
  if p_tu_thang <= d.tu_thang then
    raise exception 'thang_khong_hop_le: tháng chuyển phải sau tháng bắt đầu (%) của bản đang chạy — sửa PS tại chỗ nếu chỉ muốn sửa sai', d.tu_thang
      using errcode = '22023';
  end if;
  if d.den_thang is not null and p_tu_thang > d.den_thang then
    raise exception 'thang_khong_hop_le: địa bàn % / % hết hạn % nên chưa đổi PS từ % được — gia hạn địa bàn này trước', d.cust_key, d.nhom_san_pham, d.den_thang, p_tu_thang
      using errcode = '22023';
  end if;
  if btrim(p_ps_moi) = d.ps then
    raise exception 'trung_ps: PS mới trùng PS đang phụ trách' using errcode = '22023';
  end if;

  v_dong := thang_truoc(p_tu_thang);

  begin
    -- Bản mới thừa hưởng đuôi khoảng cũ (NULL = còn hiệu lực).
    insert into dm_dia_ban (bu, ma_khach_hang, khach_hang, nhom_san_pham, mien, ps,
                            active, tu_thang, den_thang)
    values (d.bu, d.ma_khach_hang, d.khach_hang, d.nhom_san_pham,
            nullif(btrim(coalesce(p_mien, '')), ''), btrim(p_ps_moi),
            true, p_tu_thang, d.den_thang)
    returning id into v_new;
  exception when unique_violation then
    raise exception 'dup_dia_ban: đã có bản khai báo cho PS đó từ tháng %', p_tu_thang
      using errcode = '23505';
  end;

  -- Đóng và mở liền mạch nên không sinh khoảng trống; không kiểm v_dia_ban_khoang_trong vì
  -- khoảng trống có sẵn từ trước (dòng FY25) không do lệnh này gây ra.
  update dm_dia_ban set den_thang = v_dong, updated_at = now() where id = p_id;

  return jsonb_build_object('id_cu', p_id, 'den_thang_cu', v_dong, 'id_moi', v_new);
end;
$function$;

-- ── 4) Xoá khai báo ──────────────────────────────────────────────────────
create or replace function public.delete_dm_dia_ban(
  p_ids bigint[], p_bu text, p_mien text, p_ps text, p_groups text[])
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'shared', 'app_sale'
as $function$
declare
  v_req  integer;
  v_ok   integer;
  v_del  integer := 0;
  v_xoa  jsonb;
  v_msg  text;
begin
  select count(*), count(d.id) into v_req, v_ok
    from unnest(coalesce(p_ids, '{}'::bigint[])) as u(id)
    left join dm_dia_ban d
           on d.id = u.id
          and (p_bu     is null or d.bu            =     p_bu)
          and (shared.mien_in(d.mien, p_mien))
          and (p_ps     is null or d.ps            =     p_ps)
          and (p_groups is null or d.nhom_san_pham = any(p_groups));
  if v_req = 0 then
    return jsonb_build_object('deleted', 0);
  end if;
  if v_ok <> v_req then
    raise exception 'out_of_scope: % / % dòng nằm ngoài phạm vi quyền hoặc không còn tồn tại',
                    v_req - v_ok, v_req
      using errcode = '42501';
  end if;

  with x as (
    delete from dm_dia_ban where id = any(p_ids)
    returning bu, cust_key, nhom_san_pham, tu_thang, den_thang
  )
  select count(*), jsonb_agg(to_jsonb(x)) into v_del, v_xoa from x;

  -- Chỉ chặn tháng bị hở DO LẦN XOÁ NÀY (nằm trong khoảng của bản vừa xoá).
  select string_agg(t.line, '; ') into v_msg
  from (
    select g.cust_key || ' / ' || g.nhom_san_pham || ': thiếu ' ||
           string_agg(distinct g.thang_thieu, ', ' order by g.thang_thieu) as line
    from   v_dia_ban_khoang_trong g
    join   jsonb_to_recordset(v_xoa)
             as k(bu text, cust_key text, nhom_san_pham text, tu_thang text, den_thang text)
        on k.bu = g.bu and k.cust_key = g.cust_key and k.nhom_san_pham = g.nhom_san_pham
       and g.thang_thieu between k.tu_thang and coalesce(k.den_thang, '9999-12')
    group  by g.cust_key, g.nhom_san_pham
    limit  3
  ) t;
  if v_msg is not null then
    raise exception 'khoang_trong: % — mỗi tháng đang có kế hoạch phải có người phụ trách', v_msg
      using errcode = '23514';
  end if;

  return jsonb_build_object('deleted', v_del);
end;
$function$;

-- ── 5) Đổi PS từ một tháng cho nhiều bản ─────────────────────────────────
-- p_rows: [{id, ps, mien}]. Bản bắt đầu từ p_tu_thang trở đi thì sửa PS tại chỗ (cả bản đều nằm
-- sau mốc); bản bắt đầu trước đó thì tách tại mốc. Lỗi một bản là huỷ cả lô.
create or replace function public.chuyen_dia_ban_hang_loat(
  p_rows jsonb, p_tu_thang text, p_bu text, p_mien text, p_ps text, p_groups text[])
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  r       record;
  d       shared.dm_dia_ban;
  v_ids   bigint[] := '{}';
  v_tach  integer := 0;
  v_sua   integer := 0;
  v_kq    jsonb;
begin
  if p_tu_thang is null or p_tu_thang !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'thang_khong_hop_le: tháng phải dạng YYYY-MM' using errcode = '22023';
  end if;

  for r in
    select (e->>'id')::bigint as id, btrim(coalesce(e->>'ps', '')) as ps,
           nullif(btrim(coalesce(e->>'mien', '')), '') as mien
      from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) e
     order by 1
  loop
    select * into d from shared.dm_dia_ban where id = r.id for update;
    if found and d.tu_thang >= p_tu_thang then
      if (p_bu     is not null and d.bu <> p_bu)
      or (p_mien   is not null and not shared.mien_in(d.mien, p_mien))
      or (p_ps     is not null and d.ps <> p_ps)
      or (p_groups is not null and not (d.nhom_san_pham = any(p_groups))) then
        raise exception 'out_of_scope: bản khai báo nằm ngoài phạm vi quyền' using errcode = '42501';
      end if;
      if r.ps = '' then
        raise exception 'thieu_du_lieu: chưa chọn PS mới' using errcode = '22023';
      end if;
      begin
        update shared.dm_dia_ban set ps = r.ps, mien = r.mien, updated_at = now() where id = r.id;
      exception when unique_violation then
        raise exception 'dup_dia_ban: đã có bản khai báo cho PS đó từ tháng %', d.tu_thang
          using errcode = '23505';
      end;
      v_ids := v_ids || r.id;
      v_sua := v_sua + 1;
    else
      v_kq  := public.chuyen_dia_ban(r.id, r.ps, r.mien, p_tu_thang, p_bu, p_mien, p_ps, p_groups);
      v_ids := v_ids || (v_kq->>'id_moi')::bigint;
      v_tach := v_tach + 1;
    end if;
  end loop;

  return jsonb_build_object('tach', v_tach, 'sua', v_sua,
                            'apply', public.apply_dia_ban_to_plan(v_ids));
end;
$function$;

comment on function public.chuyen_dia_ban_hang_loat(jsonb, text, text, text, text, text[]) is
  'Đổi PS từ p_tu_thang cho nhiều bản dm_dia_ban trong một giao dịch, rồi áp vào kế hoạch từ tháng đó. Tháng trước mốc giữ PS cũ.';

-- ── 6) Gia hạn hàng loạt ─────────────────────────────────────────────────
-- p_den_thang NULL = không thời hạn. p_xem_truoc = true: chỉ tính, không ghi.
-- Không áp vào kế hoạch: gia hạn không đổi người phụ trách của tháng nào đang có.
create or replace function public.gia_han_dia_ban(
  p_ids bigint[], p_den_thang text, p_xem_truoc boolean,
  p_bu text, p_mien text, p_ps text, p_groups text[])
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_req  integer;
  v_ok   integer;
  v_n    integer := 0;
  v_het  text := coalesce(p_den_thang, '9999-12');
  v_nhan bigint[];
  v_bo   jsonb;
begin
  if p_den_thang is not null and p_den_thang !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'thang_khong_hop_le: tháng phải dạng YYYY-MM' using errcode = '22023';
  end if;

  select count(*), count(d.id) into v_req, v_ok
    from (select distinct unnest(coalesce(p_ids, '{}'::bigint[])) as id) u
    left join shared.dm_dia_ban d
           on d.id = u.id
          and (p_bu     is null or d.bu = p_bu)
          and shared.mien_in(d.mien, p_mien)
          and (p_ps     is null or d.ps = p_ps)
          and (p_groups is null or d.nhom_san_pham = any(p_groups));
  if v_ok <> v_req then
    raise exception 'out_of_scope: % / % dòng nằm ngoài phạm vi quyền hoặc không còn tồn tại',
                    v_req - v_ok, v_req
      using errcode = '42501';
  end if;

  if not coalesce(p_xem_truoc, false) then
    perform 1 from shared.dm_dia_ban d where d.id = any(p_ids) order by d.id for update;
  end if;

  with xet as (
    select d.id, d.khach_hang, d.cust_key, d.nhom_san_pham, d.ps, d.den_thang,
      case
        when not d.active then 'da_tat'
        when d.den_thang is null or d.den_thang >= v_het then 'da_du_han'
        when exists (select 1 from shared.dm_dia_ban x
                      where x.bu = d.bu and x.cust_key = d.cust_key and x.nhom_san_pham = d.nhom_san_pham
                        and x.active and x.ps <> d.ps
                        and x.tu_thang <= v_het
                        and d.tu_thang <= coalesce(x.den_thang, '9999-12')) then 'co_ps_khac'
        when exists (select 1 from shared.dm_dia_ban x
                      where x.bu = d.bu and x.cust_key = d.cust_key and x.nhom_san_pham = d.nhom_san_pham
                        and x.active and x.ps = d.ps and x.tu_thang > d.tu_thang) then 'co_ban_sau'
        -- PS không có trong dm_ps (team TEST) không coi là nghỉ.
        when exists (select 1 from shared.dm_ps p where lower(btrim(p.ps)) = lower(btrim(d.ps)))
         and not exists (select 1 from shared.dm_ps p
                          where lower(btrim(p.ps)) = lower(btrim(d.ps)) and p.trang_thai = 'Active') then 'ps_nghi'
      end as ly_do
      from shared.dm_dia_ban d
     where d.id = any(coalesce(p_ids, '{}'::bigint[]))
  )
  select array_agg(id) filter (where ly_do is null),
         coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'khach_hang', khach_hang, 'ma_kh', cust_key, 'nhom', nhom_san_pham,
           'ps', ps, 'den_thang', den_thang, 'ly_do', ly_do)
           order by khach_hang, nhom_san_pham) filter (where ly_do is not null), '[]'::jsonb)
    into v_nhan, v_bo
    from xet;

  if coalesce(p_xem_truoc, false) then
    v_n := coalesce(array_length(v_nhan, 1), 0);
  else
    update shared.dm_dia_ban set den_thang = p_den_thang, updated_at = now()
     where id = any(coalesce(v_nhan, '{}'::bigint[]));
    get diagnostics v_n = row_count;
  end if;

  return jsonb_build_object('gia_han', v_n, 'bo_qua', v_bo, 'xem_truoc', coalesce(p_xem_truoc, false));
end;
$function$;

comment on function public.gia_han_dia_ban(bigint[], text, boolean, text, text, text, text[]) is
  'Kéo dài den_thang (NULL = không thời hạn) cho nhiều bản dm_dia_ban. Bỏ qua và trả về lý do: da_tat, da_du_han, co_ps_khac, co_ban_sau, ps_nghi. p_xem_truoc = true thì không ghi.';

-- Như các RPC địa bàn khác: chỉ edge function (service_role) gọi.
revoke all on function public.chuyen_dia_ban_hang_loat(jsonb, text, text, text, text, text[]) from public, anon, authenticated;
grant execute on function public.chuyen_dia_ban_hang_loat(jsonb, text, text, text, text, text[]) to service_role;
revoke all on function public.gia_han_dia_ban(bigint[], text, boolean, text, text, text, text[]) from public, anon, authenticated;
grant execute on function public.gia_han_dia_ban(bigint[], text, boolean, text, text, text, text[]) to service_role;

commit;

notify pgrst, 'reload schema';
