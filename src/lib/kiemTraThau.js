// Logic tab "Kiểm tra thông tin thầu": 3 bước, mỗi bước ra danh sách việc cùng một dạng
//   { key, buoc, ps, custId, tenKh, grp, bu, giaTri, nn, moTa, ... }
// để bộ lọc, gom nhóm, trạng thái xử lý (app_sale.kiem_tra_thau_xu_ly) và ảnh chụp số liệu
// (app_sale.kiem_tra_thau_snapshot) dùng chung.

export const BUOC = [
  { id: 'dot', label: 'Đợt thiếu tháng / hiệu lực', ngan: 'Đợt thầu' },
  { id: 'am', label: 'SP quota khả dụng âm', ngan: 'Quota âm' },
  { id: 'hd', label: 'Quota ↔ hợp đồng', ngan: 'Hợp đồng' },
];

export const TRANG_THAI = {
  chua: { label: 'Chưa xử lý', cls: 'bg-slate-100 text-slate-600' },
  dang_xu_ly: { label: 'Đang xử lý', cls: 'bg-amber-50 text-amber-800 border border-amber-200' },
  bo_qua: { label: 'Bỏ qua', cls: 'bg-slate-50 text-slate-500 border border-slate-200' },
  xong: { label: 'Đã xong', cls: 'bg-emerald-50 text-emerald-700 border border-emerald-200' },
};

export const LOAI_DOT = { cu: 'Thầu cũ', chinh: 'Thầu chính', bo_sung: 'Thầu bổ sung' };
export const khoaDot = (x) => [x.fy, x.ps, x.custId, x.grp, x.loai, x.dot].join('|');
// Nhãn đợt: thầu cũ đợt 1 không đánh số (thường chỉ 1 đợt); đợt 2+ ghi rõ số đợt.
export const tenDot = (d, sep = ' ') =>
  d.loai === 'cu' && !(Number(d.dot) > 1) ? LOAI_DOT.cu : `${LOAI_DOT[d.loai] || d.loai}${sep}đợt ${d.dot}`;
export const khoaXuLy = (buoc, khoa) => buoc + '|' + khoa;

// Trạng thái hiển thị: bản ghi 'xong' mà việc vẫn còn trong danh sách = tái phát → chưa xử lý.
export const trangThaiCua = (rec) => (!rec || rec.trang_thai === 'xong' ? 'chua' : rec.trang_thai);
export const laViecMo = (rec) => trangThaiCua(rec) !== 'bo_qua';

// ---------- bước 2: nhóm lý do của SP quota âm (lib/quota.js sanPhamAmQuota.lyDo) ----------
export function nhomLyDoAm(lyDo) {
  const s = lyDo || '';
  if (s.startsWith('Quota đang nhập ở giá khác')) return 'Quota nhập ở mức giá khác';
  if (s.startsWith('Còn ')) return 'Đợt chưa tới tháng thầu / thiếu thông tin';
  if (s === 'Chưa nhập quota') return 'Chưa nhập quota';
  if (s.startsWith('Hết hạn chưa bán')) return 'Quota hết hạn chưa bán';
  return 'Quota nhỏ hơn thực hiện';
}

// ---------- bước 3: đối chiếu quota ↔ hợp đồng ----------
// Nhóm nguyên nhân (gộp các mã A1..F3 của phân rã 18/11 thành việc cần làm).
export const NN_HD = {
  lech_ma: 'Nghi lệch mã SP (ghép mã)',
  nham_loai: 'Nhầm loại 1.4 ↔ chính',
  up_da_ky: 'Upcoming đã ký HĐ',
  hd_thieu_quota: 'Có HĐ, thiếu quota',
  quota_chua_hd: 'Quota chưa có HĐ',
  thieu_du_lieu_hd: 'Dữ liệu HĐ thiếu / cũ',
  lech_sl: 'Lệch số lượng',
};
const n = (x) => Number(x) || 0;
const nhom1 = (r) => String(r.nhom || '').split(',')[0].trim();
const cuaSoLabel = { fy: 'Trong năm', 14: 'Quota 1.4' };

