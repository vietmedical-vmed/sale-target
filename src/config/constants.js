export const MONTHS = [
  '2026-04', '2026-05', '2026-06', '2026-07', '2026-08', '2026-09',
  '2026-10', '2026-11', '2026-12', '2027-01', '2027-02', '2027-03',
];

// Mã năm tài chính suy từ tháng đầu ('2026-04' → 'FY26'), dùng cho nhãn cột.
export const FY_LABEL = `FY${MONTHS[0].slice(2, 4)}`;
// Cột khả dụng định mức (quota định mức − TH YTD).
export const NHAN_KD_DM = `Khả dụng ${FY_LABEL}`;

export const MONTH_LABELS = [
  'T4', 'T5', 'T6', 'T7', 'T8', 'T9', 'T10', 'T11', 'T12', 'T1', 'T2', 'T3',
];

export let CURRENT_MONTH = '2026-09';
export function setCurrentMonth(m) { CURRENT_MONTH = m; }

export const getCurIdx = () => MONTHS.indexOf(CURRENT_MONTH);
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
  const homNay = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Ho_Chi_Minh', year: 'numeric', month: '2-digit', day: '2-digit',
  }).format(new Date());
  const thangNay = homNay.slice(0, 7);
  return mo < thangNay || (mo === thangNay && Number(homNay.slice(8, 10)) > DEADLINE_DAY);
}

// Quota hết hiệu lực (quá tháng thầu + 3 + hiệu lực − 1): luôn KHÔNG tính vào on hand /
// tổng quota / khả dụng. Cờ này chỉ quyết định có HIỆN riêng phần đó (cột "Hết HL",
// nhãn "hết HL") hay ẩn đi. Tạm ẩn (15/10) vì gây hoang mang cho user.
export const HIEN_HET_HIEU_LUC = false;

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
