import React, { useState, useEffect, useLayoutEffect, useMemo, useCallback, useRef } from 'react';
import { ChevronDown, ChevronRight, Filter } from './icons.jsx';
import {
  MONTHS, MONTH_LABELS, CURRENT_MONTH, OOP_CUST, MASK_MONEY, HIEN_HET_HIEU_LUC, NHAN_KD_DM,
  getCurIdx, isYtdMonth, duKienThang,
} from '../config/constants.js';
import { fmtTy3, moneyTy3, moneyPrice } from '../lib/format.js';
import { inSel, planCustKeys, custInPlan, matchSearch } from '../lib/text.js';
import { useFitHeight, useSummaryScrollbar, useStickyRows } from '../hooks/useLayout.jsx';
import { exportSummaryPS, exportGiaiTrinh } from '../lib/excel.js';
import { api } from '../api/client.js';
import { buKhaDungBvTu } from '../lib/quota.js';
import { danhGiaDuKien, dgRong, congDg, NHAN_DG } from '../lib/danhGia.js';
import { GiaiTrinhModal, _openGiaiTrinh, setOpenGiaiTrinh } from './GiaiTrinhModal.jsx';

export function SummaryView({
  rows,
  psFilter,
  regionFilter,
  custFilter,
  groupFilter,
  search,
  onExport,
  auth,
  bvTu,
  ngayCapNhat,
}) {
  const [noteInfo, setNoteInfo] = useState(null);
  useEffect(() => {
    setOpenGiaiTrinh(setNoteInfo);
    return () => {
      setOpenGiaiTrinh(null);
    };
  }, []);
  const boxRef = useFitHeight();
  useSummaryScrollbar(boxRef);
  useStickyRows(boxRef); // ghim hàng Miền / PS / Khách hàng / Nhóm SP khi cuộn
  const data = useMemo(() => {
    const q = (search || '').toLowerCase().trim();
    const filtered = rows.filter(
      (r) =>
        inSel(psFilter, r.ps) &&
        inSel(regionFilter, r.region) &&
        inSel(custFilter, r.cust) &&
        inSel(groupFilter, r.grp) &&
        matchSearch(r, q),
    );
    // Tính trên TOÀN BỘ rows (không phải `filtered`): bộ lọc có thể đang ẩn dòng kế
    // hoạch của KH đó, không vì thế mà coi họ là KH lạ.
    const planCusts = planCustKeys(rows);
    // BV tư: khả dụng âm theo KH × SP tính là 0 (xem buKhaDungBvTu).
    const buTu = buKhaDungBvTu(filtered, bvTu);
    const buTuDm = buKhaDungBvTu(filtered, bvTu, '_qDinhMuc');
    const regMap = new Map();
    for (const r of filtered) {
      // Bỏ dòng ngoài 12 tháng của năm tài chính. Dòng kế hoạch luôn nằm trong FY,
      // chỉ dòng THỰC HIỆN NGOÀI KẾ HOẠCH mới có tháng của năm trước — mà
      // isYtdMonth('2025-07') vẫn ra true nên nếu không chặn thì doanh số năm ngoái
      // bị cộng vào Thực hiện YTD/DThu của FY này. Màn Tổng hợp theo SP đã chặn sẵn.
      if (MONTHS.indexOf(r.mo) < 0) continue;
      const rKey = r.region || '(Không rõ miền)';
      if (!regMap.has(rKey))
        regMap.set(rKey, {
          region: rKey,
          psMap: new Map(),
        });
      const reg = regMap.get(rKey);
      const psKey = r.ps || '(Không rõ PS)';
      if (!reg.psMap.has(psKey))
        reg.psMap.set(psKey, {
          ps: psKey,
          custMap: new Map(),
        });
      const ps = reg.psMap.get(psKey);
      // Dòng ngoài kế hoạch gom hết vào 1 nhóm "Ngoài kế hoạch";
      // KH thật của dòng thực hiện nằm ở cấp con ngay dưới nhóm này.
      // Chỉ KH LẠ (không có dòng kế hoạch nào) mới vào nhóm "Ngoài kế hoạch";
      // KH đã có kế hoạch thì dòng thực hiện nhập thẳng vào chính KH đó, rồi rơi
      // xuống đúng nhóm SP / sản phẩm ở dưới như một dòng bình thường.
      const isOop = !!r._oop && !custInPlan(planCusts, r);
      const cKey = isOop ? OOP_CUST : r.cust || '—';
      const newCust = (name, id) => ({
        cust: name,
        custId: id,
        oop: isOop, // ngoài kế hoạch → không có quota, không tính khả dụng còn lại
        dt: 0,
        dtYtd: 0,
        dtUpd: 0,
        quotaFY: 0,
        quotaFYDt: 0,
        q14: 0,
        q14Dt: 0,
        qUpcoming: 0,
        qUpcomingDt: 0,
        qHet: 0,
        qHetDt: 0,
        qDinhMuc: 0, // khả dụng định mức (lib/quota.js)
        qDinhMucDt: 0,
        kdDmBu: 0, // phần bù KD định mức âm của BV tư (SL)
        kdDmBuDt: 0,
        qCuDt: 0, // quota 1.4 (tiền), cho cờ tin cậy của đánh giá
        ytd: 0,
        qYtd: 0,
        qDtYtd: 0,
        kdBu: 0, // phần bù khả dụng âm của BV tư (SL)
        kdBuDt: 0,
        khLeft: 0,
        khLeftDt: 0,
        moKh: MONTHS.map(() => 0),
        moKhDt: MONTHS.map(() => 0),
        moAct: MONTHS.map(() => 0),
        moActDt: MONTHS.map(() => 0),
        khYtd: 0,
        khYtdDt: 0,
        moDn: MONTHS.map(() => 0),
        moDnDt: MONTHS.map(() => 0),
        dnYtd: 0,
        dnYtdDt: 0,
        slDauNam: 0,
        slUpd: 0,
        prods: new Set(),
        subMap: new Map(), // chỉ nhóm "Ngoài kế hoạch" dùng: KH thật → { grpMap }
        grpMap: new Map(), // Nhóm SP → { prodMap: Sản phẩm }
      });
      if (!ps.custMap.has(cKey))
        ps.custMap.set(cKey, newCust(cKey, isOop ? '' : r.custId));
      const c = ps.custMap.get(cKey);
      const price = Number(r.price) || 0; // đơn giá TỪNG DÒNG
      const dtActVal = Number(r.dtAct) || 0;
      const mi = MONTHS.indexOf(r.mo); // vị trí tháng (−1 nếu ngoài 12 tháng)
      const inYtd = isYtdMonth(r.mo); // luỹ kế YTD gồm cả tháng hiện tại
      const actQty = Number(r.act) || 0;
      // KH update THÔ theo tháng (KHÔNG ép tháng đã qua = thực hiện) → giống màn SP, để % TH có nghĩa
      const planUpd =
        r.revUpd !== undefined && r.revUpd !== '' && r.revUpd !== null
          ? Number(r.revUpd) || 0
          : Number(r.rev) || 0;
      // SL dự kiến: tháng qua = TH, tháng hiện tại = max(TH, KH update), tháng sau = KH update
      const updQty = duKienThang(r.mo, actQty, planUpd);
      // Delta của DÒNG này — dùng chung cho cả 3 cấp: KH → Nhóm SP → Sản phẩm
      const dSl = Number(r.rev) || 0;
      const dDt = dSl * price;
      const dDtUpd = duKienThang(r.mo, dtActVal, planUpd * price);
      // On-hand / upcoming đã tính sẵn theo tháng đợt thầu (lib/quota.js).
      const dQ14 = Number(r._qOnHand) || 0;
      const dQUpcoming = Number(r._qUp) || 0;
      const dQHet = Number(r._qHet) || 0; // hết hiệu lực: hiện riêng, không vào tổng
      const dQDinhMuc = Number(r._qDinhMuc) || 0;
      const dQuota = dQ14 + dQUpcoming;
      const dQuotaDt = dQuota * price;
      const dQ14Dt = dQ14 * price;
      const dQUpcomingDt = dQUpcoming * price;
      const dYtd = inYtd ? actQty : 0;
      const dDtYtd = inYtd ? dtActVal : 0;
      const dQYtd = r._hasQuota ? dYtd : 0;
      const dQDtYtd = r._hasQuota ? dYtd * price : 0;
      const bu = buTu.get(r);
      const dKdBu = bu ? bu.sl : 0;
      const dKdBuDt = bu ? bu.dt : 0;
      const buDm = buTuDm.get(r);
      const dKhLeft = inYtd ? 0 : updQty; // KH còn lại YTD = KH update các tháng SAU tháng hiện tại
      const dKhLeftDt = dKhLeft * price;
      const dMoKh = planUpd * price; // DThu KH update của tháng này
      const dMoAct = dtActVal; // DThu thực hiện của tháng này
      const dKhYtdDt = isOop ? 0 : inYtd ? dMoKh : 0; // DThu KH update luỹ kế YTD (bỏ OOP khỏi mẫu)
      const bump = (o) => {
        o.dt += dDt;
        o.dtUpd += dDtUpd;
        o.quotaFY += dQuota;
        o.quotaFYDt += dQuotaDt;
        o.q14 += dQ14;
        o.q14Dt += dQ14Dt;
        o.qUpcoming += dQUpcoming;
        o.qUpcomingDt += dQUpcomingDt;
        o.qHet += dQHet;
        o.qHetDt += dQHet * price;
        o.qDinhMuc += dQDinhMuc;
        o.qDinhMucDt += dQDinhMuc * price;
        o.qCuDt += (Number(r._qCu) || 0) * price;
        if (buDm) {
          o.kdDmBu += buDm.sl;
          o.kdDmBuDt += buDm.dt;
        }
        o.ytd += dYtd;
        o.qYtd += dQYtd;
        o.qDtYtd += dQDtYtd;
        o.kdBu += dKdBu;
        o.kdBuDt += dKdBuDt;
        o.khLeft += dKhLeft;
        o.khLeftDt += dKhLeftDt;
        o.dtYtd += dDtYtd;
        o.slDauNam += dSl;
        o.slUpd += updQty;
        if (mi >= 0) {
          o.moKh[mi] += planUpd;
          o.moKhDt[mi] += dMoKh;
          o.moAct[mi] += actQty;
          o.moActDt[mi] += dMoAct;
          o.moDn[mi] += dSl;
          o.moDnDt[mi] += dDt;
        }
        o.khYtd += isOop ? 0 : inYtd ? planUpd : 0;
        o.khYtdDt += dKhYtdDt;
        o.dnYtd += isOop ? 0 : inYtd ? dSl : 0; // Target đầu năm luỹ kế YTD
        o.dnYtdDt += isOop ? 0 : inYtd ? dDt : 0;
      };
      const prodKey = `${r.grp}||${r.mset}||${r.prod}`;
      bump(c);
      c.prods.add(prodKey);
      // --- Cấp Khách hàng thật (chỉ dưới nhóm "Ngoài kế hoạch") ---
      // Nhóm SP / Sản phẩm treo dưới KH thật, không treo thẳng vào nhóm "Ngoài kế hoạch".
      let host = c;
      if (isOop && r.cust && r.cust !== OOP_CUST) {
        if (!c.subMap.has(r.cust))
          c.subMap.set(r.cust, newCust(r.cust, r.custId));
        host = c.subMap.get(r.cust);
        bump(host);
        host.prods.add(prodKey);
      }
      // --- Cấp Nhóm sản phẩm ---
      const gKey = r.grp || '(Không rõ nhóm)';
      if (!host.grpMap.has(gKey))
        host.grpMap.set(gKey, {
          grp: gKey,
          dt: 0,
          dtYtd: 0,
          dtUpd: 0,
          quotaFY: 0,
          quotaFYDt: 0,
          q14: 0,
          q14Dt: 0,
          qUpcoming: 0,
          qUpcomingDt: 0,
          qHet: 0,
          qHetDt: 0,
          qDinhMuc: 0, // khả dụng định mức (lib/quota.js)
          qDinhMucDt: 0,
          kdDmBu: 0, // phần bù KD định mức âm của BV tư (SL)
          kdDmBuDt: 0,
          qCuDt: 0, // quota 1.4 (tiền), cho cờ tin cậy của đánh giá
          ytd: 0,
          qYtd: 0,
          qDtYtd: 0,
          kdBu: 0, // phần bù khả dụng âm của BV tư (SL)
          kdBuDt: 0,
          khLeft: 0,
          khLeftDt: 0,
          moKh: MONTHS.map(() => 0),
          moKhDt: MONTHS.map(() => 0),
          moAct: MONTHS.map(() => 0),
          moActDt: MONTHS.map(() => 0),
          khYtd: 0,
          khYtdDt: 0,
          moDn: MONTHS.map(() => 0),
          moDnDt: MONTHS.map(() => 0),
          dnYtd: 0,
          dnYtdDt: 0,
          slDauNam: 0,
          slUpd: 0,
          prodMap: new Map(),
        });
      const gNode = host.grpMap.get(gKey);
      bump(gNode);
      // --- Cấp Sản phẩm (trong 1 nhóm, phân biệt theo bộ vật tư + sản phẩm) ---
      const pKey = `${r.mset}||${r.prod}`;
      if (!gNode.prodMap.has(pKey))
        gNode.prodMap.set(pKey, {
          prod: r.prod || '—',
          mset: r.mset || '',
          price: 0,
          dt: 0,
          dtYtd: 0,
          dtUpd: 0,
          quotaFY: 0,
          quotaFYDt: 0,
          q14: 0,
          q14Dt: 0,
          qUpcoming: 0,
          qUpcomingDt: 0,
          qHet: 0,
          qHetDt: 0,
          qDinhMuc: 0, // khả dụng định mức (lib/quota.js)
          qDinhMucDt: 0,
          kdDmBu: 0, // phần bù KD định mức âm của BV tư (SL)
          kdDmBuDt: 0,
          qCuDt: 0, // quota 1.4 (tiền), cho cờ tin cậy của đánh giá
          ytd: 0,
          qYtd: 0,
          qDtYtd: 0,
          kdBu: 0, // phần bù khả dụng âm của BV tư (SL)
          kdBuDt: 0,
          khLeft: 0,
          khLeftDt: 0,
          moKh: MONTHS.map(() => 0),
          moKhDt: MONTHS.map(() => 0),
          moAct: MONTHS.map(() => 0),
          moActDt: MONTHS.map(() => 0),
          khYtd: 0,
          khYtdDt: 0,
          moDn: MONTHS.map(() => 0),
          moDnDt: MONTHS.map(() => 0),
          dnYtd: 0,
          dnYtdDt: 0,
          slDauNam: 0,
          slUpd: 0,
        });
      const pNode = gNode.prodMap.get(pKey);
      if (price > 0) {
        if (pNode.price === 0) pNode.price = price;
        else if (pNode.price > 0 && pNode.price !== price) pNode.price = -1;
      }
      bump(pNode);
    }
    const fold = () => ({
      dt: 0,
      dtYtd: 0,
      dtUpd: 0,
      quotaFY: 0,
      quotaFYDt: 0,
      q14: 0,
      q14Dt: 0,
      qUpcoming: 0,
      qUpcomingDt: 0,
      qHet: 0,
      qHetDt: 0,
      qDinhMuc: 0, // khả dụng định mức (lib/quota.js)
      qDinhMucDt: 0,
      kdDmBu: 0, // phần bù KD định mức âm của BV tư (SL)
      kdDmBuDt: 0,
      qCuDt: 0, // quota 1.4 (tiền), cho cờ tin cậy của đánh giá
      ytd: 0,
      qYtd: 0,
      qDtYtd: 0,
      kdBu: 0, // phần bù khả dụng âm của BV tư (SL)
      kdBuDt: 0,
      khLeft: 0,
      khLeftDt: 0,
      moKh: MONTHS.map(() => 0),
      moKhDt: MONTHS.map(() => 0),
      moAct: MONTHS.map(() => 0),
      moActDt: MONTHS.map(() => 0),
      khYtd: 0,
      khYtdDt: 0,
      moDn: MONTHS.map(() => 0),
      moDnDt: MONTHS.map(() => 0),
      dnYtd: 0,
      dnYtdDt: 0,
      slDauNam: 0,
      slUpd: 0,
      prodCount: 0,
      custCount: 0,
    });
    const add = (a, c) => {
      a.dt += c.dt;
      a.dtYtd += c.dtYtd;
      a.dtUpd += c.dtUpd;
      a.quotaFY += c.quotaFY;
      a.quotaFYDt += c.quotaFYDt;
      a.q14 += c.q14;
      a.q14Dt += c.q14Dt;
      a.qUpcoming += c.qUpcoming;
      a.qUpcomingDt += c.qUpcomingDt;
      a.qHet += c.qHet;
      a.qHetDt += c.qHetDt;
      a.qDinhMuc += c.qDinhMuc;
      a.qDinhMucDt += c.qDinhMucDt;
      a.kdDmBu += c.kdDmBu;
      a.kdDmBuDt += c.kdDmBuDt;
      a.qCuDt += c.qCuDt;
      a.ytd += c.ytd;
      a.qYtd += c.qYtd;
      a.qDtYtd += c.qDtYtd;
      a.kdBu += c.kdBu;
      a.kdBuDt += c.kdBuDt;
      a.khLeft += c.khLeft;
      a.khLeftDt += c.khLeftDt;
      for (let i = 0; i < 12; i++) {
        a.moKh[i] += c.moKh[i];
        a.moKhDt[i] += c.moKhDt[i];
        a.moAct[i] += c.moAct[i];
        a.moActDt[i] += c.moActDt[i];
        a.moDn[i] += c.moDn[i];
        a.moDnDt[i] += c.moDnDt[i];
      }
      a.khYtd += c.khYtd;
      a.khYtdDt += c.khYtdDt;
      a.dnYtd += c.dnYtd;
      a.dnYtdDt += c.dnYtdDt;
      a.slDauNam += c.slDauNam;
      a.slUpd += c.slUpd;
      a.prodCount += c.prodCount;
      return a;
    };
    // Thứ tự PS/KH: có DThu KH update xếp trước (giảm dần theo KH update); không có thì
    // xếp sau (giảm dần theo DThu thực hiện YTD); "Ngoài kế hoạch" luôn xuống cuối.
    const orderByUpd = (a, b) => {
      const oa = a.cust === OOP_CUST ? 1 : 0,
        ob = b.cust === OOP_CUST ? 1 : 0;
      if (oa !== ob) return oa - ob;
      const ha = (a.dtUpd || 0) > 0 ? 0 : 1,
        hb = (b.dtUpd || 0) > 0 ? 0 : 1;
      if (ha !== hb) return ha - hb;
      return ha === 0
        ? (b.dtUpd || 0) - (a.dtUpd || 0)
        : (b.dtYtd || 0) - (a.dtYtd || 0);
    };
    // Khả dụng = on hand − TH YTD, cộng phần bù để khả dụng âm của BV tư thành 0.
    const khaDung = (o) => o.q14 - o.ytd + o.kdBu;
    const khaDungDt = (o) => o.q14Dt - o.dtYtd + o.kdBuDt;
    // Đánh giá DThu dự kiến (chỉ admin xem): theo PS × KH × nhóm SP, bỏ BV tư và KH
    // ngoài kế hoạch; cấp trên chỉ đếm theo màu (lib/danhGia.js).
    const thangDaQua = Math.max(0, getCurIdx() + 1);
    const thangConLai = MONTHS.length - thangDaQua;
    const danhGia = (gp) =>
      danhGiaDuKien({
        target: gp.dt,
        duKien: gp.dtUpd,
        tieuChuan: gp.qDinhMucDt,
        thYtd: gp.dtYtd,
        quota14: gp.qCuDt,
        thangDaQua,
        thangConLai,
      });
    const tongDg = (list) => list.reduce((a, x) => congDg(a, x.dgTong), dgRong());
    const regions = Array.from(regMap.values()).map((reg) => {
      const psList = Array.from(reg.psMap.values()).map((ps) => {
        // Đệ quy: nhóm "Ngoài kế hoạch" có thêm 1 cấp KH thật (subs) trước khi tới Nhóm SP
        const buildCust = (c) => {
          // KH ngoài kế hoạch: quotaAvail = null → hiển thị "—" (không tính, không để âm)
          const avail = (o) => (c.oop ? null : khaDung(o));
          const availDt = (o) => (c.oop ? null : khaDungDt(o));
          // Nhóm SP dưới KH, và Sản phẩm dưới Nhóm SP
          const xet = !c.oop && !(bvTu && bvTu.has(String(c.custId || '')));
          const grps = Array.from(c.grpMap.values()).map((gp) => {
            const prods = Array.from(gp.prodMap.values()).map((pp) => ({
              ...pp,
              quotaAvail: avail(pp),
              quotaAvailDt: availDt(pp),
            }));
            prods.sort((a, b) => b.dt - a.dt);
            return {
              ...gp,
              _ps: ps.ps,
              _custId: c.custId || '',
              prods,
              prodCount: prods.length,
              quotaAvail: avail(gp),
              quotaAvailDt: availDt(gp),
              dg: xet ? danhGia(gp) : null,
            };
          });
          grps.sort((a, b) => b.dt - a.dt);
          const subs = Array.from(c.subMap.values()).map(buildCust);
          subs.sort((a, b) => b.ytd - a.ytd); // KH ngoài kế hoạch: xếp theo SL thực hiện
          return {
            ...c,
            grps,
            subs,
            prodCount: c.prods.size,
            quotaAvail: avail(c),
            quotaAvailDt: availDt(c),
            dgTong: grps.reduce((a, gp) => congDg(a, gp.dg), dgRong()),
          };
        };
        const custs = Array.from(ps.custMap.values()).map(buildCust);
        custs.sort(orderByUpd);
        const tot = custs.reduce(add, fold());
        tot.custCount = custs.length;
        return {
          ps: ps.ps,
          custs,
          ...tot,
          quotaAvail: khaDung(tot),
          quotaAvailDt: khaDungDt(tot),
          dgTong: tongDg(custs),
        };
      });
      psList.sort(orderByUpd);
      const tot = psList.reduce((a, p) => {
        add(a, p);
        a.custCount += p.custCount;
        return a;
      }, fold());
      return {
        region: reg.region,
        psList,
        ...tot,
        quotaAvail: khaDung(tot),
        quotaAvailDt: khaDungDt(tot),
        dgTong: tongDg(psList),
      };
    });
    regions.sort((a, b) => b.dt - a.dt);
    const grand = regions.reduce((a, rg) => {
      add(a, rg);
      a.custCount += rg.custCount;
      return a;
    }, fold());
    grand.quotaAvail = khaDung(grand);
    grand.quotaAvailDt = khaDungDt(grand);
    grand.dgTong = tongDg(regions);
    return {
      regions,
      grand,
    };
  }, [rows, psFilter, regionFilter, custFilter, groupFilter, search, bvTu]);
  const g = data.grand;
  // Thu gọn/mở phần thực hiện theo tháng (mặc định thu gọn → chỉ còn Luỹ kế YTD).
  const [showMonths, setShowMonths] = useState(false);
  const [viewMode, setViewMode] = useState('money');
  // Mốc đối chiếu thực hiện: 'upd' = KH update / DThu dự kiến, 'dn' = Target đầu năm.
  const [base, setBase] = useState('upd');
  SUM_SHOW_MONTHS = showMonths; // set trước khi render header/rows (chúng đọc biến module này)
  SUM_VIEW_MODE = viewMode;
  SUM_BASE = base;
  SUM_SHOW_DG = auth?.role === 'admin'; // tạm thời chỉ admin xem đánh giá dự kiến
  // Nút xuất Excel nằm trên thanh bộ lọc (do App vẽ) → đăng ký hàm xuất lên đó
  useEffect(() => {
    onExport(() => exportSummaryPS(data, base));
    return () => onExport(null);
  }, [data, base, onExport]);
  // Xuất giải trình 1 tháng (mặc định tháng hiện tại) theo PS × KH × nhóm SP đang hiện.
  // Chọn được các tháng của năm tài chính tới tháng hiện tại, mới nhất trước.
  // Tính mỗi lần render: admin đổi tháng hiện tại thì danh sách đổi theo.
  const curIdxGt = getCurIdx();
  const thangChonGt = (curIdxGt >= 0 ? MONTHS.slice(0, curIdxGt + 1) : MONTHS).slice().reverse();
  const [thangChon, setThangChon] = useState(CURRENT_MONTH);
  const thangGt = thangChonGt.includes(thangChon) ? thangChon : thangChonGt[0];
  const [xuatGt, setXuatGt] = useState(false);
  const xuatGiaiTrinh = async () => {
    setXuatGt(true);
    try {
      const r = await api('getGiaiTrinhThang', { month: thangGt });
      await exportGiaiTrinh(data, r.logs || [], thangGt);
    } catch (e) {
      alert('Lỗi xuất giải trình: ' + (e.message || e));
    }
    setXuatGt(false);
  };
  const nhanThang = (mo) => (mo ? `T${Number(mo.slice(5))}/${mo.slice(2, 4)}` : '');

  // ===== Chế độ trình chiếu =====
  // Bảng phủ toàn màn hình (Fullscreen API nếu trình duyệt cho, không thì chỉ phủ
  // cửa sổ), CSS zoom lên <table>, ẩn cột theo bộ riêng, ghim dòng + spotlight.
  const isAdmin = auth?.role === 'admin';
  const [present, setPresent] = useState(false);
  const [cotAnThuong, setCotAnThuong] = useState(() => docCotAn(LS_COT_AN.thuong, []));
  const [cotAnTc, setCotAnTc] = useState(() => docCotAn(LS_COT_AN.trinhChieu, BO_COT.baocao.an));
  const cotAn = present ? cotAnTc : cotAnThuong;
  SUM_HIDE = new Set(cotAn);
  const datCotAn = (arr) => {
    (present ? setCotAnTc : setCotAnThuong)(arr);
    try {
      localStorage.setItem(present ? LS_COT_AN.trinhChieu : LS_COT_AN.thuong, JSON.stringify(arr));
    } catch {
      /* hết chỗ / chặn localStorage: chỉ áp trong phiên */
    }
  };
  const [zoom, setZoom] = useState(1);
  const [fit, setFit] = useState(true); // tự vừa khít bề ngang
  const [pins, setPins] = useState(() => new Set()); // data-k của các dòng đã ghim
  const [spot, setSpot] = useState(false);
  const tblRef = useRef(null);
  const colStyleRef = useRef(null);
  const hoverCol = useRef(-1);
  const fsCuaTa = useRef(false); // fullscreen do màn này bật → tự thoát cùng
  const zoomEff = present ? zoom : 1;
  const doiZoom = useCallback((buoc) => {
    setFit(false);
    setZoom((z) => Math.min(3, Math.max(0.5, Math.round((z + buoc * 0.1) * 100) / 100)));
  }, []);
  const vuaKhit = useCallback(() => {
    const box = boxRef.current;
    const tbl = tblRef.current;
    if (!box || !tbl || !tbl.offsetWidth) return;
    // offsetWidth của bảng là bề rộng CHƯA nhân zoom (đã đo trên Chromium).
    const z = Math.floor(((box.clientWidth - 2) / tbl.offsetWidth) * 100) / 100;
    setZoom(Math.min(3, Math.max(0.5, z)));
  }, [boxRef]);
  const batTrinhChieu = useCallback(() => {
    setPresent(true);
    setFit(true);
    const el = document.documentElement;
    if (el.requestFullscreen && !document.fullscreenElement) {
      el.requestFullscreen()
        .then(() => {
          fsCuaTa.current = true;
        })
        .catch(() => {});
    }
  }, []);
  const thoatTrinhChieu = useCallback(() => {
    setPresent(false);
    setSpot(false);
    if (fsCuaTa.current && document.fullscreenElement) document.exitFullscreen().catch(() => {});
    fsCuaTa.current = false;
  }, []);
  // Esc của trình duyệt thoát fullscreen trước (keydown không tới) → thoát theo.
  useEffect(() => {
    const on = () => {
      if (!document.fullscreenElement && fsCuaTa.current) {
        fsCuaTa.current = false;
        setPresent(false);
        setSpot(false);
      }
    };
    document.addEventListener('fullscreenchange', on);
    return () => {
      document.removeEventListener('fullscreenchange', on);
      if (fsCuaTa.current && document.fullscreenElement) document.exitFullscreen().catch(() => {});
    };
  }, []);
  // Ghi zoom / cờ trình chiếu lên box cho useStickyRows quy đổi toạ độ, rồi báo
  // resize để các hook layout (ghim dòng, thanh cuộn ngang) đo lại.
  useLayoutEffect(() => {
    const box = boxRef.current;
    if (!box) return;
    box.dataset.zoom = String(zoomEff);
    box.dataset.present = present ? '1' : '';
    const ev = new Event('resize');
    ev._sumPs = true;
    window.dispatchEvent(ev);
  }, [zoomEff, present, boxRef]);
  useLayoutEffect(() => {
    if (present && fit) vuaKhit();
  }, [present, fit, vuaKhit, cotAn, showMonths, viewMode, base, data]);
  useEffect(() => {
    if (!present || !fit) return;
    const on = (e) => {
      if (!e._sumPs) vuaKhit();
    };
    window.addEventListener('resize', on);
    // Mở / gập dòng có thể làm cột tên rộng ra (tên KH dài) → khít lại.
    // offsetWidth không phụ thuộc zoom nên không tạo vòng lặp.
    const tb = tblRef.current && tblRef.current.tBodies[0];
    const mo = tb && typeof MutationObserver === 'function' ? new MutationObserver(() => vuaKhit()) : null;
    if (mo) mo.observe(tb, { childList: true });
    return () => {
      window.removeEventListener('resize', on);
      if (mo) mo.disconnect();
    };
  }, [present, fit, vuaKhit]);
  // Trang phía sau không cuộn theo; Ctrl + lăn chuột = zoom bảng.
  useEffect(() => {
    if (!present) return;
    const box = boxRef.current;
    const colStyle = colStyleRef.current;
    const old = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    const onWheel = (e) => {
      if (!e.ctrlKey) return;
      e.preventDefault();
      doiZoom(e.deltaY < 0 ? 1 : -1);
    };
    box && box.addEventListener('wheel', onWheel, { passive: false });
    return () => {
      document.body.style.overflow = old;
      box && box.removeEventListener('wheel', onWheel);
      if (colStyle) colStyle.textContent = '';
      hoverCol.current = -1;
    };
  }, [present, boxRef, doiZoom]);
  // Phím tắt: F bật / tắt, Esc thoát, + − zoom, 0 vừa khít, S spotlight, C bỏ ghim.
  useEffect(() => {
    const onKey = (e) => {
      const t = e.target;
      if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
      if (e.ctrlKey || e.metaKey || e.altKey || noteInfo) return;
      const k = e.key;
      if (!present) {
        if (k !== 'f' && k !== 'F') return;
        batTrinhChieu();
      } else if (k === 'Escape' || k === 'f' || k === 'F') thoatTrinhChieu();
      else if (k === '+' || k === '=') doiZoom(1);
      else if (k === '-' || k === '_') doiZoom(-1);
      else if (k === '0') setFit(true);
      else if (k === 's' || k === 'S') setSpot((v) => !v);
      else if (k === 'c' || k === 'C') setPins(new Set());
      else return;
      e.preventDefault();
    };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [present, noteInfo, batTrinhChieu, thoatTrinhChieu, doiZoom]);
  // Click ô số = ghim / bỏ ghim dòng; click ô tên vẫn mở / gập như thường.
  const onTblClickCap = (e) => {
    if (!present) return;
    const td = e.target.closest && e.target.closest('td');
    if (!td || td.cellIndex === 0 || e.target.closest('button')) return;
    const k = td.parentElement && td.parentElement.dataset.k;
    if (!k) return;
    e.stopPropagation();
    setPins((s0) => {
      const s1 = new Set(s0);
      if (s1.has(k)) s1.delete(k);
      else s1.add(k);
      return s1;
    });
  };
  // Tô cột dưới con trỏ: ghi thẳng vào thẻ <style> (không render lại cả bảng).
  const onTblOver = (e) => {
    const td = e.target.closest && e.target.closest('tbody td');
    const i = td ? td.cellIndex : -1;
    if (i === hoverCol.current || !colStyleRef.current) return;
    hoverCol.current = i;
    colStyleRef.current.textContent =
      i > 0
        ? `.pres-tbl tbody td:nth-child(${i + 1}){background-image:linear-gradient(rgba(37,99,235,.10),rgba(37,99,235,.10))}`
        : '';
  };
  const onTblLeave = () => {
    hoverCol.current = -1;
    if (colStyleRef.current) colStyleRef.current.textContent = '';
  };
  const cssGhim = useMemo(() => {
    if (!pins.size) return '';
    const sel = [...pins].map((k) => `[data-k="${CSS.escape(k)}"]`);
    let css =
      sel.map((x) => `.pres-tbl tbody tr${x} > td`).join(',') +
      '{background-image:linear-gradient(rgba(250,204,21,.38),rgba(250,204,21,.38)) !important}';
    if (spot) {
      const khac = '.pres-tbl tbody tr' + sel.map((x) => `:not(${x})`).join('');
      css +=
        `${khac} > td,${khac} > td *{color:#cbd5e1 !important}` +
        `${khac} > td span[class*="bg-"]{opacity:.35}`;
    }
    return css;
  }, [pins, spot]);
  const moTaLoc =
    [
      ['Miền', regionFilter],
      ['PS', psFilter],
      ['KH', custFilter],
      ['Nhóm SP', groupFilter],
    ]
      .filter(([, v]) => v && v.length)
      .map(([n, v]) => `${n}: ${v.slice(0, 3).join(', ')}${v.length > 3 ? ` +${v.length - 3}` : ''}`)
      .concat(search && search.trim() ? [`Tìm: "${search.trim()}"`] : [])
      .join(' · ') || 'Toàn bộ';
  const btn =
    'inline-flex items-center gap-1.5 px-3 py-1.5 text-[12px] font-medium rounded-md border border-slate-200 bg-white text-slate-600 hover:bg-slate-50';
  return (
    <React.Fragment>
      <GiaiTrinhModal
        info={noteInfo}
        onClose={() => setNoteInfo(null)}
        auth={auth}
      />
      <div className="px-6 pb-8">
        <div
          className={
            present
              ? 'fixed inset-0 z-[500] bg-white flex flex-col'
              : 'bg-white rounded-lg border border-slate-200 overflow-hidden'
          }
        >
          {present && <style>{cssGhim}</style>}
          <style ref={colStyleRef} />
          <div
            className={
              'flex items-center gap-2 px-3 py-2 border-b border-slate-100 bg-slate-50/50 ' +
              (present ? 'flex-wrap' : 'justify-end')
            }
          >
            {present && (
              <div className="mr-auto min-w-0 pr-2">
                <div className="text-[15px] font-bold text-slate-800 truncate">
                  Tổng hợp theo PS · {viewMode === 'money' ? 'Doanh thu' : 'Số lượng'} · so với{' '}
                  {base === 'dn' ? 'Target đầu năm' : 'KH update'}
                </div>
                <div className="text-[11.5px] text-slate-500 truncate">
                  {moTaLoc}
                  {ngayCapNhat ? ` · Dữ liệu cập nhật đến ngày ${ngayCapNhat}` : ''}
                </div>
              </div>
            )}
            {!present && <div className="inline-flex items-center rounded-md border border-amber-200 bg-white overflow-hidden text-[12px] font-medium">
              <button
                onClick={xuatGiaiTrinh}
                disabled={xuatGt}
                title={`Xuất Excel giải trình ${nhanThang(thangGt)} theo PS × Khách hàng × Nhóm SP đang hiện (chưa có giải trình thì để trống; KH / TH YTD luỹ kế tới hết tháng chọn)`}
                className="px-3 py-1.5 text-amber-700 hover:bg-amber-50 disabled:opacity-60"
              >
                {xuatGt ? 'Đang xuất…' : '📝 Xuất giải trình'}
              </button>
              <select
                value={thangGt}
                onChange={(e) => setThangChon(e.target.value)}
                disabled={xuatGt}
                title="Chọn tháng giải trình cần xuất"
                className="py-1.5 pl-2 pr-1 border-l border-amber-200 text-amber-700 bg-white outline-none cursor-pointer"
              >
                {thangChonGt.map((mo) => (
                  <option key={mo} value={mo}>
                    {nhanThang(mo)}
                  </option>
                ))}
              </select>
            </div>}
            <div className="inline-flex items-center rounded-md border border-slate-200 bg-white overflow-hidden text-[12px] font-medium">
              <span className="px-2.5 py-1.5 text-slate-400 border-r border-slate-200">So TH với</span>
              {[
                ['upd', 'KH update', 'Thực hiện so với KH update (DThu dự kiến)'],
                ['dn', 'Target đầu năm', 'Thực hiện so với Target đầu năm theo tháng, YTD và cả năm'],
              ].map(([k, label, tip]) => (
                <button
                  key={k}
                  onClick={() => setBase(k)}
                  title={tip}
                  className={
                    'px-3 py-1.5 ' +
                    (base === k
                      ? 'bg-emerald-600 text-white'
                      : 'text-slate-600 hover:bg-slate-50')
                  }
                >
                  {label}
                </button>
              ))}
            </div>
            <button
              onClick={() => setViewMode((m) => (m === 'money' ? 'qty' : 'money'))}
              title={viewMode === 'money' ? 'Chuyển sang xem Số lượng' : 'Chuyển sang xem Doanh thu'}
              className="inline-flex items-center gap-1.5 px-3 py-1.5 text-[12px] font-medium rounded-md border border-slate-200 bg-white text-slate-600 hover:bg-slate-50"
            >
              {viewMode === 'money' ? '💰 Doanh thu' : '📦 Số lượng'}
            </button>
            <button
              onClick={() => setShowMonths((s) => !s)}
              title={
                showMonths
                  ? 'Thu gọn, chỉ hiện tháng hiện tại + Luỹ kế YTD'
                  : 'Hiện chi tiết doanh thu theo từng tháng'
              }
              className="inline-flex items-center gap-1.5 px-3 py-1.5 text-[12px] font-medium rounded-md border border-slate-200 bg-white text-slate-600 hover:bg-slate-50"
            >
              {showMonths ? '▾ Thu gọn theo tháng' : '▸ Chi tiết theo tháng'}
            </button>
            <CotMenu an={cotAn} onDoi={datCotAn} base={base} isAdmin={isAdmin} present={present} btn={btn} />
            {present ? (
              <React.Fragment>
                <div className="inline-flex items-center rounded-md border border-slate-200 bg-white overflow-hidden text-[12px] font-medium">
                  <button
                    onClick={() => doiZoom(-1)}
                    title="Thu nhỏ (phím −, hoặc Ctrl + lăn chuột)"
                    className="px-2.5 py-1.5 text-slate-600 hover:bg-slate-50"
                  >
                    −
                  </button>
                  <span className="px-2 py-1.5 min-w-[52px] text-center tabular-nums text-slate-700 border-x border-slate-200">
                    {Math.round(zoom * 100)}%
                  </span>
                  <button
                    onClick={() => doiZoom(1)}
                    title="Phóng to (phím +, hoặc Ctrl + lăn chuột)"
                    className="px-2.5 py-1.5 text-slate-600 hover:bg-slate-50"
                  >
                    +
                  </button>
                  <button
                    onClick={() => setFit(true)}
                    title="Fit: vừa khít bề ngang màn hình (phím 0)"
                    className={
                      'px-2.5 py-1.5 border-l border-slate-200 ' +
                      (fit ? 'bg-emerald-600 text-white' : 'text-slate-600 hover:bg-slate-50')
                    }
                  >
                    ↔ Fit
                  </button>
                </div>
                <button
                  onClick={() => setSpot((v) => !v)}
                  title="Click vào ô số của một dòng để ghim (tô vàng), click lại để bỏ. Spotlight làm mờ mọi dòng chưa ghim (phím S)."
                  className={
                    btn + (spot ? ' !bg-amber-500 !text-white !border-amber-500' : '')
                  }
                >
                  🔦 Spotlight
                </button>
                {pins.size > 0 && (
                  <button onClick={() => setPins(new Set())} title="Bỏ hết dòng đã ghim (phím C)" className={btn}>
                    ✕ Bỏ ghim ({pins.size})
                  </button>
                )}
                <button onClick={thoatTrinhChieu} title="Thoát trình chiếu (Esc)" className={btn}>
                  ⤫ Thoát
                </button>
              </React.Fragment>
            ) : (
              <button
                onClick={batTrinhChieu}
                title="Trình chiếu toàn màn hình: phóng to, ẩn cột, ghim dòng (phím F)"
                className={btn}
              >
                🖥 Trình chiếu
              </button>
            )}
          </div>
          <div
            ref={boxRef}
            className={'overflow-auto summary-scroll' + (present ? ' pres-box flex-1 min-h-0' : '')}
          >
            <table
              ref={tblRef}
              className={'border-collapse sticky-head' + (present ? ' pres-tbl' : ' w-full')}
              style={present ? { zoom: zoomEff, width: 'max-content' } : undefined}
              onClickCapture={onTblClickCap}
              onMouseOver={present ? onTblOver : undefined}
              onMouseLeave={present ? onTblLeave : undefined}
            >
              <thead>
                <SummaryHead />
              </thead>
              <tbody>
                {data.regions.map((rg) => (
                  <SummaryRegionRow key={rg.region} reg={rg} />
                ))}
                <tr data-k="TỔNG CỘNG" className="bg-slate-800 text-white font-semibold">
                  <td className="px-3 py-2.5 text-[12.5px] border-t-2 border-slate-900 sticky left-0 z-10 bg-slate-800">
                    TỔNG CỘNG
                  </td>
                  <StatCells d={g} dark />
                  {vis('gt') && <td className="px-4 py-2.5" />}
                </tr>
              </tbody>
            </table>
          </div>
        </div>
        <p className="text-[11px] text-slate-400 mt-2">
          {viewMode === 'money'
            ? 'Chế độ Doanh thu: tất cả giá trị = SL × đơn giá (triệu VNĐ). '
            : 'Chế độ Số lượng: tất cả giá trị = SL; đơn giá hiện ở dòng sản phẩm. '}
          {base === 'dn'
            ? 'Target = Target đầu năm (SL kế hoạch gốc), TH = thực hiện, % = TH / Target. Luỹ kế YTD tính đến hết tháng hiện tại. Tốc độ TH YTD = TH YTD / Target cả năm; tốc độ Target YTD = Target YTD / Target cả năm; CL = tốc độ TH − tốc độ Target. Cả năm: % HT = TH YTD / Target đầu năm; Còn lại = Target đầu năm − TH YTD.'
            : 'KH = KH update, TH = thực hiện, % = TH / KH. Luỹ kế YTD tính đến hết tháng hiện tại. Tốc độ TH YTD = TH YTD / KH update cả năm; tốc độ KH YTD = KH YTD / KH update cả năm; CL = tốc độ TH − tốc độ KH.'}{' '}
          Quota: On
          hand = quota thầu cũ + quota chính / BS đã tới tháng và còn hiệu lực (đợt đã hết hạn chỉ tính
          phần đã bán khi còn hạn); Upcoming = chưa tới tháng hoặc đợt chưa
          đủ tháng / hiệu lực; Hết HL = quota hết hạn mà chưa bán, không vào Tổng quota; Khả dụng = On
          hand − TH YTD; {NHAN_KD_DM} = quota 1.4 + quota chính / BS × số tháng hiệu
          lực (từ tháng thầu + 3) nằm trong năm tài chính / hiệu lực − TH YTD.
        </p>
      </div>
    </React.Fragment>
  );
}
const chCls = (v) =>
  v > 0 ? 'text-emerald-700' : v < 0 ? 'text-red-600' : 'text-slate-400';
// % Thực hiện YTD = DThu thực hiện YTD / DThu KH update cả năm
const pctYtd = (th, kh) => (kh > 0 ? ((th / kh) * 100).toFixed(1) + '%' : '—');

// ===== Cột theo tháng (doanh thu) cho màn Tổng hợp theo PS — giống bố cục màn SP =====
const getSumCurIdx = () => Math.max(0, getCurIdx());
const moHasAct = (i) => i <= getSumCurIdx(); // tháng đã qua/hiện tại mới có TH → 3 cột con; tháng sau chỉ 1 cột KH
const moBgSum = (i) =>
  MONTHS[i] === CURRENT_MONTH ? 'bg-blue-50/50' : i % 2 ? 'bg-slate-50/60' : '';
const pctTxtSum = (th, kh) =>
  kh > 0 ? Math.round((th / kh) * 100) + '%' : '—';
const pctClsSum = (th, kh) => {
  if (!(kh > 0)) return 'text-slate-300';
  return Math.round((th / kh) * 100) >= 90 ? 'text-green-700' : 'text-red-600';
};
// Nút "chi tiết theo tháng": khi false chỉ hiện THÁNG HIỆN TẠI + Luỹ kế YTD; khi true hiện đủ 12 tháng.
// SummaryView set biến này trước khi render con (giống cơ chế MASK_MONEY).
let SUM_SHOW_MONTHS = false;
let SUM_VIEW_MODE = 'money'; // 'money' | 'qty'
let SUM_BASE = 'upd'; // 'upd' (KH update) | 'dn' (Target đầu năm)
let SUM_SHOW_DG = false; // cột Đánh giá dự kiến — chỉ admin
// ===== Ẩn / hiện cột (màn thường và chế độ trình chiếu lưu riêng) =====
// SummaryView set SUM_HIDE trước khi render header / dòng, như các biến ở trên.
let SUM_HIDE = new Set();
const vis = (k) => !SUM_HIDE.has(k);
const demCot = (keys) => keys.filter((k) => k && vis(k)).length;
// Lọc một nhóm cột [[khoá, phần tử], …] theo SUM_HIDE; cột cuối còn hiện nhận
// đường kẻ đóng nhóm (`dong`) để nhóm vẫn có vạch ngăn khi ẩn bớt cột cuối.
const nhomCot = (items, dong) => {
  const v = items.filter((x) => x && vis(x[0])).map((x) => x[1]);
  if (v.length && dong) {
    const i = v.length - 1;
    v[i] = React.cloneElement(v[i], { className: v[i].props.className + ' ' + dong });
  }
  return v;
};
const COT_THANG = ['mk', 'ma', 'mp'];
const COT_YTD = ['yk', 'ya', 'yp', 'ytd', 'ykp', 'ycl'];
const cotTarget = () => (SUM_BASE === 'dn' ? ['dt', 'du', 'ch', 'kl'] : ['dt', 'du', 'dp', 'ch', 'kl']);
const COT_QUOTA = ['q14', 'qup', HIEN_HET_HIEU_LUC && 'qhet', 'q', 'qth', 'qav', 'qdm'].filter(Boolean);
// Danh sách cột cho menu "Cột": nhãn theo mốc so sánh đang chọn.
const cotNhom = (base, isAdmin) => [
  { ten: 'Theo tháng', cot: [['mk', base === 'dn' ? 'Target tháng' : 'KH tháng'], ['ma', 'TH tháng'], ['mp', '% TH tháng']] },
  {
    ten: 'Luỹ kế YTD',
    cot: [
      ['yk', base === 'dn' ? 'Target YTD' : 'KH YTD'], ['ya', 'TH YTD'], ['yp', '% TH YTD'],
      ['ytd', 'Tốc độ TH YTD'], ['ykp', base === 'dn' ? 'Tốc độ Target YTD' : 'Tốc độ KH YTD'], ['ycl', 'CL tốc độ'],
    ],
  },
  {
    ten: base === 'dn' ? 'Cả năm' : 'Target',
    cot: [
      ['dt', 'Target đầu năm'],
      ['du', base === 'dn' ? 'TH YTD' : 'DThu dự kiến'],
      ...(base === 'dn' ? [] : [['dp', '% Dự kiến / Target']]),
      ['ch', base === 'dn' ? '% HT năm' : 'Chênh lệch'],
      ['kl', base === 'dn' ? 'Còn lại' : 'KH còn lại'],
    ],
  },
  {
    ten: 'Quota',
    cot: [
      ['q14', 'On hand'], ['qup', 'Upcoming'], ...(HIEN_HET_HIEU_LUC ? [['qhet', 'Hết HL']] : []),
      ['q', 'Tổng quota'], ['qth', 'TH YTD'], ['qav', 'Khả dụng'], ['qdm', NHAN_KD_DM],
    ],
  },
  { ten: 'Khác', cot: [...(isAdmin ? [['dg', 'Đánh giá']] : []), ['gt', 'Giải trình']] },
];
// Bộ cột dựng sẵn = danh sách khoá cột bị ẩn.
const BO_COT = {
  baocao: { ten: 'Báo cáo sếp', an: ['ytd', 'ykp', 'q14', 'qup', 'qhet', 'q', 'qth', 'qav', 'qdm', 'dg', 'gt'] },
  quota: {
    ten: 'Quota',
    an: ['mk', 'ma', 'mp', 'yk', 'ya', 'yp', 'ytd', 'ykp', 'ycl', 'dt', 'dp', 'ch', 'kl', 'dg', 'gt'],
  },
  daydu: { ten: 'Đầy đủ', an: [] },
};
const LS_COT_AN = { thuong: 'sumps.cotAn.thuong', trinhChieu: 'sumps.cotAn.trinhChieu' };
const docCotAn = (k, macDinh) => {
  try {
    const v = JSON.parse(localStorage.getItem(k));
    return Array.isArray(v) ? v : macDinh;
  } catch {
    return macDinh;
  }
};
const baseLbl = () => (SUM_BASE === 'dn' ? 'Target' : 'KH');
const fmtSL = (v) => (!v ? '—' : Math.round(v).toLocaleString('en-US'));
// Các cột tháng hiển thị: mặc định chỉ tháng hiện tại; bấm "Chi tiết theo tháng" thì hiện cả 12.
const sumMonthIdxs = () =>
  SUM_SHOW_MONTHS
    ? MONTHS.map((_, i) => i)
    : getCurIdx() >= 0
      ? [getCurIdx()]
      : [];

// Menu chọn cột: bộ dựng sẵn + checkbox theo nhóm. `an` = khoá cột đang ẩn.
function CotMenu({ an, onDoi, base, isAdmin, present, btn }) {
  const [mo, setMo] = useState(false);
  const ref = useRef(null);
  useEffect(() => setMo(false), [present]); // đổi chế độ thì đóng menu (bộ cột khác nhau)
  useEffect(() => {
    if (!mo) return;
    const h = (e) => {
      if (ref.current && !ref.current.contains(e.target)) setMo(false);
    };
    document.addEventListener('mousedown', h);
    return () => document.removeEventListener('mousedown', h);
  }, [mo]);
  const anSet = new Set(an);
  const nhom = cotNhom(base, isAdmin);
  const soAn = nhom.flatMap((g) => g.cot).filter(([k]) => anSet.has(k)).length;
  const doi = (keys, hien) => {
    const s1 = new Set(an);
    keys.forEach((k) => (hien ? s1.delete(k) : s1.add(k)));
    onDoi([...s1]);
  };
  return (
    <div ref={ref} className="relative">
      <button onClick={() => setMo((v) => !v)} title="Chọn cột hiển thị" className={btn}>
        ☰ Cột{soAn ? ` (ẩn ${soAn})` : ''} ▾
      </button>
      {mo && (
        <div className="absolute right-0 top-full mt-1 z-[60] w-[280px] max-h-[70vh] overflow-auto bg-white border border-slate-200 rounded-lg shadow-lg p-2 text-[12px]">
          <div className="text-[10.5px] uppercase tracking-wide text-slate-400 px-1 pb-1">Bộ cột</div>
          <div className="flex flex-wrap gap-1 pb-2 mb-1 border-b border-slate-100">
            {Object.entries(BO_COT).map(([id, b]) => (
              <button
                key={id}
                onClick={() => onDoi(b.an)}
                className="px-2 py-1 rounded border border-slate-200 text-slate-600 hover:bg-slate-50"
              >
                {b.ten}
              </button>
            ))}
          </div>
          {nhom.map((g) => {
            const keys = g.cot.map((c) => c[0]);
            const nHien = keys.filter((k) => !anSet.has(k)).length;
            return (
              <div key={g.ten} className="py-1">
                <label className="flex items-center gap-2 px-1 font-semibold text-slate-700 cursor-pointer">
                  <input
                    type="checkbox"
                    checked={nHien === keys.length}
                    ref={(el) => {
                      if (el) el.indeterminate = nHien > 0 && nHien < keys.length;
                    }}
                    onChange={(e) => doi(keys, e.target.checked)}
                  />
                  {g.ten}
                </label>
                <div className="pl-6">
                  {g.cot.map(([k, ten]) => (
                    <label key={k} className="flex items-center gap-2 py-0.5 text-slate-600 cursor-pointer">
                      <input type="checkbox" checked={!anSet.has(k)} onChange={(e) => doi([k], e.target.checked)} />
                      {ten}
                    </label>
                  ))}
                </div>
              </div>
            );
          })}
          <div className="pt-1.5 mt-1 border-t border-slate-100 text-[10.5px] text-slate-400 px-1">
            Áp cho {present ? 'chế độ trình chiếu' : 'màn thường'} (hai chế độ lưu riêng, trên máy này). Xuất Excel vẫn đủ cột.
          </div>
        </div>
      )}
    </div>
  );
}

// Header 2 tầng cho màn Tổng hợp theo PS.
function SummaryHead() {
  const base =
    'font-semibold uppercase tracking-wide border-b border-slate-200';
  const monthThOf = (i) => {
    const m = MONTH_LABELS[i];
    const n = moHasAct(i) ? demCot(COT_THANG) : demCot(['mk']);
    if (!n) return null;
    const tone =
      MONTHS[i] < CURRENT_MONTH
        ? 'bg-teal-50/60 text-teal-700'
        : MONTHS[i] === CURRENT_MONTH
          ? 'bg-blue-100/60 text-blue-700'
          : 'bg-blue-50/40 text-blue-600';
    return (
      <th
        key={'mh' + i}
        colSpan={moHasAct(i) ? n : undefined}
        rowSpan={moHasAct(i) ? undefined : 2}
        className={`px-2 py-1.5 text-[10px] ${base} border-r align-bottom ${moHasAct(i) ? 'text-center' : 'text-right'} ${tone}`}
      >
        {m}
      </th>
    );
  };
  const sub = (key, tone, pctLabel = '%') => nhomCot([
    ['mk', <th
      key={key + 'k'}
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-slate-500 border-b border-slate-200 ${tone}`}
    >
      {baseLbl()}
    </th>],
    ['ma', <th
      key={key + 'a'}
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-green-600 border-b border-slate-200 ${tone}`}
    >
      TH
    </th>],
    ['mp', <th
      key={key + 'p'}
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-slate-500 border-r border-b border-slate-200 whitespace-nowrap ${tone}`}
    >
      {pctLabel}
    </th>],
  ], 'border-r');
  // Nhóm Luỹ kế YTD: KH · TH · % TH YTD · tốc độ TH YTD · tốc độ KH YTD · CL tốc độ (chỉ cột cuối có border-r đóng nhóm).
  const ybg = 'bg-amber-50/40';
  const ytdSub = nhomCot([
    ['yk', <th
      key="ytk"
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-slate-500 border-b border-slate-200 ${ybg}`}
    >
      {baseLbl()}
    </th>],
    ['ya', <th
      key="yta"
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-green-600 border-b border-slate-200 ${ybg}`}
    >
      TH
    </th>],
    ['yp', <th
      key="ytp"
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-slate-500 border-b border-slate-200 whitespace-nowrap ${ybg}`}
    >
      % TH YTD
    </th>],
    ['ytd', <th
      key="yttd"
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-slate-500 border-b border-slate-200 whitespace-nowrap ${ybg}`}
    >
      tốc độ TH YTD
    </th>],
    ['ykp', <th
      key="ytkp"
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-slate-500 border-b border-slate-200 whitespace-nowrap ${ybg}`}
    >
      tốc độ {baseLbl()} YTD
    </th>],
    ['ycl', <th
      key="ytcl"
      className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-slate-500 border-r border-b border-slate-200 whitespace-nowrap ${ybg}`}
    >
      CL tốc độ
    </th>],
  ], 'border-r');
  return (
    <React.Fragment>
      {React.createElement(
        'tr',
        { className: 'bg-slate-100' },
        <th
          rowSpan={2}
          className={`px-4 py-2 text-left text-[11px] ${base} border-r text-slate-600 align-bottom sticky left-0 z-[11] bg-slate-100`}
          style={{ minWidth: 200 }}
        >
          Miền / PS / Khách hàng
        </th>,
        ...sumMonthIdxs().map(monthThOf).filter(Boolean),
        demCot(COT_YTD) > 0 && <th
          key="gytd"
          colSpan={demCot(COT_YTD)}
          className="px-3 py-1.5 text-center text-[11px] font-bold uppercase tracking-wide text-amber-800 border-r border-b border-slate-200 bg-amber-50/60"
        >
          Luỹ kế YTD
        </th>,
        demCot(cotTarget()) > 0 && <th
          key="gtg"
          colSpan={demCot(cotTarget())}
          className="px-3 py-1.5 text-center text-[11px] font-bold uppercase tracking-wide text-emerald-800 border-r border-b border-slate-200 bg-emerald-50/60"
        >
          {SUM_BASE === 'dn' ? 'Cả năm' : 'Target'}
        </th>,
        demCot(COT_QUOTA) > 0 && <th
          key="gq"
          colSpan={demCot(COT_QUOTA)}
          className="px-3 py-1.5 text-center text-[11px] font-bold uppercase tracking-wide text-teal-800 border-r border-b border-slate-200 bg-teal-50/60"
        >
          Quota
        </th>,
        SUM_SHOW_DG && vis('dg') && <th
          key="dg"
          rowSpan={2}
          title="Đánh giá DThu dự kiến theo PS × KH × nhóm SP (không xét BV tư). Dthu tiêu chuẩn = quota định mức cả năm. Ô màu: % dự kiến / target (ngưỡng 90%) × % dự kiến / Dthu tiêu chuẩn (90–110%). ⚠ = dồn cuối năm, ? = quota thầu cũ chiếm > 50% nên kết luận chưa chắc. Cấp trên đếm số nhóm theo màu."
          className={`px-2 py-2 text-center text-[11px] ${base} border-r text-indigo-700 align-bottom bg-indigo-50/60`}
          style={{ minWidth: 120 }}
        >
          Đánh giá
        </th>,
        vis('gt') && <th
          key="gt"
          rowSpan={2}
          className={`px-2 py-2 text-center text-[11px] ${base} text-amber-700 align-bottom`}
          style={{ width: 90 }}
        >
          Giải trình
        </th>,
      )}
      {React.createElement(
        'tr',
        { className: 'bg-slate-100' },
        ...sumMonthIdxs().flatMap((i) =>
          moHasAct(i)
            ? sub('s' + i, MONTHS[i] === CURRENT_MONTH ? 'bg-blue-50/40' : '')
            : [],
        ),
        ...ytdSub,
        ...nhomCot([
        ['dt', <th
          key="tdt"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-emerald-700 border-b border-slate-200 bg-emerald-50/40 whitespace-nowrap`}
        >
          {SUM_VIEW_MODE === 'qty' ? 'SL đầu năm' : 'Target đầu năm'}
        </th>],
        ['du', <th
          key="tdu"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-blue-600 border-b border-slate-200 bg-emerald-50/40 whitespace-nowrap`}
        >
          {SUM_BASE === 'dn' ? 'TH YTD' : SUM_VIEW_MODE === 'qty' ? 'SL dự kiến' : 'DThu dự kiến'}
        </th>],
        SUM_BASE !== 'dn' && ['dp', <th
          key="tpct"
          title={SUM_VIEW_MODE === 'qty' ? 'SL dự kiến / SL đầu năm' : 'DThu dự kiến / Target đầu năm'}
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-emerald-700 border-b border-slate-200 bg-emerald-50/40 whitespace-nowrap`}
        >
          {SUM_VIEW_MODE === 'qty' ? '% Dự kiến / SL ĐN' : '% Dự kiến / Target'}
        </th>],
        ['ch', <th
          key="tch"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-emerald-700 border-b border-slate-200 bg-emerald-50/40 whitespace-nowrap`}
        >
          {SUM_BASE === 'dn' ? '% HT năm' : 'Chênh lệch'}
        </th>],
        ['kl', <th
          key="tkl"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-purple-600 border-r border-b border-slate-200 bg-emerald-50/40 whitespace-nowrap`}
        >
          {SUM_BASE === 'dn' ? 'Còn lại' : 'KH còn lại'}
        </th>],
        ], 'border-r'),
        ...nhomCot([
        ['q14', <th
          key="qq14"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-teal-700 border-b border-slate-200 bg-teal-50/40 whitespace-nowrap`}
        >
          On hand
        </th>],
        ['qup', <th
          key="qqup"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-teal-700 border-b border-slate-200 bg-teal-50/40 whitespace-nowrap`}
        >
          Upcoming
        </th>],
        HIEN_HET_HIEU_LUC && ['qhet', <th
          key="qqhet"
          title="Quota đã hết hạn mà chưa bán. Phần đã bán khi còn hạn vẫn nằm trong On hand. Không tính vào Tổng quota / Khả dụng."
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-red-600 border-b border-slate-200 bg-teal-50/40 whitespace-nowrap`}
        >
          Hết HL
        </th>],
        ['q', <th
          key="qqfy"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-teal-700 border-b border-slate-200 bg-teal-50/40 whitespace-nowrap`}
        >
          Tổng quota
        </th>],
        ['qth', <th
          key="qqth"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-green-600 border-b border-slate-200 bg-teal-50/40 whitespace-nowrap`}
        >
          TH YTD
        </th>],
        ['qav', <th
          key="qqav"
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-teal-700 border-b border-slate-200 bg-teal-50/40 whitespace-nowrap`}
        >
          Khả dụng
        </th>],
        ['qdm', <th
          key="qqdm"
          title="Khả dụng định mức = quota 1.4 (thầu cũ: đợt đã khớp HĐ lấy quota × số tháng hiệu lực trong năm / số tháng hiệu lực còn lại từ đầu năm; chưa khớp HĐ tính đủ) + phần quota thầu chính / BS dùng được trong năm tài chính (quota × số tháng hiệu lực trong năm / hiệu lực; chưa liên kết HĐ thì hiệu lực tính từ tháng thầu + 3) − TH YTD. Đợt đã hết hạn trước tháng hiện tại chỉ tính phần đã bán trong hạn. BV tư âm tính là 0."
          className={`px-2 py-1 text-right text-[9.5px] font-medium uppercase text-purple-600 border-r border-b border-slate-200 bg-teal-50/40 whitespace-nowrap`}
        >
          {NHAN_KD_DM}
        </th>],
        ], 'border-r'),
      )}
    </React.Fragment>
  );
}

