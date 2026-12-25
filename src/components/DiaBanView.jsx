import React, { useState, useEffect, useLayoutEffect, useMemo, useRef } from 'react';
import { Check, Loader2, Plus, RefreshCw, Search, Settings, Trash2, XIcon } from './icons.jsx';
import { CURRENT_MONTH, FY_LABEL, MONTHS, MONTH_LABELS, NAM_DANG_LAP, thangCuaNam } from '../config/constants.js';
import { fmtInt } from '../lib/format.js';
import { custLabel, deaccent, inSel } from '../lib/text.js';
import {
  dbCustKey, doanhThuTheoKh, doiChieuKeHoach, dungCay, sapHetHan, toHopChongLan,
} from '../lib/diaBan.js';
import { fmtThang } from '../lib/audit.js';
import { api } from '../api/client.js';
import { CustomerPicker } from './CustomerPicker.jsx';
import { DiaBanCay } from './DiaBanCay.jsx';
import { DiaBanChiTiet } from './DiaBanChiTiet.jsx';
import { GiaHanDiaBan, namSau } from './GiaHanDiaBan.jsx';
import { LapKeHoachNam } from './LapKeHoachNam.jsx';
import { HoaDonLoaiTruButton } from './HoaDonLoaiTru.jsx';
import { KhTruSoButton } from './KhTruSo.jsx';

// ============ CẤU HÌNH ĐỊA BÀN (Khách hàng × Ngành hàng → PS) ============
// dm_dia_ban khai báo ai phụ trách ngành hàng nào của khách hàng nào, từ tháng nào đến tháng nào.
// Lưu khai báo là backend ghi luôn PS vào kế hoạch của các tháng trong khoảng hiệu lực (trừ tổ
// hợp có nhiều PS cùng lúc).
// Bên trái: cây Miền → bệnh viện → nhóm SP. Bên phải: thẻ chi tiết bệnh viện đang chọn.
const MAX_KHAI_BAO = 500; // trần số dòng của một lần khai báo hàng loạt
const TU_MO_TOI_DA = 30; // tìm / lọc ra không quá ngần này bệnh viện thì mở sẵn nhóm SP

export { dbCustKey };

// Dịch lỗi backend địa bàn sang câu cho người cấu hình. Loại có CHI TIẾT (thiếu
// tháng nào, tháng nào không hợp lệ) được backend trả nguyên văn kèm dữ liệu cụ thể
// → chỉ bỏ tiền tố mã lỗi, giữ nguyên phần nội dung.
export const diaBanErrMsg = (m) => {
  const s = String(m || '');
  if (s === 'dup_dia_ban')
    return 'địa bàn này đã được khai báo cho PS đó từ cùng một tháng.';
  if (s === 'forbidden') return 'chỉ admin được sửa cấu hình địa bàn.';
  if (s.startsWith('da_co_ps_khac:'))
    return (
      'tổ hợp đã có PS khác phụ trách (địa bàn hoặc kế hoạch) — nhờ admin chuyển: ' +
      s.slice('da_co_ps_khac:'.length).trim()
    );
  if (s === 'forbidden_rows') return 'có dòng ngoài phạm vi quyền của bạn.';
  if (s === 'thieu_du_lieu') return 'thiếu khách hàng / ngành hàng / PS.';
  if (s === 'khong_ton_tai')
    return 'bản khai báo này không còn tồn tại — hãy tải lại.';
  if (s.startsWith('khoang_trong:')) {
    return (
      'sẽ có tháng không ai phụ trách — ' +
      s.slice('khoang_trong:'.length).trim()
    );
  }
  const i = s.indexOf(':');
  if (i > 0 && /^[a-z_]+$/.test(s.slice(0, i))) return s.slice(i + 1).trim();
  return s;
};