// rows: kết quả app_sale.kiem_tra_doi_chieu_hop_dong(). Một khoá KH × SP ra tối đa 2 việc
// (cửa sổ quota 1.4 và cửa sổ trong năm), chỉ lấy kết quả khác 'Khớp'.
export function viecHopDong(rows) {
  const khHdFy = new Set();
  const khHdCu = new Set();
  const khQuota = new Set();
  const tap = { cqFy: new Set(), chFy: new Set(), cq14: new Set(), ch14: new Set() };
  for (const r of rows) {
    if (n(r.hFy) > 0) khHdFy.add(r.kh);
    if (n(r.hTruoc) > 0) khHdCu.add(r.kh);
    if (n(r.q14) + n(r.qChinh) + n(r.qBs) + n(r.qUp) > 0) khQuota.add(r.kh);
    const kn = r.kh + '|' + nhom1(r);
    if (r.kqFy === 'Chỉ có quota') tap.cqFy.add(kn);
    if (r.kqFy === 'Chỉ có HĐ') tap.chFy.add(kn);
    if (r.kq14 === 'Chỉ có quota') tap.cq14.add(kn);
    if (r.kq14 === 'Chỉ có HĐ') tap.ch14.add(kn);
  }
  const nnFy = (r) => {
    const q14 = n(r.q14), qon = n(r.qChinh) + n(r.qBs), qup = n(r.qUp);
    const h14 = n(r.h14), hcu = n(r.hTruoc), hfy = n(r.hFy);
    const kn = r.kh + '|' + nhom1(r);
    if (r.kqFy === 'Chỉ có quota') {
      if (hcu > 0 && q14 < h14) return ['nham_loai', 'HĐ ký trước năm TC → có thể là quota 1.4 ghi nhầm chính / BS'];
      if (!khHdFy.has(r.kh)) return ['thieu_du_lieu_hd', 'KH chưa có HĐ nào ký trong năm (HĐ chưa nạp hoặc chưa ký)'];
      if (tap.chFy.has(kn)) return ['lech_ma', 'Cùng KH × nhóm có SP "chỉ có HĐ" → nghi lệch mã'];
      return ['quota_chua_hd', 'KH có HĐ năm nay nhưng không có SP này'];
    }
    if (r.kqFy === 'Chỉ có HĐ') {
      if (qup > 0) return ['up_da_ky', 'Đã ký HĐ nhưng quota còn ở upcoming → chuyển on hand'];
      if (q14 > 0) return ['nham_loai', 'Có quota 1.4, HĐ ký trong năm → nghi HĐ gia hạn / ghi nhầm 1.4'];
      if (tap.cqFy.has(kn)) return ['lech_ma', 'Cùng KH × nhóm có SP "chỉ có quota" → nghi lệch mã'];
      if (khQuota.has(r.kh)) return ['hd_thieu_quota', 'KH có quota nhưng thiếu quota SP này'];
      return ['hd_thieu_quota', 'KH không có quota nào'];
    }
    if (q14 + qon === h14 + hfy) return ['nham_loai', 'Tổng 1.4 + on hand khớp tổng HĐ → chỉ lệch phân loại 1.4 ↔ chính'];
    if (qon + qup === hfy) return ['up_da_ky', 'Phần upcoming đã ký HĐ → chuyển on hand'];
    return ['lech_sl', 'Lệch SL thật (HĐ khung / phân bổ / nhập sai)'];
  };
  const nn14 = (r) => {
    const q14 = n(r.q14), qon = n(r.qChinh) + n(r.qBs);
    const h14 = n(r.h14), hfy = n(r.hFy);
    const kn = r.kh + '|' + nhom1(r);
    if (r.kq14 === 'HĐ đã bán hết trước 1/4') return ['quota_chua_hd', 'HĐ đã bán hết trước 1/4 → quota 1.4 thừa hoặc thuộc HĐ khác'];
    if (r.kq14 === 'Chỉ có quota') {
      if (hfy > 0 && qon < hfy) return ['nham_loai', 'HĐ ký trong năm, quota lại ghi 1.4 → nghi phân loại nhầm'];
      if (!khHdCu.has(r.kh)) return ['thieu_du_lieu_hd', 'KH không có HĐ cũ trong bảng HĐ (HĐ trước 04/2024 / chưa nạp)'];
      if (tap.ch14.has(kn)) return ['lech_ma', 'Cùng KH × nhóm có SP "chỉ có HĐ" → nghi lệch mã'];
      return ['quota_chua_hd', 'KH có HĐ cũ nhưng không có SP này'];
    }
    if (r.kq14 === 'Chỉ có HĐ') {
      if (qon > 0) return ['nham_loai', 'HĐ cũ còn SL nhưng quota ghi ở chính / BS → nghi phân loại nhầm'];
      if (tap.cq14.has(kn)) return ['lech_ma', 'Cùng KH × nhóm có SP "chỉ có quota" → nghi lệch mã'];
      if (khQuota.has(r.kh)) return ['hd_thieu_quota', 'HĐ cũ còn SL, chưa nhập quota 1.4'];
      return ['hd_thieu_quota', 'KH không có quota nào'];
    }
    if ((r.canhBao || '').includes('thiếu hóa đơn cũ'))
      return ['thieu_du_lieu_hd', 'HĐ ký trước 04/2025, thiếu hóa đơn cũ → SL còn lại chưa chuẩn'];
    if (q14 + qon === h14 + hfy) return ['nham_loai', 'Tổng khớp, chỉ lệch phân loại 1.4 ↔ chính'];
    return ['lech_sl', 'Lệch SL thật'];
  };
  const out = [];
  for (const r of rows) {
    for (const cs of ['14', 'fy']) {
      const kq = cs === 'fy' ? r.kqFy : r.kq14;
      if (!kq || kq === 'Khớp') continue;
      const [nnMa, nnChiTiet] = cs === 'fy' ? nnFy(r) : nn14(r);
      const slQ = cs === 'fy' ? n(r.qChinh) + n(r.qBs) : n(r.q14);
      const slH = cs === 'fy' ? n(r.hFy) : n(r.h14);
      const tienQ = cs === 'fy' ? n(r.tQOn) : n(r.tQ14);
      // Tiền HĐ còn lại đầu năm không có sẵn: SL còn lại × giá HĐ bình quân.
      const tienH = cs === 'fy' ? n(r.tHFy) : slH * n(r.giaH);
      const ps = r.psQ || r.psH || '';
      out.push({
        key: `${cs}|${r.kh}|${r.khoa}`,
        buoc: 'hd',
        cuaSo: cs,
        cuaSoLabel: cuaSoLabel[cs],
        ps,
        custId: r.kh || '',
        tenKh: r.tenKh || r.kh || '',
        grp: nhom1(r),
        bu: String(r.bu || '').split(',')[0].trim(),
        buList: String(r.bu || '').split(',').map((x) => x.trim()).filter(Boolean),
        kq,
        nnMa,
        nn: NN_HD[nnMa],
        nnChiTiet,
        slQ,
        slH,
        tienQ,
        tienH,
        giaTri: Math.abs(tienQ - tienH),
        soHd: cs === 'fy' ? r.soHdFy : r.soHdTruoc,
        moTa: `${cuaSoLabel[cs]} · ${r.tenKh || r.kh} · ${r.tenSp || r.khoa} · ${kq}`,
        row: r,
      });
    }
  }
  return out;
}

