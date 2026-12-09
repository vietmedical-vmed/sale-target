import React, { useState, useEffect, useCallback } from 'react';
import { GitMerge, Loader2, Pencil, Trash2 } from './icons.jsx';
import { fmtInt, money } from '../lib/format.js';
import { api } from '../api/client.js';
import { Modal } from './Modal.jsx';
import { CustomerPicker } from './CustomerPicker.jsx';

// ============ GỘP MÃ KH CHI NHÁNH VỀ TRỤ SỞ ============
// Một bệnh viện nhiều chi nhánh, mỗi chi nhánh một mã KH, hóa đơn xuất theo mã chi
// nhánh, nhưng kế hoạch chỉ lập ở trụ sở. Khai báo cặp chi nhánh -> trụ sở (lưu ở
// app_sale.kh_tru_so, có hiệu lực theo tháng):
//   - Lưu = chuyển luôn kế hoạch / đợt thầu / quota đang đứng tên chi nhánh sang
//     trụ sở (gộp dòng trùng khoá).
//   - Thực hiện từ hóa đơn chi nhánh tính vào trụ sở sau "Đồng bộ thực hiện":
//     báo lên qua onChanged, đóng popup có thay đổi sẽ gọi onDone để tự đồng bộ.
//   - Xoá cặp KHÔNG tách lại kế hoạch về chi nhánh.

const errMsg = (e) => {
  const m = String((e && e.message) || e || '');
  if (m === 'khong_ton_tai') return 'Khai báo không còn tồn tại — hãy tải lại.';
  if (m === 'thieu_du_lieu') return 'Chọn đủ chi nhánh, trụ sở; tháng dạng YYYY-MM.';
  if (m === 'forbidden') return 'Chỉ admin được khai báo gộp chi nhánh.';
  return m;
};

// '2026-04' -> 'T4/2026'
const fmtThang = (t) => {
  const p = String(t || '').split('-');
  return p.length === 2 ? 'T' + Number(p[1]) + '/' + p[0] : '';
};
const hieuLuc = (r) => {
  if (!r.tu_thang && !r.den_thang) return 'Mọi tháng';
  if (!r.den_thang) return 'Từ ' + fmtThang(r.tu_thang);
  if (!r.tu_thang) return 'Đến ' + fmtThang(r.den_thang);
  return fmtThang(r.tu_thang) + ' – ' + fmtThang(r.den_thang);
};

// Tóm tắt kết quả chuyển kế hoạch trả về từ RPC
const tomTatChuyen = (c) => {
  if (!c) return '';
  const p = [];
  if (c.sale_target) p.push(fmtInt(c.sale_target) + ' dòng kế hoạch');
  if (c.gop_xoa) p.push('gộp ' + fmtInt(c.gop_xoa) + ' dòng trùng');
  const dot = (c.dot_thau || 0) + (c.dot_gop || 0) + (c.dot_so_moi || 0);
  if (dot) p.push(fmtInt(dot) + ' đợt thầu' + (c.dot_so_moi ? ' (' + c.dot_so_moi + ' đánh số đợt mới)' : ''));
  const qt = (c.quota || 0) + (c.quota_cong || 0);
  if (qt) p.push(fmtInt(qt) + ' dòng quota' + (c.quota_cong ? ' (' + c.quota_cong + ' cộng vào trụ sở)' : ''));
  if (c.giai_trinh) p.push(fmtInt(c.giai_trinh) + ' giải trình');
  return p.length ? 'Đã chuyển ' + p.join(', ') + '.' : 'Không có dòng nào cần chuyển.';
};

const th =
  'px-2 py-1.5 text-left text-[11px] font-semibold text-slate-500 uppercase tracking-wide whitespace-nowrap';
const td = 'px-2 py-1.5 text-[12.5px] border-t border-slate-100 align-top';
const inp =
  'px-2 py-1.5 text-[13px] border border-slate-200 rounded-md outline-none focus:border-emerald-400 focus:ring-2 focus:ring-emerald-100';

const FORM_TRONG = { id: null, con: '', cha: '', tuThang: '', denThang: '', ghiChu: '' };

