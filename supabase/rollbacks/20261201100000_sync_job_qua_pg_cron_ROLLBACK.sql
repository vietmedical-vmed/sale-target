-- Hoàn tác 20261201100000_sync_job_qua_pg_cron.sql: trả về đường pg_net + service_role key.
-- Lưu ý: đường này chỉ chạy được nếu legacy API keys được bật lại, hoặc
-- app_sale._internal_config.service_role_key được thay bằng key còn hiệu lực.

CREATE OR REPLACE FUNCTION public.start_sync_job(p_actor text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'shared', 'extensions'
AS $function$
DECLARE
  v_id bigint;
  v_url text;
  v_key text;
BEGIN
  SELECT j.id INTO v_id FROM app_sale.sync_job j
    WHERE j.status IN ('pending','running') AND j.started_at > now() - interval '10 minutes'
    LIMIT 1;
  IF v_id IS NOT NULL THEN
    RAISE EXCEPTION 'sync_already_running: job % is still running', v_id USING ERRCODE = '23505';
  END IF;
  INSERT INTO app_sale.sync_job (status, started_by) VALUES ('pending', p_actor) RETURNING id INTO v_id;
  SELECT value INTO v_url FROM app_sale._internal_config WHERE key = 'supabase_url';
  SELECT value INTO v_key FROM app_sale._internal_config WHERE key = 'service_role_key';
  PERFORM net.http_post(
    url := v_url || '/rest/v1/rpc/execute_sync_job',
    headers := jsonb_build_object('apikey', v_key, 'Authorization', 'Bearer ' || v_key, 'Content-Type', 'application/json'),
    body := jsonb_build_object('p_job_id', v_id)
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
  UPDATE app_sale.sync_job SET status = 'running', started_at = now() WHERE id = p_job_id;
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

-- Gỡ các lịch pg_cron một lần còn sót (nếu có).
SELECT cron.unschedule(jobname) FROM cron.job WHERE jobname LIKE 'sync\_job\_%';