// mienByPs: PS -> Miền (suy từ dữ liệu kế hoạch, chỉ khi PS đó thuộc đúng 1 miền).
// Miền KHÔNG phải trường nhập tay: nó là thuộc tính của PS, chọn tay chỉ tạo cơ hội
// gán lệch miền cho cùng một PS. Backend cũng tự suy lại khi lưu, không tin client.
export function DiaBanView({
  rows,
  // rows + dòng thực hiện ngoài kế hoạch, để doanh thu khớp 2 màn tổng hợp.
  rowsDoanhThu,
  diaBan,
  customers,
  psOptions,
  mienByPs,
  psKnown,
  groupOptions,
  canEdit,
  // Được mở "Thêm địa bàn" (admin/manager, và PS — PS chỉ thêm cho chính mình,
  // tổ hợp chưa có PS khác; backend kiểm). Sửa/xoá/dọn vẫn theo canEdit.
  canAdd = canEdit,
  psFilter,
  regionFilter,
  groupFilter,
  custFilter,
  onSave,
  onChuyen,
  onGiaHan,
  onDelete,
  onDopChongLan,
  busy,
  prefill,
  onPrefillDone,
  viewBu,
  onToolbar,
  curMonth,
  isAdmin,
  onMonthChange,
  nams = [],
  onLapNam,
  onChuyenNam,
  // Nút "Đối chiếu thực hiện" do app dựng sẵn (cần oopRows + handler ở app), đặt
  // căn phải trong thẻ Cấu hình hệ thống.
  oopAction,
  chonXem,
}) {
  // PS lạ = có trong kế hoạch/khai báo nhưng KHÔNG có trong danh mục dm_ps.
  // psKnown rỗng (chưa tải được danh mục) → không kiểm tra, tránh báo động nhầm.
  const psLa = (ps) =>
    psKnown &&
    psKnown.size > 0 &&
    !psKnown.has(
      String(ps || '')
        .trim()
        .toLowerCase(),
    );
  // Lọc diaBan theo team đang xem (viewBu). Không lọc khi xem tất cả hoặc test.
  const filteredDiaBan = useMemo(
    () =>
      viewBu && viewBu !== 'test'
        ? diaBan.filter((d) => d.bu === viewBu)
        : diaBan,
    [diaBan, viewBu],
  );
  const [edits, setEdits] = useState({}); // { id: ps } — PS đã đổi, chưa lưu
  const [doiTu, setDoiTu] = useState(''); // '' = cả khoảng hiệu lực, 'YYYY-MM' = từ tháng đó
  const [giaHanOpen, setGiaHanOpen] = useState(false);
  const [lapNamOpen, setLapNamOpen] = useState(false);
  const [search, setSearch] = useState('');
  const [statusFilter, setStatusFilter] = useState(''); // '' | 'ok' | 'diff' | 'noplan' | 'missing'
  const [sapXep, setSapXep] = useState('ten'); // 'ten' | 'dt'
  const [chon, setChon] = useState(''); // khoá bệnh viện đang xem ở thẻ chi tiết
  const [mienDong, setMienDong] = useState(() => new Set()); // miền đang thu gọn
  const [moKh, setMoKh] = useState(() => new Map()); // key → đóng/mở do người dùng bấm
  const [moTatCa, setMoTatCa] = useState(false);
  // Modal "Thêm địa bàn" — cho thêm NHIỀU dòng trong 1 lượt lưu. Nút "+ Thêm dòng"
  // thêm ô mới; Xác nhận gửi toàn bộ danh sách vào onSave (backend tự áp vào kế
  // hoạch cho tất cả tổ hợp không chồng lấn).
  const [addOpen, setAddOpen] = useState(false);
  // Chỉ 1 PS để chọn (PS tự khai báo) → điền sẵn luôn.
  const psMacDinh = psOptions.length === 1 ? psOptions[0] : '';
  const emptyAddRow = { custKey: '', grp: '', ps: psMacDinh };
  const [addRows, setAddRows] = useState([emptyAddRow]);
  const cayRef = useRef(null);
  const canCuon = useRef(''); // bệnh viện cần cuộn tới sau lần render kế tiếp
  const xemBenhVien = (key) => {
    setChon(key);
    setMoKh((prev) => new Map(prev).set(key, true));
  };

  // Prefill từ modal OOP:
  //  purpose='add'    → mở modal Thêm địa bàn với 1 dòng điền sẵn (KH + grp).
  //  purpose='chuyen' → lọc cây còn KH đó, chọn + mở KH và cuộn tới.
  useEffect(() => {
    if (!prefill) return;
    if (prefill.purpose === 'chuyen') {
      const key = dbCustKey(prefill.custId, prefill.cust);
      setSearch(prefill.custId || '');
      setStatusFilter('');
      setMienDong(new Set());
      xemBenhVien(key);
      canCuon.current = key;
    } else {
      // 'add' hoặc mặc định — mở modal Thêm địa bàn với 1 dòng điền sẵn
      setAddRows([
        {
          custKey: prefill.custId || prefill.cust || '',
          grp: prefill.grp || '',
          ps: psMacDinh,
        },
      ]);
      setAddOpen(true);
    }
    if (onPrefillDone) onPrefillDone();
  }, [prefill]);

  // (Khách hàng × ngành hàng) -> PS đang THẬT SỰ có dòng kế hoạch, TÁCH THEO THÁNG
  // (khai báo có khoảng hiệu lực nên đối chiếu cũng phải theo tháng).
  const planIdx = useMemo(() => {
    const m = new Map();
    rows.forEach((r) => {
      if (!r.grp || !r.ps || !r.mo) return;
      const k = dbCustKey(r.custId, r.custRaw || r.cust);
      if (!k) return;
      const mk = k + '||' + r.grp;
      let e = m.get(mk);
      if (!e) {
        e = {
          custId: r.custId || '',
          cust: r.custRaw || r.cust,
          grp: r.grp,
          mien: r.region || '',
          psByMonth: new Map(),
          months: new Set(),
        };
        m.set(mk, e);
      }
      e.months.add(r.mo);
      let s = e.psByMonth.get(r.mo);
      if (!s) {
        s = new Set();
        e.psByMonth.set(r.mo, s);
      }
      s.add(r.ps);
    });
    return m;
  }, [rows]);

  // Mọi bản khai báo của một tổ hợp (KHÔNG lọc theo tháng đang xem) — dùng để tính
  // khoảng trống và để biết tổ hợp đã khai báo hay chưa.
  const cfgByPair = useMemo(() => {
    const m = new Map();
    filteredDiaBan.forEach((d) => {
      const k = dbCustKey(d.custId, d.cust) + '||' + d.grp;
      let a = m.get(k);
      if (!a) {
        a = [];
        m.set(k, a);
      }
      a.push(d);
    });
    return m;
  }, [filteredDiaBan]);

  // Có kế hoạch nhưng CHƯA khai báo địa bàn. Suy khai báo theo TỪNG KHOẢNG THÁNG
  // LIÊN TIẾP của mỗi PS trong kế hoạch → khai báo lại đúng lịch sử, không tạo
  // khoảng trống và không tạo chồng lấn vô cớ.
  const missing = useMemo(() => {
    // Bỏ khoảng thời gian: mỗi (tổ hợp × PS) chỉ cần 1 dòng khai báo cho cả năm.
    // Tổ hợp có nhiều PS trong kế hoạch → mỗi PS 1 dòng (khai báo → ambiguous,
    // user tự dọn).
    const out = [];
    planIdx.forEach((e, pairKey) => {
      if (cfgByPair.has(pairKey)) return;
      const psSet = new Set();
      e.psByMonth.forEach((s) => s.forEach((p) => psSet.add(p)));
      psSet.forEach((ps) =>
        out.push({ custId: e.custId, cust: e.cust, grp: e.grp, ps }),
      );
    });
    return out.sort(
      (a, b) =>
        (a.cust || '').localeCompare(b.cust || '') ||
        a.grp.localeCompare(b.grp) ||
        a.ps.localeCompare(b.ps),
    );
  }, [planIdx, cfgByPair]);

  // Mọi khai báo kèm trạng thái đối chiếu kế hoạch trong khoảng hiệu lực, cộng dòng ảo cho tổ hợp có
  // kế hoạch mà chưa khai báo. CHƯA lọc: thẻ chi tiết cần đủ nhóm SP của bệnh viện.
  const tatCa = useMemo(() => {
    const mienCua = (ps, mac) => mienByPs.get(ps) || mac || '';
    const out = filteredDiaBan.map((d) => {
      const ps = edits[d.id] || d.ps;
      const plan = planIdx.get(dbCustKey(d.custId, d.cust) + '||' + d.grp);
      const { status, planPs } = doiChieuKeHoach(d, ps, plan && plan.psByMonth);
      return {
        ...d,
        ps,
        mien: mienCua(ps, d.mien),
        mienCay: mienCua(d.ps, d.mien),
        ten: custLabel(d.custId, d.cust),
        status,
        planPs,
      };
    });
    missing.forEach((m, i) => {
      const mien = mienCua(m.ps, '');
      out.push({
        ...m,
        id: 'miss_' + i,
        mien,
        mienCay: mien,
        ten: custLabel(m.custId, m.cust),
        status: 'missing',
        planPs: [],
        virtual: true,
      });
    });
    return out;
  }, [filteredDiaBan, edits, mienByPs, planIdx, missing, customers]);

  // Qua bộ lọc chung + ô tìm kiếm.
  const list = useMemo(() => {
    const q = deaccent(search.trim());
    return tatCa.filter(
      (d) =>
        inSel(regionFilter, d.mien) &&
        inSel(psFilter, d.ps) &&
        inSel(groupFilter, d.grp) &&
        inSel(custFilter, d.ten) &&
        (!q ||
          [d.cust, d.ten, d.custId, d.ps, d.grp].some((v) =>
            deaccent(v).includes(q),
          )),
    );
  }, [tatCa, search, psFilter, regionFilter, groupFilter, custFilter]);

  const dem = useMemo(() => {
    const c = { ok: 0, diff: 0, noplan: 0, missing: 0 };
    list.forEach((d) => c[d.status]++);
    return c;
  }, [list]);
  const diffRows = useMemo(
    () => list.filter((d) => d.status === 'diff'),
    [list],
  );
  const missingRows = useMemo(
    () => list.filter((d) => d.status === 'missing'),
    [list],
  );

  // Doanh thu FY hiện tại theo bệnh viện. curMonth trong deps: YTD phụ thuộc tháng hiện tại.
  const dtTheoKh = useMemo(
    () => doanhThuTheoKh(rowsDoanhThu || rows),
    [rowsDoanhThu, rows, curMonth],
  );
  const cay = useMemo(
    () =>
      dungCay(statusFilter ? list.filter((d) => d.status === statusFilter) : list, {
        sapXep,
        dtCua: (key) => dtTheoKh.get(key)?.thYtd || 0,
      }),
    [list, statusFilter, sapXep, dtTheoKh],
  );
  const soKh = new Set(cay.flatMap((m) => m.kh.map((k) => k.key))).size;
  const tuMo =
    moTatCa || ((!!search.trim() || !!statusFilter) && soKh <= TU_MO_TOI_DA);
  const dangMo = (key) => moKh.get(key) ?? tuMo;

  // Cây và thẻ chi tiết cao bằng phần màn hình còn lại dưới header, mỗi bên tự cuộn.
  const [caoKhung, setCaoKhung] = useState(0);
  useLayoutEffect(() => {
    const head = document.querySelector('header.sticky');
    const do_ = () =>
      setCaoKhung(
        Math.max(420, window.innerHeight - (head ? head.offsetHeight : 0) - 40),
      );
    do_();
    const ro =
      head && typeof ResizeObserver === 'function' ? new ResizeObserver(do_) : null;
    if (ro) ro.observe(head);
    window.addEventListener('resize', do_);
    return () => {
      if (ro) ro.disconnect();
      window.removeEventListener('resize', do_);
    };
  }, []);
  useEffect(() => {
    if (!canCuon.current || !cayRef.current) return;
    const el = Array.from(cayRef.current.querySelectorAll('[data-kh]')).find(
      (e) => e.dataset.kh === canCuon.current,
    );
    if (!el) return;
    canCuon.current = '';
    el.scrollIntoView({ block: 'center' });
  });

  // Tổ hợp chồng lấn (>1 PS cùng bu × KH × nhóm trong cùng thời gian), tính trên toàn bộ
  // khai báo của team đang xem, không theo bộ lọc.
  const khoaTo = (d) => d.bu + '|' + dbCustKey(d.custId, d.cust) + '|' + d.grp;
  const chongLan = useMemo(() => toHopChongLan(filteredDiaBan, khoaTo), [filteredDiaBan]);
  const overlapCount = chongLan.size;
  const editCount = Object.keys(edits).length;
  const byId = useMemo(
    () => new Map(filteredDiaBan.map((d) => [d.id, d])),
    [filteredDiaBan],
  );
  // Chỉ PS là sửa được tại chỗ; Miền đi theo PS. Chọn lại đúng PS gốc = bỏ sửa.
  const setEdit = (id, ps) =>
    setEdits((prev) => {
      const o = { ...prev };
      if (ps === byId.get(id)?.ps) delete o[id];
      else o[id] = ps;
      return o;
    });
  // Mốc đổi PS: các tháng sau tháng đầu của năm đang xem, tới tháng đầu năm sau.
  const dauNamSau = thangCuaNam(namSau(FY_LABEL))[0];
  const mocDoi = MONTHS.slice(1).concat(dauNamSau);
  // Khai báo đang hiện (theo bộ lọc) hết hạn trong năm đang xem mà chưa có bản nối tiếp.
  const sapHet = useMemo(() => {
    const het = new Set(sapHetHan(filteredDiaBan, MONTHS[MONTHS.length - 1], khoaTo).map((d) => d.id));
    return list.filter((d) => !d.virtual && het.has(d.id));
  }, [list, filteredDiaBan]);
  const saveEdits = async () => {
    if (doiTu) {
      const ds = Object.entries(edits)
        .filter(([, ps]) => ps)
        .map(([id, ps]) => ({ id: Number(id), ps }));
      if (ds.length && (await onChuyen(ds, doiTu))) {
        setEdits({});
        setDoiTu('');
      }
      return;
    }
    // KHÔNG gửi mien (backend suy theo PS) và KHÔNG gửi khoảng hiệu lực (giữ nguyên).
    const payload = Object.entries(edits)
      .map(([id, ps]) => {
        const base = byId.get(Number(id)) || {};
        return {
          id: Number(id),
          custId: base.custId,
          cust: base.cust,
          grp: base.grp,
          ps,
        };
      })
      .filter((r) => r.ps && r.grp);
    if (!payload.length) return;
    if (await onSave(payload)) setEdits({});
  };

  // Modal Thêm địa bàn — thao tác trên addRows (nhiều dòng cùng lúc).
  const custById = useMemo(() => {
    const m = new Map();
    customers.forEach((c) => m.set(c.custId || c.cust, c));
    return m;
  }, [customers]);
  // Bệnh viện đang xem ở thẻ chi tiết: mọi khai báo của KH, không theo bộ lọc.
  const dongChon = useMemo(
    () => (chon ? tatCa.filter((d) => dbCustKey(d.custId, d.cust) === chon) : []),
    [tatCa, chon],
  );
  const khChon = useMemo(() => {
    const d = dongChon[0];
    if (!d) return null;
    const mien = Array.from(new Set(dongChon.map((x) => x.mienCay).filter(Boolean)));
    return {
      custId: d.custId,
      cust: custById.get(d.custId)?.cust || d.cust,
      ten: d.ten,
      mien: mien.join(', '),
    };
  }, [dongChon, custById]);
  const chiNhanhChon = useMemo(
    () =>
      khChon && khChon.custId
        ? customers
            .filter((c) => c.truSo === khChon.custId)
            .map((c) => ({ custId: c.custId, ten: custLabel(c.custId, c.cust) }))
        : [],
    [customers, khChon],
  );
  const setAddRowAt = (i, patch) =>
    setAddRows((prev) =>
      prev.map((r, idx) => (idx === i ? { ...r, ...patch } : r)),
    );
  const removeAddRow = (i) =>
    setAddRows((prev) =>
      prev.length > 1 ? prev.filter((_, idx) => idx !== i) : prev,
    );
  const appendAddRow = () => setAddRows((prev) => prev.concat([emptyAddRow]));
  const readyRows = addRows.filter((r) => r.custKey && r.grp && r.ps);
  const openAdd = (custKey = '') => {
    setAddRows([{ ...emptyAddRow, custKey }]);
    setAddOpen(true);
  };
  const closeAdd = () => {
    setAddOpen(false);
    setAddRows([emptyAddRow]);
  };
  const saveBatch = async () => {
    if (!readyRows.length) return;
    // Không gửi tuThang: server lấy tháng đầu của năm đang xem.
    const payload = readyRows.map((r) => {
      const c = custById.get(r.custKey);
      return {
        custId: (c && c.custId) || '',
        cust: (c && c.cust) || r.custKey,
        grp: r.grp,
        ps: r.ps,
      };
    });
    const ok = await onSave(payload);
    if (ok) closeAdd();
  };

  const declareMissing = async () => {
    // Khai báo đúng những gì kế hoạch đang có → không sinh thay đổi nào cho
    // sale_target (backend tự apply nhưng nội dung y hệt).
    const batch = missingRows.slice(0, MAX_KHAI_BAO).map((m) => ({
      custId: m.custId,
      cust: m.cust,
      grp: m.grp,
      ps: m.ps,
    }));
    if (!batch.length) return;
    if (
      !confirm(
        `Khai báo ${batch.length} địa bàn theo đúng PS đang có trong kế hoạch?`,
      )
    )
      return;
    await onSave(batch);
  };

  const applyDiffToPlan = async () => {
    if (!diffRows.length) return;
    const batch = diffRows.map((d) => ({
      id: d.id,
      custId: d.custId,
      cust: d.cust,
      grp: d.grp,
      ps: d.ps,
    }));
    if (
      !confirm(
        `Áp dụng PS từ ${batch.length} địa bàn lệch vào kế hoạch?\n\n` +
          `Dòng kế hoạch sẽ đổi PS theo đúng địa bàn đã khai báo, chỉ các tháng trong khoảng hiệu lực. ` +
          `Tổ hợp có nhiều PS chồng lấn sẽ được bỏ qua — cần dọn chồng lấn trước.`,
      )
    )
      return;
    await onSave(batch);
  };

  const doDelete = (d) => {
    if (
      confirm(
        `Xóa khai báo địa bàn "${d.grp}" của ${custLabel(d.custId, d.cust)} — PS ${d.ps}?\n\n` +
          `Các dòng kế hoạch đã có KHÔNG bị xóa; PS trên dòng kế hoạch giữ nguyên đến khi bạn khai báo bản mới hoặc sửa tay.`,
      )
    )
      onDelete([d.id]);
  };

  const lbl =
    'block text-[10.5px] uppercase tracking-wide text-slate-500 font-medium mb-1';
  const sel =
    'w-full px-2.5 py-2 text-[13px] border border-slate-200 rounded-md bg-white outline-none focus:border-emerald-500 focus:ring-2 focus:ring-emerald-100 disabled:bg-slate-50';

  // Đăng ký toolbar buttons lên thanh lọc chung của App.
  useEffect(() => {
    if (!onToolbar) return;
    onToolbar(() => (
      <React.Fragment>
        {canEdit && overlapCount > 0 && (
          <button
            onClick={onDopChongLan}
            disabled={busy}
            title={
              'Dọn tổ hợp chồng lấn theo bản hiệu lực tại tháng ' +
              CURRENT_MONTH
            }
            className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-semibold bg-amber-500 hover:bg-amber-600 text-white rounded-md disabled:opacity-50"
          >
            <RefreshCw size={14} />
            Dọn {overlapCount} chồng lấn
          </button>
        )}
        {canEdit && diffRows.length > 0 && (
          <button
            onClick={applyDiffToPlan}
            disabled={busy}
            title="Áp dụng PS từ địa bàn vào các dòng kế hoạch đang lệch"
            className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-semibold bg-blue-600 hover:bg-blue-700 text-white rounded-md disabled:opacity-50"
          >
            <RefreshCw size={14} />
            Áp {diffRows.length} lệch vào KH
          </button>
        )}
        {canEdit && sapHet.length > 0 && (
          <button
            onClick={() => setGiaHanOpen(true)}
            disabled={busy}
            title={`Các khai báo đang hiện, hết hạn trong ${FY_LABEL}`}
            className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-semibold border border-emerald-600 text-emerald-700 hover:bg-emerald-50 rounded-md disabled:opacity-50"
          >
            <RefreshCw size={14} />
            Gia hạn {sapHet.length} địa bàn
          </button>
        )}
        {canAdd && (
          <button
            onClick={() => openAdd()}
            disabled={busy}
            title="Mở popup Thêm địa bàn"
            className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-semibold bg-emerald-600 hover:bg-emerald-700 text-white rounded-md disabled:opacity-50"
          >
            <Plus size={14} />
            Thêm địa bàn
          </button>
        )}
        <div className="relative">
          <Search
            size={14}
            className="absolute left-2.5 top-1/2 -translate-y-1/2 text-slate-400"
          />
          <input
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Tìm bệnh viện, mã, PS, nhóm SP…"
            className="pl-8 pr-3 py-1.5 text-[13px] border border-slate-200 rounded-md w-64 outline-none focus:border-emerald-500 focus:ring-2 focus:ring-emerald-100"
          />
        </div>
        {canEdit && editCount > 0 && (
          <React.Fragment>
            <label className="flex items-center gap-1.5 text-[12.5px] text-slate-600">
              Đổi PS
              <select
                value={doiTu}
                onChange={(e) => setDoiTu(e.target.value)}
                disabled={busy}
                className="px-2 py-1.5 text-[13px] border border-amber-400 rounded-md bg-white outline-none focus:ring-2 focus:ring-amber-100"
              >
                <option value="">cho cả khoảng hiệu lực</option>
                {mocDoi.map((mo) => (
                  <option key={mo} value={mo}>
                    {`từ ${fmtThang(mo)}${mo === dauNamSau ? ` (${namSau(FY_LABEL)})` : ''}`}
                  </option>
                ))}
              </select>
            </label>
            <button
              onClick={() => {
                setEdits({});
                setDoiTu('');
              }}
              disabled={busy}
              className="px-3 py-1.5 text-[13px] text-slate-500 hover:text-red-600 hover:bg-red-50 rounded-md disabled:opacity-50"
            >
              Hủy
            </button>
            <button
              onClick={saveEdits}
              disabled={busy}
              className="flex items-center gap-1.5 px-4 py-1.5 text-[13px] font-semibold bg-emerald-600 hover:bg-emerald-700 text-white rounded-md disabled:opacity-50"
            >
              {busy ? (
                <Loader2 size={14} className="animate-spin" />
              ) : (
                <Check size={14} />
              )}
              Lưu & áp dụng ({editCount})
            </button>
          </React.Fragment>
        )}
      </React.Fragment>
    ));
    return () => {
      if (onToolbar) onToolbar(null);
    };
  }, [
    canEdit,
    canAdd,
    overlapCount,
    diffRows,
    busy,
    search,
    // Cả edits chứ không chỉ số lượng: đổi PS lần 2 trên cùng dòng giữ nguyên số
    // lượng, nút Lưu sẽ gửi PS cũ.
    edits,
    doiTu,
    sapHet,
    byId,
    onSave,
    onChuyen,
    onDopChongLan,
    psMacDinh,
  ]);

  const [savingMonth, setSavingMonth] = useState(false);
  const handleMonthChange = async (mo) => {
    if (!onMonthChange || mo === curMonth) return;
    setSavingMonth(true);
    try {
      await onMonthChange(mo);
    } finally {
      setSavingMonth(false);
    }
  };
  const [syncing, setSyncing] = useState(false);
  const [syncResult, setSyncResult] = useState(null);
  // Đổi cấu hình loại trừ hóa đơn mà chưa đồng bộ xong -> nhắc. Đóng popup loại trừ
  // có thay đổi sẽ tự chạy runSync.
  const [loaiTruDirty, setLoaiTruDirty] = useState(false);
  const runSync = async () => {
    setSyncing(true);
    setSyncResult(null);
    try {
      const r = await api('syncThucHien');
      const jobId = r.jobId;
      if (!jobId) {
        setSyncResult({ ok: false, msg: 'Không nhận được jobId' });
        setSyncing(false);
        return;
      }
      if (r.running) {
        setSyncResult({ ok: false, msg: 'Đang chạy job #' + jobId });
      }
      const poll = async () => {
        for (let i = 0; i < 100; i++) {
          await new Promise((r) => setTimeout(r, 3000));
          try {
            const s = await api('syncJobStatus', { jobId });
            const job = s.job;
            if (!job) continue;
            if (job.status === 'done') {
              const d = job.result || {};
              setSyncResult({
                ok: true,
                matched: d.matched_keys || 0,
                unmatched: d.unmatched_keys || 0,
                set: d.set_rows || 0,
              });
              // job đang chạy sẵn có thể bắt đầu TRƯỚC khi đổi cấu hình -> vẫn nhắc
              if (!r.running) setLoaiTruDirty(false);
              setSyncing(false);
              return;
            }
            if (job.status === 'error') {
              setSyncResult({ ok: false, msg: job.error || 'Lỗi không xác định' });
              setSyncing(false);
              return;
            }
          } catch {
            // keep polling
          }
        }
        setSyncResult({ ok: false, msg: 'Timeout — job vẫn chạy ở server' });
        setSyncing(false);
      };
      poll();
    } catch (e) {
      setSyncResult({ ok: false, msg: e.message });
      setSyncing(false);
    }
  };

  return (
    <div className="px-6 pb-8">
      {
        // ---- Cấu hình hệ thống (admin only) ----
        isAdmin && (
          <div className="bg-white rounded-lg border border-slate-200 mb-3 px-4 py-3">
            <div className="flex items-center gap-3 flex-wrap">
              <Settings size={15} className="text-slate-400" />
              <span className="text-[13px] font-semibold text-slate-700">
                Cấu hình hệ thống
              </span>
              <div className="flex items-center gap-2 ml-4">
                <span className="text-[12px] text-slate-500">
                  Tháng hiện tại:
                </span>
                <select
                  value={curMonth || ''}
                  onChange={(e) => handleMonthChange(e.target.value)}
                  disabled={savingMonth || NAM_DANG_LAP}
                  title={NAM_DANG_LAP ? 'Chuyển về năm đang chạy để đổi tháng hiện tại' : undefined}
                  className="px-2 py-1 text-[13px] font-medium border border-slate-200 rounded-md outline-none focus:border-emerald-400 focus:ring-2 focus:ring-emerald-100 disabled:opacity-50"
                >
                  {curMonth && !MONTHS.includes(curMonth) && (
                    <option value={curMonth}>{`Ngoài ${FY_LABEL} (${curMonth})`}</option>
                  )}
                  {MONTHS.map((mo, i) => (
                    <option key={mo} value={mo}>
                      {MONTH_LABELS[i] + ' (' + mo + ')'}
                    </option>
                  ))}
                </select>
                {savingMonth && (
                  <span className="text-[11px] text-slate-400 animate-pulse">
                    Đang lưu...
                  </span>
                )}
              </div>
              <div className="flex items-center gap-2 ml-6 border-l border-slate-200 pl-6">
                <button
                  disabled={syncing}
                  onClick={runSync}
                  className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-medium border border-blue-200 bg-blue-50 text-blue-700 hover:bg-blue-100 rounded-md disabled:opacity-50"
                >
                  {syncing ? (
                    <Loader2 size={14} className="animate-spin" />
                  ) : (
                    <RefreshCw size={14} />
                  )}
                  {syncing ? ' Đang đồng bộ...' : ' Đồng bộ thực hiện'}
                </button>
                {syncResult &&
                  (syncResult.ok ? (
                    <span className="text-[11px] text-emerald-600">
                      Khớp: {syncResult.matched}/ Lệch: {syncResult.unmatched}/
                      Cập nhật: {syncResult.set}
                    </span>
                  ) : (
                    <span className="text-[11px] text-red-600">
                      {syncResult.msg}
                    </span>
                  ))}
                {loaiTruDirty && !syncing && (
                  <span className="text-[11px] text-amber-700">
                    Cấu hình loại trừ HĐ / gộp chi nhánh đã đổi — cần đồng bộ
                  </span>
                )}
              </div>
              <div className="flex items-center gap-2 border-l border-slate-200 pl-6">
                <HoaDonLoaiTruButton
                  onChanged={() => setLoaiTruDirty(true)}
                  onDone={() => {
                    if (!syncing) runSync();
                  }}
                />
                <KhTruSoButton
                  customers={customers}
                  onChanged={() => setLoaiTruDirty(true)}
                  onDone={() => {
                    if (!syncing) runSync();
                  }}
                />
              </div>
              <div className="flex items-center gap-2 border-l border-slate-200 pl-6">
                {chonXem}
                <button
                  type="button"
                  onClick={() => setLapNamOpen(true)}
                  className="px-3 py-1.5 text-[13px] font-medium border border-slate-200 bg-white text-slate-700 hover:bg-slate-50 rounded-md"
                >
                  Kế hoạch năm sau
                </button>
                <LapKeHoachNam
                  open={lapNamOpen}
                  onClose={() => setLapNamOpen(false)}
                  nams={nams}
                  laTest={viewBu === 'test'}
                  onXong={onLapNam}
                  onChuyen={onChuyenNam}
                />
              </div>
              {oopAction && <div className="ml-auto">{oopAction}</div>}
            </div>
          </div>
        )
      }
      {/* ---- Stat cards ---- */}
      <div className="grid grid-cols-2 md:grid-cols-5 gap-2 mb-3">
        {[
          { key: '', label: 'Tổng', count: list.length,
            active: 'border-slate-400 bg-slate-50 ring-2 ring-slate-200',
            num: 'text-slate-600' },
          { key: 'ok', label: 'Khớp KH', count: dem.ok,
            active: 'border-emerald-400 bg-emerald-50 ring-2 ring-emerald-200',
            num: 'text-emerald-600' },
          { key: 'diff', label: 'Lệch KH', count: dem.diff,
            active: 'border-amber-400 bg-amber-50 ring-2 ring-amber-200',
            num: 'text-amber-600' },
          { key: 'noplan', label: 'Chưa có KH', count: dem.noplan,
            active: 'border-slate-400 bg-slate-50 ring-2 ring-slate-200',
            num: 'text-slate-500' },
          { key: 'missing', label: 'Thiếu khai báo', count: dem.missing,
            active: 'border-red-400 bg-red-50 ring-2 ring-red-200',
            num: 'text-red-600' },
        ].map((s) => (
          <button
            key={s.key || '_all'}
            onClick={() => setStatusFilter(statusFilter === s.key ? '' : s.key)}
            className={`rounded-lg border px-3 py-2.5 text-left transition-all ${
              statusFilter === s.key
                ? s.active
                : 'border-slate-200 bg-white hover:border-slate-300'
            }`}
          >
            <div className={'text-[20px] font-bold ' + s.num}>
              {fmtInt(s.count)}
            </div>
            <div className="text-[11px] text-slate-500 mt-0.5">{s.label}</div>
          </button>
        ))}
      </div>
      {canEdit && dem.missing > 0 && statusFilter === 'missing' && (
        <div className="mb-3 flex items-center gap-2 px-1">
          <button
            onClick={declareMissing}
            disabled={busy}
            className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-medium border border-emerald-200 bg-emerald-50 text-emerald-700 hover:bg-emerald-100 rounded-md disabled:opacity-50"
          >
            <Plus size={14} />
            Khai báo {Math.min(dem.missing, MAX_KHAI_BAO)} địa bàn theo kế hoạch
          </button>
        </div>
      )}
      {
        // ---- Modal Thêm địa bàn (nhiều dòng) — mở qua nút "+ Thêm địa bàn" ở toolbar
        canAdd && addOpen && (
          <div
            className="fixed inset-0 bg-slate-900/40 z-50 flex items-center justify-center p-4"
            onClick={closeAdd}
          >
            <div
              onClick={(e) => e.stopPropagation()}
              className="bg-white rounded-xl border border-slate-200 shadow-xl w-full max-w-4xl max-h-[85vh] flex flex-col"
            >
              <div className="px-4 py-3 border-b border-slate-100 flex items-center gap-3">
                <Plus size={16} className="text-emerald-600" />
                <div className="text-[14px] font-semibold text-slate-800">
                  Thêm địa bàn
                </div>
                <span className="text-[11.5px] text-slate-500">
                  {addRows.length} dòng · áp vào kế hoạch từ đầu {FY_LABEL} sau khi lưu
                </span>
                <div className="flex-1" />
                <button
                  onClick={closeAdd}
                  className="p-1 text-slate-400 hover:text-slate-700 hover:bg-slate-100 rounded"
                >
                  <XIcon size={16} />
                </button>
              </div>
              <div className="px-4 py-3 space-y-2 overflow-auto flex-1">
                {addRows.map((r, i) => {
                  const cust = custById.get(r.custKey);
                  const mien = (r.ps && mienByPs.get(r.ps)) || '';
                  return (
                    <div
                      key={i}
                      className="grid grid-cols-12 gap-2 items-end p-2 rounded-md border border-slate-100 bg-slate-50/40"
                    >
                      <div className="col-span-12 md:col-span-4">
                        <label className={lbl}>Khách hàng</label>
                        <CustomerPicker
                          customers={customers}
                          value={r.custKey}
                          onChange={(v) => setAddRowAt(i, { custKey: v })}
                          className={sel}
                        />
                      </div>
                      <div className="col-span-6 md:col-span-3">
                        <label className={lbl}>Ngành hàng</label>
                        <select
                          value={r.grp}
                          onChange={(e) =>
                            setAddRowAt(i, { grp: e.target.value })
                          }
                          disabled={!cust}
                          className={sel}
                        >
                          <option value="">— Chọn —</option>
                          {groupOptions.map((g) => (
                            <option key={g} value={g}>
                              {g}
                            </option>
                          ))}
                        </select>
                      </div>
                      <div className="col-span-6 md:col-span-4">
                        <label className={lbl}>
                          PS phụ trách
                          {mien && (
                            <span className="text-slate-400 normal-case tracking-normal">
                              · miền {mien}
                            </span>
                          )}
                        </label>
                        <select
                          value={r.ps}
                          onChange={(e) =>
                            setAddRowAt(i, { ps: e.target.value })
                          }
                          disabled={!cust}
                          className={sel}
                        >
                          <option value="">— Chọn —</option>
                          {psOptions.map((p) => (
                            <option key={p} value={p}>
                              {p}
                            </option>
                          ))}
                        </select>
                      </div>
                      <div className="col-span-12 md:col-span-1 flex justify-end">
                        {addRows.length > 1 && (
                          <button
                            onClick={() => removeAddRow(i)}
                            title="Bỏ dòng này"
                            className="p-1.5 text-slate-400 hover:text-red-600 hover:bg-red-50 rounded"
                          >
                            <Trash2 size={14} />
                          </button>
                        )}
                      </div>
                    </div>
                  );
                })}
                <button
                  onClick={appendAddRow}
                  className="w-full py-2 text-[12.5px] font-medium text-emerald-700 border-2 border-dashed border-emerald-200 hover:bg-emerald-50 rounded-md"
                >
                  + Thêm dòng nữa
                </button>
              </div>
              <div className="px-4 py-3 border-t border-slate-100 flex items-center gap-3">
                <span className="text-[11.5px] text-slate-500">
                  {readyRows.length}/{addRows.length} dòng đầy đủ (KH · Ngành
                  hàng · PS)
                  {!canEdit &&
                    ' · chỉ thêm được KH × ngành hàng chưa có PS khác phụ trách'}
                </span>
                <div className="flex-1" />
                <button
                  onClick={closeAdd}
                  className="px-3 py-1.5 text-[13px] text-slate-600 hover:bg-slate-100 rounded-md"
                >
                  Huỷ
                </button>
                <button
                  onClick={saveBatch}
                  disabled={busy || !readyRows.length}
                  className="flex items-center gap-1.5 px-4 py-1.5 text-[13px] font-semibold bg-emerald-600 hover:bg-emerald-700 text-white rounded-md disabled:opacity-50"
                >
                  {busy ? (
                    <Loader2 size={14} className="animate-spin" />
                  ) : (
                    <Check size={14} />
                  )}
                  Lưu {readyRows.length} địa bàn & áp dụng
                </button>
              </div>
            </div>
          </div>
        )
      }
      {canEdit && giaHanOpen && (
        <GiaHanDiaBan
          open
          onClose={() => setGiaHanOpen(false)}
          ids={sapHet.map((d) => d.id)}
          busy={busy}
          onGiaHan={onGiaHan}
        />
      )}
      {/* ---- Cây địa bàn (trái) + thẻ chi tiết bệnh viện (phải) ---- */}
      <div
        className="grid gap-3 items-start lg:grid-cols-[minmax(0,1fr)_minmax(340px,32%)]"
        style={{ '--db-h': caoKhung + 'px' }}
      >
        <div className="flex flex-col lg:h-[var(--db-h)] min-w-0">
          <div className="flex items-center gap-3 pb-2 text-[12px] text-slate-600">
            <span>
              {fmtInt(soKh)} bệnh viện · số tiền là thực hiện YTD {FY_LABEL}
            </span>
            <span className="flex-1" />
            <label className="flex items-center gap-1.5">
              Sắp xếp
              <select
                value={sapXep}
                onChange={(e) => setSapXep(e.target.value)}
                className="px-1.5 py-1 text-[12px] border border-slate-200 rounded-md bg-white outline-none focus:border-emerald-500"
              >
                <option value="ten">Tên</option>
                <option value="dt">Doanh thu</option>
              </select>
            </label>
            <button
              type="button"
              onClick={() => {
                setMoTatCa(!tuMo);
                setMoKh(new Map());
                if (!tuMo) setMienDong(new Set());
              }}
              className="px-2 py-1 text-[12px] text-slate-700 border border-slate-200 bg-white rounded-md hover:bg-slate-50"
            >
              {tuMo ? 'Thu gọn nhóm SP' : 'Mở hết nhóm SP'}
            </button>
          </div>
          <div ref={cayRef} className="flex-1 min-h-0 lg:overflow-y-auto">
            {cay.length === 0 ? (
              <div className="bg-white rounded-lg border border-slate-200 px-4 py-12 text-center text-slate-500 text-[13px]">
                {tatCa.length === 0
                  ? 'Chưa có địa bàn nào được khai báo'
                  : 'Không có địa bàn nào khớp bộ lọc'}
              </div>
            ) : (
              <DiaBanCay
                cay={cay}
                mienDong={mienDong}
                onMoMien={(m) =>
                  setMienDong((prev) => {
                    const o = new Set(prev);
                    if (!o.delete(m)) o.add(m);
                    return o;
                  })
                }
                ctx={{
                  edits,
                  canEdit,
                  busy,
                  psOptions,
                  psLa,
                  chongLan: (d) => !d.virtual && chongLan.has(khoaTo(d)),
                  chon,
                  dangMo,
                  loaiBvCua: (id) => custById.get(id)?.loaiBv,
                  onChon: xemBenhVien,
                  onMoKh: (key, mo) => setMoKh((prev) => new Map(prev).set(key, mo)),
                  onEdit: setEdit,
                  onApDung: (d) =>
                    onSave([{ id: d.id, custId: d.custId, cust: d.cust, grp: d.grp, ps: d.ps }]),
                  onKhaiBao: (d) =>
                    onSave([{ custId: d.custId, cust: d.cust, grp: d.grp, ps: d.ps }]),
                  onXoa: doDelete,
                }}
              />
            )}
          </div>
        </div>
        <aside
          aria-label="Thông tin bệnh viện"
          className={
            'bg-white rounded-lg border border-slate-200 lg:max-h-[var(--db-h)] overflow-y-auto min-w-0 ' +
            // Màn hẹp không đủ chỗ cho 2 cột: thẻ chi tiết thành tấm trượt ở đáy màn hình.
            'max-lg:fixed max-lg:inset-x-0 max-lg:bottom-0 max-lg:z-40 max-lg:max-h-[70vh] max-lg:shadow-2xl' +
            (khChon ? '' : ' max-lg:hidden')
          }
        >
          <DiaBanChiTiet
            kh={khChon}
            loaiBv={khChon && custById.get(khChon.custId)?.loaiBv}
            dong={dongChon}
            dt={dtTheoKh.get(chon)}
            chiNhanh={chiNhanhChon}
            onDong={() => setChon('')}
            onThem={canAdd ? () => openAdd(chon) : null}
          />
        </aside>
      </div>
    </div>
  );
}
