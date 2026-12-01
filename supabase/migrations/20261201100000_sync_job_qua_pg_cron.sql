-- "Đồng bộ thực hiện" bị treo ở 'pending' từ 30/11/2026.
-- start_sync_job dùng pg_net gọi PostgREST /rpc/execute_sync_job bằng service_role JWT
-- lưu trong app_sale._internal_config. Legacy API keys bị tắt lúc 2026-11-30 15:39 UTC,
-- nên lời gọi trả 401 "Legacy API keys are disabled" và execute_sync_job không bao giờ chạy.
--
-- Sửa: bỏ đường HTTP + key. start_sync_job hẹn một job pg_cron chạy 1 lần (lịch '1 seconds'),
-- job đó tự gỡ lịch rồi gọi execute_sync_job ngay trong DB. Không cần key nào trong DB nữa.
-- execute_sync_job chỉ nhận job đang 'pending' (chống chạy lặp nếu cron bắn 2 lần).
-- CREATE OR REPLACE giữ nguyên quyền EXECUTE (chỉ postgres/service_role).
-- Hoàn tác: supabase/rollbacks/20261201100000_sync_job_qua_pg_cron_ROLLBACK.sql

CREATE OR REPLACE FUNCTION public.start_sync_job(p_actor text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared', 'extensions'
AS $function$
DECLARE
  v_id bigint;
BEGIN
  SELECT j.id INTO v_id FROM app_sale.sync_job j
    WHERE j.status IN ('pending','running') AND j.started_at > now() - interval '10 minutes'
    LIMIT 1;
  IF v_id IS NOT NULL THEN
    RAISE EXCEPTION 'sync_already_running: job % is still running', v_id USING ERRCODE = '23505';
  END IF;
  INSERT INTO app_sale.sync_job (status, started_by) VALUES ('pending', p_actor) RETURNING id INTO v_id;
  PERFORM cron.schedule(
    'sync_job_' || v_id,
    '1 seconds',
    format('SELECT cron.unschedule(%L); SELECT public.execute_sync_job(%s);', 'sync_job_' || v_id, v_id)
  );
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.execute_sync_job(p_job_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared'
 SET statement_timeout TO '5min'
AS $function$
DECLARE v_result jsonb;
BEGIN
  UPDATE app_sale.sync_job SET status = 'running', started_at = now()
    WHERE id = p_job_id AND status = 'pending';
  IF NOT FOUND THEN
    RETURN;
  END IF;
  BEGIN
    v_result := public.cap_nhat_thuc_hien();
    INSERT INTO shared.app_config (key, value, updated_at)
    VALUES ('sale_target_epoch', to_jsonb(clock_timestamp()::text), now())
    ON CONFLICT (key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at;
    UPDATE app_sale.sync_job SET status = 'done', result = v_result, finished_at = clock_timestamp() WHERE id = p_job_id;
  EXCEPTION WHEN OTHERS THEN
    UPDATE app_sale.sync_job SET status = 'error', error = SQLERRM, finished_at = clock_timestamp() WHERE id = p_job_id;
  END;
END;
$function$;

-- Job treo do 401: đánh dấu lỗi để UI thôi chờ và cho phép đồng bộ lại.
UPDATE app_sale.sync_job
   SET status = 'error', error = 'pg_net 401: legacy API keys disabled', finished_at = clock_timestamp()
 WHERE status = 'pending' AND started_at >= '2026-11-30 15:39:00+00';

DO $$
BEGIN
  IF has_function_privilege('anon', 'public.execute_sync_job(bigint)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.execute_sync_job(bigint)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.start_sync_job(text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.start_sync_job(text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'sync_job_mo_cho_anon';
  END IF;
END $$;
