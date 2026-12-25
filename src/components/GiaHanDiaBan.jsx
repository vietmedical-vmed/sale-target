import React, { useEffect, useRef, useState } from "react";
import { Check, Loader2, RefreshCw } from "./icons.jsx";
import { Modal } from "./Modal.jsx";
import { FY_LABEL, thangCuaNam } from "../config/constants.js";
import { fmtThang } from "../lib/audit.js";
import { custLabel } from "../lib/text.js";
import { api } from "../api/client.js";

const LY_DO = {
  co_ps_khac: "có PS khác phụ trách cùng thời gian",
  ps_nghi: "PS không còn Active",
  co_ban_sau: "đã có khai báo nối tiếp",
  da_du_han: "đã đủ hạn",
  da_tat: "khai báo đang tắt",
};

export const namSau = (fy) => "FY" + String((Number(fy.slice(2)) + 1) % 100).padStart(2, "0");

// Gia hạn hàng loạt các khai báo sắp hết hạn. Server quyết định bản nào gia hạn được:
// mở popup / đổi hạn là hỏi server ở chế độ xem trước, bấm nút mới ghi.
export function GiaHanDiaBan({ open, onClose, ids, busy, onGiaHan }) {
  const fySau = namSau(FY_LABEL);
  const hetNamSau = thangCuaNam(fySau)[11];
  const [han, setHan] = useState(hetNamSau); // '' = không thời hạn
  const [xem, setXem] = useState(null);
  const [loi, setLoi] = useState("");
  // Danh sách chốt lúc mở popup: bộ lọc hay dữ liệu đổi phía sau không làm đổi thứ sắp ghi.
  const chot = useRef([]);
  useEffect(() => {
    if (!open) return undefined;
    if (!chot.current.length) chot.current = ids;
    let huy = false;
    setXem(null);
    setLoi("");
    api("giaHanDiaBan", { ids: chot.current, denThang: han, xemTruoc: true })
      .then((r) => !huy && setXem(r.stats || {}))
      .catch((e) => !huy && setLoi(e.message));
    return () => {
      huy = true;
    };
  }, [open, han]);
  const dong = () => {
    chot.current = [];
    onClose();
  };
  const n = (xem && xem.gia_han) || 0;
  const boQua = (xem && xem.bo_qua) || [];
  const luu = async () => {
    if (await onGiaHan(chot.current, han)) dong();
  };
  const chonHan = [
    [hetNamSau, `Đến hết ${fySau} (${fmtThang(hetNamSau)})`],
    ["", "Không thời hạn"],
  ];
  return (
    <Modal
      open={open}
      onClose={dong}
      title="Gia hạn địa bàn"
      icon={<RefreshCw size={16} className="text-emerald-600" />}
      width={640}
    >
      <div className="p-4">
        <fieldset className="flex flex-wrap gap-x-6 gap-y-2 text-[13px] text-slate-800">
          <legend className="mb-1.5 text-[12px] text-slate-500">Hạn mới</legend>
          {chonHan.map(([v, nhan]) => (
            <label key={v || "vo_han"} className="flex items-center gap-2">
              <input
                type="radio"
                name="han-dia-ban"
                checked={han === v}
                disabled={busy}
                onChange={() => setHan(v)}
              />
              {nhan}
            </label>
          ))}
        </fieldset>
        <div className="mt-4 text-[13px] text-slate-700" aria-live="polite">
          {loi ? (
            <span className="text-red-600">Không kiểm tra được: {loi}</span>
          ) : !xem ? (
            <span className="flex items-center gap-2 text-slate-500">
              <Loader2 size={14} className="animate-spin" /> Đang kiểm tra{" "}
              {chot.current.length || ids.length} khai báo…
            </span>
          ) : (
            <React.Fragment>
              <p>
                Gia hạn được <b>{n}</b> khai báo, giữ nguyên PS phụ trách. Kế hoạch đang có không
                đổi.
              </p>
              {boQua.length > 0 && (
                <div className="mt-3">
                  <p className="text-amber-800">Bỏ qua {boQua.length} khai báo, cần xử lý riêng:</p>
                  <ul className="mt-1 max-h-56 overflow-y-auto border border-slate-200 rounded-md divide-y divide-slate-100 text-[12px]">
                    {boQua.map((b) => (
                      <li key={b.id} className="px-2.5 py-1.5">
                        <span className="text-slate-800">
                          {custLabel(b.ma_kh, b.khach_hang)} · {b.nhom} · {b.ps}
                        </span>
                        <span className="block text-slate-500">
                          {LY_DO[b.ly_do] || b.ly_do}
                          {b.den_thang ? `, hết hạn ${fmtThang(b.den_thang)}` : ""}
                        </span>
                      </li>
                    ))}
                  </ul>
                </div>
              )}
            </React.Fragment>
          )}
        </div>
        <div className="mt-4 pt-3 border-t border-slate-100 flex justify-end gap-3">
          <button
            type="button"
            onClick={dong}
            className="px-3 py-1.5 text-[13px] text-slate-600 hover:bg-slate-100 rounded-md"
          >
            Huỷ
          </button>
          <button
            type="button"
            onClick={luu}
            disabled={busy || !n}
            className="flex items-center gap-1.5 px-4 py-1.5 text-[13px] font-semibold bg-emerald-600 hover:bg-emerald-700 text-white rounded-md disabled:opacity-50"
          >
            {busy ? <Loader2 size={14} className="animate-spin" /> : <Check size={14} />}
            Gia hạn {n} khai báo
          </button>
        </div>
      </div>
    </Modal>
  );
}
