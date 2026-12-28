-- Tăng tốc lệnh gắn quota với hợp đồng (B14). Chỉ đổi 3 hàm, không sửa dòng dữ liệu nào.
-- Kết quả gắn giữ nguyên; xem số đo trong báo cáo 2026-11.
--   gan_quota_hop_dong_tu_dong : đối chiếu 1 lần thay vì 2; phép ghép quota × hợp đồng dùng bảng tạm có thống kê.
--   tach_dot_cu_theo_hop_dong  : đọc nhật ký 1 lần thay vì mỗi nhóm một lần; bỏ qua nhóm chưa gắn hợp đồng.
--   chay_gan_quota_hop_dong    : giới hạn riêng 60 giây (mặc định của API là 8 giây).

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
begin
  delete from app_sale.quota_hop_dong l
  using shared.quota_thau q
  where q.id = l.quota_id and q.nam_tai_chinh = p_nam and l.cach_gan = 'tu_dong';
  get diagnostics v_xoa = row_count;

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
    'so_dong_quota_co_lien_ket', (select count(distinct l.quota_id) from app_sale.quota_hop_dong l
                                  join shared.quota_thau q on q.id = l.quota_id where q.nam_tai_chinh = p_nam),
    'so_dong_hd_co_lien_ket', (select count(distinct l.contract_item_id) from app_sale.quota_hop_dong l
                               join shared.quota_thau q on q.id = l.quota_id where q.nam_tai_chinh = p_nam)
  ) into v_kq;
  return v_kq;
end;
$function$;

CREATE OR REPLACE FUNCTION app_sale.tach_dot_cu_theo_hop_dong(p_nam text DEFAULT shared.nam_dang_chay(), p_buoc text DEFAULT NULL::text)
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
    ), da_tach as materialized (
      select distinct l.truoc->>'nam_tai_chinh' as nam_tai_chinh, l.truoc->>'ps' as ps,
        l.truoc->>'ma_khach_hang' as ma_khach_hang, l.truoc->>'nhom_san_pham' as nhom_san_pham
      from app_sale.quota_chuan_hoa_log l
      where l.buoc like 'tach\_dot\_cu\_%' and l.bang = 'shared.dot_thau' and l.truoc is not null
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
        select 1 from da_tach l
        where l.nam_tai_chinh = n.nam_tai_chinh and l.ps = n.ps
          and l.ma_khach_hang = n.ma_khach_hang and l.nhom_san_pham = n.nhom_san_pham)
      -- Chưa gắn hợp đồng nào thì không có gì để tách: bỏ qua, khỏi dựng bảng tạm cho từng nhóm.
      and exists (
        select 1 from q join app_sale.quota_hop_dong x on x.quota_id = q.id and x.cua_so = 'quota_1_4'
        where q.nam_tai_chinh = n.nam_tai_chinh and q.ps = n.ps
          and q.ma_khach_hang = n.ma_khach_hang and q.nhom_san_pham = n.nhom_san_pham)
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

CREATE OR REPLACE FUNCTION app_sale.chay_gan_quota_hop_dong(p_actor text DEFAULT 'cron'::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
 SET statement_timeout TO '60s'
AS $function$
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

notify pgrst, 'reload schema';

commit;