// Tỷ lệ tiền quota on hand (1.4 + chính / BS đang hiệu lực) thuộc khoá đã khớp HĐ.
export function tyLeKhopHopDong(rows, viewBu) {
  let tong = 0;
  let khop = 0;
  let nKhop = 0;
  for (const r of rows) {
    if (viewBu && !String(r.bu || '').split(',').map((x) => x.trim()).includes(viewBu)) continue;
    const t14 = n(r.tQ14);
    const tOn = n(r.tQOn);
    tong += t14 + tOn;
    if (r.kq14 === 'Khớp') {
      khop += t14;
      nKhop++;
    }
    if (r.kqFy === 'Khớp') {
      khop += tOn;
      nKhop++;
    }
  }
  return { tyLe: tong > 0 ? khop / tong : 0, nKhop, tong, khop };
}

// ---------- gom nhóm ----------
export const NHOM_THEO = [
  { id: 'nn', label: 'Nguyên nhân' },
  { id: 'ps', label: 'PS' },
  { id: 'kh', label: 'Khách hàng' },
  { id: 'grp', label: 'Nhóm SP' },
  { id: 'none', label: 'Không gom' },
];
const khoaNhom = { nn: (x) => x.nn || '—', ps: (x) => x.ps || '—', kh: (x) => x.tenKh || x.custId || '—', grp: (x) => x.grp || '—' };

