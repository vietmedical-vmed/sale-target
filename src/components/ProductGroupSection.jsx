import React, { useState, useEffect, useMemo, useRef, useContext, useCallback } from 'react';
import { ChevronDown, ChevronRight, Trash2, Clock } from './icons.jsx';
import { CURRENT_MONTH, MASK_MONEY, MONTHS, NHAN_KD_DM, MONTH_LABELS, isYtdMonth, duKienThang, HIEN_HET_HIEU_LUC, NAM_DANG_LAP, isKhUpdateLocked } from '../config/constants.js';
import { fmtInt, fmtTy3, moneyTy3 } from '../lib/format.js';
import { EditableCell, PriceCell } from './EditableCell.jsx';
import { QuotaThauCtx, DotThauPanel, QuotaThauModal, QuotaCell, prodKey, grpKey } from './QuotaThau.jsx';
import { GiaiTrinhModal, _openGiaiTrinh, setOpenGiaiTrinh } from './GiaiTrinhModal.jsx';
import { trangThaiDot, quotaSanPham, quotaHetHanChuaBan, banTheoThang, dinhMucQuota } from '../lib/quota.js';
import { LichSuSanPhamModal } from './LichSu.jsx';

// ============ PRODUCT ROW ============
// Inline-edit cho ô sticky (bộ vật tư / sản phẩm) — chỉ dùng cho admin.
function StickyEdit({ value, onSave, className = '', title }) {
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState(value || '');
  const ref = useRef(null);
  useEffect(() => {
    if (editing && ref.current) {
      ref.current.focus();
      ref.current.select();
    }
  }, [editing]);
  useEffect(() => {
    setDraft(value || '');
  }, [value]);
  if (editing) {
    const commit = () => {
      const v = draft.trim();
      if (v !== (value || '')) onSave(v);
      setEditing(false);
    };
    return (
      <input
        ref={ref}
        value={draft}
        onChange={(e) => setDraft(e.target.value)}
        onBlur={commit}
        onKeyDown={(e) => {
          if (e.key === 'Enter') {
            e.preventDefault();
            commit();
          } else if (e.key === 'Escape') setEditing(false);
        }}
        className="w-full px-1 py-0.5 text-[12px] outline-none ring-2 ring-emerald-500 ring-inset bg-white rounded"
      />
    );
  }
  return (
    <div
      className={`${className} cursor-text hover:bg-emerald-50/60 rounded px-0.5 -mx-0.5`}
      title={(title || value || '') + ' — bấm để sửa'}
      onClick={() => {
        setDraft(value || '');
        setEditing(true);
      }}
    >
      {value || '·'}
    </div>
  );
}

