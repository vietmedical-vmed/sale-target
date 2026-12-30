import { MASK_MONEY } from '../config/constants.js';
import { fmtTy3, moneyTy3 } from '../lib/format.js';

// 5 cột số dùng chung cho dòng khách hàng và dòng nhóm SP ở tab Chi tiết kế hoạch.
// Tên cột chỉ ghi một lần ở đầu danh sách (NhanCot), nên bề rộng hai bên phải bằng nhau.
const COT = ['Target', 'Dự kiến', 'Chênh lệch', 'KH còn lại', 'Khả dụng'];
const O = 'w-[84px] shrink-0 text-right';

export function NhanCot() {
  return COT.map((t) => (
    <span key={t} className={`${O} text-[12px] font-semibold text-slate-700`}>
      {t}
    </span>
  ));
}

export function CotSo({ dt, dtUpd, conLai, khaDung }) {
  const chenh = dtUpd - dt;
  const o = `${O} text-[13px] font-semibold tabular-nums`;
  const mauChenh = chenh > 0 ? 'text-emerald-700' : chenh < 0 ? 'text-red-600' : 'text-slate-500';
  const mauKhaDung =
    khaDung > 0 ? 'text-orange-600' : khaDung < 0 ? 'text-red-600' : 'text-slate-500';
  return (
    <div className="hidden md:flex shrink-0 items-center">
      <span className={`${o} text-slate-700`}>{moneyTy3(dt)}</span>
      <span className={`${o} text-blue-700`}>{moneyTy3(dtUpd)}</span>
      <span className={`${o} ${mauChenh}`}>
        {chenh === 0 ? '—' : MASK_MONEY ? '•••' : (chenh > 0 ? '+' : '') + fmtTy3(chenh)}
      </span>
      <span className={`${o} text-slate-700`}>{moneyTy3(conLai)}</span>
      <span className={`${o} ${mauKhaDung}`}>{moneyTy3(khaDung)}</span>
    </div>
  );
}
