// Năm tài chính: FYyy = tháng 4 năm yy → tháng 3 năm sau. Năm nào có và năm nào đang chạy
// nằm ở bảng shared.nam_tai_chinh, không viết cứng trong mã. File này là logic thuần (không
// gọi Deno API / DB) để test bằng vitest.
// trang_thai: dang_lap (đang nhập SL đầu năm) → dang_chay → da_khoa (chỉ xem).
// bu_da_khoa: team admin đã khoá nhập SL đầu năm, chỉ có nghĩa khi dang_lap.
export type NamTaiChinh = { fy: string; trang_thai: string; bu_da_khoa?: string[] };

// Database chưa chạy migration nam_tai_chinh: giữ đúng hành vi cũ (chỉ có FY26).
export const NAM_MAC_DINH: NamTaiChinh[] = [{ fy: "FY26", trang_thai: "dang_chay" }];

export const laMaNam = (fy: unknown): fy is string => typeof fy === "string" && /^FY\d{2}$/.test(fy);

// "FY26" → ["2026-04", …, "2027-03"].
export function thangCuaNam(fy: string): string[] {
  if (!laMaNam(fy)) throw new Error("nam_khong_hop_le: " + fy);
  const y = 2000 + Number(fy.slice(2));
  return Array.from({ length: 12 }, (_, i) => {
    const m = i + 4;
    return m <= 12 ? `${y}-${String(m).padStart(2, "0")}` : `${y + 1}-${String(m - 12).padStart(2, "0")}`;
  });
}

// Năm dùng cho một request: client gửi thì phải có trong bảng, không gửi thì lấy năm đang
// chạy. Trả null khi năm client gửi không tồn tại — không tự đổi sang năm khác, vì như vậy
// sẽ ghi / trả dữ liệu nhầm năm mà client không biết.
export function chonNam(xin: unknown, ds: NamTaiChinh[]): string | null {
  if (xin !== undefined && xin !== null && xin !== "") {
    return laMaNam(xin) && ds.some((n) => n.fy === xin) ? xin : null;
  }
  return ds.find((n) => n.trang_thai === "dang_chay")?.fy ?? null;
}

// Năm đã khoá chỉ xem: trả lý do nếu có năm nào trong `fys` đã khoá, null = được ghi. fys là năm của
// các dòng sắp ghi. Số thực hiện (đồng bộ, hoá đơn) không đi qua đây nên vẫn cập nhật ở năm đã khoá.
export function loiNamDaKhoa(fys: Iterable<unknown>, ds: NamTaiChinh[]): string | null {
  const co = new Set(fys);
  const nam = ds.find((n) => n.trang_thai === "da_khoa" && co.has(n.fy));
  return nam ? `Kế hoạch ${nam.fy} đã khoá, chỉ xem được.` : null;
}

// Lý do không được sửa một dòng kế hoạch, null = được. `nam` là năm của DÒNG (không phải năm
// client đang xem); khoa = các trường đang sửa. Phạm vi PS / nhóm SP kiểm riêng ở RPC.
export function loiSuaTheoNam(
  role: string, khoa: Iterable<string>, bu: string, nam: NamTaiChinh | undefined,
): string | null {
  const co = new Set(khoa);
  const daKhoa = nam ? loiNamDaKhoa([nam.fy], [nam]) : null;
  if (daKhoa) return daKhoa;
  const dangLap = nam?.trang_thai === "dang_lap";
  if (co.has("revUpd") && dangLap) {
    return `${nam!.fy} đang lập kế hoạch: nhập vào SL kế hoạch đầu năm, chưa dùng SL KH update.`;
  }
  if (co.has("rev") && role !== "admin" && role !== "manager") {
    if (!dangLap) return "Chỉ quản lý và admin sửa được SL kế hoạch đầu năm.";
    if ((nam!.bu_da_khoa || []).includes(bu)) {
      return `SL kế hoạch đầu năm ${nam!.fy} của team đã khoá. Liên hệ quản lý hoặc admin nếu cần điều chỉnh.`;
    }
  }
  return null;
}

// Lý do không lưu được một mục của setAppConfig, null = được lưu. Cả hệ thống đọc các khoá này: tháng
// hiện tại sai làm hỏng số KH update và việc chụp kế hoạch, nên chỉ nhận tháng của năm đang chạy.
// Chuyển sang năm mới đi qua chuyenNam. Khoá do hàm trong database tự ghi thì không sửa ở đây.
export function loiCauHinh(key: string, value: unknown, ds: NamTaiChinh[]): string | null {
  if (key === "current_month") {
    const fy = chonNam(undefined, ds);
    if (!fy) return "Chưa có năm tài chính nào đang chạy.";
    return typeof value === "string" && thangCuaNam(fy).includes(value)
      ? null : `Tháng hiện tại phải nằm trong ${fy}, là năm đang chạy.`;
  }
  if (key === "deadline_day") {
    return typeof value === "number" && Number.isInteger(value) && value >= 1 && value <= 28
      ? null : "Hạn chót phải là ngày từ 1 đến 28.";
  }
  if (key === "help_content") {
    return typeof value === "string" && value.length <= 100_000
      ? null : "Nội dung hướng dẫn phải là chữ, tối đa 100.000 ký tự.";
  }
  return "Không có cấu hình này: " + key.slice(0, 50);
}