// monthly[i] = { rev, dt, revUpd, hasUpd, rows: [...] }
const ProductRow = React.memo(function ProductRow({
  product,
  bvTu,
  mset,
  showMset,
  monthly,
  pendingKeys,
  onCommit,
  canEdit,
  isAdmin,
  suaThangDangTH,
  canEditBasePlan,
  onDeleteProduct,
  showBasePlan,
  productCode,
  conflicts,
  onResolveConflict,
  onOpenQuota,
  onEnsureMonthRow,
  onOpenHistory,
}) {
  const allRows = useMemo(() => monthly.flatMap((c) => c.rows), [monthly]);
  const anchor = allRows.length ? allRows[0] : null;
  // Tháng chưa có dòng: chỉ người có onEnsureMonthRow (admin / manager) tạo thêm được.
  const themDuocThang = !!anchor && !!onEnsureMonthRow;
  // Quota chỉ đọc từ shared.quota_thau (tách theo mức giá và theo đợt);
  // sale_target không còn lưu quota. Sản phẩm không có dòng quota thì hiện 0.
  const quotaCtx = useContext(QuotaThauCtx);
  const qInfo = useMemo(
    () =>
      quotaCtx
        ? quotaSanPham(quotaCtx.dotsByGroup, quotaCtx.quotasByProduct, anchor, mset, product, CURRENT_MONTH,
            banTheoThang(allRows, anchor?.price))
        : null,
    [quotaCtx, anchor, mset, product, allRows],
  );
  const prices = useMemo(() => {
    const s = new Set();
    for (const r of allRows) s.add(Number(r.price) || 0);
    return [...s];
  }, [allRows]);
  const stats = useMemo(() => {
    let q14 = 0,
      qMain = 0,
      qAdd = 0,
      onHand = 0,
      price = 0;
    allRows.forEach((r) => {
      if (!price && r.price) price = Number(r.price) || 0;
    });
    let revBase = 0,
      khLeft = 0, // KH còn lại YTD = SL KH update các tháng SAU tháng hiện tại
      ytd = 0, // Thực hiện YTD = SL thực hiện đến hết tháng hiện tại
      dtBase = 0,
      dtUpd = 0;
    monthly.forEach((c, i) => {
      revBase += c.rev;
      if (isYtdMonth(MONTHS[i])) ytd += c.act;
      else khLeft += c.hasUpd ? c.revUpd : c.rev;
      c.rows.forEach((r) => {
        const pr = Number(r.price) || 0;
        const act = Number(r.act) || 0;
        dtBase += (Number(r.rev) || 0) * pr;
        const kh =
          r.revUpd !== undefined && r.revUpd !== '' && r.revUpd !== null
            ? Number(r.revUpd) || 0
            : Number(r.rev) || 0;
        dtUpd += duKienThang(MONTHS[i], act, kh) * pr;
      });
    });
    if (qInfo) {
      q14 = qInfo.cu;
      qMain = qInfo.chinh;
      qAdd = qInfo.bo_sung;
      onHand = qInfo.onHand;
    }
    // Quota hết hiệu lực không vào tổng (cột thầu chính / BS vẫn hiện số đã nhập).
    const het = qInfo && HIEN_HET_HIEU_LUC ? qInfo.het : 0;
    const totalQuota = q14 + qMain + qAdd - het;
    return {
      q14,
      qMain,
      qAdd,
      onHand,
      ytd,
      khLeft,
      price,
      totalQuota,
      het,
      // Khả dụng FY26 = quota định mức − TH YTD (BV tư âm tính 0), như màn tổng hợp.
      quotaAvailable: qInfo?.hasQuota
        ? bvTu && qInfo.dinhMuc - ytd < 0 ? 0 : qInfo.dinhMuc - ytd
        : null,
      dtBase,
      dtUpd,
      chenh: dtUpd - dtBase,
    };
  }, [allRows, monthly, qInfo, bvTu]);
  // edit SL update cell → write revUpd to first row, zero others
  const commitRevUpd = (monthIdx, newVal) => {
    const cell = monthly[monthIdx];
    if (!cell || cell.rows.length === 0) return;
    const updates = [];
    cell.rows.forEach((r, j) =>
      updates.push({
        row: r._row,
        key: 'revUpd',
        value: j === 0 ? newVal : 0,
      }),
    );
    onCommit(updates);
  };
  // admin / manager sửa SL KH đầu năm → cập nhật rev + dt (doanh thu = SL × đơn giá)
  const commitRevDauNam = async (monthIdx, newVal) => {
    const cell = monthly[monthIdx];
    if (!cell) return;
    if (cell.rows.length === 0) {
      if (!anchor || !onEnsureMonthRow) return;
      await onEnsureMonthRow(anchor._row, monthIdx, newVal);
      return;
    }
    const updates = [];
    cell.rows.forEach((r, j) => {
      const qty = j === 0 ? newVal : 0;
      const pr = Number(r.price) || 0;
      updates.push({ row: r._row, key: 'rev', value: qty });
      updates.push({ row: r._row, key: 'dt', value: qty * pr });
    });
    onCommit(updates);
  };
  // Đơn giá: ghi CÙNG một giá trị vào tất cả các dòng của SP
  // (DThu = Σ SL × đơn_giá theo từng dòng → mọi dòng phải cùng đơn giá).
  const commitPrice = (newVal) => {
    if (!allRows.length) return;
    onCommit(
      allRows.map((r) => ({
        row: r._row,
        key: 'price',
        value: newVal,
      })),
    );
  };
  // Cột nhận diện (bộ vật tư / sản phẩm): ghi CÙNG một giá trị vào MỌI dòng của SP.
  const commitIdentity = (key, value) => {
    if (!allRows.length) return;
    onCommit(allRows.map((r) => ({ row: r._row, key, value })));
  };
  const handleDelete = () => {
    if (!allRows.length) return;
    if (
      confirm(
        `Xóa sản phẩm "${product}"${mset ? ` (bộ: ${mset})` : ''} — ${allRows.length} dòng (mọi tháng)?\nKhông hoàn tác được.`,
      )
    ) {
      onDeleteProduct(allRows.map((r) => r._row));
    }
  };
  const conflictIds = useMemo(() => {
    if (!conflicts || !conflicts.length) return null;
    const ids = new Set(conflicts.map((c) => c.id));
    const matched = allRows.filter((r) => ids.has(r._row));
    return matched.length ? ids : null;
  }, [conflicts, allRows]);
  const pend = (key) =>
    allRows.some((r) => pendingKeys.has(`${r._row}:${key}`));
  const pendUpd = (cell) =>
    cell.rows.some((r) => pendingKeys.has(`${r._row}:revUpd`));
  const pendDauNam = (cell) =>
    cell.rows.some((r) => pendingKeys.has(`${r._row}:rev`));
  return (
    <>
    <tr className={`group hover:bg-slate-50/40${conflictIds ? ' ring-2 ring-inset ring-red-400' : ''}`}>
      <td
        className="px-3 py-1.5 text-[11.5px] text-slate-500 border-r border-b border-slate-100 sticky left-0 bg-white group-hover:bg-slate-50/40 z-[1]"
        style={{
          width: 130,
          minWidth: 130,
          maxWidth: 130,
        }}
      >
        <div className="truncate" title={productCode || ''}>
          {productCode || ''}
        </div>
      </td>
      <td
        className="px-3 py-1.5 text-[12px] text-slate-800 border-r border-b border-slate-100 sticky bg-white group-hover:bg-slate-50/40 z-[1] font-medium"
        style={{
          width: 220,
          minWidth: 220,
          maxWidth: 220,
          left: 130,
        }}
      >
        <div className="flex items-center gap-1">
          <div className="flex-1 min-w-0">
            {isAdmin ? (
              <StickyEdit
                value={product}
                title={product}
                className="truncate font-medium"
                onSave={(v) => commitIdentity('prod', v)}
              />
            ) : (
              <div className="truncate" title={product}>
                {product}
              </div>
            )}
          </div>
          {onOpenHistory && allRows.length > 0 && (
            <button
              onClick={() => onOpenHistory({ product, mset, ids: allRows.map((r) => r._row) })}
              title="Xem lịch sử sửa của sản phẩm này"
              className="shrink-0 text-slate-300 hover:text-emerald-600 opacity-0 group-hover:opacity-100 transition"
            >
              <Clock size={13} />
            </button>
          )}
          {isAdmin && (
            <button
              onClick={handleDelete}
              title="Xóa sản phẩm (mọi tháng)"
              className="shrink-0 text-slate-300 hover:text-red-600 opacity-0 group-hover:opacity-100 transition"
            >
              <Trash2 size={13} />
            </button>
          )}
        </div>
      </td>
      <PriceCell
        value={stats.price}
        pending={pend('price')}
        locked={!canEdit}
        onCommit={commitPrice}
      />
      <QuotaCell
        value={stats.q14}
        width={72}
        onOpen={
          quotaCtx && anchor && onOpenQuota
            ? () => onOpenQuota({ mset, prod: product, price: prices[0] || 0 })
            : null
        }
      />
      <QuotaCell
        value={stats.qMain}
        width={80}
        onOpen={
          quotaCtx && anchor && onOpenQuota
            ? () => onOpenQuota({ mset, prod: product, price: prices[0] || 0 })
            : null
        }
      />
      <QuotaCell
        value={stats.qAdd}
        width={72}
        onOpen={
          quotaCtx && anchor && onOpenQuota
            ? () => onOpenQuota({ mset, prod: product, price: prices[0] || 0 })
            : null
        }
      />
      <td
        className="px-2 py-1.5 text-[12px] text-right tabular-nums text-slate-700 font-medium border-r border-b border-slate-100 bg-slate-50/60"
        style={{
          width: 90,
        }}
      >
        <span title={stats.het ? `Đã trừ ${fmtInt(stats.het)} quota hết hiệu lực` : undefined}>
          {fmtInt(stats.totalQuota)}
          {stats.het ? <span className="ml-0.5 text-[10px] text-red-500">*</span> : null}
        </span>
      </td>
      <td
        className="px-2 py-1.5 text-[12px] text-right tabular-nums text-slate-600 border-r border-b border-slate-100 bg-orange-50/40"
        style={{
          width: 90,
        }}
      >
        {fmtInt(stats.ytd)}
      </td>
      <td
        className="px-2 py-1.5 text-[12px] text-right tabular-nums text-slate-700 font-medium border-r border-b border-slate-100 bg-slate-50/60"
        style={{
          width: 110,
        }}
      >
        {fmtInt(stats.quotaAvailable)}
      </td>
      {showBasePlan
        ? MONTHS.map((mo, i) => (
            <EditableCell
              key={'b' + mo}
              value={monthly[i].rev}
              lyDoKhoa="SL kế hoạch đầu năm đã khoá"
              locked={!canEditBasePlan || (monthly[i].rows.length === 0 && !themDuocThang)}
              pending={canEditBasePlan ? pendDauNam(monthly[i]) : false}
              width={58}
              bg={canEditBasePlan && (monthly[i].rows.length > 0 || themDuocThang) ? 'bg-amber-50/50' : 'bg-slate-50/40'}
              onCommit={canEditBasePlan && (monthly[i].rows.length > 0 || themDuocThang) ? (nv) => commitRevDauNam(i, nv) : undefined}
            />
          ))
        : [
            <td
              key="b-collapsed"
              className="px-1 py-1 border-r border-b border-slate-100 bg-slate-50/40"
            />,
          ]}
      <td
        className="px-2 py-1.5 text-[12px] text-right tabular-nums font-semibold text-slate-800 border-r border-b border-slate-100 bg-slate-100/70"
        style={{
          width: 100,
        }}
      >
        {moneyTy3(stats.dtBase)}
      </td>
      {MONTHS.map((mo, i) => {
        const cell = monthly[i];
        // Tháng đã qua, hoặc tháng hiện tại đã có thực hiện (trừ admin/manager): hiện TH, khoá
        // — không cho sửa KH khi đang thực hiện. Admin/manager vẫn thấy và sửa KH update tháng này.
        if (mo < CURRENT_MONTH || (mo === CURRENT_MONTH && cell.hasAct && !suaThangDangTH)) {
          return (
            <EditableCell
              key={'u' + mo}
              value={cell.act}
              locked
              width={58}
              bg="bg-teal-50/50"
            />
          );
        }
        const eff = cell.hasUpd ? cell.revUpd : cell.rev;
        const locked = cell.rows.length === 0 || !canEdit || NAM_DANG_LAP || (!isAdmin && isKhUpdateLocked(mo));
        return (
          <EditableCell
            key={'u' + mo}
            value={eff}
            pending={pendUpd(cell)}
            locked={locked}
            lyDoKhoa={NAM_DANG_LAP ? 'Năm đang lập kế hoạch: nhập ở cột SL Kế hoạch đầu năm' : undefined}
            width={58}
            bg={mo === CURRENT_MONTH ? 'bg-blue-100/50' : 'bg-blue-50/30'}
            onCommit={(nv) => commitRevUpd(i, nv)}
          />
        );
      })}
      <td
        className="px-2 py-1.5 text-[12px] text-right tabular-nums font-semibold text-slate-900 border-r border-b border-slate-100 bg-blue-50/40"
        style={{
          width: 100,
        }}
      >
        {moneyTy3(stats.dtUpd)}
      </td>
      <td
        className={`px-2 py-1.5 text-[12px] text-right tabular-nums font-semibold border-b border-slate-100 ${stats.chenh > 0 ? 'text-emerald-700 bg-emerald-50/40' : stats.chenh < 0 ? 'text-red-600 bg-red-50/40' : 'text-slate-400'}`}
        style={{
          width: 110,
        }}
      >
        {stats.chenh === 0
          ? '—'
          : MASK_MONEY
            ? '•••'
            : (stats.chenh > 0 ? '+' : '') + fmtTy3(stats.chenh)}
      </td>
    </tr>
    {conflictIds && onResolveConflict && (
      <tr className="bg-red-50">
        <td colSpan={99} className="px-4 py-2 text-[12px]">
          <span className="text-red-700 font-semibold mr-3">Xung đột</span>
          <span className="text-red-600 mr-4">Người khác đã sửa dòng này trước bạn.</span>
          {allRows.filter((r) => conflictIds.has(r._row)).map((r) => (
            <span key={r._row} className="inline-flex gap-1.5 mr-3">
              <button
                className="px-2 py-0.5 text-[11px] font-semibold rounded bg-blue-600 text-white hover:bg-blue-700"
                onClick={() => onResolveConflict(r._row, 'keep-mine')}
              >
                Giữ của tôi
              </button>
              <button
                className="px-2 py-0.5 text-[11px] font-semibold rounded bg-slate-200 text-slate-700 hover:bg-slate-300"
                onClick={() => onResolveConflict(r._row, 'take-server')}
              >
                Lấy bản mới
              </button>
            </span>
          ))}
        </td>
      </tr>
    )}
    </>
  );
});


