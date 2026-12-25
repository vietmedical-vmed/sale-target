import React from 'react';
import { ChevronDown, ChevronRight, Plus, RefreshCw, Trash2 } from './icons.jsx';
import { LoaiBvTag } from './LoaiBvTag.jsx';
import { fmtInt, moneyTy3 } from '../lib/format.js';
import { fmtThang } from '../lib/audit.js';

export const TRANG_THAI = {
  ok: { dot: 'bg-emerald-500', label: 'Khớp', cls: 'text-emerald-700' },
  diff: { dot: 'bg-amber-500', label: 'Lệch', cls: 'text-amber-700' },
  noplan: { dot: 'bg-slate-300', label: 'Chưa có KH', cls: 'text-slate-500' },
  missing: { dot: 'bg-red-400', label: 'Thiếu khai báo', cls: 'text-red-600' },
};

// Trạng thái cần xử lý hiện ngay ở hàng bệnh viện, không phải mở ra mới thấy.
const CAN_XU_LY = ['diff', 'missing'];

// Khoảng hiệu lực của khai báo: "T4/26 – T3/27", hoặc "từ T4/26" khi không thời hạn.
const hieuLuc = (d) =>
  d.denThang ? `${fmtThang(d.tuThang)} – ${fmtThang(d.denThang)}` : `từ ${fmtThang(d.tuThang)}`;

function DongNhom({ d, ctx }) {
  const { edits, canEdit, busy, psOptions, psLa, chongLan, onEdit, onApDung, onKhaiBao, onXoa } = ctx;
  const dirty = !d.virtual && !!edits[d.id];
  const st = TRANG_THAI[d.status] || TRANG_THAI.noplan;
  const nut = 'p-1 rounded text-slate-400 disabled:opacity-50 ';
  return (
    <div
      className={
        'grid grid-cols-[minmax(0,1fr)_120px] sm:grid-cols-[minmax(0,1fr)_minmax(110px,170px)_104px_52px] items-center gap-2 pl-10 pr-3 py-1 border-t border-slate-100 text-[12px] ' +
        (dirty ? 'bg-amber-50' : d.virtual ? 'bg-red-50/40' : 'bg-slate-50/60')
      }
    >
      <div className="min-w-0 flex items-center gap-1.5">
        <div className="min-w-0 leading-tight">
          <div className="truncate text-slate-700" title={d.grp}>
            {d.grp}
          </div>
          {!d.virtual && d.tuThang && (
            <div className="text-[11px] text-slate-500 tabular-nums" title="Khoảng hiệu lực">
              {hieuLuc(d)}
            </div>
          )}
        </div>
        {chongLan(d) && (
          <span
            title="Nhóm này có nhiều PS phụ trách cùng một thời gian"
            className="shrink-0 px-1 rounded bg-amber-100 text-amber-800 text-[10px] font-medium"
          >
            Chồng lấn
          </span>
        )}
      </div>
      <div className="flex items-center gap-1 min-w-0">
        {canEdit && !d.virtual ? (
          <select
            value={d.ps}
            onChange={(e) => onEdit(d.id, e.target.value)}
            aria-label={`PS phụ trách ${d.grp}`}
            title="Đổi PS. Chọn áp dụng từ tháng nào ở cạnh nút Lưu."
            className={
              'w-full min-w-0 px-1.5 py-1 text-[12px] border rounded bg-white outline-none focus:border-emerald-500 ' +
              (dirty ? 'border-amber-400' : 'border-slate-200')
            }
          >
            {psOptions.map((p) => (
              <option key={p} value={p}>
                {p}
              </option>
            ))}
            {!psOptions.includes(d.ps) && <option value={d.ps}>{d.ps}</option>}
          </select>
        ) : (
          <span className="truncate">{d.ps}</span>
        )}
        {psLa(d.ps) && (
          <span
            title="PS không có trong dm_ps, hoá đơn sẽ không khớp kế hoạch."
            className="shrink-0 px-1 rounded bg-red-100 text-red-700 text-[10px] font-bold cursor-help"
          >
            !
          </span>
        )}
      </div>
      <div
        className="flex items-center gap-1.5 min-w-0"
        title={d.status === 'diff' ? 'PS trong kế hoạch: ' + d.planPs.join(', ') : st.label}
      >
        <span className={'w-2 h-2 rounded-full shrink-0 ' + st.dot} />
        <span className={'text-[11px] font-medium truncate ' + st.cls}>{st.label}</span>
      </div>
      <div className="flex justify-end">
        {canEdit && d.status === 'diff' && (
          <button
            type="button"
            onClick={() => onApDung(d)}
            disabled={busy}
            title="Áp dụng PS này vào kế hoạch, trong khoảng hiệu lực"
            className={nut + 'hover:text-blue-600 hover:bg-blue-50'}
          >
            <RefreshCw size={13} />
          </button>
        )}
        {canEdit &&
          (d.virtual ? (
            <button
              type="button"
              onClick={() => onKhaiBao(d)}
              disabled={busy}
              title="Khai báo địa bàn này"
              className={nut + 'hover:text-emerald-600 hover:bg-emerald-50'}
            >
              <Plus size={13} />
            </button>
          ) : (
            <button
              type="button"
              onClick={() => onXoa(d)}
              disabled={busy}
              title="Xoá khai báo"
              className={nut + 'hover:text-red-600 hover:bg-red-50'}
            >
              <Trash2 size={13} />
            </button>
          ))}
      </div>
    </div>
  );
}

