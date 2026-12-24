// Ghép Target đầu năm vào dữ liệu so sánh KH update.
// Target = SL đầu năm × đơn giá hiện tại từ sale_target (cùng cách tính với màn Tổng hợp theo PS),
// nên giống nhau dù chọn kỳ nào. Bản chụp chỉ dùng cho 2 cột so sánh.
// Khoá trùng cách gộp của RPC so_sanh_chot_ke_hoach: FY × tháng × BU × miền × PS × KH × nhóm.
const khoa = (r) =>
  [r.fy, r.mo, r.bu, r.region, r.ps, r.custId, r.grp].map((v) => String(v ?? '').trim()).join('||');

// soSanh: dòng từ RPC; keHoach: dòng sale_target đã nạp ở app. Trả mảng mới, mỗi dòng có thêm dn.
// Chỉ lấy target của năm tài chính có trong soSanh. KH × nhóm có target mà không có ở cả 2 bên
// so sánh vẫn thành 1 dòng riêng (dtA = dtB = 0) để tổng target khớp màn Tổng hợp.
export function ghepTargetDauNam(soSanh, keHoach) {
  if (!soSanh.length) return [];
  const out = soSanh.map((r) => ({ ...r, dn: 0 }));
  const theoKhoa = new Map(out.map((r) => [khoa(r), r]));
  const fys = new Set(soSanh.map((r) => String(r.fy ?? '')));
  for (const r of keHoach || []) {
    const dn = (Number(r.rev) || 0) * (Number(r.price) || 0);
    if (!dn || !fys.has(String(r.fy ?? ''))) continue;
    const k = khoa(r);
    let g = theoKhoa.get(k);
    if (!g) {
      g = {
        fy: r.fy, mo: r.mo, bu: r.bu, region: r.region, ps: r.ps, custId: r.custId,
        cust: r.custRaw || r.cust, grp: r.grp, dtA: 0, dtB: 0, khA: 0, khB: 0, dn: 0,
      };
      theoKhoa.set(k, g);
      out.push(g);
    }
    g.dn += dn;
  }
  return out;
}
