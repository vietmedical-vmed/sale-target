import { MONTHS, HIEN_HET_HIEU_LUC, NO_MSET, OOP_CUST, isYtdMonth } from '../config/constants.js';
import { fmtInt } from './format.js';

const grpKey = (fy, ps, custId, grp) =>
  [fy || '', ps || '', custId || '', grp || ''].join('||');
const prodKey = (fy, ps, custId, grp, mset, prod) =>
  [fy || '', ps || '', custId || '', grp || '', mset || '', prod || ''].join('||');

// Hiệu lực thầu = số tháng (dot_thau.thoi_gian). Tháng cuối còn hiệu lực (hết hạn):
//   đợt CHƯA liên kết HĐ: tháng thầu + 3 tháng + hiệu lực − 1 (user chốt 16/10; vd 2026-03,
//     24 tháng → 2028-05) — 3 tháng chờ ký hợp đồng;
//   đợt ĐÃ liên kết HĐ (coHd, app_sale.v_dot_lien_ket_hop_dong): tháng thầu + hiệu lực − 1,
//     đúng hiệu lực theo hợp đồng (user chốt 23/11).
// Thầu cũ luôn không cộng 3 tháng, kể cả đợt chưa khớp HĐ (gọi với coHd = true).
export const THANG_CONG_THEM_HIEU_LUC = 3;
const congThem = (coHd) => (coHd ? 0 : THANG_CONG_THEM_HIEU_LUC);
export function hetHanDot(thang, hieuLuc, coHd = false) {
  const n = Number(hieuLuc);
  if (!/^\d{4}-\d{2}$/.test(thang || '') || !(n > 0)) return '';
  const [y, m] = thang.split('-').map(Number);
  const t = y * 12 + (m - 1) + congThem(coHd) + Math.trunc(n) - 1;
  return `${Math.floor(t / 12)}-${String((t % 12) + 1).padStart(2, '0')}`;
}

// Đợt có tháng thầu và tháng hết hạn trùng với một hợp đồng đã gắn (hds: { ngayKy, thoiHan }).
export function dotKhopHopDong(thang, hieuLuc, hds) {
  const het = hetHanDot(thang, hieuLuc, true);
  return !!het && (hds || []).some(
    (h) => String(h.ngayKy || '').slice(0, 7) === thang && String(h.thoiHan || '').slice(0, 7) === het,
  );
}

// Trạng thái quota của 1 đợt so với tháng hiện tại:
//   'up'  — chưa tới tháng thầu, hoặc đợt còn thiếu tháng / hiệu lực
//   'on'  — đang trong hiệu lực, HOẶC đã hết hạn nhưng trong năm tài chính đang xem
//   'het' — hết hiệu lực trước đầu năm tài chính (không tính on hand, không vào tổng)
// Đợt hết hạn giữa năm vẫn tính on hand và tổng: thực hiện YTD đã gồm phần bán theo
// đợt đó từ đầu năm, bỏ đợt ra thì tổng giảm và khả dụng (on hand − TH YTD) bị âm.
export function trangThaiDot(thang, hieuLuc, curMonth, fyStart = MONTHS[0], coHd = false) {
  const het = hetHanDot(thang, hieuLuc, coHd);
  if (!het || thang > curMonth) return 'up';
  return het < curMonth && het < fyStart ? 'het' : 'on';
}

const thangSo = (s) => {
  const [y, m] = s.split('-').map(Number);
  return y * 12 + (m - 1);
};

// Tỷ lệ quota của 1 đợt thầu chính / bổ sung dùng được trong năm tài chính đang xem
// = số tháng hiệu lực rơi vào năm tài chính / hiệu lực. Cửa sổ hiệu lực giống
// hetHanDot: [tháng thầu + 3, tháng thầu + 3 + hiệu lực − 1]; đợt đã liên kết HĐ (coHd) thì
// [tháng thầu, tháng thầu + hiệu lực − 1]. Đợt thiếu tháng / hiệu lực → 0.
// Vd 2026-09, 12 tháng → 2026-12..2027-11, trong FY26 có 4 tháng → 4/12 (đã liên kết: 7/12).
export function tyLeDinhMucDot(thang, hieuLuc, fyStart = MONTHS[0], fyEnd = MONTHS[MONTHS.length - 1], coHd = false) {
  const het = hetHanDot(thang, hieuLuc, coHd);
  if (!het) return 0;
  const hl = Math.trunc(Number(hieuLuc));
  const tu = Math.max(thangSo(thang) + congThem(coHd), thangSo(fyStart));
  const den = Math.min(thangSo(het), thangSo(fyEnd));
  return den < tu ? 0 : (den - tu + 1) / hl;
}