function HangBenhVien({ k, ctx }) {
  const { chon, dangMo, onChon, onMoKh, loaiBvCua } = ctx;
  const mo = dangMo(k.key);
  const duocChon = chon === k.key;
  const dem = {};
  k.dong.forEach((d) => {
    dem[d.status] = (dem[d.status] || 0) + 1;
  });
  return (
    <div data-kh={k.key} className="border-t border-slate-100">
      <div
        className={
          'flex items-center border-l-[3px] ' +
          (duocChon ? 'bg-emerald-50 border-emerald-500' : 'border-transparent hover:bg-slate-50')
        }
      >
        <button
          type="button"
          onClick={() => onMoKh(k.key, !mo)}
          aria-expanded={mo}
          aria-label={(mo ? 'Thu gọn ' : 'Mở ') + k.ten}
          className="p-2 text-slate-400 hover:text-slate-700"
        >
          {mo ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
        </button>
        <button
          type="button"
          onClick={() => onChon(k.key)}
          aria-pressed={duocChon}
          className="flex-1 min-w-0 flex items-center gap-2 py-2 pr-3 text-left"
        >
          <span className="font-mono text-[11px] text-slate-500 shrink-0 w-14">
            {k.custId || '—'}
          </span>
          <span
            title={k.ten}
            className={
              'text-[13px] truncate ' +
              (duocChon ? 'font-semibold text-emerald-900' : 'text-slate-800')
            }
          >
            {k.ten}
          </span>
          <LoaiBvTag loaiBv={loaiBvCua(k.custId)} />
          <span className="flex-1" />
          {CAN_XU_LY.filter((s) => dem[s]).map((s) => (
            <span
              key={s}
              title={`${dem[s]} nhóm: ${TRANG_THAI[s].label}`}
              className={'shrink-0 inline-flex items-center gap-1 text-[11px] ' + TRANG_THAI[s].cls}
            >
              <span className={'w-2 h-2 rounded-full ' + TRANG_THAI[s].dot} />
              {dem[s]}
            </span>
          ))}
          <span className="hidden sm:inline shrink-0 text-[11.5px] text-slate-500 whitespace-nowrap">
            {new Set(k.dong.map((d) => d.grp)).size} nhóm
          </span>
          <span className="shrink-0 w-16 text-right text-[12px] tabular-nums text-slate-700">
            {moneyTy3(k.dt)}
          </span>
        </button>
      </div>
      {mo && k.dong.map((d) => <DongNhom key={d.id} d={d} ctx={ctx} />)}
    </div>
  );
}

// Cây cấu hình: thẻ Miền → bệnh viện → nhóm sản phẩm.
export function DiaBanCay({ cay, mienDong, onMoMien, ctx }) {
  return (
    <div className="space-y-2.5">
      {cay.map((m) => {
        const mo = !mienDong.has(m.mien);
        return (
          <section key={m.mien} className="bg-white rounded-lg border border-slate-200">
            <button
              type="button"
              onClick={() => onMoMien(m.mien)}
              aria-expanded={mo}
              className={
                'sticky top-0 z-10 w-full flex items-center gap-2 px-2 py-2.5 bg-slate-100 hover:bg-slate-200 text-left ' +
                (mo ? 'rounded-t-lg' : 'rounded-lg')
              }
            >
              <span className="text-slate-500">
                {mo ? <ChevronDown size={16} /> : <ChevronRight size={16} />}
              </span>
              <span className="text-[14px] font-semibold text-slate-800">{m.mien}</span>
              <span className="text-[12px] text-slate-500">
                {fmtInt(m.kh.length)} bệnh viện · {fmtInt(m.soDong)} khai báo
              </span>
              <span className="flex-1" />
              <span className="pr-1 text-[13px] font-semibold tabular-nums text-slate-800">
                {moneyTy3(m.dt)}
              </span>
            </button>
            {mo && m.kh.map((k) => <HangBenhVien key={k.key} k={k} ctx={ctx} />)}
          </section>
        );
      })}
    </div>
  );
}
