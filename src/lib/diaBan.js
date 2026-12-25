import { MONTHS, isYtdMonth, duKienThang } from '../config/constants.js';

// Khoá đối chiếu khách hàng giữa dm_dia_ban và sale_target: ưu tiên mã KH, rỗng
// thì rơi về tên GỐC trong DB (cust đã fmtCust không dùng được để so khớp).
// Phải khớp đúng cột sinh cust_key của dm_dia_ban.
export const dbCustKey = (custId, cust) =>
  String(custId || '').trim() || String(cust || '').trim();

// Khai báo có hiệu lực từ tuThang đến denThang ('YYYY-MM', denThang rỗng = không thời hạn).
export const trongHieuLuc = (d, mo) =>
  (d.tuThang || '') <= mo && (!d.denThang || mo <= d.denThang);
export const giaoThoiGian = (a, b) =>
  (!b.denThang || (a.tuThang || '') <= b.denThang) &&
  (!a.denThang || (b.tuThang || '') <= a.denThang);

// Khoá các tổ hợp có 2 PS phụ trách CÙNG LÚC. PS A hết 03/2027, PS B từ 04/2027 không tính.
export function toHopChongLan(dong, khoaCua) {
  const theoKhoa = new Map();
  for (const d of dong) {
    if (d.active === false) continue;
    const k = khoaCua(d);
    if (!theoKhoa.has(k)) theoKhoa.set(k, []);
    theoKhoa.get(k).push(d);
  }
  const out = new Set();
  theoKhoa.forEach((ds, k) => {
    if (ds.some((a, i) => ds.slice(i + 1).some((b) => a.ps !== b.ps && giaoThoiGian(a, b)))) out.add(k);
  });
  return out;
}

// Khai báo hết hạn không muộn hơn `cuoi` mà chưa có ai nhận tiếp. Bản đã đóng khi đổi PS giữa
// năm có bản nối sau nên không tính.
export function sapHetHan(dong, cuoi, khoaCua) {
  const batDau = new Map();
  for (const d of dong) {
    if (d.active === false) continue;
    const k = khoaCua(d);
    batDau.set(k, [...(batDau.get(k) || []), d.tuThang || '']);
  }
  return dong.filter(
    (d) =>
      d.active !== false && d.denThang && d.denThang <= cuoi &&
      !batDau.get(khoaCua(d)).some((t) => t > d.denThang),
  );
}

// Đối chiếu một khai báo với kế hoạch, chỉ xét các tháng khai báo có hiệu lực.
//   psTheoThang: Map tháng → Set PS đang có dòng kế hoạch ở tổ hợp đó.
export function doiChieuKeHoach(d, ps, psTheoThang) {
  const co = new Set();
  if (psTheoThang)
    psTheoThang.forEach((s, mo) => {
      if (trongHieuLuc(d, mo)) s.forEach((p) => co.add(p));
    });
  if (!co.size) return { status: 'noplan', planPs: [] };
  if (co.size === 1 && co.has(ps)) return { status: 'ok', planPs: [] };
  return { status: 'diff', planPs: Array.from(co).filter((p) => p !== ps) };
}

const dtRong = () => ({
  thYtd: 0, // DThu thực hiện luỹ kế đến tháng hiện tại
  khYtd: 0, // DThu KH update luỹ kế đến tháng hiện tại
  target: 0, // DThu kế hoạch đầu năm, cả năm
  duKien: 0, // DThu dự kiến cả năm (duKienThang)
});

// Doanh thu trong năm tài chính theo khách hàng, rồi theo nhóm sản phẩm. Cùng công thức
// với màn Tổng hợp theo PS. rows gồm cả dòng thực hiện ngoài kế hoạch (_oop): các dòng
// này chỉ có thực hiện, không cộng vào kế hoạch.
export function doanhThuTheoKh(rows) {
  const out = new Map();
  for (const r of rows) {
    if (!MONTHS.includes(r.mo)) continue;
    const key = dbCustKey(r.custId, r.custRaw || r.cust);
    if (!key) continue;
    let k = out.get(key);
    if (!k) {
      k = { ...dtRong(), nhom: new Map() };
      out.set(key, k);
    }
    const grp = r.grp || '(Không rõ nhóm)';
    let g = k.nhom.get(grp);
    if (!g) {
      g = dtRong();
      k.nhom.set(grp, g);
    }
    const gia = Number(r.price) || 0;
    const th = Number(r.dtAct) || 0;
    const slDauNam = r._oop ? 0 : Number(r.rev) || 0;
    const coUpd = r.revUpd !== undefined && r.revUpd !== '' && r.revUpd !== null;
    const kh = r._oop ? 0 : (coUpd ? Number(r.revUpd) || 0 : slDauNam) * gia;
    const ytd = isYtdMonth(r.mo);
    const duKien = duKienThang(r.mo, th, kh);
    for (const o of [k, g]) {
      if (ytd) {
        o.thYtd += th;
        o.khYtd += kh;
      }
      o.target += slDauNam * gia;
      o.duKien += duKien;
    }
  }
  return out;
}

const THU_TU_MIEN = ['Miền Bắc', 'Miền Trung', 'Miền Nam'];
export const MIEN_RONG = '(Chưa rõ miền)';
const hangMien = (m) => {
  if (m === MIEN_RONG) return 99;
  const i = THU_TU_MIEN.indexOf(m);
  return i < 0 ? 50 : i;
};

// Cây Miền → bệnh viện → dòng khai báo (nhóm SP × PS).
//   dong: { custId, cust, ten, grp, ps, mienCay, status }; mienCay là miền của PS ĐÃ LƯU,
//         nên đổi PS chưa lưu không làm bệnh viện nhảy sang miền khác.
//   dtCua(key): doanh thu của KH, dùng cho tổng miền và khi sapXep = 'dt'.
export function dungCay(dong, { sapXep = 'ten', dtCua = () => 0 } = {}) {
  const mien = new Map();
  for (const d of dong) {
    const tenMien = d.mienCay || MIEN_RONG;
    let m = mien.get(tenMien);
    if (!m) {
      m = { mien: tenMien, kh: new Map() };
      mien.set(tenMien, m);
    }
    const key = dbCustKey(d.custId, d.cust);
    let k = m.kh.get(key);
    if (!k) {
      k = { key, custId: d.custId, cust: d.cust, ten: d.ten || d.cust || '', dt: dtCua(key), dong: [] };
      m.kh.set(key, k);
    }
    k.dong.push(d);
  }
  const theoTen = (a, b) => a.ten.localeCompare(b.ten, 'vi', { numeric: true });
  return Array.from(mien.values())
    .map((m) => {
      const kh = Array.from(m.kh.values());
      kh.forEach((k) =>
        k.dong.sort(
          (a, b) =>
            (a.grp || '').localeCompare(b.grp || '', 'vi') ||
            (a.tuThang || '').localeCompare(b.tuThang || '') ||
            (a.ps || '').localeCompare(b.ps || '', 'vi'),
        ),
      );
      kh.sort(sapXep === 'dt' ? (a, b) => b.dt - a.dt || theoTen(a, b) : theoTen);
      return {
        mien: m.mien,
        kh,
        dt: kh.reduce((s, k) => s + k.dt, 0),
        soDong: kh.reduce((s, k) => s + k.dong.length, 0),
      };
    })
    .sort((a, b) => hangMien(a.mien) - hangMien(b.mien) || a.mien.localeCompare(b.mien, 'vi'));
}
