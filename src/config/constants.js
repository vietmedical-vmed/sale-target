// Năm tài chính đang xem: FYyy = tháng 4 năm yy → tháng 3 năm sau. Server quyết định năm
// (bảng shared.nam_tai_chinh) và trả về trong getData; loadData gọi setNamTaiChinh. Giá trị
// khởi tạo chỉ dùng trước lần tải đầu, hoặc khi API là bản cũ chưa trả `fy`.
export function thangCuaNam(fy) {
  const m = /^FY(\d{2})$/.exec(fy || '');
  if (!m) return null;
  const y = 2000 + Number(m[1]);
  return Array.from({ length: 12 }, (_, i) =>
    i < 9 ? `${y}-${String(i + 4).padStart(2, '0')}` : `${y + 1}-0${i - 8}`,
  );
}

// Mã năm ('FY26') dùng cho nhãn cột và gửi kèm request. Các biến dưới là live binding:
// đọc trong hàm / render, không chép ra hằng số ở đầu module khác.
export let FY_LABEL = 'FY26';
export let MONTHS = thangCuaNam(FY_LABEL);
// Cột khả dụng định mức (quota định mức − TH YTD).
export let NHAN_KD_DM = `Khả dụng ${FY_LABEL}`;
// Năm đang xem còn ở bước lập kế hoạch: nhập SL đầu năm, chưa dùng SL KH update (server chặn cùng luật).
export let NAM_DANG_LAP = false;
// Mã năm sai / trống: giữ nguyên năm đang xem.
export function setNamTaiChinh(fy, trangThai) {
  const thang = thangCuaNam(fy);
  if (!thang) return;
  NAM_DANG_LAP = trangThai === 'dang_lap';
  FY_LABEL = fy;
  MONTHS = thang;
  NHAN_KD_DM = `Khả dụng ${fy}`;
}

export const MONTH_LABELS = [
  'T4', 'T5', 'T6', 'T7', 'T8', 'T9', 'T10', 'T11', 'T12', 'T1', 'T2', 'T3',
];

export let CURRENT_MONTH = '2026-09';
// Tháng hiện tại có thể nằm ngoài năm đang xem (đầu tháng 4 chưa chuyển năm, xem năm cũ):
// vẫn giữ tháng thật, không bỏ qua — bỏ qua thì app chạy tiếp với giá trị khởi tạo ở trên.
export function setCurrentMonth(m) {
  if (/^\d{4}-(0[1-9]|1[0-2])$/.test(m || '')) CURRENT_MONTH = m;
}

// Vị trí tháng hiện tại trong 12 tháng. Năm đã qua hết → tháng cuối; năm chưa bắt đầu → −1.
export const getCurIdx = () =>
  CURRENT_MONTH > MONTHS[MONTHS.length - 1] ? MONTHS.length - 1 : MONTHS.indexOf(CURRENT_MONTH);
export const getNoteMonth = () => MONTHS[Math.max(0, getCurIdx() - 1)];
export const isYtdMonth = (mo) => (mo || '') <= CURRENT_MONTH;

// Giá trị "dự kiến cả năm" (DThu hoặc SL) của 1 dòng × tháng mo:
//   tháng đã qua      → thực hiện (th)
//   tháng hiện tại    → max(thực hiện, KH update): tháng đang chạy, thực hiện còn dở nên lấy
//                       KH update; nhưng nếu đã bán vượt KH (hoặc dòng ngoài KH, KH = 0) thì giữ TH
//   tháng sau         → KH update (kh)
export function duKienThang(mo, th, kh) {
  const m = mo || '';
  if (m < CURRENT_MONTH) return th;
  if (m === CURRENT_MONTH) return Math.max(th, kh);
  return kh;
}

// Hôm nay theo giờ VN, dạng yyyy-mm-dd.
export function homNayVN() {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Ho_Chi_Minh', year: 'numeric', month: '2-digit', day: '2-digit',
  }).format(new Date());
}

// Hạn chót sale điền KH update (shared.app_config.deadline_day). Tháng M khoá sửa SL KH update
// từ ngày DEADLINE_DAY + 1 của chính tháng M (giờ VN) — bản ghi kế hoạch tháng đã chụp lúc
// 23:59 ngày hạn chót — và mọi tháng trước tháng lịch hiện tại. Admin không bị khoá.
// Server chặn cùng luật trong updateCells.
export let DEADLINE_DAY = 5;
export function setDeadlineDay(d) {
  const n = Number(d);
  if (Number.isInteger(n) && n >= 1 && n <= 28) DEADLINE_DAY = n;
}
export function isKhUpdateLocked(mo) {
  if (!mo) return false;
  const homNay = homNayVN();
  const thangNay = homNay.slice(0, 7);
  return mo < thangNay || (mo === thangNay && Number(homNay.slice(8, 10)) > DEADLINE_DAY);
}

// Quota hết hạn mà chưa bán (lib/quota.js, quotaHetHanChuaBan): luôn KHÔNG tính vào on hand /
// tổng quota / khả dụng. Cờ này chỉ quyết định có HIỆN riêng phần đó (cột "Hết HL",
// nhãn "hết HL") hay ẩn đi. Ẩn từ 15/10, user cho hiện lại 31/12.
export const HIEN_HET_HIEU_LUC = true;

export const NO_MSET = '(Không phân loại)';
export const TOK_KEY = 'sp_tok';

export const ROLE_LABELS = {
  admin: 'Quản trị',
  manager: 'Quản lý',
  area_manager: 'Quản lý miền',
  product_manager: 'Quản lý ngành hàng',
  ps: 'Sale (PS)',
};

export const TEAMS = {
  chcs: { label: 'CH&CS', name: 'CHCS', gradient: '#2a78d6' },
  cttm: { label: 'CTTM & CTUT', name: 'CTTM', gradient: '#1baf7a' },
  thnk: { label: 'THNS & CSVT', name: 'THNK', gradient: '#eda100' },
  test: { label: 'TEST', name: 'TEST', gradient: '#898781' },
};

export const TEAM_ALL = {
  label: 'Tất cả',
  name: 'Tất cả team',
  gradient: 'linear-gradient(135deg,#2a78d6,#1baf7a,#eda100)',
};

export const canSwitchTeam = (role) => role === 'admin' || role === 'manager';

export const OOP_CUST = 'Ngoài kế hoạch';

export const LY_DO_LABEL = {
  chua_co_dia_ban: { short: 'Chưa có địa bàn', color: 'red', desc: 'KH × nhóm SP chưa được khai báo địa bàn' },
  thieu_dong_ke_hoach: { short: 'Thiếu SP trong KH', color: 'amber', desc: 'Địa bàn đúng PS, kế hoạch chưa có sản phẩm này' },
  sai_bo_vat_tu: { short: 'Sai bộ vật tư', color: 'orange', desc: 'Kế hoạch có SP nhưng khác bộ vật tư' },
  sai_ps: { short: 'Sai PS', color: 'red', desc: 'Hoá đơn ghi PS khác PS trong địa bàn' },
  ps_la: { short: 'PS ngoài dm_ps', color: 'red', desc: 'PS trong hoá đơn không có trong danh mục PS' },
};

export let MASK_MONEY = false;
export function setMaskMoney(v) { MASK_MONEY = v; }

export let ALIAS_MAP = new Map();
export function setAliasMap(m) { ALIAS_MAP = m; }
