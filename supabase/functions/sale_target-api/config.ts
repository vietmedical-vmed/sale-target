export const COL: Record<string, string> = {
  fy: "nam_tai_chinh", mo: "thang_ke_hoach", region: "mien", ps: "ps",
  cust: "khach_hang", custId: "ma_khach_hang", grp: "nhom_san_pham",
  prod: "san_pham", mset: "bo_vat_tu", rev: "sl_ke_hoach_dau_nam",
  revUpd: "sl_ke_hoach_update", price: "don_gia",
  act: "sl_thuc_hien", dtAct: "doanh_thu_thuc_hien",
  dt: "doanh_thu_kh_dau_nam", bu: "bu", oop: "ngoai_ke_hoach",
  maSp: "ma_san_pham",
};

// maSp (chỉ đọc, trigger điền theo danh mục): mã SP từng dòng, để hiện mã cho vật tư
// riêng lẻ không có trong dm_bo_vat_tu_mapping. Thêm cột thì nối vào CUỐI — client đọc theo tên.
export const FIELDS = [
  "fy","mo","region","ps","cust","custId","grp","prod","mset",
  "rev","revUpd","price","act","dtAct","dt","bu","oop","maSp",
];

// Quota / tháng / thời gian thầu nằm ở quota_thau / dot_thau; sale_target không còn các cột đó.
export const EDITABLE = new Set(["revUpd","price"]);
export const ADMIN_EDITABLE = new Set(["mset","prod","rev","dt"]);
// Manager chỉ sửa SL đầu năm; doanh thu đầu năm do server tính = SL × đơn giá.
export const MANAGER_EDITABLE = new Set(["rev"]);
// PS / quản lý miền: SL đầu năm chỉ khi năm đang lập và team chưa khoá (loiSuaTheoNam trong nam.ts).
export const LAP_EDITABLE = new Set(["rev"]);

export const DEMO_BU = "test";
export const OOP_CUST = "Ngoài kế hoạch";

// Chỉ dòng thuộc 12 tháng của năm tài chính đang đọc (thangCuaNam): bảng chứa nhiều năm
// (FY25 chỉ có ~5.600 dòng thực hiện ngoài kế hoạch), bỏ ở server cho đỡ tải mỗi lần mở app.
// deno-lint-ignore no-explicit-any
export function onlyMonths(q: any, months: string[]) {
  return q.gte("thang_ke_hoach", months[0]).lte("thang_ke_hoach", months[months.length - 1]);
}

export const PAGE = 1000;
export const CONCURRENCY = 6;