export function gomNhom(items, theo) {
  if (theo === 'none' || !khoaNhom[theo]) return [{ key: '', label: '', items }];
  const m = new Map();
  for (const it of items) {
    const k = khoaNhom[theo](it);
    if (!m.has(k)) m.set(k, []);
    m.get(k).push(it);
  }
  return [...m]
    .map(([k, list]) => ({ key: k, label: k, items: list, giaTri: list.reduce((s, x) => s + (x.giaTri || 0), 0) }))
    .sort((a, b) => b.giaTri - a.giaTri || b.items.length - a.items.length || a.label.localeCompare(b.label, 'vi'));
}

// ---------- ảnh chụp số liệu ----------
// snapshot: các bản [{ngay, bu, buoc, so_viec, gia_tri}] mới → cũ. Lấy bản gần nhất TRƯỚC homNay.
export function banTruoc(snapshot, bu, buoc, homNay) {
  for (const s of snapshot || []) {
    if ((s.bu || '') === (bu || '') && s.buoc === buoc && s.ngay < homNay) return s;
  }
  return null;
}

// ---------- thao tác trên việc quota ↔ HĐ ----------
// SL HĐ chưa có quota của một cửa sổ ('truoc' = HĐ cũ ↔ quota 1.4, 'trong' = HĐ trong năm ↔ on hand).
export function slHdConThieu(cuaSo, quota, hopDong) {
  const hd = hopDong
    .filter((h) => h.cuaSo === cuaSo)
    .reduce((s, h) => s + n(cuaSo === 'truoc' ? h.conLai : h.soLuong), 0);
  const q = quota
    .filter((x) => (cuaSo === 'truoc' ? x.tt === 'cu' : x.tt === 'on'))
    .reduce((s, x) => s + n(x.sl), 0);
  return Math.max(0, hd - q);
}

// Dòng chọn sẵn khi mở việc: thiếu quota → dòng HĐ; nhầm loại → cặp quota + HĐ khác cửa sổ.
export function chonSanChoViec(viec, quota, hopDong) {
  const conSl = (h) => n(h.cuaSo === 'truoc' ? h.conLai : h.soLuong) > 0;
  const cs = viec.cuaSo === 'fy' ? 'trong' : 'truoc';
  if (viec.nnMa === 'hd_thieu_quota') {
    const h = hopDong.find((x) => x.cuaSo === cs && conSl(x));
    return { quotaId: null, itemId: h ? h.itemId : null };
  }
  if (viec.nnMa !== 'nham_loai') return { quotaId: null, itemId: null };
  const veCu = () => {
    const q = quota.find((x) => (x.loai === 'chinh' || x.loai === 'bo_sung') && !x.bung);
    const h = hopDong.find((x) => x.cuaSo === 'truoc' && conSl(x));
    return q && h && slHdConThieu('truoc', quota, hopDong) > 0 ? { quotaId: q.quotaId, itemId: h.itemId } : null;
  };
  const sangChinh = () => {
    const q = quota.find((x) => x.tt === 'cu' && !x.bung);
    const h = hopDong.find((x) => x.cuaSo === 'trong' && conSl(x));
    return q && h && slHdConThieu('trong', quota, hopDong) > 0 ? { quotaId: q.quotaId, itemId: h.itemId } : null;
  };
  return veCu() || sangChinh() || { quotaId: null, itemId: null };
}

