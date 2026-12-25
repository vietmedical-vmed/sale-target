import React, { useEffect, useState } from 'react';
import { Check, LockIcon, Loader2, Plus, RefreshCw } from './icons.jsx';
import { Modal } from './Modal.jsx';
import { CURRENT_MONTH, TEAMS, thangCuaNam } from '../config/constants.js';
import { fmtInt, moneyTy3 } from '../lib/format.js';
import { fmtThang } from '../lib/audit.js';
import { namSau } from './GiaHanDiaBan.jsx';
import { api } from '../api/client.js';

// Chỗ cần người xử lý, tính từ kết quả xem trước. Trả [{ id, text }].
export function luuYLapNam(xem, fyCu, thangDau) {
  const ds = [];
  const them = (n, id, text) => n > 0 && ds.push({ id, text });
  them(
    xem.nhom_thieu_dia_ban,
    'dia_ban',
    `${fmtInt(xem.nhom_thieu_dia_ban)} cặp bệnh viện và nhóm sản phẩm chưa có địa bàn từ ${fmtThang(thangDau)}: tạm giữ PS cuối ${fyCu}. Nên gia hạn địa bàn trước.`,
  );
  them(
    xem.nhom_nhieu_ps,
    'nhieu_ps',
    `${fmtInt(xem.nhom_nhieu_ps)} cặp có hai PS cùng phụ trách từ ${fmtThang(thangDau)}: tạm giữ PS cuối ${fyCu}.`,
  );
  them((xem.ps_nghi || []).length, 'ps_nghi', `PS không còn Active: ${(xem.ps_nghi || []).join(', ')}.`);
  them(xem.doi_gia, 'doi_gia', `${fmtInt(xem.doi_gia)} sản phẩm CTTM & CTUT đổi đơn giá theo danh mục vật tư.`);
  them(xem.thieu_gia, 'thieu_gia', `${fmtInt(xem.thieu_gia)} sản phẩm chưa có đơn giá.`);
  return ds;
}

const NUT =
  'flex items-center gap-1.5 px-3 py-1.5 text-[13px] font-semibold rounded-md disabled:opacity-50 whitespace-nowrap';
const NUT_CHINH = `${NUT} bg-emerald-600 hover:bg-emerald-700 text-white`;
const NUT_PHU = `${NUT} border border-slate-300 bg-white hover:bg-slate-50 text-slate-700`;

function Muc({ ten, children }) {
  return (
    <section className="py-3 border-b border-slate-100 last:border-b-0">
      <h4 className="mb-1.5 text-[13px] font-semibold text-slate-800">{ten}</h4>
      {children}
    </section>
  );
}

