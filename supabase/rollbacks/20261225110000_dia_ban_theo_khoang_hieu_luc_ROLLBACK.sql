-- Rollback 20261225110000_dia_ban_theo_khoang_hieu_luc: trả 4 hàm về bản đang chạy ngày
-- 25/12/2026 (áp PS cho MỌI tháng), xoá 2 hàm mới. Không trả lại dữ liệu đã gia hạn / đã đổi PS.
--
-- CẢNH BÁO: nếu đã có kế hoạch FY27, sau rollback mỗi lần lưu địa bàn sẽ ghi PS cho cả FY26 lẫn FY27.
BEGIN;

CREATE OR REPLACE FUNCTION public.apply_dia_ban_to_plan(p_ids bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = public, shared
AS $function$
DECLARE
  v_upd integer := 0;
  v_amb integer := 0;
  v_cfg integer := 0;
  v_ids bigint[];
  v_gop jsonb := jsonb_build_object('nhom', 0, 'xoa', 0);
BEGIN
  CREATE TEMP TABLE _cfg ON COMMIT DROP AS
  SELECT d.id, d.bu, d.cust_key, d.nhom_san_pham, d.mien, d.ps,
         (SELECT count(DISTINCT d2.ps)
            FROM dm_dia_ban d2
           WHERE d2.bu            = d.bu
             AND d2.cust_key      = d.cust_key
             AND d2.nhom_san_pham = d.nhom_san_pham
             AND d2.active) AS so_ps
  FROM   dm_dia_ban d
  WHERE  d.id = ANY(coalesce(p_ids, '{}'::bigint[]))
    AND  d.active;

  SELECT count(*) FILTER (WHERE so_ps > 1), count(*) FILTER (WHERE so_ps = 1)
    INTO v_amb, v_cfg
    FROM _cfg;

  IF v_cfg > 0 THEN
    -- Dời PS có thể dồn dòng của 2 PS về cùng khoá → hoãn ràng buộc trùng,
    -- gộp các dòng vừa dời, rồi kiểm tra lại ngay.
    SET CONSTRAINTS shared.uq_sale_target_khoa DEFERRED;

    -- Ghi cho MỌI dòng kế hoạch của tổ hợp (bu, KH, ngành hàng), không giới
    -- hạn theo tháng. Tổ hợp chồng lấn nhiều PS -> bỏ qua ở filter so_ps=1.
    WITH u AS (
      UPDATE sale_target s SET
        ps         = c.ps,
        mien       = coalesce(c.mien, s.mien),
        updated_at = now()
      FROM  (SELECT * FROM _cfg WHERE so_ps = 1) c
      WHERE s.bu            = c.bu
        AND s.nhom_san_pham = c.nhom_san_pham
        AND coalesce(nullif(btrim(coalesce(s.ma_khach_hang, '')), ''), btrim(s.khach_hang)) = c.cust_key
        AND (s.ps IS DISTINCT FROM c.ps
             OR s.mien IS DISTINCT FROM coalesce(c.mien, s.mien))
      RETURNING s.id
    )
    SELECT array_agg(id), count(*) INTO v_ids, v_upd FROM u;

    IF v_upd > 0 THEN
      v_gop := shared.gop_dong_trung_sale_target(v_ids);
    END IF;

    SET CONSTRAINTS shared.uq_sale_target_khoa IMMEDIATE;
  END IF;

  RETURN jsonb_build_object('applied', v_cfg, 'ambiguous', v_amb, 'updated_rows', v_upd,
                            'merged_rows', v_gop->'xoa');
END;
$function$;

CREATE OR REPLACE FUNCTION public.chuyen_dia_ban(p_id bigint, p_ps_moi text, p_mien text, p_tu_thang text, p_bu text, p_mien_scope text, p_ps_scope text, p_groups text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = public, shared, app_sale
AS $function$
DECLARE
  d      dm_dia_ban;
  v_new  bigint;
  v_dong text;
BEGIN
  SELECT * INTO d FROM dm_dia_ban WHERE id = p_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'khong_ton_tai: không còn bản khai báo này' USING ERRCODE = '02000';
  END IF;
  IF (p_bu         IS NOT NULL AND d.bu            <>     p_bu)
  OR (p_mien_scope IS NOT NULL AND NOT shared.mien_in(d.mien, p_mien_scope))
  OR (p_ps_scope   IS NOT NULL AND d.ps            <>     p_ps_scope)
  OR (p_groups     IS NOT NULL AND NOT (d.nhom_san_pham = ANY(p_groups))) THEN
    RAISE EXCEPTION 'out_of_scope: bản khai báo nằm ngoài phạm vi quyền' USING ERRCODE = '42501';
  END IF;

  IF coalesce(btrim(p_ps_moi), '') = '' THEN
    RAISE EXCEPTION 'thieu_du_lieu: chưa chọn PS mới' USING ERRCODE = '22023';
  END IF;
  IF p_tu_thang !~ '^[0-9]{4}-[0-9]{2}$' THEN
    RAISE EXCEPTION 'thang_khong_hop_le: tháng phải dạng YYYY-MM' USING ERRCODE = '22023';
  END IF;
  -- Phải nằm TRONG khoảng của bản cũ và không phải tháng bắt đầu của nó (chuyển
  -- ngay từ tháng đầu = sửa sai, dùng đường sửa để không tạo bản rỗng).
  IF p_tu_thang <= d.tu_thang THEN
    RAISE EXCEPTION 'thang_khong_hop_le: tháng chuyển phải sau tháng bắt đầu (%) của bản đang chạy — sửa PS tại chỗ nếu chỉ muốn sửa sai', d.tu_thang
      USING ERRCODE = '22023';
  END IF;
  IF d.den_thang IS NOT NULL AND p_tu_thang > d.den_thang THEN
    RAISE EXCEPTION 'thang_khong_hop_le: tháng chuyển vượt quá tháng kết thúc (%) của bản đang chạy', d.den_thang
      USING ERRCODE = '22023';
  END IF;
  IF btrim(p_ps_moi) = d.ps THEN
    RAISE EXCEPTION 'trung_ps: PS mới trùng PS đang phụ trách' USING ERRCODE = '22023';
  END IF;

  v_dong := thang_truoc(p_tu_thang);

  BEGIN
    -- Bản mới thừa hưởng đuôi khoảng cũ (NULL = còn hiệu lực).
    INSERT INTO dm_dia_ban (bu, ma_khach_hang, khach_hang, nhom_san_pham, mien, ps,
                            active, tu_thang, den_thang)
    VALUES (d.bu, d.ma_khach_hang, d.khach_hang, d.nhom_san_pham,
            nullif(btrim(coalesce(p_mien, '')), ''), btrim(p_ps_moi),
            true, p_tu_thang, d.den_thang)
    RETURNING id INTO v_new;
  EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'dup_dia_ban: đã có bản khai báo cho PS đó từ tháng %', p_tu_thang
      USING ERRCODE = '23505';
  END;

  UPDATE dm_dia_ban SET den_thang = v_dong, updated_at = now() WHERE id = p_id;

  -- Đóng+mở liền mạch nên không sinh khoảng trống, nhưng vẫn soi lại: tổ hợp có
  -- thể đã lệch từ trước và không được để lần ghi này đi qua âm thầm.
  PERFORM kiem_tra_khoang_trong(jsonb_build_array(jsonb_build_object(
    'bu', d.bu, 'cust_key', d.cust_key, 'nhom_san_pham', d.nhom_san_pham)));

  RETURN jsonb_build_object('id_cu', p_id, 'den_thang_cu', v_dong, 'id_moi', v_new);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.delete_dm_dia_ban(p_ids bigint[], p_bu text, p_mien text, p_ps text, p_groups text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = public, shared, app_sale
AS $function$
DECLARE
  v_req  integer;
  v_ok   integer;
  v_del  integer := 0;
  v_keys jsonb;
BEGIN
  SELECT count(*), count(d.id) INTO v_req, v_ok
    FROM unnest(coalesce(p_ids, '{}'::bigint[])) AS u(id)
    LEFT JOIN dm_dia_ban d
           ON d.id = u.id
          AND (p_bu     IS NULL OR d.bu            =     p_bu)
          AND (shared.mien_in(d.mien, p_mien))
          AND (p_ps     IS NULL OR d.ps            =     p_ps)
          AND (p_groups IS NULL OR d.nhom_san_pham = ANY(p_groups));
  IF v_req = 0 THEN
    RETURN jsonb_build_object('deleted', 0);
  END IF;
  IF v_ok <> v_req THEN
    RAISE EXCEPTION 'out_of_scope: % / % dòng nằm ngoài phạm vi quyền hoặc không còn tồn tại',
                    v_req - v_ok, v_req
      USING ERRCODE = '42501';
  END IF;

  SELECT jsonb_agg(DISTINCT jsonb_build_object(
           'bu', d.bu, 'cust_key', d.cust_key, 'nhom_san_pham', d.nhom_san_pham))
    INTO v_keys
    FROM dm_dia_ban d WHERE d.id = ANY(p_ids);

  DELETE FROM dm_dia_ban WHERE id = ANY(p_ids);
  GET DIAGNOSTICS v_del = ROW_COUNT;

  PERFORM kiem_tra_khoang_trong(coalesce(v_keys, '[]'::jsonb));

  RETURN jsonb_build_object('deleted', v_del);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.dep_dia_ban_chong_lan(p_thang text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, shared
AS $$
DECLARE
  v_deleted   int := 0;
  v_resolved  int := 0;
  v_amb_list  jsonb := '[]'::jsonb;
  v_apply     jsonb;
  v_keep_ids  bigint[];
BEGIN
  IF p_thang IS NULL OR p_thang !~ '^[0-9]{4}-[0-9]{2}$' THEN
    RAISE EXCEPTION 'thang_khong_hop_le: tháng phải dạng YYYY-MM' USING ERRCODE = '22023';
  END IF;

  -- Mọi tổ hợp có >1 PS trong dm_dia_ban, kèm số PS đang hiệu lực tại p_thang.
  -- eff_ps chỉ có giá trị khi n_eff_ps = 1 (dùng MIN/MAX trên cùng tập ps hiệu lực).
  CREATE TEMP TABLE _tup ON COMMIT DROP AS
  WITH agg AS (
    SELECT bu, cust_key, nhom_san_pham,
           count(DISTINCT ps) AS n_ps,
           count(DISTINCT CASE WHEN active
                                 AND tu_thang <= p_thang
                                 AND (den_thang IS NULL OR den_thang >= p_thang)
                               THEN ps END) AS n_eff_ps,
           min(CASE WHEN active
                      AND tu_thang <= p_thang
                      AND (den_thang IS NULL OR den_thang >= p_thang)
                    THEN ps END) AS eff_ps,
           max(khach_hang) AS khach_hang
      FROM dm_dia_ban
     GROUP BY bu, cust_key, nhom_san_pham
    HAVING count(DISTINCT ps) > 1
  )
  SELECT * FROM agg;

  -- Liệt kê tổ hợp không dọn được (≠ 1 PS hiệu lực tại tháng đó).
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'bu',             bu,
    'cust_key',       cust_key,
    'khach_hang',     khach_hang,
    'nhom_san_pham',  nhom_san_pham,
    'n_ps',           n_ps,
    'n_eff_ps',       n_eff_ps
  )), '[]'::jsonb) INTO v_amb_list
    FROM _tup WHERE n_eff_ps <> 1;

  -- Auto-dọn: với tổ hợp có 1 PS hiệu lực → xoá mọi bản khác PS.
  WITH del AS (
    DELETE FROM dm_dia_ban d
    USING _tup t
    WHERE t.n_eff_ps = 1
      AND d.bu             = t.bu
      AND d.cust_key       = t.cust_key
      AND d.nhom_san_pham  = t.nhom_san_pham
      AND d.ps            <> t.eff_ps
    RETURNING d.id
  )
  SELECT count(*) INTO v_deleted FROM del;

  SELECT count(*) INTO v_resolved FROM _tup WHERE n_eff_ps = 1;

  -- Sau xoá, tổ hợp chỉ còn 1 PS → apply xuống kế hoạch cho các bản còn lại.
  SELECT array_agg(d.id) INTO v_keep_ids
    FROM dm_dia_ban d
    JOIN _tup t ON t.n_eff_ps = 1
               AND t.bu             = d.bu
               AND t.cust_key       = d.cust_key
               AND t.nhom_san_pham  = d.nhom_san_pham;

  IF v_keep_ids IS NOT NULL AND array_length(v_keep_ids, 1) > 0 THEN
    v_apply := public.apply_dia_ban_to_plan(v_keep_ids);
  END IF;

  RETURN jsonb_build_object(
    'resolved',  v_resolved,
    'deleted',   v_deleted,
    'ambiguous', v_amb_list,
    'apply',     v_apply
  );
END;
$$;

DROP FUNCTION IF EXISTS public.chuyen_dia_ban_hang_loat(jsonb, text, text, text, text, text[]);
DROP FUNCTION IF EXISTS public.gia_han_dia_ban(bigint[], text, boolean, text, text, text, text[]);

COMMIT;

NOTIFY pgrst, 'reload schema';
