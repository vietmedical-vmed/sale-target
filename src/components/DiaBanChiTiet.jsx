import React, { useEffect, useState } from 'react';
import { Plus, XIcon } from './icons.jsx';
import { api } from '../api/client.js';
import { LoaiBvTag } from './LoaiBvTag.jsx';
import { TRANG_THAI } from './DiaBanCay.jsx';
import { CURRENT_MONTH, FY_LABEL, MONTHS, MONTH_LABELS } from '../config/constants.js';
import { moneyTy3 } from '../lib/format.js';

// Địa chỉ, loại hình… chỉ tải khi mở thẻ, rồi giữ lại cho lần xem sau trong phiên.
const nhoTam = new Map();

function useThongTinKh(custId) {
  const [tt, setTt] = useState({ custId: '', data: null, loi: false });
  useEffect(() => {
    if (!custId || nhoTam.has(custId)) return;
    let huy = false;
    api('getThongTinKh', { custId })
      .then((r) => {
        nhoTam.set(custId, r.kh || {});
        if (!huy) setTt({ custId, data: r.kh || {}, loi: false });
      })
      .catch(() => {
        if (!huy) setTt({ custId, data: null, loi: true });
      });
    return () => {
      huy = true;
    };
  }, [custId]);
  if (!custId) return { data: {}, tai: false, loi: false };
  if (nhoTam.has(custId)) return { data: nhoTam.get(custId), tai: false, loi: false };
  const dung = tt.custId === custId;
  return { data: (dung && tt.data) || {}, tai: !dung, loi: dung && tt.loi };
}

const phanTram = (a, b) => (b > 0 ? Math.round((a / b) * 100) + '%' : '—');

function Dong({ nhan, children }) {
  return (
    <div className="grid grid-cols-[116px_minmax(0,1fr)] gap-3 py-1.5 text-[13px]">
      <dt className="text-slate-500">{nhan}</dt>
      <dd className="text-slate-800 break-words">{children}</dd>
    </div>
  );
}

function OSo({ nhan, giaTri, phu }) {
  return (
    <div className="px-3 py-2.5 bg-white">
      <div className="text-[11.5px] text-slate-500">{nhan}</div>
      <div className="mt-0.5 text-[17px] font-semibold text-slate-900 tabular-nums">{giaTri}</div>
      {phu && <div className="text-[11.5px] text-slate-500">{phu}</div>}
    </div>
  );
}

// Thực hiện theo tháng (cột) so với KH update (vạch). Rê chuột hoặc Tab để đọc số.
function CotThang({ th, kh }) {
  const [xem, setXem] = useState(-1);
  const max = Math.max(...th, ...kh, 1);
  const i = xem >= 0 ? xem : MONTHS.indexOf(CURRENT_MONTH);
  const cao = (v) => (v > 0 ? Math.max((v / max) * 100, 2) : 0) + '%';
  return (
    <div>
      <div className="flex flex-wrap items-center gap-x-4 gap-y-1 text-[11.5px] text-slate-600 mb-2">
        <span className="inline-flex items-center gap-1.5">
          <span className="w-2.5 h-2.5 rounded-sm bg-[#2a78d6]" />
          Thực hiện
        </span>
        <span className="inline-flex items-center gap-1.5">
          <span className="w-3 h-0.5 bg-slate-700" />
          KH update
        </span>
        {i >= 0 && (
          <span className="ml-auto tabular-nums text-slate-700" aria-live="polite">
            <b className="font-semibold">{MONTH_LABELS[i]}</b>: {moneyTy3(th[i])} / {moneyTy3(kh[i])}
          </span>
        )}
      </div>
      <div className="flex h-24 border-b border-slate-300" onMouseLeave={() => setXem(-1)}>
        {MONTHS.map((mo, j) => (
          <div
            key={mo}
            tabIndex={0}
            role="img"
            aria-label={`${MONTH_LABELS[j]}: thực hiện ${moneyTy3(th[j])}, KH update ${moneyTy3(kh[j])}`}
            onMouseEnter={() => setXem(j)}
            onFocus={() => setXem(j)}
            onBlur={() => setXem(-1)}
            className={'relative flex-1 outline-none ' + (xem === j ? 'bg-slate-100' : '')}
          >
            <div
              className="absolute bottom-0 inset-x-[22%] rounded-t bg-[#2a78d6]"
              style={{ height: cao(th[j]) }}
            />
            {kh[j] > 0 && (
              <div
                className="absolute inset-x-[10%] h-0.5 bg-slate-700"
                style={{ bottom: `calc(${cao(kh[j])} - 1px)` }}
              />
            )}
          </div>
        ))}
      </div>
      <div className="flex mt-1">
        {MONTHS.map((mo, j) => (
          <div
            key={mo}
            className={
              'flex-1 text-center text-[10.5px] ' +
              (mo === CURRENT_MONTH ? 'font-semibold text-slate-900' : 'text-slate-500')
            }
          >
            {MONTH_LABELS[j]}
          </div>
        ))}
      </div>
    </div>
  );
}