// Sản phẩm ứng viên: có trong kế hoạch trước, PS trùng PS trên HĐ, rồi giá kế hoạch gần giá HĐ.
export function xepUngVien(rows, h) {
  const lech = (x) => (x.nguon === 'ke_hoach' ? Math.abs(n(x.don_gia) - n(h.donGia)) : 0);
  return [...rows].sort(
    (a, b) =>
      Number(b.nguon === 'ke_hoach') - Number(a.nguon === 'ke_hoach') ||
      Number(b.ps === h.ps) - Number(a.ps === h.ps) ||
      lech(a) - lech(b) ||
      String(a.ps).localeCompare(String(b.ps), 'vi'),
  );
}

const LOI_THAO_TAC = {
  hd_da_du_quota: 'HĐ đã đủ quota, có thể đã được ghi trước đó',
  khong_tim_thay_quota: 'Dòng quota không còn, tải lại đối chiếu.',
  quota_khong_phai_chinh_bo_sung: 'Dòng quota không còn là thầu chính / bổ sung, tải lại đối chiếu.',
  quota_khong_phai_1_4: 'Dòng quota không còn là thầu cũ, tải lại đối chiếu.',
  chi_admin_them_dot_cu: 'Nhóm đã có đợt thầu cũ, chỉ admin tạo thêm được đợt. Chọn đợt có sẵn hoặc nhờ admin.',
  sl_vuot_hop_dong: 'SL lớn hơn SL của dòng HĐ',
  sl_vuot_quota: 'SL lớn hơn quota đang có',
  dot_dich_chua_toi_thang_thau: 'Đợt đích chưa tới tháng thầu.',
  dot_dich_thieu_thang_hoac_hieu_luc: 'Đợt đích thiếu tháng thầu hoặc hiệu lực.',
  khong_tim_thay_dot_dich: 'Đợt đích không còn, tải lại rồi chọn lại.',
  thang_moi_chua_toi: 'Tháng thầu của đợt mới chưa tới',
  thang_khong_hop_le: 'Tháng thầu phải có dạng yyyy-mm.',
  hieu_luc_khong_hop_le: 'Hiệu lực phải từ 1 đến 120 tháng.',
  san_pham_khong_thuoc_khoa: 'Sản phẩm không ứng với mã HĐ này, tải lại rồi chọn lại.',
  quota_khong_khop_khoa: 'Mã SP trên kế hoạch không khớp mã HĐ nên chưa ghi. Kiểm tra mã SP hoặc cặp nối mã.',
  quota_chua_chinh_thuc: 'Đã có quota chờ duyệt cho sản phẩm này, xử lý phần chờ duyệt trước.',
  ngoai_pham_vi_nhom: 'Nhóm SP ngoài phạm vi của bạn.',
  bo_bung_linh_kien_lam_tay: 'Bộ được bung ra linh kiện, sửa trong bảng nhập quota.',
};
export function loiThaoTacHd(msg) {
  const [ma, ...ct] = String(msg || '').split(':');
  const s = LOI_THAO_TAC[ma.trim()];
  return s ? s + (ct.length ? ` (${ct.join(':').trim()})` : '') : msg;
}

// ---------- xử lý hàng loạt ----------
// Hiệu lực theo HĐ = số tháng tính cả tháng ký lẫn tháng hết hạn, để tháng hết hiệu lực
// (tháng thầu + HL − 1) trùng tháng hết hạn HĐ (migration 20261125110000).
export const soThang = (tu, den) => {
  if (!tu || !den) return null;
  const [y1, m1] = tu.split('-').map(Number);
  const [y2, m2] = den.split('-').map(Number);
  const t = y2 * 12 + m2 - (y1 * 12 + m1) + 1;
  return t >= 1 && t <= 120 ? t : null;
};
export const chiaLo = (ds, co) => {
  const out = [];
  for (let i = 0; i < ds.length; i += co) out.push(ds.slice(i, i + co));
  return out;
};
export const laViecHangLoat = (v) => v.buoc === 'hd' && (v.nnMa === 'hd_thieu_quota' || v.nnMa === 'nham_loai');