// Các ô số: [tháng] → Luỹ kế YTD → Target → Quota.
function StatCells({ d, size, dark }) {
  const isQty = SUM_VIEW_MODE === 'qty';
  const fmt = isQty ? fmtSL : moneyTy3;
  const fmtCh = isQty
    ? (v) => (!v ? '—' : (v > 0 ? '+' : '') + Math.round(v).toLocaleString('en-US'))
    : (v) => (!v ? '—' : MASK_MONEY ? '•••' : (v > 0 ? '+' : '') + fmtTy3(v));
  const isDn = SUM_BASE === 'dn';
  // Mốc so sánh: KH update hoặc Target đầu năm (theo tháng / YTD / cả năm)
  const moKh = isDn ? (isQty ? d.moDn : d.moDnDt) : isQty ? d.moKh : d.moKhDt;
  const moAct = isQty ? d.moAct : d.moActDt;
  const khYtdV = isDn ? (isQty ? d.dnYtd : d.dnYtdDt) : isQty ? d.khYtd : d.khYtdDt;
  const dtYtdV = isQty ? d.ytd : d.dtYtd;
  const dtV = isQty ? d.slDauNam : d.dt;
  const dtUpdV = isDn ? dtV : isQty ? d.slUpd : d.dtUpd; // mẫu số tốc độ = KH cả năm của mốc
  const klV = isQty ? d.khLeft : d.khLeftDt;
  const q14V = isQty ? d.q14 : d.q14Dt;
  const qUpV = isQty ? d.qUpcoming : d.qUpcomingDt;
  const qHetV = isQty ? d.qHet : d.qHetDt;
  const qFYV = isQty ? d.quotaFY : d.quotaFYDt;
  const qAvV = isQty ? d.quotaAvail : d.quotaAvailDt;
  // KD định mức = quota định mức − TH YTD, BV tư âm tính là 0; KH ngoài kế hoạch → "—".
  const qDmV =
    d.quotaAvail == null
      ? null
      : isQty
        ? d.qDinhMuc - d.ytd + d.kdDmBu
        : d.qDinhMucDt - d.dtYtd + d.kdDmBuDt;
  const p =
    size === 'sm'
      ? 'py-1.5 text-[12px]'
      : dark
        ? 'py-2.5 text-[12.5px]'
        : 'py-2 text-[13px]';
  const base = dark
    ? 'text-white'
    : size === 'sm'
      ? 'text-slate-600'
      : 'text-slate-700';
  const green = dark
    ? 'text-green-300'
    : size === 'sm'
      ? 'text-green-600'
      : 'text-green-700';
  const blue = dark
    ? 'text-blue-200'
    : size === 'sm'
      ? 'text-blue-600'
      : 'text-blue-700';
  const cells = [];
  for (const i of sumMonthIdxs()) {
    const bg = dark ? '' : moBgSum(i);
    const kh = moKh[i], act = moAct[i];
    if (!moHasAct(i)) {
      if (vis('mk')) cells.push(
        <td key={'k' + i} className={`px-2 ${p} text-right tabular-nums border-r border-slate-100 ${base} ${bg}`}>
          {fmt(kh)}
        </td>,
      );
      continue;
    }
    cells.push(...nhomCot([
      ['mk', <td key={'k' + i} className={`px-2 ${p} text-right tabular-nums ${base} ${bg}`}>{fmt(kh)}</td>],
      ['ma', <td key={'a' + i} className={`px-2 ${p} text-right tabular-nums ${green} ${bg}`}>{fmt(act)}</td>],
      ['mp', <td key={'pc' + i} className={`px-2 ${p} text-right tabular-nums border-r border-slate-200 ${dark ? 'text-slate-300' : pctClsSum(act, kh)} ${bg}`}>
        {pctTxtSum(act, kh)}
      </td>],
    ], 'border-r border-slate-200'));
  }
  // --- Luỹ kế YTD ---
  const ybg = dark ? '' : 'bg-amber-50/40';
  const tdTh = dtUpdV > 0 ? dtYtdV / dtUpdV : null;
  const tdKh = dtUpdV > 0 ? khYtdV / dtUpdV : null;
  const clVal = tdTh != null && tdKh != null ? Math.round((tdTh - tdKh) * 100) : null;
  const clCol = dark ? 'text-slate-300' : chCls(clVal || 0);
  cells.push(...nhomCot([
    ['yk', <td key="yk" className={`px-3 ${p} text-right tabular-nums font-medium ${base} ${ybg}`}>{fmt(khYtdV)}</td>],
    ['ya', <td key="ya" className={`px-3 ${p} text-right tabular-nums font-medium ${green} ${ybg}`}>{fmt(dtYtdV)}</td>],
    ['yp', <td key="yp" className={`px-3 ${p} text-right tabular-nums font-semibold ${dark ? 'text-slate-300' : pctClsSum(dtYtdV, khYtdV)} ${ybg}`}>
      {pctTxtSum(dtYtdV, khYtdV)}
    </td>],
    ['ytd', <td key="ytd" className={`px-3 ${p} text-right tabular-nums font-medium ${dark ? 'text-slate-300' : 'text-slate-500'} ${ybg}`}>
      {pctTxtSum(dtYtdV, dtUpdV)}
    </td>],
    ['ykp', <td key="ykp" className={`px-3 ${p} text-right tabular-nums font-medium ${dark ? 'text-slate-300' : 'text-slate-500'} ${ybg}`}>
      {pctTxtSum(khYtdV, dtUpdV)}
    </td>],
    ['ycl', <td key="ycl" className={`px-3 ${p} text-right tabular-nums font-semibold border-r border-slate-200 ${clCol} ${ybg}`}>
      {clVal == null ? '—' : (clVal > 0 ? '+' : '') + clVal + '%'}
    </td>],
  ], 'border-r border-slate-200'));
  // --- Target ---
  const tbg = dark ? '' : 'bg-emerald-50/30';
  if (isDn) {
    // Cả năm theo Target đầu năm: Target · TH YTD · % hoàn thành năm · còn lại phải làm
    const conLai = (dtV || 0) - (dtYtdV || 0);
    cells.push(...nhomCot([
      ['dt', <td key="dt" className={`px-3 ${p} text-right tabular-nums font-medium ${base} ${tbg}`}>{fmt(dtV)}</td>],
      ['du', <td key="du" className={`px-3 ${p} text-right tabular-nums font-medium ${green} ${tbg}`}>{fmt(dtYtdV)}</td>],
      ['ch', <td key="ch" className={`px-3 ${p} text-right tabular-nums font-semibold ${dark ? 'text-slate-300' : 'text-slate-600'} ${tbg}`}>
        {pctTxtSum(dtYtdV, dtV)}
      </td>],
      ['kl', <td key="kl" className={`px-3 ${p} text-right tabular-nums font-medium border-r border-slate-200 ${dark ? 'text-purple-200' : 'text-purple-600'} ${tbg}`}>
        {isQty ? fmtSL(conLai) : MASK_MONEY ? '•••' : moneyTy3(conLai)}
      </td>],
    ], 'border-r border-slate-200'));
  } else {
  const ch =(dtUpdV || 0) - (dtV || 0);
  const chCol = dark ? (ch > 0 ? 'text-emerald-300' : ch < 0 ? 'text-red-300' : '') : chCls(ch);
  const khConLai = (dtUpdV || 0) - (dtYtdV || 0);
  const klCol = dark ? 'text-purple-200' : 'text-purple-600';
  cells.push(...nhomCot([
    ['dt', <td key="dt" className={`px-3 ${p} text-right tabular-nums font-medium ${base} ${tbg}`}>{fmt(dtV)}</td>],
    ['du', <td key="du" className={`px-3 ${p} text-right tabular-nums font-medium ${blue} ${tbg}`}>{fmt(dtUpdV)}</td>],
    // % Dthu dự kiến / Target đầu năm — xanh khi ≥ 90%, đỏ khi dưới
    ['dp', <td key="dp" className={`px-3 ${p} text-right tabular-nums font-semibold ${dark ? 'text-slate-300' : pctClsSum(dtUpdV || 0, dtV)} ${tbg}`}>
      {pctTxtSum(dtUpdV || 0, dtV)}
    </td>],
    ['ch', <td key="ch" className={`px-3 ${p} text-right tabular-nums font-semibold ${chCol} ${tbg}`}>{fmtCh(ch)}</td>],
    ['kl', <td key="kl" className={`px-3 ${p} text-right tabular-nums font-medium border-r border-slate-200 ${klCol} ${tbg}`}>
      {isQty ? fmtSL(khConLai) : MASK_MONEY ? '•••' : moneyTy3(khConLai)}
    </td>],
  ], 'border-r border-slate-200'));
  }
  // --- Quota ---
  const qbg = dark ? '' : 'bg-teal-50/30';
  const quotaRemain = qAvV; // on hand − TH YTD, BV tư âm đã tính là 0
  cells.push(...nhomCot([
    ['q14', <td key="q14" className={`px-3 ${p} text-right tabular-nums font-medium ${base} ${qbg}`}>{fmt(q14V)}</td>],
    ['qup', <td key="qup" className={`px-3 ${p} text-right tabular-nums font-medium ${base} ${qbg}`}>{fmt(qUpV)}</td>],
    HIEN_HET_HIEU_LUC && ['qhet', <td key="qhet" className={`px-3 ${p} text-right tabular-nums font-medium ${dark ? 'text-red-200' : 'text-red-500'} ${qbg}`}>{fmt(qHetV)}</td>],
    ['q', <td key="q" className={`px-3 ${p} text-right tabular-nums font-medium ${base} ${qbg}`}>{fmt(qFYV)}</td>],
    ['qth', <td key="qth" className={`px-3 ${p} text-right tabular-nums font-medium ${green} ${qbg}`}>{fmt(dtYtdV)}</td>],
    ['qav', <td key="qav" className={`px-3 ${p} text-right tabular-nums font-medium ${quotaRemain == null ? (dark ? 'text-slate-500' : 'text-slate-300') : base} ${qbg}`}>
      {quotaRemain == null ? '—' : fmt(quotaRemain)}
    </td>],
    ['qdm', <td key="qdm" className={`px-3 ${p} text-right tabular-nums font-medium border-r border-slate-100 ${qDmV == null ? (dark ? 'text-slate-500' : 'text-slate-300') : dark ? 'text-purple-200' : 'text-purple-600'} ${qbg}`}>
      {qDmV == null ? '—' : fmt(qDmV)}
    </td>],
  ], 'border-r border-slate-100'));
  if (SUM_SHOW_DG && vis('dg')) cells.push(<DgCell key="dg" d={d} p={p} dark={dark} />);
  return React.createElement(React.Fragment, null, ...cells);
}
// Ô Đánh giá dự kiến (chỉ admin). Nhóm SP: nhãn ma trận + cờ; cấp trên: đếm theo màu.
const DG_MAU = {
  do: 'bg-red-100 text-red-700 border-red-200',
  cam: 'bg-orange-100 text-orange-700 border-orange-200',
  vang: 'bg-yellow-100 text-yellow-800 border-yellow-200',
  xanh: 'bg-emerald-100 text-emerald-700 border-emerald-200',
};
const DG_CHAM = { do: 'bg-red-500', cam: 'bg-orange-400', vang: 'bg-yellow-400', xanh: 'bg-emerald-500' };
const pctDg = (v) => (v == null ? '—' : Math.round(v * 100) + '%');
function DgCell({ d, p, dark }) {
  const cls = `px-2 ${p} text-center border-r border-slate-100 whitespace-nowrap ${dark ? '' : 'bg-indigo-50/20'}`;
  const x = d.dg;
  if (x) {
    const nhan = NHAN_DG[x.nhan];
    const title = [
      `${nhan.ten}: ${nhan.goiY}`,
      `% Dự kiến / Target: ${pctDg(x.pTarget)}`,
      `% Dự kiến / Dthu tiêu chuẩn: ${pctDg(x.pTc)}`,
      `Dthu tiêu chuẩn (quota định mức): ${moneyTy3(d.qDinhMucDt)}`,
      `Hụt target do thiếu quota: ${moneyTy3(x.thieuQuota)}`,
      `Hụt target do chưa khai thác quota: ${moneyTy3(x.chuaKhaiThac)}`,
      x.tocDoTh != null
        ? `Tốc độ TH YTD: ${moneyTy3(x.tocDoTh)}/tháng; cần cho tháng còn lại: ${moneyTy3(x.tocDoCan)}/tháng`
        : '',
      x.donCuoiNam ? '⚠ Dự kiến dồn cuối năm (tốc độ cần > 1,3 × tốc độ TH YTD)' : '',
      x.tinCayThap ? '? Quota thầu cũ chiếm > 50% Dthu tiêu chuẩn, chưa liên kết hợp đồng: kết luận chưa chắc' : '',
    ]
      .filter(Boolean)
      .join('\n');
    return (
      <td className={cls} title={title}>
        <span className={`inline-block px-1.5 py-0.5 rounded border text-[10.5px] font-medium ${DG_MAU[x.mau]}`}>
          {nhan.ten}
        </span>
        {x.donCuoiNam && <span className="ml-1 text-[11px] text-amber-600">⚠</span>}
        {x.tinCayThap && <span className="ml-0.5 text-[11px] font-bold text-slate-400">?</span>}
      </td>
    );
  }
  const t = d.dgTong;
  if (!t || !(t.do + t.cam + t.vang + t.xanh)) return <td className={cls} />;
  const title = [
    `Số nhóm PS × KH × nhóm SP: đỏ ${t.do}, cam ${t.cam}, vàng ${t.vang}, xanh ${t.xanh}`,
    `Dồn cuối năm: ${t.donCuoiNam} nhóm`,
    `Hụt target do thiếu quota: ${moneyTy3(t.thieuQuota)}`,
    `Hụt target do chưa khai thác quota: ${moneyTy3(t.chuaKhaiThac)}`,
  ].join('\n');
  return (
    <td className={cls} title={title}>
      <span className={`inline-flex items-center gap-1.5 text-[10.5px] tabular-nums ${dark ? 'text-slate-200' : 'text-slate-600'}`}>
        {['do', 'cam', 'vang', 'xanh'].map((m) => (
          <span key={m} className={`inline-flex items-center gap-0.5 ${t[m] ? '' : 'opacity-30'}`}>
            <span className={`inline-block w-2 h-2 rounded-full ${DG_CHAM[m]}`} />
            {t[m]}
          </span>
        ))}
      </span>
    </td>
  );
}
function SummaryRegionRow({ reg }) {
  const [open, setOpen] = useState(true);
  return (
    <React.Fragment>
      <tr
        data-lv={0}
        data-k={reg.region}
        className="bg-sky-50 hover:bg-sky-100 cursor-pointer border-b border-slate-200"
        onClick={() => setOpen(!open)}
      >
        <td className="px-3 py-2 text-[13px] font-bold text-sky-900 border-r border-slate-100 sticky left-0 z-10 bg-sky-50">
          <span className="inline-flex items-center gap-1.5">
            {open ? (
              <ChevronDown size={14} className="text-sky-600" />
            ) : (
              <ChevronRight size={14} className="text-sky-600" />
            )}
            {reg.region}
          </span>
        </td>
        <StatCells d={reg} />
        {vis('gt') && <td className="border-b border-slate-100" />}
      </tr>
      {open && reg.psList.map((ps) => <SummaryPSRow key={ps.ps} ps={ps} pk={reg.region} />)}
    </React.Fragment>
  );
}
function SummaryPSRow({ ps, pk: pk0 }) {
  const [open, setOpen] = useState(false);
  const pk = pk0 + '›' + ps.ps;
  return (
    <React.Fragment>
      <tr
        data-lv={1}
        data-k={pk}
        className="bg-slate-50 hover:bg-slate-100 cursor-pointer border-b border-slate-200"
        onClick={() => setOpen(!open)}
      >
        <td className="px-3 py-2 text-[13px] font-semibold text-slate-800 border-r border-slate-100 whitespace-nowrap sticky left-0 z-10 bg-slate-50">
          <span className="inline-flex items-center gap-1.5">
            {open ? (
              <ChevronDown size={14} className="text-slate-500" />
            ) : (
              <ChevronRight size={14} className="text-slate-500" />
            )}
            {ps.ps}
          </span>
        </td>
        <StatCells d={ps} />
        {vis('gt') && <td className="border-b border-slate-100" />}
      </tr>
      {open && ps.custs.map((c) => <SummaryCustRow key={c.cust} cust={c} pk={pk} />)}
    </React.Fragment>
  );
}
// Cấp Khách hàng — mở ra để xem Nhóm sản phẩm bên dưới.
// Riêng nhóm "Ngoài kế hoạch": con là các KH thật (depth+1), rồi mới tới Nhóm SP.
function SummaryCustRow({ cust: c, depth = 0, pk: pk0 }) {
  const [open, setOpen] = useState(false);
  const pk = pk0 + '›' + c.cust + '#' + (c.custId || '');
  const subs = c.subs || [];
  const grps = c.grps || [];
  const hasKids = subs.length > 0 || grps.length > 0;
  return (
    <React.Fragment>
      <tr
        data-lv={2}
        data-k={pk}
        className={
          (c.oop ? 'bg-amber-50/40' : 'bg-white') +
          ' hover:bg-slate-50/60 border-b border-slate-100' +
          (hasKids ? ' cursor-pointer' : '')
        }
        onClick={hasKids ? () => setOpen(!open) : undefined}
      >
        <td
          className={
            'px-3 py-1.5 text-[12px] text-slate-600 border-r border-slate-100 sticky left-0 z-10 ' +
            (c.oop ? 'bg-amber-50/40' : 'bg-white')
          }
        >
          <span className="inline-flex items-center gap-1">
            {hasKids ? (
              open ? (
                <ChevronDown size={12} className="text-slate-400" />
              ) : (
                <ChevronRight size={12} className="text-slate-400" />
              )
            ) : (
              <span style={{ width: 12, display: 'inline-block' }} />
            )}
            <span
              className={
                'truncate' +
                (c.cust === OOP_CUST ? ' text-amber-700 font-medium' : '')
              }
            >
              {c.cust}
            </span>{' '}
            {c.cust === OOP_CUST ? (
              <span className="text-[9.5px] px-1.5 py-0.5 rounded bg-amber-100 text-amber-700 font-medium whitespace-nowrap">
                Ngoài KH
              </span>
            ) : (
              <span className="text-[10px] text-slate-400 font-mono">
                {c.custId}
              </span>
            )}
          </span>
        </td>
        <StatCells d={c} size="sm" />
        {vis('gt') && <td className="border-b border-slate-100" />}
      </tr>
      {open &&
        (subs.length
          ? subs.map((s) => (
              <SummaryCustRow key={s.cust} cust={s} depth={depth + 1} pk={pk} />
            ))
          : grps.map((gp) => (
              <SummaryGroupRow key={gp.grp} grp={gp} depth={depth} pk={pk} />
            )))}
    </React.Fragment>
  );
}
// Cấp Nhóm sản phẩm — có thể mở ra để xem từng Sản phẩm bên dưới.
function SummaryGroupRow({ grp: g, depth = 0, pk: pk0 }) {
  const [open, setOpen] = useState(false);
  const pk = pk0 + '›' + g.grp;
  const hasKids = g.prods && g.prods.length > 0;
  return (
    <React.Fragment>
      <tr
        data-lv={3}
        data-k={pk}
        className={
          'bg-slate-50 hover:bg-slate-100/60 border-b border-slate-100' +
          (hasKids ? ' cursor-pointer' : '')
        }
        onClick={hasKids ? () => setOpen(!open) : undefined}
      >
        <td className="px-3 py-1.5 text-[12px] text-slate-700 border-r border-slate-100 sticky left-0 z-10 bg-slate-50">
          <span className="inline-flex items-center gap-1">
            {hasKids ? (
              open ? (
                <ChevronDown size={12} className="text-slate-400" />
              ) : (
                <ChevronRight size={12} className="text-slate-400" />
              )
            ) : (
              <span style={{ width: 12, display: 'inline-block' }} />
            )}
            <span className="truncate font-medium">{g.grp}</span>
          </span>
        </td>
        <StatCells d={g} size="sm" />
        {vis('gt') && <td className="px-1 py-1.5 text-center border-b border-slate-100">
          <button
            className="inline-flex items-center gap-0.5 px-1.5 py-0.5 text-[11px] font-medium rounded border border-amber-200 text-amber-700 bg-white hover:bg-amber-50 whitespace-nowrap"
            onClick={(e) => {
              e.stopPropagation();
              _openGiaiTrinh &&
                _openGiaiTrinh({ ps: g._ps, custId: g._custId, grp: g.grp });
            }}
          >
            📝
          </button>
        </td>}
      </tr>
      {open &&
        g.prods.map((p, i) => (
          <tr
            key={p.mset + '||' + p.prod + '||' + i}
            data-k={pk + '›' + p.mset + '|' + p.prod + '|' + i}
            className="hover:bg-slate-50/40 border-b border-slate-100"
          >
            <td className="px-3 py-1.5 text-[11.5px] text-slate-500 border-r border-slate-100 sticky left-0 z-10 bg-white">
              <div className="break-words">
                {p.prod}
                {SUM_VIEW_MODE === 'qty' && p.price > 0 && (
                  <span className="ml-1.5 text-[10px] text-slate-400">
                    ĐG: {moneyPrice(p.price)}tr
                  </span>
                )}
              </div>
            </td>
            <StatCells d={p} size="sm" />
            {vis('gt') && <td className="border-b border-slate-100" />}
          </tr>
        ))}
    </React.Fragment>
  );
}