const DT_RONG = { thYtd: 0, khYtd: 0, target: 0, duKien: 0 };

// Gộp khai báo + doanh thu theo nhóm SP. Nhóm chỉ có doanh thu mà không khai báo vẫn hiện.
function gopNhom(dong, dt) {
  const m = new Map();
  const lay = (grp) => {
    if (!m.has(grp)) m.set(grp, { grp, ps: [], tt: '', ...DT_RONG });
    return m.get(grp);
  };
  dong.forEach((d) => {
    const g = lay(d.grp);
    if (!g.ps.includes(d.ps)) g.ps.push(d.ps);
    if (!g.tt || d.status === 'diff' || d.status === 'missing') g.tt = d.status;
  });
  if (dt)
    dt.nhom.forEach((v, grp) => {
      Object.assign(lay(grp), v);
    });
  return Array.from(m.values())
    .filter((g) => g.tt || g.thYtd || g.khYtd || g.duKien)
    .sort((a, b) => b.thYtd - a.thYtd || a.grp.localeCompare(b.grp, 'vi'));
}

// Thẻ thông tin chi tiết của bệnh viện đang chọn ở cây địa bàn.
//   kh: { key, custId, cust, ten, mien }; dong: mọi khai báo của KH (không theo bộ lọc)
//   dt: phần tử của doanhThuTheoKh, undefined khi KH chưa có kế hoạch lẫn thực hiện
export function DiaBanChiTiet({ kh, loaiBv, dong, dt, chiNhanh, onDong, onThem }) {
  const { data, tai, loi } = useThongTinKh(kh ? kh.custId : '');
  if (!kh)
    return (
      <div className="h-full min-h-[220px] flex items-center justify-center px-8 text-center text-[13px] text-slate-500">
        Bấm vào một bệnh viện để xem mã, địa chỉ, nhóm sản phẩm và doanh thu {FY_LABEL}.
      </div>
    );
  const nhom = gopNhom(dong, dt);
  const psList = Array.from(new Set(dong.map((d) => d.ps).filter(Boolean))).sort();
  const tuXa = (v) => (tai ? 'Đang tải…' : loi ? 'Chưa tải được' : v || 'Chưa có');
  const t = dt || DT_RONG;
  const th = 'px-2 py-1.5 text-[11px] font-medium text-slate-500 whitespace-nowrap';
  return (
    <div>
      <div className="sticky top-0 z-10 bg-white flex items-start gap-2 px-4 py-3 border-b border-slate-200">
        <div className="min-w-0 flex-1">
          <h3 className="text-[15px] font-semibold text-slate-900 leading-snug">{kh.ten}</h3>
          <div className="mt-1 flex items-center gap-2">
            <span className="font-mono text-[12px] text-slate-600">{kh.custId || 'Chưa có mã'}</span>
            <LoaiBvTag loaiBv={loaiBv} />
          </div>
        </div>
        <button
          type="button"
          onClick={onDong}
          aria-label="Đóng thẻ chi tiết"
          className="p-1 text-slate-400 hover:text-slate-700 hover:bg-slate-100 rounded"
        >
          <XIcon size={16} />
        </button>
      </div>

      <dl className="px-4 py-2 divide-y divide-slate-100">
        <Dong nhan="Mã bệnh viện">
          <span className="font-mono">{kh.custId || 'Chưa có'}</span>
        </Dong>
        <Dong nhan="Tên đầy đủ">{kh.cust}</Dong>
        <Dong nhan="Công / Tư">{loaiBv || 'Chưa phân loại'}</Dong>
        <Dong nhan="Loại khách hàng">{tuXa(data.loaiKh)}</Dong>
        <Dong nhan="Địa chỉ">{tuXa(data.diaChi)}</Dong>
        <Dong nhan="Miền">
          {kh.mien || 'Chưa rõ'}
          {data.mien && kh.mien && data.mien !== kh.mien && (
            <span className="block text-[12px] text-amber-700">
              Danh mục khách hàng ghi {data.mien}
            </span>
          )}
        </Dong>
        <Dong nhan="PS phụ trách">{psList.join(', ') || 'Chưa có'}</Dong>
        {chiNhanh.length > 0 && (
          <Dong nhan="Chi nhánh gộp">
            {chiNhanh.map((c) => (
              <span key={c.custId} className="block">
                <span className="font-mono text-[12px] text-slate-500">{c.custId}</span> {c.ten}
              </span>
            ))}
          </Dong>
        )}
      </dl>

      <div className="px-4 pt-2 pb-4">
        <h4 className="text-[13px] font-semibold text-slate-800 mb-2">Doanh thu {FY_LABEL}</h4>
        <div className="grid grid-cols-2 gap-px bg-slate-200 border border-slate-200 rounded-md overflow-hidden mb-4">
          <OSo
            nhan="Thực hiện YTD"
            giaTri={moneyTy3(t.thYtd)}
            phu={`${phanTram(t.thYtd, t.khYtd)} KH update`}
          />
          <OSo nhan="KH update YTD" giaTri={moneyTy3(t.khYtd)} />
          <OSo
            nhan="Dự kiến cả năm"
            giaTri={moneyTy3(t.duKien)}
            phu={`${phanTram(t.duKien, t.target)} target`}
          />
          <OSo nhan="Target đầu năm" giaTri={moneyTy3(t.target)} />
        </div>
        {dt ? (
          <CotThang th={dt.thThang} kh={dt.khThang} />
        ) : (
          <p className="text-[12.5px] text-slate-500">
            Bệnh viện này chưa có kế hoạch hay doanh thu trong {FY_LABEL}.
          </p>
        )}
      </div>

      <div className="px-4 pb-4">
        <div className="flex items-center mb-1.5">
          <h4 className="text-[13px] font-semibold text-slate-800">
            Nhóm sản phẩm kinh doanh ({nhom.length})
          </h4>
          {onThem && (
            <button
              type="button"
              onClick={onThem}
              className="ml-auto inline-flex items-center gap-1 px-2 py-1 text-[12px] font-medium text-emerald-700 hover:bg-emerald-50 rounded-md"
            >
              <Plus size={13} />
              Thêm nhóm
            </button>
          )}
        </div>
        <div className="border border-slate-200 rounded-md overflow-x-auto">
          <table className="w-full text-[12px]">
            <thead className="bg-slate-50">
              <tr>
                <th className={th}>Nhóm SP</th>
                <th className={th}>PS</th>
                <th className={th}>TH YTD</th>
                <th className={th}>% KH</th>
                <th className={th}>Dự kiến năm</th>
              </tr>
            </thead>
            <tbody>
              {nhom.map((g) => (
                <tr key={g.grp} className="border-t border-slate-100">
                  <td className="px-2 py-1.5 text-slate-800">
                    {g.grp}
                    {(!g.tt || g.tt === 'missing') && (
                      <span className={'block text-[11px] ' + TRANG_THAI.missing.cls}>
                        Chưa khai báo địa bàn
                      </span>
                    )}
                  </td>
                  <td className="px-2 py-1.5 text-slate-700">{g.ps.join(', ') || '—'}</td>
                  <td className="px-2 py-1.5 text-right tabular-nums">{moneyTy3(g.thYtd)}</td>
                  <td className="px-2 py-1.5 text-right tabular-nums">{phanTram(g.thYtd, g.khYtd)}</td>
                  <td className="px-2 py-1.5 text-right tabular-nums">{moneyTy3(g.duKien)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
}