// Giá HĐ hay lệch giá quota đúng 5% VAT: lệch tới 6% coi là cùng giá.
const LECH_GIA = 0.06;
const slCua = (h) => n(h.cuaSo === 'truoc' ? h.conLai : h.soLuong);

// Lập đề xuất cho các việc đã chọn. duLieu: Map 'kh|khoa' → { quota, hopDong, ungVien }.
// dong: mỗi phần tử = 1 lần ghi (1 dòng HĐ × 1 sản phẩm / dòng quota); canXem rỗng = chọn sẵn.
// boQua: việc không lập được đề xuất, kèm lý do.
export function deXuatHangLoat(viecs, duLieu) {
  const dong = [];
  const boQua = [];
  const daXet = new Set();
  for (const v of viecs) {
    if (!laViecHangLoat(v)) continue;
    const r = v.row;
    const khoa = r.kh + '|' + r.khoa;
    // Nhầm loại xét cả 2 chiều trên cùng khoá; 2 việc (1.4 và trong năm) của khoá chỉ làm 1 lần.
    const cs = v.cuaSo === 'fy' ? 'trong' : 'truoc';
    const dau = khoa + '|' + (v.nnMa === 'nham_loai' ? 'chuyen' : 'them|' + cs);
    if (daXet.has(dau)) continue;
    daXet.add(dau);
    const bo = (lyDo) => boQua.push({ id: dau, kh: r.kh, tenKh: r.tenKh || r.kh, sp: r.tenSp || r.khoa, lyDo });
    const d = duLieu.get(khoa);
    if (!d) {
      bo('Không còn dữ liệu đối chiếu, tải lại');
      continue;
    }
    const ds = v.nnMa === 'nham_loai' ? dongDoiLoai(d) : dongThemQuota(d, cs);
    if (ds.lyDo) {
      bo(ds.lyDo);
      continue;
    }
    ds.forEach((x, i) =>
      dong.push({
        ...x,
        id: `${dau}|${i}`,
        kh: r.kh,
        tenKh: r.tenKh || r.kh,
        giaTri: x.sl * x.donGia,
        payload: { ...x.payload, viec: x.viec, kh: r.kh, khoa: r.khoa, loai: x.loai, sl: x.sl },
      }),
    );
  }
  return { dong, boQua };
}

const theoHdCua = (h) => {
  const thang = (h.ngayKy || '').slice(0, 7);
  return { itemId: h.itemId, thang, hieuLuc: soThang(thang, (h.thoiHan || '').slice(0, 7)) };
};
const hienHd = (h) => ({ soHd: h.soHd || h.maHd, ngayKy: h.ngayKy || '—', thoiHan: h.thoiHan || '—' });
const LY_DO_HAN = 'HĐ thiếu hoặc sai thời hạn, làm từng việc để tự nhập hiệu lực';

