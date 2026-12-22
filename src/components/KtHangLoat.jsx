import { useState, useEffect, useMemo, useRef } from 'react';
import { Loader2, AlertCircle } from './icons.jsx';
import { Modal } from './Modal.jsx';
import { api } from '../api/client.js';
import { fmtInt, moneyTy3 } from '../lib/format.js';
import { LOAI_DOT, deXuatHangLoat, loiThaoTacHd, chiaLo } from '../lib/kiemTraThau.js';

const LO_DOC = 300; // khoá / lần đọc
const LO_GHI = 25; // dòng / lần ghi: mỗi lần gọi server chạy ≈5–10 giây
const HIEN = 200;
const so = (v) => (v ? fmtInt(v) : '0'); // fmtInt(0) ra dấu chấm, chỉ hợp trong ô bảng

// Xử lý hàng loạt bước quota ↔ hợp đồng: lập đề xuất cho các việc đã chọn, người dùng xem và bỏ
// chọn dòng không muốn, rồi ghi theo lô. Mỗi dòng độc lập: dòng lỗi không ảnh hưởng dòng khác.
export function KtHangLoatModal({ viecs, onClose, onXong }) {
  const [kq, setKq] = useState(null); // { dong, boQua }
  const [loi, setLoi] = useState('');
  const [chon, setChon] = useState(() => new Set());
  const [tab, setTab] = useState('san_sang');
  const [hien, setHien] = useState(HIEN);
  const [chay, setChay] = useState(null); // { xong, tong }
  const [ketQua, setKetQua] = useState(null); // Map id → { ok, loi, ... }
  const [canhBao, setCanhBao] = useState('');
  const dung = useRef(false);

  useEffect(() => {
    let huy = false;
    (async () => {
      const m = new Map();
      for (const v of viecs) m.set(v.row.kh + '|' + v.row.khoa, { kh: v.row.kh, khoa: v.row.khoa });
      const duLieu = new Map();
      for (const lo of chiaLo([...m.values()], LO_DOC)) {
        const r = await api('ktDuLieuHangLoat', { khoa: lo });
        if (huy) return;
        for (const x of r.rows || []) duLieu.set(x.kh + '|' + x.khoa, x);
      }
      const d = deXuatHangLoat(viecs, duLieu);
      setKq(d);
      setChon(new Set(d.dong.filter((x) => !x.canXem.length).map((x) => x.id)));
      setTab(d.dong.some((x) => !x.canXem.length) ? 'san_sang' : d.dong.length ? 'can_xem' : 'bo_qua');
    })().catch((e) => !huy && setLoi('Lập đề xuất thất bại: ' + e.message));
    return () => {
      huy = true;
    };
  }, [viecs]);

  const nhom = useMemo(() => {
    const dong = kq ? kq.dong : [];
    return {
      san_sang: dong.filter((x) => !x.canXem.length),
      can_xem: dong.filter((x) => x.canXem.length),
      loi: ketQua ? dong.filter((x) => ketQua.get(x.id) && !ketQua.get(x.id).ok) : [],
    };
  }, [kq, ketQua]);
  const dsChon = useMemo(
    () => (kq ? kq.dong.filter((x) => chon.has(x.id) && !(ketQua && ketQua.get(x.id)?.ok)) : []),
    [kq, chon, ketQua],
  );
  const tong = (viec) => dsChon.filter((x) => x.viec === viec).reduce((s, x) => s + x.giaTri, 0);
  const dem = (viec) => dsChon.filter((x) => x.viec === viec).length;
  const dangChay = !!chay;

  const ghi = async () => {
    const ds = dsChon;
    if (
      !confirm(
        `Ghi ${fmtInt(ds.length)} dòng?\n\n` +
          (dem('them') ? `• Thêm quota: ${fmtInt(dem('them'))} dòng, tổng quota tăng ${moneyTy3(tong('them'))}\n` : '') +
          (dem('chuyen') ? `• Đổi loại: ${fmtInt(dem('chuyen'))} dòng, ${moneyTy3(tong('chuyen'))}, tổng quota giữ nguyên\n` : '') +
          '\nKế hoạch không đổi. App không có nút hoàn tác cho cả lô.',
      )
    )
      return;
    dung.current = false;
    setLoi('');
    setCanhBao('');
    setChay({ xong: 0, tong: ds.length });
    const m = new Map(ketQua || []);
    const guiLo = async (lo) => {
      const r = await api('ktGhiHangLoat', { viec: lo.map((x) => ({ ...x.payload, id: x.id })) });
      for (const x of r.rows || []) m.set(x.id, x.ok ? x : { ok: false, loi: loiThaoTacHd(x.loi) });
    };
    let xong = 0;
    let matKetNoi = '';
    for (const lo of chiaLo(ds, LO_GHI)) {
      if (dung.current || matKetNoi) break;
      try {
        await guiLo(lo);
      } catch (e) {
        // Chỉ lỗi khoá SP sai mới chắc chắn cả lô chưa ghi → gửi lại từng dòng để tách dòng lỗi.
        // Lỗi khác (mất mạng, quá giờ) không rõ server đã ghi chưa → dừng, để đối chiếu lại.
        if (!String(e.message).startsWith('quota_khong_khop_khoa')) {
          matKetNoi = e.message;
        } else {
          for (const x of lo) {
            try {
              await guiLo([x]);
            } catch (e1) {
              m.set(x.id, { ok: false, loi: loiThaoTacHd(e1.message) });
            }
          }
        }
      }
      if (!matKetNoi) xong += lo.length;
      setChay({ xong, tong: ds.length });
      setKetQua(new Map(m));
    }
    if (matKetNoi)
      setLoi(`Dừng ở dòng ${fmtInt(xong + 1)}: ${matKetNoi}. Lô đang gửi có thể đã ghi; đóng cửa sổ, chờ đối chiếu tải lại rồi chọn lại.`);
    try {
      await api('ktGhiHangLoat', { viec: [], ketThuc: true });
    } catch (e) {
      setCanhBao(`Đã ghi quota nhưng chưa gắn lại liên kết HĐ (${e.message}). Job đêm sẽ tự gắn.`);
    }
    try {
      await onXong();
    } catch (e) {
      setCanhBao(`Đã ghi quota nhưng chưa tải lại được số liệu (${e.message}). Bấm "Tải lại".`);
    }
    setChay(null);
    if ([...m.values()].some((x) => !x.ok)) setTab('loi');
  };

  const nOk = ketQua ? [...ketQua.values()].filter((x) => x.ok).length : 0;
  const hetQuota = useMemo(() => {
    if (!ketQua || !kq) return [];
    const s = new Set();
    for (const x of kq.dong) {
      const k = ketQua.get(x.id);
      if (k && k.ok && k.dotNguonHetQuota) s.add(`${x.kh} · ${x.nhom} · ${x.ps} · ${LOAI_DOT[k.loaiNguon]} đợt ${k.dotNguon}`);
    }
    return [...s];
  }, [ketQua, kq]);

  const tabs = [
    ['san_sang', 'Sẵn sàng', nhom.san_sang.length],
    ['can_xem', 'Cần xem lại', nhom.can_xem.length],
    ['bo_qua', 'Không làm được', kq ? kq.boQua.length : 0],
    ...(nhom.loi.length ? [['loi', 'Ghi lỗi', nhom.loi.length]] : []),
  ];
  const ds = tab === 'bo_qua' ? (kq ? kq.boQua : []) : nhom[tab] || [];
  const conGhi = tab === 'bo_qua' ? [] : ds.filter((x) => !ketQua?.get(x.id)?.ok);
  const tatCa = conGhi.length > 0 && conGhi.every((x) => chon.has(x.id));
  const doi = (ids, on) =>
    setChon((p) => {
      const s = new Set(p);
      for (const i of ids) on ? s.add(i) : s.delete(i);
      return s;
    });
  const th = 'px-2 py-1.5 font-semibold text-slate-600 text-left whitespace-nowrap bg-slate-50';
  const td = 'px-2 py-1 align-top';
  return (
    <Modal open onClose={dangChay ? () => {} : onClose} title={`Xử lý hàng loạt · ${fmtInt(viecs.length)} việc`} width={1200}>
      <div className="p-4 space-y-3 text-[12px]">
        {loi && (
          <div className="flex items-center gap-1.5 text-red-600">
            <AlertCircle size={13} /> {loi}
          </div>
        )}
        {canhBao && <div className="text-amber-700">{canhBao}</div>}
        {!kq && !loi && (
          <div className="flex items-center gap-2 text-slate-400">
            <Loader2 size={14} className="animate-spin" /> Đang lập đề xuất…
          </div>
        )}
        {kq && (
          <>
            <div className="text-slate-500">
              “Sẵn sàng” được chọn sẵn. “Cần xem lại” chỉ ghi khi bạn tự chọn. Đợt đích là đợt đã gắn đúng HĐ; chưa có thì tạo
              theo tháng ký và hạn HĐ. Muốn đổi SL, giá hay PS thì mở từng việc trong danh sách.
            </div>
            <div className="flex items-center gap-1.5 flex-wrap">
              {tabs.map(([k, label, n]) => (
                <button
                  key={k}
                  onClick={() => {
                    setTab(k);
                    setHien(HIEN);
                  }}
                  className={`px-2.5 py-1 rounded-md border ${tab === k ? 'border-emerald-500 ring-2 ring-emerald-100 text-emerald-800 bg-emerald-50' : 'border-slate-200 text-slate-600 hover:bg-slate-50'}`}
                >
                  {label} {so(n)}
                </button>
              ))}
              {ketQua && <span className="ml-2 text-emerald-700">Đã ghi {so(nOk)} dòng</span>}
            </div>
            {hetQuota.length > 0 && (
              <details className="text-slate-600">
                <summary className="cursor-pointer">{hetQuota.length} đợt nguồn không còn quota (admin xoá đợt trong bảng nhập quota nếu không dùng)</summary>
                <ul className="mt-1 max-h-28 overflow-y-auto">
                  {hetQuota.map((x) => (
                    <li key={x}>{x}</li>
                  ))}
                </ul>
              </details>
            )}
            <div className="border border-slate-200 rounded overflow-auto max-h-[52vh]">
              <table className="w-full">
                <thead className="sticky top-0">
                  {tab === 'bo_qua' ? (
                    <tr>
                      <th className={th}>Khách hàng</th>
                      <th className={th}>Sản phẩm</th>
                      <th className={th}>Lý do</th>
                    </tr>
                  ) : (
                    <tr>
                      <th className={th}>
                        <input type="checkbox" checked={tatCa} disabled={dangChay || !conGhi.length} onChange={() => doi(conGhi.map((x) => x.id), !tatCa)} title="Chọn cả thẻ này" />
                      </th>
                      <th className={th}>Khách hàng</th>
                      <th className={th}>PS · nhóm SP</th>
                      <th className={th}>Sản phẩm</th>
                      <th className={th}>Thao tác</th>
                      <th className={`${th} text-right`}>SL</th>
                      <th className={`${th} text-right`}>Đơn giá</th>
                      <th className={th}>HĐ</th>
                      <th className={th}>{tab === 'loi' ? 'Lỗi' : 'Ghi chú'}</th>
                    </tr>
                  )}
                </thead>
                <tbody>
                  {ds.length === 0 && (
                    <tr>
                      <td colSpan={9} className="px-2 py-6 text-center text-slate-400">
                        Không có dòng nào
                      </td>
                    </tr>
                  )}
                  {ds.slice(0, hien).map((x) => {
                    if (tab === 'bo_qua')
                      return (
                        <tr key={x.id} className="border-t border-slate-100">
                          <td className={td}>
                            {x.tenKh} <span className="text-slate-400">{x.kh}</span>
                          </td>
                          <td className={td}>{x.sp}</td>
                          <td className={`${td} text-slate-600`}>{x.lyDo}</td>
                        </tr>
                      );
                    const k = ketQua && ketQua.get(x.id);
                    return (
                      <tr key={x.id} className={`border-t border-slate-100 ${k && k.ok ? 'text-slate-400' : 'text-slate-700'}`}>
                        <td className={td}>
                          <input type="checkbox" checked={chon.has(x.id)} disabled={dangChay || !!(k && k.ok)} onChange={() => doi([x.id], !chon.has(x.id))} />
                        </td>
                        <td className={td}>
                          <div>{x.tenKh}</div>
                          <div className="text-[10px] text-slate-400">{x.kh}</div>
                        </td>
                        <td className={td}>
                          <div>{x.ps}</div>
                          <div className="text-[10px] text-slate-400">{x.nhom}</div>
                        </td>
                        <td className={td}>{x.sp}</td>
                        <td className={`${td} whitespace-nowrap`}>
                          {x.viec === 'them' ? `Thêm vào ${LOAI_DOT[x.loai].toLowerCase()}` : `${x.tu} → ${LOAI_DOT[x.loai].toLowerCase()}`}
                        </td>
                        <td className={`${td} text-right tabular-nums`}>{fmtInt(x.sl)}</td>
                        <td className={`${td} text-right tabular-nums`}>{fmtInt(x.donGia)}</td>
                        <td className={`${td} whitespace-nowrap`}>
                          <div>{x.soHd}</div>
                          <div className="text-[10px] text-slate-400">
                            ký {x.ngayKy} · hạn {x.thoiHan}
                          </div>
                        </td>
                        <td className={`${td} max-w-[260px]`}>
                          {k && k.ok ? (
                            <span className="text-emerald-700">
                              Đã ghi vào đợt {k.dot}
                              {k.taoDotMoi ? ' (đợt mới)' : ''}
                            </span>
                          ) : k ? (
                            <span className="text-red-600">{k.loi}</span>
                          ) : (
                            <span className="text-amber-700">{x.canXem.join('; ')}</span>
                          )}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            {ds.length > hien && (
              <button onClick={() => setHien((n) => n + HIEN)} className="text-blue-700 hover:underline">
                Hiện thêm ({fmtInt(ds.length - hien)} dòng)
              </button>
            )}
            <div className="flex items-center gap-3 flex-wrap">
              <span className="text-slate-600">
                Đã chọn {so(dsChon.length)} dòng
                {dem('them') > 0 && ` · thêm ${moneyTy3(tong('them'))}`}
                {dem('chuyen') > 0 && ` · đổi loại ${moneyTy3(tong('chuyen'))}`}
              </span>
              <div className="flex-1" />
              {dangChay ? (
                <>
                  <span className="inline-flex items-center gap-1.5 text-slate-600">
                    <Loader2 size={13} className="animate-spin" />
                    {chay.xong < chay.tong && !dung.current ? `Đang ghi ${so(chay.xong)}/${fmtInt(chay.tong)}` : 'Đang gắn lại liên kết và tải số liệu'}
                  </span>
                  <button onClick={() => (dung.current = true)} className="px-2.5 py-1.5 rounded-md border border-slate-200 text-slate-700 hover:bg-slate-50">
                    Dừng sau lô này
                  </button>
                </>
              ) : (
                <>
                  <button onClick={onClose} className="px-2.5 py-1.5 rounded-md border border-slate-200 text-slate-700 hover:bg-slate-50">
                    Đóng
                  </button>
                  <button
                    onClick={ghi}
                    disabled={!dsChon.length || !!loi}
                    className="px-3 py-1.5 rounded-md font-semibold border border-blue-300 text-blue-700 bg-white hover:bg-blue-50 disabled:opacity-50"
                  >
                    Ghi {so(dsChon.length)} dòng
                  </button>
                </>
              )}
            </div>
          </>
        )}
      </div>
    </Modal>
  );
}
