// Năm tài chính: FYyy = tháng 4 năm yy → tháng 3 năm sau. Năm nào có và năm nào đang chạy
// nằm ở bảng shared.nam_tai_chinh, không viết cứng trong mã. File này là logic thuần (không
// gọi Deno API / DB) để test bằng vitest.
export type NamTaiChinh = { fy: string; trang_thai: string };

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