// Tỷ lệ định mức của 1 đợt thầu cũ (quota 1.4) ĐÃ liên kết HĐ (coHd). Quota 1.4 là số
// còn lại ở đầu năm tài chính, bán đều từ đầu năm (hoặc tháng thầu nếu muộn hơn) tới
// tháng hết hạn theo HĐ = tháng thầu + hiệu lực − 1 (chốt 21/10, 07/12). Tỷ lệ = số
// tháng còn hiệu lực rơi vào năm tài chính / số tháng hiệu lực còn lại tính từ đầu năm.
// HĐ hết hạn trong năm → 1; hết hạn trước đầu năm → 0; thiếu tháng / hiệu lực → 1
// (coi như chưa khớp HĐ, tính đủ). Vd 2025-01, 30 tháng → hết 2027-06, từ 2026-04 còn
// 15 tháng, 12 tháng trong FY26 → 12/15.
export function tyLeDinhMucCu(thang, hieuLuc, fyStart = MONTHS[0], fyEnd = MONTHS[MONTHS.length - 1]) {
  const het = hetHanDot(thang, hieuLuc, true);
  if (!het) return 1;
  const tu = Math.max(thangSo(thang), thangSo(fyStart));
  const cuoi = thangSo(het);
  if (cuoi < tu) return 0;
  const den = Math.min(cuoi, thangSo(fyEnd));
  return den < tu ? 0 : (den - tu + 1) / (cuoi - tu + 1);
}

// SL thực hiện theo tháng của 1 sản phẩm × mức giá, từ các dòng kế hoạch (r.act). Bỏ dòng
// ngoài kế hoạch và dòng khác giá.
export function banTheoThang(rows, price) {
  const m = new Map();
  const gia = Number(price) || 0;
  for (const r of rows || []) {
    if (!r || r._oop || (Number(r.price) || 0) !== gia || !MONTHS.includes(r.mo)) continue;
    m.set(r.mo, (m.get(r.mo) || 0) + (Number(r.act) || 0));
  }
  return m;
}

// Quota HẾT HẠN TRONG NĂM mà CHƯA BÁN (chốt 07/12): đợt hết hạn giữa năm vẫn tính on hand
// (TH YTD đã gồm phần bán theo đợt đó), nhưng phần chưa bán thì không còn bán được nữa.
// Cách tính cho 1 sản phẩm × mức giá (list = các dòng quota của khoá đó):
//   - Đợt tham gia: thầu cũ (hiệu lực từ đầu năm; hết hạn = tháng thầu + hiệu lực − 1, kể cả
//     đợt chưa khớp HĐ mà đã ghi tháng / hiệu lực — chốt 31/12; thiếu tháng / hiệu lực thì coi
//     như không hết hạn) và đợt chính / BS đang 'on'.
//   - Thực hiện từng tháng (tới tháng hiện tại) chia cho các đợt còn hiệu lực ở tháng đó,
//     đợt hết hạn sớm nhất nhận trước, mỗi đợt nhận tối đa sức chứa của nó.
//   - Đợt hết hạn trước tháng hiện tại: phần chưa nhận được là quota mất.
// Sức chứa = SL quota; đợt chính / BS bắt đầu trước năm tài chính thì = SL × tyLeDinhMucDot
// (phần còn lại coi như đã bán năm trước). Trả Map(dòng quota → { onHand, dinhMuc }):
// onHand = SL quota − phần bán trong năm (bớt khỏi on hand), dinhMuc = sức chứa − phần bán
// (bớt khỏi quota định mức). Chỉ có mặt các đợt có phần mất > 0.
export function quotaHetHanChuaBan(list, dotInfo, ban, curMonth, fyStart = MONTHS[0], fyEnd = MONTHS[MONTHS.length - 1]) {
  const ds = [];
  for (const q of list || []) {
    const n = Number(q.qty) || 0;
    if (!(n > 0)) continue;
    const d = dotInfo ? dotInfo.get(`${q.loai}|${q.dot}`) : null;
    let tu, het, cap = n;
    if (q.loai === 'cu') {
      tu = fyStart;
      het = d ? hetHanDot(d.thang, d.thoiGian, true) : '';
    } else {
      if (!d || trangThaiDot(d.thang, d.thoiGian, curMonth, fyStart, d.coHd) !== 'on') continue;
      tu = d.thang;
      het = hetHanDot(d.thang, d.thoiGian, d.coHd);
      if (d.thang < fyStart) cap = n * tyLeDinhMucDot(d.thang, d.thoiGian, fyStart, fyEnd, d.coHd);
    }
    ds.push({ q, n, tu, het: het || '9999-12', cap, ban: 0 });
  }
  const out = new Map();
  if (!ds.some((x) => x.het < curMonth)) return out;
  ds.sort((a, b) => a.het.localeCompare(b.het));
  const thang = [...(ban || new Map()).keys()].filter((m) => m >= fyStart && m <= curMonth).sort();
  for (const m of thang) {
    let con = Number(ban.get(m)) || 0;
    for (const x of ds) {
      if (con <= 0) break;
      if (x.tu > m || x.het < m) continue;
      const lay = Math.min(con, x.cap - x.ban);
      if (lay > 0) {
        x.ban += lay;
        con -= lay;
      }
    }
  }
  for (const x of ds) {
    if (x.het >= curMonth) continue;
    const onHand = x.n - x.ban;
    const dinhMuc = Math.max(0, x.cap - x.ban);
    if (onHand > 1e-9) out.set(x.q, { onHand, dinhMuc });
  }
  return out;
}