// Kết quả kiểm tra trước khi chuyển năm.
function KiemTraChuyen({ kt, thangDau }) {
  const hd = String(kt.hoa_don_moi_nhat || '').slice(0, 10);
  const canhBao = [];
  if (!hd || hd < `${thangDau}-01`)
    canhBao.push('Hoá đơn tháng 3 có thể chưa nạp đủ, thầu còn lại sẽ cao hơn thực tế.');
  if (kt.chua_nhap > 0) canhBao.push(`${fmtInt(kt.chua_nhap)} sản phẩm chưa nhập SL đầu năm.`);
  if (kt.nhom_thieu_dia_ban > 0)
    canhBao.push(
      `${fmtInt(kt.nhom_thieu_dia_ban)} cặp bệnh viện và nhóm sản phẩm chưa có địa bàn từ ${fmtThang(thangDau)}.`,
    );
  const thau = kt.thau || {};
  return (
    <div className="mt-2">
      <table className="w-full border border-slate-200">
        <thead className="bg-slate-50 text-[12px] text-slate-500">
          <tr>
            {['Team', 'Sản phẩm', 'Chưa nhập SL', 'Target đầu năm'].map((t, i) => (
              <th key={t} className="px-3 py-1.5 font-medium" style={{ textAlign: i ? 'right' : 'left' }}>
                {t}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {(kt.theo_team || []).map((t) => (
            <tr key={t.bu} className="border-t border-slate-100">
              <td className="px-3 py-1.5 text-slate-800">{TEAMS[t.bu]?.label || t.bu}</td>
              <td className="px-3 py-1.5 text-right tabular-nums">{fmtInt(t.san_pham)}</td>
              <td className="px-3 py-1.5 text-right tabular-nums">{fmtInt(t.chua_nhap)}</td>
              <td className="px-3 py-1.5 text-right tabular-nums">{moneyTy3(t.dt)}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="mt-2">
        Hoá đơn mới nhất: {hd ? hd.split('-').reverse().join('/') : 'chưa có'}. Thầu cũ chỉ trừ số đã bán:{' '}
        {fmtInt(thau.so_dong || 0)} dòng, khoảng {moneyTy3(thau.tong_tien)}.
      </p>
      {canhBao.length > 0 && (
        <ul className="mt-2 list-disc pl-5 space-y-1 text-amber-800">
          {canhBao.map((x) => (
            <li key={x}>{x}</li>
          ))}
        </ul>
      )}
    </div>
  );
}

// Admin tạo kế hoạch năm sau, khoá nhập SL đầu năm theo team, tính lại thầu cũ. Mọi con số lấy từ
// server ở chế độ xem trước; bấm nút mới ghi. laTest: chạy thử chỉ với team TEST.
export function LapKeHoachNam({ open, onClose, nams, laTest, onXong, onChuyen }) {
  const fyCu = (nams.find((n) => n.trang_thai === 'dang_chay') || {}).fy || 'FY26';
  const fy = namSau(fyCu);
  const nam = nams.find((n) => n.fy === fy);
  const thangDau = thangCuaNam(fy)[0];
  // Tháng đầu sau khi chuyển năm: còn tính lại được thầu cũ của năm đang chạy (hoá đơn về muộn).
  const vuaChuyen =
    CURRENT_MONTH === thangCuaNam(fyCu)[0] &&
    nams.some((n) => n.trang_thai === 'da_khoa' && namSau(n.fy) === fyCu);
  const [xem, setXem] = useState(null);
  const [boRong, setBoRong] = useState(false);
  const [loi, setLoi] = useState('');
  const [dang, setDang] = useState(''); // việc đang chạy
  const [bao, setBao] = useState('');
  const [khoa, setKhoa] = useState([]);
  const [kt, setKt] = useState(null); // kết quả kiểm tra trước khi chuyển năm
  const [lan, setLan] = useState(0); // tăng để tính lại bản xem trước
  const bu = laTest ? 'test' : '';
  // Năm có thể đã được tạo cho TEST mà chưa có team thật (hoặc ngược lại): vẫn hiện màn hình tạo.
  const daTao = !!nam && xem?.da_co > 0;

  useEffect(() => {
    if (open) setKhoa((nam && nam.bu_da_khoa) || []);
  }, [open, nam]);
  useEffect(() => {
    setKt(null);
    setBao('');
  }, [open]);
  useEffect(() => {
    if (!open) return undefined;
    let huy = false;
    setXem(null);
    setLoi('');
    api('lapKeHoachNam', { fy, bu, boRong, xemTruoc: true })
      .then((r) => !huy && setXem(r.ketQua || {}))
      .catch((e) => !huy && setLoi('Không tính được bản xem trước: ' + e.message));
    return () => {
      huy = true;
    };
  }, [open, fy, bu, boRong, lan]);

  const chay = async (viec, fn) => {
    setDang(viec);
    setLoi('');
    setBao('');
    try {
      const kq = await fn();
      if (kq) {
        setBao(kq);
        await onXong();
      }
    } catch (e) {
      setLoi(e.message.replace(/^[a-z_]+: /, ''));
    }
    setDang('');
  };
  const tao = () =>
    chay('tao', async () => {
      const r = (await api('lapKeHoachNam', { fy, bu, boRong, xemTruoc: false })).ketQua;
      setLan((n) => n + 1);
      return `Đã thêm ${fmtInt(r.san_pham)} sản phẩm vào ${fy}. Chọn ${fy} ở thẻ Cấu hình hệ thống để nhập.`;
    });
  const tinhThau = (namThau) =>
    chay('thau', async () => {
      const r = (await api('tinhLaiThauCu', { fy: namThau, bu, xemTruoc: false })).ketQua;
      setLan((n) => n + 1);
      return `Đã tính lại thầu cũ của ${fmtInt(r.so_nhom)} nhóm.`;
    });
  const kiemTra = () =>
    chay('kiem_tra', async () => {
      setKt((await api('chuyenNam', { fy, xemTruoc: true })).ketQua);
      return '';
    });
  const chuyen = () => {
    if (!confirm(`Chuyển sang ${fy}? Mọi người sẽ mở app vào ${fy}; ${fyCu} chỉ còn xem được.`)) return;
    chay('chuyen', async () => {
      await api('chuyenNam', { fy, xemTruoc: false });
      onClose();
      await onChuyen(fy);
      return '';
    });
  };
  const doiKhoa = (t) =>
    chay('khoa_' + t, async () => {
      const dong = !khoa.includes(t);
      const r = await api('khoaSlDauNam', { fy, bu: t, khoa: dong });
      setKhoa(r.buDaKhoa || []);
      return `${dong ? 'Đã khoá' : 'Đã mở'} nhập SL đầu năm của ${TEAMS[t].label}.`;
    });

  const teams = laTest ? ['test'] : Object.keys(TEAMS).filter((k) => k !== 'test');
  const thau = (xem && xem.thau) || {};
  const luuY = xem ? luuYLapNam(xem, fyCu, thangDau) : [];
  const soMoi = (xem && xem.san_pham) || 0;
  const icon = (viec, I) =>
    dang === viec ? <Loader2 size={14} className="animate-spin" /> : <I size={14} />;

  const dongThau = (
    <p>
      {fmtInt(thau.so_dong || 0)} dòng quota, trị giá khoảng {moneyTy3(thau.tong_tien)}. Bằng quota còn
      hiệu lực trừ đã bán và kế hoạch đến hết {fyCu}.
    </p>
  );
  const chonRong = xem && (xem.rong > 0 || boRong) && (
    <label className="mt-2 flex items-start gap-2">
      <input
        type="checkbox"
        className="mt-0.5"
        checked={boRong}
        disabled={!!dang}
        onChange={(e) => setBoRong(e.target.checked)}
      />
      Bỏ qua {fmtInt(xem.rong)} sản phẩm không có kế hoạch, không bán và không còn quota trong {fyCu}
    </label>
  );
  const dsLuuY = luuY.length > 0 && (
    <ul className="mt-2 list-disc pl-5 space-y-1 text-amber-800">
      {luuY.map((x) => (
        <li key={x.id}>{x.text}</li>
      ))}
    </ul>
  );

  return (
    <Modal open={open} onClose={onClose} title={`Kế hoạch ${fy}${laTest ? ' · TEST' : ''}`} width={640}>
      <div className="px-4 pt-1 pb-4 text-[13px] text-slate-700">
        <div aria-live="polite">
          {loi && <p className="mt-2 text-red-600">{loi}</p>}
          {bao && <p className="mt-2 text-emerald-700 font-medium">{bao}</p>}
        </div>
        {vuaChuyen && (
          <Muc ten={`Thầu cũ của ${fyCu}`}>
            <p>
              Nếu hoá đơn năm trước về muộn: đồng bộ thực hiện, rồi tính lại. Chỉ làm được trong{' '}
              {fmtThang(CURRENT_MONTH)}; nhóm đã sửa tay được giữ nguyên.
            </p>
            <button type="button" disabled={!!dang} onClick={() => tinhThau(fyCu)} className={`mt-2 ${NUT_PHU}`}>
              {icon('thau', RefreshCw)} Tính lại thầu cũ của {fyCu}
            </button>
          </Muc>
        )}
        {daTao && (
          <Muc ten="Nhập SL đầu năm theo team">
            <p className="text-slate-500">
              Khi mở, PS và quản lý miền nhập được trong phạm vi của mình. Khi khoá, chỉ quản lý và
              admin sửa được.
            </p>
            <ul className="mt-2 divide-y divide-slate-100 border border-slate-200 rounded-md">
              {teams.map((t) => {
                const dong = khoa.includes(t);
                return (
                  <li key={t} className="flex items-center justify-between gap-3 px-3 py-1.5">
                    <span>
                      <span className="font-medium text-slate-800">{TEAMS[t].label}</span>
                      <span className={`ml-2 ${dong ? 'text-slate-500' : 'text-emerald-700'}`}>
                        {dong ? 'Đã khoá' : 'Đang mở'}
                      </span>
                    </span>
                    <button type="button" disabled={!!dang} onClick={() => doiKhoa(t)} className={NUT_PHU}>
                      {icon('khoa_' + t, dong ? Check : LockIcon)}
                      {dong ? 'Mở lại' : 'Khoá'}
                    </button>
                  </li>
                );
              })}
            </ul>
          </Muc>
        )}
        {!xem ? (
          !loi && (
            <p className="py-3 flex items-center gap-2 text-slate-500">
              <Loader2 size={14} className="animate-spin" /> Đang tính bản xem trước…
            </p>
          )
        ) : daTao ? (
          <React.Fragment>
            <Muc ten={`Sản phẩm có ở ${fyCu}, chưa có ở ${fy}`}>
              {soMoi || boRong ? (
                <React.Fragment>
                  <p>
                    {fmtInt(soMoi)} sản phẩm, gồm cả sản phẩm đã xoá khỏi {fy}. Bổ sung không đổi các
                    dòng đang có.
                  </p>
                  {chonRong}
                  {dsLuuY}
                  <button type="button" disabled={!!dang || !soMoi} onClick={tao} className={`mt-2 ${NUT_PHU}`}>
                    {icon('tao', Plus)} Bổ sung {fmtInt(soMoi)} sản phẩm
                  </button>
                </React.Fragment>
              ) : (
                <p className="text-slate-500">Không có.</p>
              )}
            </Muc>
            <Muc ten="Thầu cũ còn lại">
              {dongThau}
              <p className="mt-1 text-slate-500">
                Được tính lại theo số bán thật khi chuyển sang {fy}.
                {thau.nhom_giu_nguyen > 0 &&
                  ` ${fmtInt(thau.nhom_giu_nguyen)} nhóm đã sửa tay sẽ được giữ nguyên.`}
              </p>
              <button type="button" disabled={!!dang} onClick={() => tinhThau(fy)} className={`mt-2 ${NUT_PHU}`}>
                {icon('thau', RefreshCw)} Tính lại thầu cũ
              </button>
            </Muc>
            {!laTest && (
              <Muc ten={`Chuyển sang ${fy}`}>
                <p>
                  App không tự chuyển năm. Khi bạn chuyển, mọi người mở app vào {fy}, {fyCu} chỉ còn xem
                  được, và thầu cũ được tính lại theo số bán thật.
                </p>
                <p className="mt-1 text-slate-500">
                  Chuyển từ 01/{thangDau.slice(5)}/{thangDau.slice(0, 4)}, sau khi đồng bộ đủ hoá đơn tháng
                  3, và trước 23:59 ngày 05/{thangDau.slice(5)} để bản chụp kế hoạch lấy đúng {fy}.
                </p>
                {kt && <KiemTraChuyen kt={kt} thangDau={thangDau} />}
                <div className="mt-2 flex flex-wrap gap-2">
                  <button type="button" disabled={!!dang} onClick={kiemTra} className={NUT_PHU}>
                    {icon('kiem_tra', Check)} Kiểm tra trước khi chuyển
                  </button>
                  {kt && kt.toi_ngay && (
                    <button type="button" disabled={!!dang} onClick={chuyen} className={NUT_CHINH}>
                      {icon('chuyen', Check)} Chuyển sang {fy}
                    </button>
                  )}
                </div>
              </Muc>
            )}
          </React.Fragment>
        ) : (
          <React.Fragment>
            <Muc ten={`Chép từ ${fyCu}`}>
              <p>
                {fmtInt(soMoi)} sản phẩm của {fmtInt(xem.khach_hang)} bệnh viện, giữ đơn giá tháng cuối
                năm. SL đầu năm bắt đầu từ 0.
              </p>
              <table className="mt-2 w-full border border-slate-200">
                <thead className="bg-slate-50 text-[12px] text-slate-500">
                  <tr>
                    <th className="px-3 py-1.5 font-medium" style={{ textAlign: 'left' }}>Team</th>
                    <th className="px-3 py-1.5 font-medium" style={{ textAlign: 'right' }}>Bệnh viện</th>
                    <th className="px-3 py-1.5 font-medium" style={{ textAlign: 'right' }}>Sản phẩm</th>
                  </tr>
                </thead>
                <tbody>
                  {(xem.theo_team || []).map((t) => (
                    <tr key={t.bu} className="border-t border-slate-100">
                      <td className="px-3 py-1.5 text-slate-800">{TEAMS[t.bu]?.label || t.bu}</td>
                      <td className="px-3 py-1.5 text-right tabular-nums">{fmtInt(t.khach_hang)}</td>
                      <td className="px-3 py-1.5 text-right tabular-nums">{fmtInt(t.san_pham)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              {chonRong}
              {dsLuuY}
            </Muc>
            <Muc ten="Thầu cũ còn lại">{dongThau}</Muc>
            <div className="pt-3 flex justify-end gap-3">
              <button type="button" onClick={onClose} className="px-3 py-1.5 text-slate-600 hover:bg-slate-100 rounded-md">
                Huỷ
              </button>
              <button type="button" disabled={!!dang || !soMoi} onClick={tao} className={NUT_CHINH}>
                {icon('tao', Check)} Tạo kế hoạch {fy}
              </button>
            </div>
          </React.Fragment>
        )}
      </div>
    </Modal>
  );
}
