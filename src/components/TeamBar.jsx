import { useState, useRef, useEffect, useMemo } from 'react';
import { ChevronDown, TrendingUp, TrendingDown } from './icons.jsx';
import { TEAMS, TEAM_ALL, FY_LABEL, MONTHS, CURRENT_MONTH, duKienThang } from '../config/constants.js';
import { moneyTy3 } from '../lib/format.js';

// Ô chọn năm tài chính ở đầu trang; chỉ hiện khi có từ hai năm.
const NHAN_NAM = { dang_lap: ' · đang lập', da_khoa: ' · đã khoá' };
export function ChonNam({ nams, value, onChange }) {
  if (!nams || nams.length < 2) return null;
  return (
    <select
      aria-label="Năm kế hoạch"
      value={value}
      onChange={(e) => onChange(e.target.value)}
      className="px-2 py-1 text-[13px] font-semibold text-slate-800 border border-slate-300 rounded-md bg-white outline-none focus:border-emerald-400 focus:ring-2 focus:ring-emerald-100"
    >
      {nams.map((n) => (
        <option key={n.fy} value={n.fy}>
          {n.fy + (NHAN_NAM[n.trang_thai] || '')}
        </option>
      ))}
    </select>
  );
}

export function TeamSwitcher({ value, onChange }) {
  const [open, setOpen] = useState(false);
  const boxRef = useRef(null);
  useEffect(() => {
    const onDocClick = (e) => {
      if (boxRef.current && !boxRef.current.contains(e.target)) setOpen(false);
    };
    document.addEventListener('mousedown', onDocClick);
    return () => document.removeEventListener('mousedown', onDocClick);
  }, []);
  const options = [
    { key: '', name: 'Tất cả team' },
    ...Object.keys(TEAMS).map((k) => ({ key: k, name: TEAMS[k].name })),
  ];
  const current = options.find((o) => o.key === value) || options[0];
  return (
    <div
      ref={boxRef}
      style={{ position: 'relative', display: 'inline-block' }}
      className="align-middle"
    >
      <button
        type="button"
        onClick={() => setOpen((o) => !o)}
        className="flex items-center gap-1 px-2 py-1 text-[13px] font-medium border border-slate-200 rounded-md bg-white hover:bg-slate-50 text-slate-700"
      >
        {current.name}
        <ChevronDown size={12} className="text-slate-400" />
      </button>
      {open && (
        <div className="absolute left-0 top-full mt-1 min-w-[140px] bg-white border border-slate-200 rounded-md shadow-lg z-50 py-1 overflow-hidden">
          {options.map((o) => (
            <div
              key={o.key}
              onClick={() => {
                onChange(o.key);
                setOpen(false);
              }}
              className={`px-3 py-1.5 text-[13px] cursor-pointer ${o.key === value ? 'bg-emerald-50 text-emerald-700 font-medium' : 'text-slate-700 hover:bg-slate-50'}`}
            >
              {o.name}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

// Màu vòng tròn và viền trên của từng BU, đi từ màu BU sang màu sáng hơn
const MAU_THE = {
  '': ['#2a78d6', '#1baf7a', '#eda100'],
  chcs: ['#2563eb', '#0fb0d2'],
  cttm: ['#0f9d6b', '#4fd1a1'],
  thnk: ['#e08e00', '#f9c74f'],
};
const VONG = 2 * Math.PI * 42;

// pct = null khi chưa có Dthu dự kiến
function VongTron({ id, pct, mau, masked }) {
  const p = Math.max(0, Math.min(pct || 0, 100)) / 100;
  return (
    <div className="relative w-[106px] h-[106px] shrink-0">
      <svg viewBox="0 0 106 106" className="w-full h-full" aria-hidden="true">
        <defs>
          <linearGradient id={'vong-' + id} x1="1" y1="0" x2="0" y2="1">
            {mau.map((c, i) => <stop key={c} offset={i / (mau.length - 1)} stopColor={c} />)}
          </linearGradient>
        </defs>
        <circle cx="53" cy="53" r="50.5" fill="none" stroke="#e2e8f0" strokeWidth="1" />
        <circle cx="53" cy="53" r="36" fill="none" stroke="#e2e8f0" strokeWidth="1" />
        <circle cx="53" cy="53" r="42" fill="none" stroke="#e2e8f0" strokeWidth="8" />
        {!masked && p > 0 && (
          <circle
            cx="53" cy="53" r="42" fill="none" stroke={`url(#vong-${id})`} strokeWidth="8" strokeLinecap="round"
            strokeDasharray={`${VONG * p} ${VONG}`} transform="rotate(-90 53 53)"
          />
        )}
      </svg>
      <div className="absolute inset-0 flex flex-col items-center justify-center">
        <span className="text-[20px] leading-6 font-bold tabular-nums text-slate-900">{masked ? '**' : pct == null ? '—' : pct + '%'}</span>
        <span className="text-[11px] leading-[14px] text-slate-600">TH {FY_LABEL}</span>
      </div>
    </div>
  );
}

export function TeamSummaryBar({ rows, oopRows, value, onChange }) {
  const realTeams = Object.keys(TEAMS).filter((k) => k !== 'test');
  const teamStats = useMemo(() => {
    const m = {};
    realTeams.forEach((k) => {
      m[k] = { dt: 0, dtUpd: 0, dtYtd: 0, khYtdDt: 0 };
    });
    m[''] = { dt: 0, dtUpd: 0, dtYtd: 0, khYtdDt: 0 };
    const process = (r, isOop) => {
      const bu = r.bu || '';
      const idx = MONTHS.indexOf(r.mo);
      if (idx < 0) return;
      const pr = Number(r.price) || 0;
      const rev = Number(r.rev) || 0;
      const dtActR = Number(r.dtAct) || 0;
      const rawUpd =
        r.revUpd !== undefined && r.revUpd !== '' && r.revUpd !== null
          ? Number(r.revUpd) || 0
          : rev;
      const inYtd = MONTHS[idx] <= CURRENT_MONTH;
      const upd = duKienThang(MONTHS[idx], dtActR, rawUpd * pr);
      const dDt = rev * pr;
      const actDt = dtActR;
      const khDt = rawUpd * pr;
      if (m[bu]) {
        m[bu].dt += dDt;
        m[bu].dtUpd += upd;
        if (inYtd) {
          m[bu].dtYtd += actDt;
          if (!isOop) m[bu].khYtdDt += khDt;
        }
      }
      m[''].dt += dDt;
      m[''].dtUpd += upd;
      if (inYtd) {
        m[''].dtYtd += actDt;
        if (!isOop) m[''].khYtdDt += khDt;
      }
    };
    for (const r of rows) process(r, false);
    for (const r of oopRows) process(r, true);
    return m;
  }, [rows, oopRows]);
  const items = [
    { key: '', label: TEAM_ALL.label, gradient: TEAM_ALL.gradient },
    ...realTeams.map((k) => ({
      key: k,
      label: TEAMS[k].label,
      gradient: TEAMS[k].gradient,
    })),
  ];
  // "191.6tỷ" -> "191.6 tỷ" cho dễ đọc ở cỡ chữ lớn
  const so = (v) => moneyTy3(v).replace(/(tỷ|tr)$/, ' $1');
  return (
    <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-4 gap-2 mb-3">
      {items.map((t) => {
        const s = teamStats[t.key] || { dt: 0, dtUpd: 0, dtYtd: 0, khYtdDt: 0 };
        const pct = s.dtUpd > 0 ? Math.round((s.dtYtd / s.dtUpd) * 100) : null;
        const updPct = s.dt > 0 ? Math.round((s.dtUpd / s.dt) * 100) : 0;
        const active = value === t.key;
        const masked = value !== '' && !active;
        const mau = MAU_THE[t.key] || [t.gradient, t.gradient];
        const coTarget = !masked && s.dt > 0;
        const MuiTen = updPct >= 100 ? TrendingUp : TrendingDown;
        const mauNhan = !coTarget
          ? 'bg-slate-50 border-slate-200 text-slate-500'
          : updPct >= 90
            ? 'bg-emerald-50 border-emerald-200 text-emerald-700'
            : 'bg-rose-50 border-rose-200 text-rose-700';
        return (
          <button
            key={t.key || 'all'}
            type="button"
            onClick={() => onChange(t.key)}
            aria-pressed={active}
            className={`relative overflow-hidden rounded-xl bg-white px-4 pt-3 pb-2.5 text-left shadow-sm transition-shadow hover:shadow-md ${active ? 'ring-2 ring-emerald-500' : 'border border-slate-200 hover:border-slate-300'}`}
          >
            {!masked && (
              <span
                className="absolute inset-x-0 top-0 h-[3px]"
                style={{
                  background: `linear-gradient(90deg, transparent, ${mau.join(', ')}, transparent)`,
                }}
              />
            )}
            <div className="flex items-center gap-2.5 h-[26px]">
              <span
                className="w-[9px] h-[9px] ml-1.5 rounded-full shrink-0"
                style={{
                  background: t.gradient,
                  boxShadow: `0 0 0 3px ${mau[0]}40, 0 0 0 6px ${mau[0]}1a`,
                }}
              />
              <span className="text-[15px] font-semibold text-slate-900 whitespace-nowrap">
                {t.label}
              </span>
              <span
                title="Dthu dự kiến / Target đầu năm"
                className={`ml-auto inline-flex items-center gap-1 h-[26px] px-2.5 rounded-full border text-[12.5px] font-semibold tabular-nums whitespace-nowrap ${mauNhan}`}
              >
                {coTarget && <MuiTen size={14} />}
                {masked ? '**' : s.dt > 0 ? updPct + '%' : '—'} Target
              </span>
            </div>
            <div className="flex items-center gap-4 mt-1.5">
              <div className="flex-1 min-w-0">
                <div className="text-[28px] leading-8 font-bold tabular-nums tracking-tight text-slate-900 whitespace-nowrap">
                  {masked ? '**' : so(s.dtUpd)}
                </div>
                <div className="text-[12px] leading-4 text-slate-600">Dthu dự kiến</div>
                <div className="border-t border-slate-200 my-1.5" />
                <div className="text-[16px] leading-5 font-semibold tabular-nums text-slate-900 whitespace-nowrap">
                  {masked ? '**' : so(s.dt)}
                </div>
                <div className="text-[12px] leading-4 text-slate-600">Target đầu năm</div>
              </div>
              <VongTron id={t.key || 'all'} pct={pct} mau={mau} masked={masked} />
            </div>
          </button>
        );
      })}
    </div>
  );
}