const khoaCua = (x) => `${prodKey(x.fy, x.ps, x.custId, x.grp, x.mset, x.prod)}|${Number(x.price) || 0}`;
// Gom đợt theo nhóm, quota và dòng kế hoạch theo khoá sản phẩm × mức giá.
function gomTheoKhoa(rows, dots, quotas) {
  const dotTheoNhom = new Map(); // grpKey → Map(`loai|dot` → đợt)
  for (const d of dots || []) {
    const k = grpKey(d.fy, d.ps, d.custId, d.grp);
    if (!dotTheoNhom.has(k)) dotTheoNhom.set(k, new Map());
    dotTheoNhom.get(k).set(`${d.loai}|${d.dot}`, d);
  }
  const quotaTheoKhoa = new Map(); // prodKey|giá → [quota]
  for (const q of quotas || []) {
    const k = khoaCua(q);
    if (!quotaTheoKhoa.has(k)) quotaTheoKhoa.set(k, []);
    quotaTheoKhoa.get(k).push(q);
  }
  const dongTheoKhoa = new Map(); // prodKey|giá → [dòng kế hoạch], để chia thực hiện cho đợt hết hạn
  for (const r of rows) {
    if (r._oop) continue;
    const k = khoaCua(r);
    if (!quotaTheoKhoa.has(k)) continue;
    if (!dongTheoKhoa.has(k)) dongTheoKhoa.set(k, []);
    dongTheoKhoa.get(k).push(r);
  }
  return { dotTheoNhom, quotaTheoKhoa, dongTheoKhoa };
}