// ============ PRODUCT GROUP (Nhóm SP) — 1 bảng, Bộ vật tư là cột ============
export const ProductGroupSection = React.memo(function ProductGroupSection({
  groupName,
  ps,
  custId,
  loaiBv,
  aprRow,
  products,
  pendingKeys,
  onCommit,
  canEdit,
  isAdmin,
  suaThangDangTH,
  canEditBasePlan,
  onDeleteProduct,
  showBasePlan,
  onToggleBasePlan,
  catIdx,
  conflicts,
  onResolveConflict,
  onEnsureMonthRow,
}) {
  const [open, setOpen] = useState(false);
  const [noteModal, setNoteModal] = useState(false);
  const grpSbRef = useRef(null);
  useEffect(() => {
    const sb = grpSbRef.current;
    if (!sb) return;
    const box = sb.closest('.detail-box');
    if (!box) return;
    const spacer = sb.firstElementChild;
    // Chỉ đồng bộ theo chiều người dùng đang kéo; đồng bộ 2 chiều cùng lúc làm
    // sự kiện scroll trễ 1 frame của bên kia kéo ngược về vị trí cũ -> giật.
    let driver = 'box';
    const onInput = (e) => {
      driver = sb.contains(e.target) ? 'sb' : 'box';
    };
    const syncFromBox = () => {
      if (driver === 'sb') return;
      if (sb.scrollLeft !== box.scrollLeft) sb.scrollLeft = box.scrollLeft;
    };
    const syncToBox = () => {
      if (driver !== 'sb') return;
      if (box.scrollLeft === sb.scrollLeft) return;
      box.scrollLeft = sb.scrollLeft;
      if (box.__pinHoriz) box.__pinHoriz();
    };
    const measure = () => {
      const w = box.scrollWidth - box.clientWidth + sb.clientWidth + 'px';
      if (spacer && spacer.style.width !== w) spacer.style.width = w;
      const sbH = Math.ceil(sb.getBoundingClientRect().height) + 'px';
      if (box.style.getPropertyValue('--detail-sb-h') !== sbH)
        box.style.setProperty('--detail-sb-h', sbH);
      if (driver !== 'sb' && sb.scrollLeft !== box.scrollLeft)
        sb.scrollLeft = box.scrollLeft;
    };
    let raf = 0;
    const schedule = () => {
      if (!raf)
        raf = requestAnimationFrame(() => {
          raf = 0;
          measure();
        });
    };
    measure();
    const inputOpts = { capture: true, passive: true };
    ['pointerdown', 'wheel', 'touchstart', 'keydown'].forEach((t) =>
      box.addEventListener(t, onInput, inputOpts),
    );
    box.addEventListener('scroll', syncFromBox, { passive: true });
    sb.addEventListener('scroll', syncToBox, { passive: true });
    const ro = new ResizeObserver(schedule);
    ro.observe(box);
    ro.observe(sb);
    const mo = new MutationObserver(schedule);
    mo.observe(box, { childList: true, subtree: true });
    window.addEventListener('resize', schedule);
    return () => {
      if (raf) cancelAnimationFrame(raf);
      ['pointerdown', 'wheel', 'touchstart', 'keydown'].forEach((t) =>
        box.removeEventListener(t, onInput, inputOpts),
      );
      box.removeEventListener('scroll', syncFromBox);
      sb.removeEventListener('scroll', syncToBox);
      ro.disconnect();
      mo.disconnect();
      window.removeEventListener('resize', schedule);
    };
  }, [open]);
  const groupRows = useMemo(
    () => products.flatMap((p) => p.monthly.flatMap((c) => c.rows)),
    [products],
  );
  // Thứ tự hiển thị: mã SP A→Z, SP không có mã xếp cuối; cùng mã giữ thứ tự gốc
  // (bộ vật tư → tên SP → đơn giá). Mã lấy từ danh mục nên phải sort tại đây.
  const sortedProducts = useMemo(() => {
    // Mã SP ghi trên các dòng của SP (nhiều tháng) — lấy mã xuất hiện nhiều nhất.
    const maDong = (p) => {
      const dem = new Map();
      p.monthly.forEach((cell) =>
        cell.rows.forEach((r) => {
          const ma = String(r.maSp || '').trim();
          if (ma && ma.toLowerCase() !== 'chưa có') dem.set(ma, (dem.get(ma) || 0) + 1);
        }),
      );
      let best = '', n = 0;
      dem.forEach((v, k) => {
        if (v > n) [best, n] = [k, v];
      });
      return best;
    };
    const withCode = products.map((p, i) => ({
      p,
      i,
      code: (catIdx ? catIdx.codeOf(groupName, p.mset, p.product, maDong(p)) : '').trim(),
    }));
    withCode.sort((a, b) => {
      if (!a.code !== !b.code) return a.code ? -1 : 1;
      return (
        a.code.localeCompare(b.code, 'vi', { numeric: true, sensitivity: 'base' }) ||
        a.i - b.i
      );
    });
    return withCode.map((x) => ({ ...x.p, _code: x.code }));
  }, [products, catIdx, groupName]);
  // Năm tài chính của nhóm, lấy từ chính dữ liệu đang hiển thị — khoá của đợt thầu.
  const quotaCtx = useContext(QuotaThauCtx);
  const grpFy = groupRows.length ? groupRows[0].fy : '';
  // Modal quota ở CẤP NHÓM: bấm ô quota của sản phẩm nào cũng mở cùng một bảng,
  // liệt kê mọi sản phẩm của nhóm -> nhập một lần, lưu một lần.
  const [quotaFocus, setQuotaFocus] = useState(null);
  const openQuota = useCallback((info) => setQuotaFocus(info), []);
  // Lịch sử sửa một sản phẩm (mọi tháng) của khách hàng này.
  const [lichSu, setLichSu] = useState(null);
  const custName = groupRows.length ? groupRows[0].cust : '';
  const openHistory = useCallback((info) => setLichSu({ ...info, cust: custName }), [custName]);
  const closeHistory = useCallback(() => setLichSu(null), []);
  const closeQuota = useCallback(() => setQuotaFocus(null), []);
  const quotaItems = useMemo(
    () =>
      products.map((p) => ({
        mset: p.mset,
        prod: p.product,
        price: Number(p.pPrice) || 0,
      })),
    [products],
  );
  // thống kê cấp nhóm SP
  const gs = useMemo(() => {
    let plan = 0,
      dt = 0,
      dtUpd = 0;
    let q14M = 0,
      qMainM = 0,
      qAddM = 0,
      onHandM = 0,
      ytdM = 0;
    // Khả dụng theo bộ × SP (gộp các mức giá), giống buKhaDungBvTu của màn tổng hợp:
    // BV tư khả dụng âm tính 0.
    const kdTheoSp = new Map();
    const mDtBase = Array(12).fill(0);
    const mDtUpd = Array(12).fill(0);
    // Quota cấp nhóm đọc cùng nguồn với từng dòng sản phẩm: shared.quota_thau.
    const gk = grpKey(grpFy, ps, custId || '', groupName);
    const dotsNhom = quotaCtx ? quotaCtx.dotsByGroup.get(gk) || [] : [];
    const dotCuaNhom = new Map();
    for (const d of dotsNhom) dotCuaNhom.set(`${d.loai}|${d.dot}`, d);
    let hetM = 0;
    products.forEach((p) => {
      const allR = p.monthly.flatMap((c) => c.rows);
      let pQ14 = 0,
        pQMain = 0,
        pQAdd = 0,
        pOnHand = 0,
        pDinhMuc = 0,
        pPrice = 0;
      allR.forEach((r) => {
        if (!pPrice && r.price) pPrice = Number(r.price) || 0;
      });
      // Dòng sản phẩm là MỘT mức giá nên chỉ lấy quota của đúng mức giá đó,
      // khớp với con số đang hiện trên từng dòng.
      const quotaSp = quotaCtx
        ? (
            quotaCtx.quotasByProduct.get(
              prodKey(grpFy, ps, custId || '', groupName, p.mset, p.product),
            ) || []
          ).filter((q) => (Number(q.price) || 0) === (Number(p.pPrice) || 0))
        : [];
      // Quota hết hạn trong năm mà chưa bán: bớt khỏi on hand (giống quotaSanPham).
      const matSp = quotaHetHanChuaBan(quotaSp, dotCuaNhom, banTheoThang(allR, p.pPrice), CURRENT_MONTH);
      {
        for (const q of quotaSp) {
          const m = matSp.get(q)?.onHand || 0;
          pDinhMuc += dinhMucQuota(q, dotCuaNhom.get(`${q.loai}|${q.dot}`)) - (matSp.get(q)?.dinhMuc || 0);
          if (HIEN_HET_HIEU_LUC) hetM += m * pPrice;
          const n = (Number(q.qty) || 0) - (HIEN_HET_HIEU_LUC ? 0 : m);
          const nOn = (Number(q.qty) || 0) - m;
          if (q.loai === 'cu') {
            pQ14 += n;
            pOnHand += nOn;
          } else {
            const d = dotCuaNhom.get(`${q.loai}|${q.dot}`);
            const tt = d ? trangThaiDot(d.thang, d.thoiGian, CURRENT_MONTH, undefined, d.coHd) : 'up';
            if (tt === 'het') {
              if (!HIEN_HET_HIEU_LUC) continue; // ẩn: bỏ khỏi cột chính / BS luôn
              hetM += n * pPrice;
            }
            if (q.loai === 'chinh') pQMain += n;
            else pQAdd += n;
            if (tt === 'on') pOnHand += nOn;
          }
        }
      }
      q14M += pQ14 * pPrice;
      qMainM += pQMain * pPrice;
      qAddM += pQAdd * pPrice;
      onHandM += pOnHand * pPrice;
      let pYtdDt = 0;
      p.monthly.forEach((c, i) => {
        plan += c.rev;
        c.rows.forEach((r) => {
          const pr = Number(r.price) || 0;
          const dtActR = Number(r.dtAct) || 0;
          const rb = (Number(r.rev) || 0) * pr;
          dt += rb;
          mDtBase[i] += rb;
          if (isYtdMonth(MONTHS[i])) {
            ytdM += dtActR;
            pYtdDt += dtActR;
          }
          const rawUpd = r.revUpd !== undefined && r.revUpd !== '' && r.revUpd !== null
            ? Number(r.revUpd) || 0
            : Number(r.rev) || 0;
          const ru = duKienThang(MONTHS[i], dtActR, rawUpd * pr);
          dtUpd += ru;
          mDtUpd[i] += ru;
        });
      });
      const kdKey = `${p.mset || ''}||${p.product || ''}`;
      kdTheoSp.set(kdKey, (kdTheoSp.get(kdKey) || 0) + pDinhMuc * pPrice - pYtdDt);
    });
    // Khả dụng FY26 = quota định mức − toàn bộ TH YTD, cùng công thức với màn tổng hợp.
    const bvTu = loaiBv === 'Tư';
    let quotaAvailM = 0;
    kdTheoSp.forEach((v) => (quotaAvailM += bvTu && v < 0 ? 0 : v));
    const totalQuotaM = q14M + qMainM + qAddM - hetM; // bỏ quota hết hiệu lực
    return {
      plan,
      dt,
      dtUpd,
      chenh: dtUpd - dt,
      q14M,
      qMainM,
      qAddM,
      onHandM,
      totalQuotaM,
      ytdM,
      quotaAvailM,
      mDtBase,
      mDtUpd,
    };
  }, [products, quotaCtx, grpFy, ps, custId, groupName, loaiBv]);
  // products: [{ mset, product, monthly }]; bảng hiển thị theo sortedProducts (mã SP A→Z)
  return (
    <div className="border-t border-slate-200">
      <button
        onClick={() => setOpen(!open)}
        className="w-full flex items-center gap-2 px-4 py-2 hover:bg-slate-100 text-left sticky-grp"
      >
        {open ? (
          <ChevronDown size={14} className="text-slate-600" />
        ) : (
          <ChevronRight size={14} className="text-slate-600" />
        )}
        <span className="text-[12.5px] font-semibold text-slate-800">
          {groupName}
        </span>
        <span className="text-[11px] text-slate-500">
          · {products.length}SP
        </span>
        {ps && (
          <span className="text-[10.5px] font-medium text-sky-700 bg-sky-50 border border-sky-200 rounded px-1.5 py-0.5">
            PS: {ps}
          </span>
        )}
        <div className="flex-1" />
        <div className="hidden md:flex items-center gap-4 flex-shrink-0 pr-1">
          <div className="text-right">
            <div className="text-[9px] uppercase tracking-wide text-slate-400">
              SL kế hoạch
            </div>
            <div className="text-[12px] font-semibold tabular-nums text-slate-700">
              {fmtInt(gs.plan)}
            </div>
          </div>
          <div className="text-right">
            <div className="text-[9px] uppercase tracking-wide text-slate-400">
              Target đầu năm
            </div>
            <div className="text-[12px] font-semibold tabular-nums text-slate-700">
              {moneyTy3(gs.dt)}
            </div>
          </div>
          <div className="text-right">
            <div className="text-[9px] uppercase tracking-wide text-slate-400">
              Dthu dự kiến
            </div>
            <div className="text-[12px] font-semibold tabular-nums text-blue-700">
              {moneyTy3(gs.dtUpd)}
            </div>
          </div>
          <div className="text-right min-w-[64px]">
            <div className="text-[9px] uppercase tracking-wide text-slate-400">
              Chênh lệch
            </div>
            <div
              className={`text-[12px] font-semibold tabular-nums ${gs.chenh > 0 ? 'text-emerald-700' : gs.chenh < 0 ? 'text-red-600' : 'text-slate-400'}`}
            >
              {gs.chenh === 0
                ? '—'
                : MASK_MONEY
                  ? '•••'
                  : (gs.chenh > 0 ? '+' : '') + fmtTy3(gs.chenh)}
            </div>
          </div>
          <div className="text-right min-w-[56px]">
            <div className="text-[9px] uppercase tracking-wide text-slate-400">
              KH còn lại
            </div>
            <div className="text-[12px] font-semibold tabular-nums text-slate-700">
              {moneyTy3(gs.dtUpd - gs.ytdM)}
            </div>
          </div>
          <div className="text-right min-w-[56px]">
            <div className="text-[9px] uppercase tracking-wide text-slate-400">
              Quota KD
            </div>
            <div
              className={`text-[12px] font-semibold tabular-nums ${gs.quotaAvailM > 0 ? 'text-orange-600' : gs.quotaAvailM < 0 ? 'text-red-600' : 'text-slate-400'}`}
            >
              {moneyTy3(gs.quotaAvailM)}
            </div>
          </div>
        </div>
      </button>
      {open && (
        <React.Fragment>
          {quotaCtx && grpFy && quotaFocus && (
            <QuotaThauModal
              fy={grpFy}
              ps={ps}
              custId={custId || ''}
              grp={groupName}
              items={quotaItems}
              focus={quotaFocus}
              locked={!canEdit}
              onClose={closeQuota}
            />
          )}
          <div className="meta-sticky-l px-4 py-2 bg-blue-50/40 border-b border-blue-100 flex flex-wrap items-center gap-x-6 gap-y-2">
            {quotaCtx && grpFy && (
              <DotThauPanel
                fy={grpFy}
                ps={ps}
                custId={custId || ''}
                grp={groupName}
                locked={!canEdit}
                onThemDot={(loai) => openQuota({ themDot: loai })}
              />
            )}
            <button
              className="inline-flex items-center gap-1.5 px-3 py-1.5 text-[11px] font-semibold rounded-md border border-amber-200 text-amber-700 bg-white hover:bg-amber-50 ml-auto"
              onClick={() => setNoteModal(true)}
            >
              <span className="text-[13px]">📝</span>Giải trình
            </button>
          </div>
          {lichSu && <LichSuSanPhamModal info={lichSu} onClose={closeHistory} />}
          {noteModal && (
            <GiaiTrinhModal
              info={{ ps: ps, custId: custId || '', grp: groupName }}
              onClose={() => setNoteModal(false)}
              auth={window.__app_auth}
            />
          )}
          <div className="fake-scrollbar-wrap" ref={grpSbRef}>
            <div style={{ height: 1 }} />
          </div>
          <div className="scroll-shadow">
            <table
              className="border-collapse"
              style={{
                tableLayout: 'fixed',
              }}
            >
              <thead>
                <tr className="bg-white">
                  <th
                    rowSpan={2}
                    className="px-3 py-1.5 text-left text-[10px] font-semibold uppercase tracking-wide text-slate-500 border-r border-b border-slate-200 sticky left-0 bg-white z-[2] align-bottom"
                    style={{
                      width: 130,
                    }}
                  >
                    Mã SP
                  </th>
                  <th
                    rowSpan={2}
                    className="px-3 py-1.5 text-left text-[10px] font-semibold uppercase tracking-wide text-slate-500 border-r border-b border-slate-200 sticky bg-white z-[2] align-bottom"
                    style={{
                      width: 220,
                      left: 130,
                    }}
                  >
                    Sản phẩm
                  </th>
                  <th
                    rowSpan={2}
                    className="px-2 py-1.5 text-right text-[10px] font-semibold uppercase tracking-wide text-amber-700 border-r border-b border-slate-200 bg-amber-50/40 align-bottom"
                    style={{
                      width: 85,
                    }}
                  >
                    Đơn giá ✏
                  </th>
                  <th
                    rowSpan={2}
                    className="px-1.5 py-1.5 text-right text-[10px] font-semibold uppercase text-blue-700 border-r border-b border-slate-200 bg-blue-50/40 align-bottom"
                    style={{
                      width: 72,
                    }}
                  >
                    Quota 1/4 ✏
                  </th>
                  <th
                    rowSpan={2}
                    className="px-1.5 py-1.5 text-right text-[10px] font-semibold uppercase text-blue-700 border-r border-b border-slate-200 bg-blue-50/40 align-bottom"
                    style={{
                      width: 80,
                    }}
                  >
                    Quota thầu chính ✏
                  </th>
                  <th
                    rowSpan={2}
                    className="px-1.5 py-1.5 text-right text-[10px] font-semibold uppercase text-blue-700 border-r border-b border-slate-200 bg-blue-50/40 align-bottom"
                    style={{
                      width: 72,
                    }}
                  >
                    Quota thầu bổ sung ✏
                  </th>
                  <th
                    rowSpan={2}
                    className="px-2 py-1.5 text-right text-[10px] font-semibold uppercase tracking-wide text-slate-500 border-r border-b border-slate-200 align-bottom"
                    style={{
                      width: 90,
                    }}
                  >
                    Tổng Quota
                  </th>
                  <th
                    rowSpan={2}
                    className="px-2 py-1.5 text-right text-[10px] font-semibold uppercase tracking-wide text-orange-700 border-r border-b border-slate-200 bg-orange-50/40 align-bottom"
                    style={{
                      width: 90,
                    }}
                  >
                    TH YTD
                  </th>
                  <th
                    rowSpan={2}
                    className="px-2 py-1.5 text-right text-[10px] font-semibold uppercase tracking-wide text-slate-500 border-r border-b border-slate-200 align-bottom"
                    style={{
                      width: 110,
                    }}
                  >
                    {NHAN_KD_DM}
                  </th>
                  <th
                    colSpan={showBasePlan ? 12 : 1}
                    onClick={() => onToggleBasePlan && onToggleBasePlan()}
                    className="px-2 py-1 text-center text-[10px] font-bold uppercase tracking-wide text-slate-600 border-r border-b border-slate-200 bg-slate-100/70 cursor-pointer select-none hover:bg-slate-200/70"
                    title={showBasePlan ? 'Bấm để thu gọn' : 'Bấm để mở rộng'}
                  >
                    <span className="inline-flex items-center gap-1">
                      {showBasePlan ? (
                        <ChevronDown size={11} />
                      ) : (
                        <ChevronRight size={11} />
                      )}
                      {showBasePlan
                        ? canEditBasePlan
                          ? 'SL Kế hoạch đầu năm ✏'
                          : 'SL Kế hoạch đầu năm (cố định)'
                        : 'SL đầu năm'}
                    </span>
                  </th>
                  <th
                    rowSpan={2}
                    className="px-2 py-1.5 text-right text-[10px] font-semibold uppercase tracking-wide text-slate-700 border-r border-b border-slate-200 bg-slate-100/70 align-bottom"
                    style={{
                      width: 100,
                    }}
                  >
                    DThu KH đầu năm
                  </th>
                  <th
                    colSpan={12}
                    className="px-2 py-1 text-center text-[10px] font-bold uppercase tracking-wide text-blue-700 border-r border-b border-slate-200 bg-blue-50/50"
                  >
                    SL update (quá khứ = thực hiện · từ tháng này = điều chỉnh
                    ✏)
                  </th>
                  <th
                    rowSpan={2}
                    className="px-2 py-1.5 text-right text-[10px] font-semibold uppercase tracking-wide text-blue-800 border-r border-b border-slate-200 bg-blue-50/50 align-bottom"
                    style={{
                      width: 100,
                    }}
                  >
                    DThu KH Update
                  </th>
                  <th
                    rowSpan={2}
                    className="px-2 py-1.5 text-right text-[10px] font-semibold uppercase tracking-wide text-red-700 border-b border-slate-200 bg-red-50/30 align-bottom"
                    style={{
                      width: 110,
                    }}
                  >
                    Chênh lệch
                  </th>
                </tr>
                <tr className="bg-white">
                  {showBasePlan
                    ? MONTH_LABELS.map((m, i) => (
                        <th
                          key={'bh' + m}
                          className={`px-1 py-1 text-[10px] font-semibold uppercase border-r border-b border-slate-200 text-right text-slate-400 bg-slate-50/40`}
                          style={{
                            width: 58,
                          }}
                        >
                          {m}
                        </th>
                      ))
                    : [
                        <th
                          key="bh-collapsed"
                          className="px-1 py-1 border-r border-b border-slate-200 bg-slate-50/40"
                        />,
                      ]}
                  {MONTH_LABELS.map((m, i) => (
                    <th
                      key={'uh' + m}
                      className={`px-1 py-1 text-[10px] font-semibold uppercase border-r border-b border-slate-200 text-right ${MONTHS[i] < CURRENT_MONTH ? 'bg-teal-50/50 text-teal-700' : MONTHS[i] === CURRENT_MONTH ? 'bg-blue-100/50 text-blue-700' : 'text-blue-600 bg-blue-50/30'}`}
                      style={{
                        width: 58,
                      }}
                    >
                      {m}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                <tr className="bg-amber-50/60 font-semibold sticky-total">
                  <td
                    colSpan={2}
                    className="px-3 py-2 text-[12px] font-bold text-slate-800 border-r border-b border-amber-200 sticky left-0 bg-amber-50 z-[1] uppercase tracking-wide"
                    style={{ width: 350, minWidth: 350 }}
                  >
                    Tổng cộng
                  </td>
                  <td
                    className="border-r border-b border-amber-200"
                    style={{ width: 85 }}
                  />
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-semibold text-slate-700 border-r border-b border-amber-200 bg-blue-50/20"
                    style={{ width: 72 }}
                  >
                    {MASK_MONEY ? '•••' : moneyTy3(gs.q14M)}
                  </td>
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-semibold text-slate-700 border-r border-b border-amber-200 bg-blue-50/20"
                    style={{ width: 80 }}
                  >
                    {MASK_MONEY ? '•••' : moneyTy3(gs.qMainM)}
                  </td>
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-semibold text-slate-700 border-r border-b border-amber-200 bg-blue-50/20"
                    style={{ width: 72 }}
                  >
                    {MASK_MONEY ? '•••' : moneyTy3(gs.qAddM)}
                  </td>
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-bold text-slate-800 border-r border-b border-amber-200 bg-amber-50/80"
                    style={{ width: 90 }}
                  >
                    {MASK_MONEY ? '•••' : moneyTy3(gs.totalQuotaM)}
                  </td>
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-semibold text-slate-700 border-r border-b border-amber-200 bg-orange-50/40"
                    style={{ width: 90 }}
                  >
                    {MASK_MONEY ? '•••' : moneyTy3(gs.ytdM)}
                  </td>
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-semibold text-slate-700 border-r border-b border-amber-200"
                    style={{ width: 110 }}
                  >
                    {MASK_MONEY ? '•••' : moneyTy3(gs.quotaAvailM)}
                  </td>
                  {showBasePlan
                    ? gs.mDtBase.map((v, i) => (
                        <td
                          key={'tb' + i}
                          className="px-1 py-2 text-[11px] text-right tabular-nums text-slate-700 font-semibold border-r border-b border-amber-200 bg-amber-50/40"
                          style={{ width: 58 }}
                        >
                          {moneyTy3(v)}
                        </td>
                      ))
                    : [
                        <td
                          key="tb-col"
                          className="border-r border-b border-amber-200"
                        />,
                      ]}
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-bold text-slate-800 border-r border-b border-amber-200 bg-amber-50/80"
                    style={{ width: 100 }}
                  >
                    {moneyTy3(gs.dt)}
                  </td>
                  {gs.mDtUpd.map((v, i) => (
                    <td
                      key={'tu' + i}
                      className={`px-1 py-2 text-[11px] text-right tabular-nums font-semibold border-r border-b border-amber-200 ${MONTHS[i] < CURRENT_MONTH ? 'text-teal-800 bg-teal-50/60' : MONTHS[i] === CURRENT_MONTH ? 'text-blue-800 bg-blue-100/60' : 'text-blue-700 bg-blue-50/40'}`}
                      style={{ width: 58 }}
                    >
                      {moneyTy3(v)}
                    </td>
                  ))}
                  <td
                    className="px-2 py-2 text-[12px] text-right tabular-nums font-bold text-blue-900 border-r border-b border-amber-200 bg-blue-50/60"
                    style={{ width: 100 }}
                  >
                    {moneyTy3(gs.dtUpd)}
                  </td>
                  <td
                    className={`px-2 py-2 text-[12px] text-right tabular-nums font-bold border-b border-amber-200 ${gs.chenh > 0 ? 'text-emerald-700 bg-emerald-50/60' : gs.chenh < 0 ? 'text-red-600 bg-red-50/60' : 'text-slate-400 bg-amber-50/40'}`}
                    style={{ width: 110 }}
                  >
                    {gs.chenh === 0
                      ? '—'
                      : MASK_MONEY
                        ? '•••'
                        : (gs.chenh > 0 ? '+' : '') + fmtTy3(gs.chenh)}
                  </td>
                </tr>
                {sortedProducts.map((p, idx) => {
                  const showMset =
                    idx === 0 || sortedProducts[idx - 1].mset !== p.mset;
                  return (
                    <ProductRow
                      key={p.mset + '||' + p.product + '||' + (p.pPrice || 0)}
                      product={p.product}
                      bvTu={loaiBv === 'Tư'}
                      mset={p.mset}
                      showMset={showMset}
                      monthly={p.monthly}
                      pendingKeys={pendingKeys}
                      onCommit={onCommit}
                      canEdit={canEdit}
                      isAdmin={isAdmin}
                      suaThangDangTH={suaThangDangTH}
                      canEditBasePlan={canEditBasePlan}
                      onDeleteProduct={onDeleteProduct}
                      showBasePlan={showBasePlan}
                      productCode={p._code}
                      conflicts={conflicts}
                      onResolveConflict={onResolveConflict}
                      onOpenQuota={openQuota}
                      onEnsureMonthRow={onEnsureMonthRow}
                      onOpenHistory={openHistory}
                    />
                  );
                })}
              </tbody>
            </table>
          </div>
        </React.Fragment>
      )}
    </div>
  );
});
