-- Trả 8 dòng quota về đợt cũ và tháng đợt cũ 4 BV0074 rồi gắn lại; đợt mới hết quota nên lượt gắn tự xoá.
begin;

update shared.quota_thau q set dot = (l.truoc->>'dot')::int, updated_at = now()
from app_sale.quota_chuan_hoa_log l
where l.buoc = 'chuyen_dot_cu_con_lai_20261231' and l.bang = 'shared.quota_thau' and q.id = l.ban_ghi_id;

update shared.dot_thau d set thang_thau = l.truoc->>'thang_thau', thoi_gian = (l.truoc->>'thoi_gian')::numeric,
  nguon = l.truoc->>'nguon', updated_by = l.truoc->>'updated_by', updated_at = now()
from app_sale.quota_chuan_hoa_log l
where l.buoc = 'chuyen_dot_cu_con_lai_20261231' and l.bang = 'shared.dot_thau' and d.id = l.ban_ghi_id;
delete from app_sale.quota_chuan_hoa_log where buoc = 'chuyen_dot_cu_con_lai_20261231';

do $$
declare v jsonb;
begin
  v := app_sale.chay_gan_quota_hop_dong('rollback_dot_cu_con_lai')::jsonb;
  if v ? 'dang_chay' then raise exception 'Đang có lượt gắn quota khác chạy, thử lại sau'; end if;
end $$;

commit;
