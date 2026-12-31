-- Trả 3 dòng quota BV1432 về đợt cũ 1 rồi gắn lại; đợt BXMCS cũ 2 hết quota nên lượt gắn tự xoá.
begin;

update shared.quota_thau q set dot = (l.truoc->>'dot')::int, updated_at = now()
from app_sale.quota_chuan_hoa_log l
where l.buoc = 'chuyen_dot_cu_bv1432_20261231' and l.bang = 'shared.quota_thau' and q.id = l.ban_ghi_id;
delete from app_sale.quota_chuan_hoa_log where buoc = 'chuyen_dot_cu_bv1432_20261231';

do $$
declare v jsonb;
begin
  v := app_sale.chay_gan_quota_hop_dong('rollback_bv1432_dot_cu')::jsonb;
  if v ? 'dang_chay' then raise exception 'Đang có lượt gắn quota khác chạy, thử lại sau'; end if;
end $$;

commit;