export function KhTruSoButton({ customers, onChanged, onDone }) {
  const [open, setOpen] = useState(false);
  const [rows, setRows] = useState(null); // null = chưa tải
  const [loading, setLoading] = useState(false);
  const [err, setErr] = useState('');
  const [info, setInfo] = useState('');
  const [busy, setBusy] = useState(false);
  const [form, setForm] = useState(FORM_TRONG);
  const [changed, setChanged] = useState(false);

  const load = useCallback(async () => {
    setLoading(true);
    setErr('');
    try {
      const r = await api('getKhTruSo');
      setRows(r.rows || []);
    } catch (e) {
      setErr(errMsg(e));
    } finally {
      setLoading(false);
    }
  }, []);

  // Tải 1 lần để có số đếm trên nút; mở modal thì tải lại cho mới
  useEffect(() => {
    load();
  }, [load]);
  useEffect(() => {
    if (open) load();
  }, [open, load]);

  const markChanged = () => {
    setChanged(true);
    if (onChanged) onChanged();
  };

  const luu = async () => {
    if (!form.con || !form.cha) {
      setErr('Chọn đủ mã chi nhánh và mã trụ sở.');
      return;
    }
    if (form.con === form.cha) {
      setErr('Chi nhánh và trụ sở phải là 2 mã khác nhau.');
      return;
    }
    const sua = form.id != null;
    const msg = sua
      ? 'Lưu thay đổi và chuyển kế hoạch đang đứng tên ' + form.con + ' sang ' + form.cha + '?'
      : 'Gộp ' + form.con + ' về trụ sở ' + form.cha + '?\n\n' +
        'Kế hoạch, đợt thầu, quota đang đứng tên chi nhánh trong khoảng hiệu lực sẽ chuyển sang trụ sở ' +
        '(dòng trùng khoá được cộng lại). Xoá khai báo sau này KHÔNG tách lại kế hoạch về chi nhánh.';
    if (!window.confirm(msg)) return;
    setBusy(true);
    setErr('');
    setInfo('');
    try {
      const r = await api('luuKhTruSo', {
        id: form.id,
        con: form.con,
        cha: form.cha,
        tuThang: form.tuThang,
        denThang: form.denThang,
        ghiChu: form.ghiChu,
      });
      markChanged();
      setInfo(form.con + ' → ' + form.cha + ': ' + tomTatChuyen(r.chuyen));
      setForm(FORM_TRONG);
      await load();
    } catch (e) {
      setErr(errMsg(e));
    } finally {
      setBusy(false);
    }
  };

  const chuyenLai = async (r) => {
    setBusy(true);
    setErr('');
    setInfo('');
    try {
      const x = await api('chuyenKhTruSo', { id: r.id });
      markChanged();
      setInfo(r.ma_kh_con + ' → ' + r.ma_kh_cha + ': ' + tomTatChuyen(x.chuyen));
      await load();
    } catch (e) {
      setErr(errMsg(e));
    } finally {
      setBusy(false);
    }
  };

  const xoa = async (r) => {
    if (
      !window.confirm(
        'Xoá khai báo gộp ' + r.ma_kh_con + ' → ' + r.ma_kh_cha + '?\n\n' +
          'Từ lần đồng bộ sau, hóa đơn của ' + r.ma_kh_con + ' tính theo mã chi nhánh ' +
          '(có thể thành ngoài kế hoạch). Kế hoạch đã gộp ở trụ sở giữ nguyên.',
      )
    )
      return;
    setBusy(true);
    setErr('');
    setInfo('');
    try {
      await api('xoaKhTruSo', { id: r.id });
      markChanged();
      if (form.id === r.id) setForm(FORM_TRONG);
      await load();
    } catch (e) {
      setErr(errMsg(e));
    } finally {
      setBusy(false);
    }
  };

  const sua = (r) =>
    setForm({
      id: r.id,
      con: r.ma_kh_con,
      cha: r.ma_kh_cha,
      tuThang: r.tu_thang || '',
      denThang: r.den_thang || '',
      ghiChu: r.ghi_chu || '',
    });

  const close = () => {
    setOpen(false);
    setForm(FORM_TRONG);
    setInfo('');
    if (changed) {
      setChanged(false);
      if (onDone) onDone();
    }
  };

  const n = (rows || []).length;

  return (
    <React.Fragment>
      <button
        onClick={() => setOpen(true)}
        title="Gộp mã KH chi nhánh về trụ sở: kế hoạch và thực hiện chỉ xem ở trụ sở"
        className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-medium border border-slate-200 bg-white text-slate-700 hover:bg-slate-50 rounded-md"
      >
        <GitMerge size={14} />
        Gộp chi nhánh
        {n > 0 && (
          <span className="ml-0.5 px-1.5 rounded-full bg-slate-600 text-white text-[11px] font-semibold tabular-nums">
            {fmtInt(n)}
          </span>
        )}
      </button>
      <Modal
        open={open}
        onClose={close}
        title="Gộp mã khách hàng chi nhánh về trụ sở"
        icon={<GitMerge size={16} className="text-slate-600" />}
        width={1100}
        footer={
          <div className="flex items-center gap-3 px-4 py-3 border-t border-slate-100">
            {changed ? (
              <span className="text-[12px] text-amber-700">
                Đã đổi cấu hình — đóng popup sẽ tự <b>Đồng bộ thực hiện</b>.
              </span>
            ) : (
              <span className="text-[12px] text-slate-500">
                Hóa đơn chi nhánh tính vào trụ sở sau khi đồng bộ thực hiện.
              </span>
            )}
            <div className="flex-1" />
            <button
              onClick={close}
              className="px-3 py-1.5 text-[13px] font-medium border border-slate-200 hover:bg-slate-50 rounded-md"
            >
              Đóng
            </button>
          </div>
        }
      >
        <div className="p-4 max-h-[70vh] overflow-y-auto space-y-4">
          {err && (
            <div className="px-3 py-2 text-[12.5px] bg-red-50 text-red-700 border border-red-200 rounded-md whitespace-pre-line">
              {err}
            </div>
          )}
          {info && (
            <div className="px-3 py-2 text-[12.5px] bg-emerald-50 text-emerald-800 border border-emerald-200 rounded-md">
              {info}
            </div>
          )}

          {/* ---- Thêm / sửa ---- */}
          <div>
            <div className="text-[12px] font-semibold text-slate-600 mb-1.5">
              {form.id != null ? 'Sửa khai báo' : 'Thêm cặp chi nhánh → trụ sở'}
            </div>
            <div className="grid grid-cols-[1fr_1fr_auto_auto] gap-2 items-end">
              <label className="text-[11.5px] text-slate-500">
                Chi nhánh (mã trên hóa đơn)
                <CustomerPicker
                  customers={customers}
                  value={form.con}
                  onChange={(v) => setForm((f) => ({ ...f, con: v }))}
                  hienChiNhanh
                  className={inp + ' w-full mt-0.5'}
                />
              </label>
              <label className="text-[11.5px] text-slate-500">
                Trụ sở (mã lập kế hoạch)
                <CustomerPicker
                  customers={customers}
                  value={form.cha}
                  onChange={(v) => setForm((f) => ({ ...f, cha: v }))}
                  className={inp + ' w-full mt-0.5'}
                />
              </label>
              <label className="text-[11.5px] text-slate-500">
                Từ tháng
                <input
                  type="month"
                  value={form.tuThang}
                  onChange={(e) => setForm((f) => ({ ...f, tuThang: e.target.value }))}
                  className={inp + ' block mt-0.5'}
                />
              </label>
              <label className="text-[11.5px] text-slate-500">
                Đến tháng
                <input
                  type="month"
                  value={form.denThang}
                  onChange={(e) => setForm((f) => ({ ...f, denThang: e.target.value }))}
                  className={inp + ' block mt-0.5'}
                />
              </label>
            </div>
            <div className="flex items-center gap-2 mt-2">
              <input
                value={form.ghiChu}
                onChange={(e) => setForm((f) => ({ ...f, ghiChu: e.target.value }))}
                placeholder="Ghi chú (tuỳ chọn)"
                className={inp + ' flex-1'}
              />
              <span className="text-[11.5px] text-slate-400">
                Bỏ trống tháng = không giới hạn
              </span>
              {form.id != null && (
                <button
                  disabled={busy}
                  onClick={() => setForm(FORM_TRONG)}
                  className="px-3 py-1.5 text-[13px] font-medium border border-slate-200 hover:bg-slate-50 rounded-md disabled:opacity-50"
                >
                  Huỷ sửa
                </button>
              )}
              <button
                disabled={busy || !form.con || !form.cha}
                onClick={luu}
                className="flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-medium border border-emerald-200 bg-emerald-50 text-emerald-700 hover:bg-emerald-100 rounded-md disabled:opacity-50"
              >
                {busy && <Loader2 size={14} className="animate-spin" />}
                {form.id != null ? 'Lưu & chuyển kế hoạch' : 'Gộp & chuyển kế hoạch'}
              </button>
            </div>
          </div>

          {/* ---- Danh sách ---- */}
          <div>
            <div className="flex items-center gap-2 mb-1.5">
              <span className="text-[12px] font-semibold text-slate-600">
                Đã khai báo ({n})
              </span>
              {loading && <Loader2 size={13} className="animate-spin text-slate-400" />}
            </div>
            {rows && rows.length === 0 ? (
              <div className="text-[12px] text-slate-400">Chưa gộp chi nhánh nào.</div>
            ) : (
              <div className="border border-slate-200 rounded-md overflow-auto">
                <table className="w-full">
                  <thead className="bg-slate-50">
                    <tr>
                      <th className={th}>Chi nhánh</th>
                      <th className={th}>Trụ sở</th>
                      <th className={th}>Hiệu lực</th>
                      <th className={th + ' text-right'}>DT HĐ chi nhánh (tr)</th>
                      <th className={th}>KH còn ở chi nhánh</th>
                      <th className={th}>Ghi chú</th>
                      <th className={th}>Cập nhật</th>
                      <th className={th}></th>
                    </tr>
                  </thead>
                  <tbody>
                    {(rows || []).map((r) => (
                      <tr key={r.id} className={form.id === r.id ? 'bg-emerald-50/50' : ''}>
                        <td className={td}>
                          <span className="font-mono text-slate-400 mr-1">{r.ma_kh_con}</span>
                          {r.ten_con}
                        </td>
                        <td className={td}>
                          <span className="font-mono text-slate-400 mr-1">{r.ma_kh_cha}</span>
                          {r.ten_cha}
                        </td>
                        <td className={td + ' whitespace-nowrap'}>{hieuLuc(r)}</td>
                        <td className={td + ' text-right tabular-nums'}>
                          {money(Number(r.doanh_thu_hd) || 0)}
                        </td>
                        <td className={td + ' whitespace-nowrap'}>
                          {Number(r.so_dong_con_lai) > 0 ? (
                            <span className="inline-flex items-center gap-1.5">
                              <span
                                className="text-amber-700"
                                title="Dòng kế hoạch đứng tên chi nhánh trong khoảng hiệu lực (vd mới thêm / nạp sau khi gộp)"
                              >
                                {fmtInt(r.so_dong_con_lai)} dòng
                              </span>
                              <button
                                disabled={busy}
                                onClick={() => chuyenLai(r)}
                                className="px-2 py-0.5 text-[12px] font-medium border border-amber-200 bg-amber-50 text-amber-700 hover:bg-amber-100 rounded disabled:opacity-50"
                              >
                                Chuyển
                              </button>
                            </span>
                          ) : (
                            <span className="text-slate-400">—</span>
                          )}
                        </td>
                        <td className={td}>{r.ghi_chu}</td>
                        <td className={td + ' whitespace-nowrap text-[11.5px] text-slate-400'}>
                          {r.updated_by || r.created_by}
                          <div>
                            {r.updated_at
                              ? new Date(r.updated_at).toLocaleDateString('vi-VN')
                              : ''}
                          </div>
                        </td>
                        <td className={td + ' whitespace-nowrap'}>
                          <button
                            disabled={busy}
                            onClick={() => sua(r)}
                            title="Sửa khai báo"
                            className="p-1 text-slate-400 hover:text-emerald-700 hover:bg-emerald-50 rounded disabled:opacity-50"
                          >
                            <Pencil size={14} />
                          </button>
                          <button
                            disabled={busy}
                            onClick={() => xoa(r)}
                            title="Xoá khai báo (kế hoạch đã gộp giữ ở trụ sở)"
                            className="p-1 text-slate-400 hover:text-red-600 hover:bg-red-50 rounded disabled:opacity-50"
                          >
                            <Trash2 size={14} />
                          </button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        </div>
      </Modal>
    </React.Fragment>
  );
}