// Gắn quota on-hand / upcoming (số lượng) vào từng dòng cho 2 màn tổng hợp:
// r._qOnHand, r._qUp, r._qHet (hết hiệu lực trước năm tài chính, hoặc hết hạn trong năm mà chưa
// bán — quotaHetHanChuaBan; không vào tổng). Cộng mọi dòng của
// 1 sản phẩm là ra quota của sản phẩm đó.
// r._qDinhMuc = quota định mức: quota 1.4 (thầu cũ) + phần quota thầu chính / bổ sung rơi
// vào năm tài chính (tyLeDinhMucDot), không phụ thuộc tháng hiện tại. Thầu cũ: đợt đã
// liên kết HĐ lấy phần hiệu lực còn lại trong năm (tyLeDinhMucCu), đợt chưa khớp HĐ tính đủ.
// r._qCu = riêng quota 1.4 (thầu cũ), dùng cho cờ độ tin cậy của đánh giá dự kiến.
// Màn tổng hợp hiện KD định mức = quota định mức − TH YTD (BV tư âm tính là 0).
//
// Nguồn duy nhất là shared.quota_thau (sale_target không còn lưu quota / tháng
// thầu); tháng thầu lấy theo TỪNG ĐỢT ở shared.dot_thau. Quota mỗi mức giá đặt lên
// 1 dòng đại diện của đúng mức giá đó (giống lưới chi tiết); quota ở mức giá không
// còn trên kế hoạch thì bỏ qua, như lưới.
export function ganQuotaTheoDot(rows, dots, quotas, curMonth) {
  const { dotTheoNhom, quotaTheoKhoa, dongTheoKhoa } = gomTheoKhoa(rows, dots, quotas);
  const quotaTheoGia = new Map(); // prodKey|giá → { onHand, up, het, dinhMuc, cu }
  for (const [k, list] of quotaTheoKhoa) {
    const q0 = list[0];
    const info = dotTheoNhom.get(grpKey(q0.fy, q0.ps, q0.custId, q0.grp)) || new Map();
    const mat = quotaHetHanChuaBan(list, info, banTheoThang(dongTheoKhoa.get(k), q0.price), curMonth);
    const o = { onHand: 0, up: 0, het: 0, dinhMuc: 0, cu: 0 };
    quotaTheoGia.set(k, o);
    for (const q of list) {
      const n = Number(q.qty) || 0;
      const d = info.get(`${q.loai}|${q.dot}`);
      const m = mat.get(q);
      if (q.loai === 'cu') {
        o.onHand += n;
        o.dinhMuc += d && d.coHd ? n * tyLeDinhMucCu(d.thang, d.thoiGian) : n;
        o.cu += n;
      } else {
        const tt = d ? trangThaiDot(d.thang, d.thoiGian, curMonth, undefined, d.coHd) : 'up';
        if (tt === 'on') o.onHand += n;
        else if (tt === 'het') o.het += n;
        else o.up += n;
        if (d) o.dinhMuc += n * tyLeDinhMucDot(d.thang, d.thoiGian, undefined, undefined, d.coHd);
      }
      // Hết hạn trong năm mà chưa bán: ra khỏi on hand và định mức, sang nhóm hết hiệu lực.
      if (m) {
        o.onHand -= m.onHand;
        o.het += m.onHand;
        o.dinhMuc -= m.dinhMuc;
      }
    }
  }
  const daGan = new Set();
  return rows.map((r) => {
    const k = `${prodKey(r.fy, r.ps, r.custId, r.grp, r.mset, r.prod)}|${Number(r.price) || 0}`;
    const q = quotaTheoGia.get(k);
    const hasQuota = !!q;
    // Dòng ngoài kế hoạch / ngoài 12 tháng không mang quota.
    if (!q || r._oop || daGan.has(k) || !MONTHS.includes(r.mo))
      return { ...r, _qOnHand: 0, _qUp: 0, _qHet: 0, _qDinhMuc: 0, _qCu: 0, _hasQuota: hasQuota && !r._oop };
    daGan.add(k);
    return { ...r, _qOnHand: q.onHand, _qUp: q.up, _qHet: q.het, _qDinhMuc: q.dinhMuc, _qCu: q.cu, _hasQuota: true };
  });
}

// On hand / hết hạn chưa bán của TỪNG dòng quota (sản phẩm × mức giá × loại × đợt), cho file
// xuất quota thầu. Cộng onHand của mọi dòng ra đúng on hand của màn tổng hợp: quota ở mức giá
// không còn trên kế hoạch thì không có trong Map, như ganQuotaTheoDot bỏ qua.
// Trả Map(khoaDongQuota → { onHand, het }).
export const khoaDongQuota = (q) => `${khoaCua(q)}|${q.loai}|${q.dot}`;
export function onHandTungDong(rows, dots, quotas, curMonth) {
  const trongNam = (rows || []).filter((r) => MONTHS.includes(r.mo));
  const { dotTheoNhom, quotaTheoKhoa, dongTheoKhoa } = gomTheoKhoa(trongNam, dots, quotas);
  const out = new Map();
  for (const [k, list] of quotaTheoKhoa) {
    const dong = dongTheoKhoa.get(k);
    if (!dong) continue;
    const q0 = list[0];
    const info = dotTheoNhom.get(grpKey(q0.fy, q0.ps, q0.custId, q0.grp)) || new Map();
    const mat = quotaHetHanChuaBan(list, info, banTheoThang(dong, q0.price), curMonth);
    for (const q of list) {
      const n = Number(q.qty) || 0;
      const d = info.get(`${q.loai}|${q.dot}`);
      const tt = q.loai === 'cu' ? 'on' : d ? trangThaiDot(d.thang, d.thoiGian, curMonth, undefined, d.coHd) : 'up';
      const m = mat.get(q)?.onHand || 0;
      out.set(khoaDongQuota(q), { onHand: tt === 'on' ? n - m : 0, het: tt === 'het' ? n : m });
    }
  }
  return out;
}