function dongThemQuota(d, cs) {
  if (slHdConThieu(cs, d.quota, d.hopDong) <= 0) return { lyDo: 'HĐ đã đủ quota, tải lại đối chiếu' };
  if (!d.ungVien.length)
    return { lyDo: 'PS chưa có kế hoạch nhóm SP này ở khách hàng, hoặc mã HĐ chưa nối mã SP' };
  let thieu = slHdConThieu(cs, d.quota, d.hopDong);
  const out = [];
  let loiHan = false;
  let loiGia = false;
  for (const h of d.hopDong) {
    if (h.cuaSo !== cs || !(slCua(h) > 0) || !(thieu > 0)) continue;
    const t = theoHdCua(h);
    if (!t.hieuLuc) {
      loiHan = true;
      continue;
    }
    const xep = xepUngVien(d.ungVien, h);
    const u = xep[0];
    const cung = xep.filter((x) => x.nguon === u.nguon);
    const giaHd = Math.round(n(h.donGia));
    const donGia = n(u.don_gia) || giaHd;
    if (!(donGia > 0)) {
      loiGia = true;
      continue;
    }
    const canXem = [];
    if (u.nguon !== 'ke_hoach') canXem.push('SP chưa có trong kế hoạch');
    else if (giaHd > 0 && Math.abs(donGia - giaHd) / giaHd > LECH_GIA) canXem.push('giá kế hoạch lệch giá HĐ');
    if (u.ps !== h.ps && new Set(cung.map((x) => x.ps)).size > 1) canXem.push('nhiều PS, chưa rõ PS nào');
    if (new Set(cung.filter((x) => x.ps === u.ps).map((x) => `${x.nhom}|${x.bo_vat_tu}|${x.san_pham}`)).size > 1)
      canXem.push('nhiều sản phẩm cùng mã HĐ');
    const sl = Math.min(slCua(h), thieu);
    thieu -= sl;
    out.push({
      viec: 'them', loai: cs === 'truoc' ? 'cu' : 'chinh', sl, donGia, canXem, ps: u.ps, nhom: u.nhom, sp: u.san_pham,
      ...hienHd(h),
      payload: { ...t, ps: u.ps, nhom: u.nhom, boVatTu: u.bo_vat_tu, sanPham: u.san_pham, donGia },
    });
  }
  if (!out.length)
    return { lyDo: loiGia ? 'HĐ và kế hoạch không có đơn giá, làm từng việc để tự nhập giá' : loiHan ? LY_DO_HAN : 'Không còn dòng HĐ phù hợp' };
  if (thieu > 0) out[0].canXem.push('chỉ bù được một phần (có HĐ sai thời hạn hoặc không có giá)');
  return out;
}

// Chỉ chuyển phần quota dư so với HĐ của cửa sổ đang ghi, và không quá phần HĐ còn thiếu của cửa sổ đích.
function dongDoiLoai(d) {
  if (d.quota.some((q) => q.bung)) return { lyDo: 'Bộ được bung ra linh kiện, sửa trong bảng nhập quota' };
  const out = [];
  let loiHan = false;
  const chieu = (nguon, csNguon, csDich, loai) => {
    const tongQ = nguon.reduce((s, q) => s + n(q.soLuong), 0);
    const tongH = d.hopDong.filter((h) => h.cuaSo === csNguon).reduce((s, h) => s + slCua(h), 0);
    let con = Math.min(Math.max(0, tongQ - tongH), slHdConThieu(csDich, d.quota, d.hopDong));
    const qs = nguon.map((q) => ({ q, con: n(q.soLuong) }));
    for (const h of d.hopDong) {
      if (h.cuaSo !== csDich) continue;
      let conH = slCua(h);
      const t = theoHdCua(h);
      if (conH > 0 && con > 0 && !t.hieuLuc) {
        loiHan = true;
        continue;
      }
      for (const x of qs) {
        const sl = Math.min(conH, con, x.con);
        if (!(sl > 0)) continue;
        conH -= sl;
        con -= sl;
        x.con -= sl;
        out.push({
          viec: 'chuyen', loai, sl, donGia: n(x.q.donGia), ps: x.q.ps, nhom: x.q.nhom, sp: x.q.sp,
          tu: `${LOAI_DOT[x.q.loai]} đợt ${x.q.dot}`,
          canXem: tongH > 0 ? ['chỉ chuyển phần dư, HĐ cửa sổ kia vẫn giữ quota'] : new Set(nguon.map((q) => q.ps)).size > 1 ? ['quota của nhiều PS'] : [],
          ...hienHd(h),
          payload: { ...t, quotaId: x.q.quotaId },
        });
      }
    }
  };
  chieu(d.quota.filter((q) => q.tt === 'on' && q.loai !== 'cu'), 'trong', 'truoc', 'cu');
  chieu(d.quota.filter((q) => q.tt === 'cu'), 'truoc', 'trong', 'chinh');
  if (!out.length)
    return { lyDo: loiHan ? LY_DO_HAN : 'Không có quota dư để đổi loại (quota upcoming, hoặc HĐ hai bên đã đủ)' };
  return out;
}
