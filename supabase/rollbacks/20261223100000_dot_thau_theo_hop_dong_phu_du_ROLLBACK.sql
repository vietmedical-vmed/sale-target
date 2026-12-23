-- Trả tháng / hiệu lực các đợt về giá trị trước lần đổi đầu tiên (chỉ khi từ đó chưa ai sửa thêm).
update shared.dot_thau d set thang_thau = l.truoc->>'thang_thau', thoi_gian = (l.truoc->>'thoi_gian')::numeric,
  nguon = l.truoc->>'nguon', updated_by = l.truoc->>'updated_by', updated_at = now()
from (select distinct on (ban_ghi_id) ban_ghi_id, truoc from app_sale.quota_chuan_hoa_log
      where buoc = 'dot_theo_hd_phu_du' order by ban_ghi_id, id) l
where d.id = l.ban_ghi_id and d.updated_by = 'hop_dong_phu_du';

CREATE OR REPLACE FUNCTION app_sale.chay_gan_quota_hop_dong(p_actor text DEFAULT 'cron'::text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'shared', 'app_sale', 'pg_temp'
AS $function$
declare
  v jsonb;
begin
  if not pg_try_advisory_xact_lock(hashtext('app_sale.gan_quota_hop_dong')) then
    return json_build_object('dang_chay', true);
  end if;
  -- Gắn lại liên kết → tách thầu cũ theo HĐ cho nhóm mới đủ điều kiện → điền tháng / HL từng đợt.
  v := app_sale.gan_quota_hop_dong_tu_dong()::jsonb
       || jsonb_build_object('tach_cu', app_sale.tach_dot_cu_theo_hop_dong()::jsonb)
       || jsonb_build_object('dot_cu', app_sale.dien_dot_cu_tu_hop_dong()::jsonb)
       || jsonb_build_object('luc', now(), 'nguoi', p_actor);
  insert into shared.app_config (key, value, updated_at)
  values ('gan_quota_hop_dong_lan_cuoi', v, now())
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
  return v::json;
end;
$function$;

drop function if exists app_sale.dong_bo_dot_theo_hop_dong(text, date);