// Bệnh viện tư không cần thầu nên bán vượt quota là bình thường: khả dụng âm của họ
// không được kéo tổng khả dụng của nhóm / PS / miền xuống. Hàm này tính khả dụng
// (on hand − TH YTD) theo khoá PS × KH × nhóm SP × bộ vật tư × SP; khoá của BV tư
// (custId nằm trong bvTu) mà khả dụng < 0 thì trả về phần bù = −khả dụng, gắn vào
// dòng ĐẦU TIÊN của khoá. Hai màn tổng hợp cộng phần bù vào mọi cấp chứa dòng đó, nên
// khả dụng của khoá thành 0. Khả dụng > 0 và BV công giữ nguyên.
// SL và tiền bù riêng: mỗi chế độ xem tự về 0 khi số của chính nó âm.
// rows: các dòng đã qua bộ lọc của màn (có _qOnHand từ ganQuotaTheoDot).
// field: cột quota gốc của khả dụng — '_qOnHand' (khả dụng) hoặc '_qDinhMuc' (KD định mức).
// Trả Map(dòng → { sl, dt }).
export function buKhaDungBvTu(rows, bvTu, field = '_qOnHand') {
  const out = new Map();
  if (!bvTu || !bvTu.size) return out;
  const acc = new Map();
  for (const r of rows) {
    if (!MONTHS.includes(r.mo) || !bvTu.has(String(r.custId || ''))) continue;
    const k = [r.ps || '', r.custId, r.grp || '', r.mset || '', r.prod || ''].join('||');
    let a = acc.get(k);
    if (!a) {
      a = { first: r, sl: 0, dt: 0 };
      acc.set(k, a);
    }
    const onHand = Number(r[field]) || 0;
    a.sl += onHand;
    a.dt += onHand * (Number(r.price) || 0);
    if (isYtdMonth(r.mo)) {
      a.sl -= Number(r.act) || 0;
      a.dt -= Number(r.dtAct) || 0;
    }
  }
  for (const a of acc.values()) {
    const sl = a.sl < 0 ? -a.sl : 0;
    const dt = a.dt < 0 ? -a.dt : 0;
    if (sl || dt) out.set(a.first, { sl, dt });
  }
  return out;
}

// Quota của MỘT dòng sản phẩm trên lưới chi tiết (khoá KH × nhóm × PS × SP × đơn giá).
// Dùng chung cho lưới (ProductGroupSection) và file Excel tab Chi tiết để hai nơi
// luôn ra cùng một số. anchor = dòng đầu tiên của sản phẩm (lấy fy/ps/custId/grp/price).
// Chỉ lấy quota của đúng mức giá của dòng: cộng cả sản phẩm thì mọi dòng giá đều
// hiện cùng một con số, nhìn như bị nhân đôi.
// ban = SL thực hiện theo tháng của dòng (banTheoThang); thiếu thì không trừ quota hết hạn chưa bán.
export function quotaSanPham(dotsByGroup, quotasByProduct, anchor, mset, product, curMonth, ban) {
  if (!dotsByGroup || !quotasByProduct || !anchor) return null;
  const gk = grpKey(anchor.fy, anchor.ps, anchor.custId, anchor.grp);
  const dots = dotsByGroup.get(gk) || [];
  const list =
    quotasByProduct.get(prodKey(anchor.fy, anchor.ps, anchor.custId, anchor.grp, mset, product)) || [];
  const giaDong = Number(anchor.price) || 0;
  const cungGia = list.filter((q) => (Number(q.price) || 0) === giaDong);
  const dotInfo = new Map();
  for (const d of dots) dotInfo.set(`${d.loai}|${d.dot}`, d);
  let cu = 0,
    chinh = 0,
    bo_sung = 0,
    onHand = 0,
    het = 0,
    dinhMuc = 0; // quota định mức (cột "Khả dụng FY26" = định mức − TH YTD), như ganQuotaTheoDot
  const dotCo = [];
  const mat = ban ? quotaHetHanChuaBan(cungGia, dotInfo, ban, curMonth) : new Map();
  let matSl = 0; // hết hạn trong năm mà chưa bán (đã gồm trong het)
  for (const q of cungGia) {
    const m = mat.get(q)?.onHand || 0;
    matSl += m;
    dinhMuc += dinhMucQuota(q, dotInfo.get(`${q.loai}|${q.dot}`)) - (mat.get(q)?.dinhMuc || 0);
    // Hết hạn trong năm mà chưa bán: ra khỏi on hand; cột loại chỉ giữ khi đang hiện cột hết HL.
    const n = (Number(q.qty) || 0) - (HIEN_HET_HIEU_LUC ? 0 : m);
    het += m;
    if (q.loai === 'cu') {
      cu += n;
      onHand += n - (HIEN_HET_HIEU_LUC ? m : 0);
    } else {
      const d = dotInfo.get(`${q.loai}|${q.dot}`);
      const tt = d ? trangThaiDot(d.thang, d.thoiGian, curMonth, undefined, d.coHd) : 'up';
      if (tt === 'het') {
        het += n;
        // Đang ẩn phần hết hiệu lực: không cộng vào cột chính / BS để Tổng = cũ + chính + BS.
        if (!HIEN_HET_HIEU_LUC) continue;
      }
      if (q.loai === 'chinh') chinh += n;
      else bo_sung += n;
      if (tt === 'on') onHand += n - (HIEN_HET_HIEU_LUC ? m : 0);
      if (d && !dotCo.includes(d)) dotCo.push(d);
    }
  }
  // Đợt thầu (chính / bổ sung) mà dòng này có quota, thầu chính trước rồi theo số đợt.
  dotCo.sort((a, b) => (a.loai === b.loai ? (a.dot || 0) - (b.dot || 0) : a.loai === 'chinh' ? -1 : 1));
  return { cu, chinh, bo_sung, onHand, het, dinhMuc, mat: matSl, hasQuota: cungGia.length > 0, dots: dotCo };
}

// Quota định mức (SL) của MỘT dòng quota_thau, chưa trừ phần hết hạn chưa bán:
// thầu cũ đã khớp HĐ lấy theo tỷ lệ tháng hiệu lực, chưa khớp tính đủ; thầu chính / BS
// lấy phần rơi vào năm tài chính (đợt thiếu thông tin = 0). Cùng công thức ganQuotaTheoDot.
export function dinhMucQuota(q, d) {
  const n = Number(q.qty) || 0;
  if (q.loai === 'cu') return d && d.coHd ? n * tyLeDinhMucCu(d.thang, d.thoiGian) : n;
  return d ? n * tyLeDinhMucDot(d.thang, d.thoiGian, undefined, undefined, d.coHd) : 0;
}

// Sản phẩm trên Chi tiết kế hoạch có quota khả dụng âm (on hand − SL TH YTD < 0).
// Gom dòng y như cây của màn Chi tiết (KH × nhóm SP × PS × SP × đơn giá) và tính quota
// bằng chính quotaSanPham của lưới, để on hand ở đây trùng với on hand của lưới.
// Sản phẩm chưa có quota ở đúng mức giá thì on hand = 0: đã bán là âm.
export function sanPhamAmQuota(rows, dotsByGroup, quotasByProduct, curMonth) {
  const groups = new Map();
  for (const r of rows) {
    if (r._oop || r.cust === OOP_CUST || !MONTHS.includes(r.mo)) continue;
    const cKey = r.custId || r.custRaw || r.cust || '—';
    const gKey = `${cKey}||${r.grp || 'Khác'}||${r.ps || ''}`;
    let g = groups.get(gKey);
    if (!g) {
      g = { cust: r.cust || '—', grpName: r.grp || 'Khác', pMap: new Map(), anchor: r };
      groups.set(gKey, g);
    }
    const mset = r.mset || NO_MSET;
    const price = Number(r.price) || 0;
    const pKey = `${mset}||${r.prod || '—'}||${price}`;
    let p = g.pMap.get(pKey);
    if (!p) {
      p = { mset, prod: r.prod || '—', price, ytd: 0, anchor: r, anchorIdx: 99, rows: [] };
      g.pMap.set(pKey, p);
    }
    // Lưới lấy dòng của tháng sớm nhất làm mốc (fy / ps / custId / grp).
    const idx = MONTHS.indexOf(r.mo);
    if (idx < p.anchorIdx) {
      p.anchor = r;
      p.anchorIdx = idx;
    }
    if ((r.mo || '') <= curMonth) p.ytd += Number(r.act) || 0;
    p.rows.push(r);
  }
  const out = [];
  for (const g of groups.values()) {
    const items = [...g.pMap.values()].map((p) => ({ mset: p.mset, prod: p.prod, price: p.price }));
    for (const p of g.pMap.values()) {
      const a = p.anchor;
      const q = quotaSanPham(dotsByGroup, quotasByProduct, a, p.mset, p.prod, curMonth, banTheoThang(p.rows, a.price));
      const onHand = q?.onHand || 0;
      const khaDung = onHand - p.ytd;
      if (Math.round(khaDung * 1000) >= 0) continue;
      const het = q && HIEN_HET_HIEU_LUC ? q.het : 0;
      const upcoming = q ? Math.max(0, q.cu + q.chinh + q.bo_sung - het - onHand) : 0;
      // Quota đã nhập nhưng ở mức giá khác với dòng kế hoạch → không cộng vào dòng này.
      const giaKhac = new Map();
      for (const x of quotasByProduct.get(prodKey(a.fy, a.ps, a.custId, a.grp, p.mset, p.prod)) || []) {
        const pr = Number(x.price) || 0;
        if (pr !== p.price && Number(x.qty) > 0) giaKhac.set(pr, (giaKhac.get(pr) || 0) + Number(x.qty));
      }
      let lyDo;
      if (giaKhac.size)
        lyDo = `Quota đang nhập ở giá khác: ${[...giaKhac].map(([pr, n]) => `${fmtInt(pr)} (SL ${fmtInt(n)})`).join('; ')}`;
      else if (upcoming > 0) lyDo = `Còn ${fmtInt(upcoming)} quota chưa tới tháng thầu hoặc đợt thiếu thông tin`;
      else if (q?.mat > 0) lyDo = `Hết hạn chưa bán ${fmtInt(q.mat)} quota (đợt đã hết hiệu lực, không còn tính on hand)`;
      else if (!q?.hasQuota) lyDo = 'Chưa nhập quota';
      else lyDo = 'Quota nhỏ hơn thực hiện';
      out.push({
        key: `${a.fy}|${a.ps}|${a.custId}|${a.grp}|${p.mset}|${p.prod}|${p.price}`,
        fy: a.fy,
        ps: a.ps || '',
        custId: a.custId || '',
        cust: g.cust,
        grp: a.grp || '',
        grpName: g.grpName,
        mset: p.mset,
        prod: p.prod,
        price: p.price,
        onHand,
        ytd: p.ytd,
        khaDung,
        thieuDt: -khaDung * p.price,
        lyDo,
        items,
      });
    }
  }
  return out;
}

// Các dòng của bảng nhập quota 1 nhóm SP: sản phẩm × mức giá trên kế hoạch, rồi mức giá chỉ
// còn ở quota của các sản phẩm đó, cuối cùng là sản phẩm có quota > 0 mà không có trên kế
// hoạch. Thiếu loại cuối thì đợt còn quota trông như rỗng và không xoá được.
export function dongNhapQuota(items, quotasNhom) {
  const out = [];
  const seen = new Set();
  const spKeHoach = new Set((items || []).map((it) => `${it.mset || ''}||${it.prod || ''}`));
  const push = (x, tuKeHoach) => {
    const mset = x.mset || '';
    const prod = x.prod || '';
    const price = Number(x.price) || 0;
    const k = `${mset}||${prod}||${price}`;
    if (seen.has(k)) return;
    seen.add(k);
    out.push({ mset, prod, price, tuKeHoach, spCoKeHoach: spKeHoach.has(`${mset}||${prod}`) });
  };
  for (const it of items || []) push(it, true);
  const theoSp = new Map();
  for (const q of quotasNhom || []) {
    const k = `${q.mset || ''}||${q.prod || ''}`;
    if (!theoSp.has(k)) theoSp.set(k, []);
    theoSp.get(k).push(q);
  }
  for (const k of spKeHoach) for (const q of theoSp.get(k) || []) push(q, false);
  for (const [k, qs] of theoSp)
    if (!spKeHoach.has(k)) for (const q of qs) if (Number(q.qty) > 0) push(q, false);
  return out;
}
