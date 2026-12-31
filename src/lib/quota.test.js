import { describe, it, expect } from "vitest";
import { sanPhamAmQuota, buKhaDungBvTu, tyLeDinhMucDot, tyLeDinhMucCu, ganQuotaTheoDot, hetHanDot, quotaHetHanChuaBan, quotaSanPham, dongNhapQuota, dotKhopHopDong, onHandTungDong, khoaDongQuota } from "./quota.js";
import { MONTHS } from "../config/constants.js";

const prodKey = (fy, ps, custId, grp, mset, prod) =>
  [fy || "", ps || "", custId || "", grp || "", mset || "", prod || ""].join("||");
const grpKey = (fy, ps, custId, grp) => [fy || "", ps || "", custId || "", grp || ""].join("||");

const CUR = MONTHS[3];
const base = { fy: "FY26", ps: "PS A", custId: "KH1", cust: "Bệnh viện 1", grp: "Nhóm 1", mset: "M1", prod: "SP1", price: 100 };
const row = (mo, act, extra = {}) => ({ ...base, mo, act, ...extra });

function maps(dots, quotas) {
  const d = new Map();
  for (const x of dots) {
    const k = grpKey(x.fy, x.ps, x.custId, x.grp);
    if (!d.has(k)) d.set(k, []);
    d.get(k).push(x);
  }
  const q = new Map();
  for (const x of quotas) {
    const k = prodKey(x.fy, x.ps, x.custId, x.grp, x.mset, x.prod);
    if (!q.has(k)) q.set(k, []);
    q.get(k).push(x);
  }
  return [d, q];
}

describe("sanPhamAmQuota", () => {
  it("flags product whose YTD actual exceeds on-hand quota", () => {
    const rows = [row(MONTHS[0], 30), row(MONTHS[1], 40), row(MONTHS[5], 999)];
    const [d, q] = maps([], [{ ...base, loai: "cu", dot: 1, qty: 50 }]);
    const out = sanPhamAmQuota(rows, d, q, CUR);
    expect(out).toHaveLength(1);
    expect(out[0].onHand).toBe(50);
    expect(out[0].ytd).toBe(70); // tháng sau tháng hiện tại không tính
    expect(out[0].khaDung).toBe(-20);
    expect(out[0].thieuDt).toBe(2000);
    expect(out[0].lyDo).toBe("Quota nhỏ hơn thực hiện");
  });

  it("skips product with enough quota or zero balance", () => {
    const rows = [row(MONTHS[0], 50)];
    const [d, q] = maps([], [{ ...base, loai: "cu", dot: 1, qty: 50 }]);
    expect(sanPhamAmQuota(rows, d, q, CUR)).toHaveLength(0);
  });

  it("treats missing quota as zero on hand", () => {
    const [d, q] = maps([], []);
    const out = sanPhamAmQuota([row(MONTHS[0], 5)], d, q, CUR);
    expect(out).toHaveLength(1);
    expect(out[0].lyDo).toBe("Chưa nhập quota");
    expect(sanPhamAmQuota([row(MONTHS[0], 0)], d, q, CUR)).toHaveLength(0);
  });

  it("hints quota entered at another price", () => {
    const [d, q] = maps([], [{ ...base, price: 120, loai: "cu", dot: 1, qty: 80 }]);
    const out = sanPhamAmQuota([row(MONTHS[0], 10)], d, q, CUR);
    expect(out).toHaveLength(1);
    expect(out[0].lyDo).toMatch(/giá khác/);
  });

  it("hints upcoming quota from a tender not yet started", () => {
    const dot = { ...base, loai: "chinh", dot: 1, thang: MONTHS[8], thoiGian: 12 };
    const [d, q] = maps([dot], [{ ...base, loai: "chinh", dot: 1, qty: 100 }]);
    const out = sanPhamAmQuota([row(MONTHS[0], 10)], d, q, CUR);
    expect(out).toHaveLength(1);
    expect(out[0].onHand).toBe(0);
    expect(out[0].lyDo).toMatch(/chưa tới tháng thầu/);
  });

  it("keeps price levels and PS separate, ignores out-of-plan rows", () => {
    const rows = [
      row(MONTHS[0], 10),
      row(MONTHS[0], 10, { price: 200 }),
      row(MONTHS[0], 10, { ps: "PS B" }),
      row(MONTHS[0], 10, { _oop: true, prod: "SP OOP" }),
    ];
    const [d, q] = maps([], [{ ...base, loai: "cu", dot: 1, qty: 10 }]);
    const out = sanPhamAmQuota(rows, d, q, CUR);
    expect(out.map((x) => `${x.ps}|${x.price}`).sort()).toEqual(["PS A|200", "PS B|100"]);
  });
});

describe("buKhaDungBvTu", () => {
  const ytdMo = MONTHS[0];
  const r = (custId, prod, onHand, act, price = 100) => ({
    ps: "PS A", custId, grp: "G", mset: "M", prod, mo: ytdMo, price,
    _qOnHand: onHand, act, dtAct: act * price,
  });

  it("offsets negative available quota of private hospitals only", () => {
    const tuAm = r("TU1", "SP1", 5, 8); // khả dụng −3
    const tuDuong = r("TU1", "SP2", 10, 4); // khả dụng +6, giữ nguyên
    const congAm = r("CONG1", "SP1", 2, 7); // BV công âm, giữ nguyên
    const bu = buKhaDungBvTu([tuAm, tuDuong, congAm], new Set(["TU1"]));
    expect(bu.get(tuAm)).toEqual({ sl: 3, dt: 300 });
    expect(bu.has(tuDuong)).toBe(false);
    expect(bu.has(congAm)).toBe(false);
  });

  it("nets all rows of one key and puts the offset on the first row only", () => {
    const a = r("TU1", "SP1", 4, 3);
    const b = { ...r("TU1", "SP1", 0, 5), mo: MONTHS[1] };
    const bu = buKhaDungBvTu([a, b], new Set(["TU1"]));
    expect(bu.get(a)).toEqual({ sl: 4, dt: 400 });
    expect(bu.has(b)).toBe(false);
  });

  it("can offset against another base quota field", () => {
    const x = { ...r("TU1", "SP1", 50, 8), _qDinhMuc: 5 };
    expect(buKhaDungBvTu([x], new Set(["TU1"])).has(x)).toBe(false);
    expect(buKhaDungBvTu([x], new Set(["TU1"]), "_qDinhMuc").get(x)).toEqual({ sl: 3, dt: 300 });
  });

  it("returns empty map without private hospitals", () => {
    expect(buKhaDungBvTu([r("TU1", "SP1", 0, 5)], new Set()).size).toBe(0);
  });
});

describe("tyLeDinhMucDot", () => {
  it("prorates months of validity inside the fiscal year", () => {
    // 2026-09 + 3 = 2026-12 .. 2027-11 → 4 tháng trong FY26 (đến 2027-03)
    expect(tyLeDinhMucDot("2026-09", 12)).toBeCloseTo(4 / 12);
    // 2026-01 + 3 = 2026-04 .. 2027-03 → đủ 12 tháng
    expect(tyLeDinhMucDot("2026-01", 12)).toBe(1);
    // thầu trước năm tài chính: chỉ tính phần còn lại trong FY (2025-10 → 2026-01..2026-12)
    expect(tyLeDinhMucDot("2025-10", 12)).toBeCloseTo(9 / 12);
    // 24 tháng: 2026-06 → 2026-09..2028-08, trong FY26 có 7 tháng
    expect(tyLeDinhMucDot("2026-06", 24)).toBeCloseTo(7 / 24);
  });

  it("returns 0 outside the fiscal year or when data is missing", () => {
    expect(tyLeDinhMucDot("2027-01", 12)).toBe(0); // bắt đầu 2027-04
    expect(tyLeDinhMucDot("2024-10", 12)).toBe(0); // hết 2025-12
    expect(tyLeDinhMucDot("", 12)).toBe(0);
    expect(tyLeDinhMucDot("2026-09", null)).toBe(0);
  });

  it("starts at the tender month, without the 3-month wait, once linked to a contract", () => {
    // 2026-09 .. 2027-08 → 7 tháng trong FY26 (2026-09..2027-03)
    expect(tyLeDinhMucDot("2026-09", 12, undefined, undefined, true)).toBeCloseTo(7 / 12);
    // 2025-10 .. 2026-09 → 6 tháng trong FY26
    expect(tyLeDinhMucDot("2025-10", 12, undefined, undefined, true)).toBeCloseTo(6 / 12);
  });
});

describe("hetHanDot", () => {
  it("adds 3 months only when the round is not linked to a contract", () => {
    expect(hetHanDot("2026-03", 24)).toBe("2028-05");
    expect(hetHanDot("2026-03", 24, true)).toBe("2028-02");
    expect(hetHanDot("2026-03", 0, true)).toBe("");
  });
});

describe("ganQuotaTheoDot _qDinhMuc", () => {
  it("adds old quota in full plus the in-year share of new tenders", () => {
    const k = { fy: "FY26", ps: "PS A", custId: "KH1", grp: "G", mset: "M", prod: "SP1", price: 100 };
    const dots = [
      { ...k, loai: "chinh", dot: 1, thang: "2026-09", thoiGian: 12 },
      { ...k, loai: "bo_sung", dot: 1, thang: "2027-02", thoiGian: 12 },
    ];
    const quotas = [
      { ...k, loai: "cu", dot: 0, qty: 30 },
      { ...k, loai: "chinh", dot: 1, qty: 120 },
      { ...k, loai: "bo_sung", dot: 1, qty: 60 },
      { ...k, loai: "bo_sung", dot: 2, qty: 50 }, // không có đợt → 0
    ];
    const rows = [{ ...k, mo: MONTHS[0] }, { ...k, mo: MONTHS[1] }];
    const out = ganQuotaTheoDot(rows, dots, quotas, MONTHS[7]);
    expect(out[0]._qDinhMuc).toBeCloseTo(30 + 40);
    expect(out[1]._qDinhMuc).toBe(0);
  });
});

describe("tyLeDinhMucCu", () => {
  it("prorates linked old tenders over the validity left at FY start", () => {
    expect(tyLeDinhMucCu("2025-01", 30)).toBeCloseTo(12 / 15); // hết 2027-06
    expect(tyLeDinhMucCu("2024-09", 24)).toBe(1); // hết 2026-08, trong FY
    expect(tyLeDinhMucCu("2024-01", 24)).toBe(0); // hết 2025-12, trước FY
    expect(tyLeDinhMucCu("2026-01", 24)).toBeCloseTo(12 / 21); // hết 2027-12
    expect(tyLeDinhMucCu("", 24)).toBe(1);
  });
  it("applies only to cu rounds linked to a contract", () => {
    const k = { fy: "FY26", ps: "PS A", custId: "KH1", grp: "G", mset: "M", prod: "SP1", price: 100 };
    const dots = [
      { ...k, loai: "cu", dot: 1, thang: "2025-01", thoiGian: 30, coHd: true },
      { ...k, loai: "cu", dot: 2, thang: "2025-01", thoiGian: 30, coHd: false },
      { ...k, loai: "cu", dot: 3, thang: "", thoiGian: null, coHd: false },
    ];
    const quotas = [
      { ...k, loai: "cu", dot: 1, qty: 150 },
      { ...k, loai: "cu", dot: 2, qty: 20 },
      { ...k, loai: "cu", dot: 3, qty: 10 },
    ];
    const out = ganQuotaTheoDot([{ ...k, mo: MONTHS[0] }], dots, quotas, MONTHS[7]);
    expect(out[0]._qDinhMuc).toBeCloseTo(120 + 20 + 10);
    expect(out[0]._qOnHand).toBe(180);
    expect(out[0]._qCu).toBe(180);
  });
});

describe("quotaHetHanChuaBan", () => {
  const info = (...ds) => new Map(ds.map((d) => [`${d.loai}|${d.dot}`, d]));
  const ban = (o) => new Map(Object.entries(o));
  it("drops the unsold part of a round that expired before the current month", () => {
    // Thầu cũ khớp HĐ hết 2026-07 (2025-08, 12 tháng); bán 3 + 4 trong hạn, 5 sau hạn (sang chính).
    const cu = { loai: "cu", dot: 1, qty: 10 };
    const chinh = { loai: "chinh", dot: 1, qty: 20 };
    const dots = info(
      { loai: "cu", dot: 1, thang: "2025-08", thoiGian: 12, coHd: true },
      { loai: "chinh", dot: 1, thang: "2026-05", thoiGian: 12, coHd: true },
    );
    const out = quotaHetHanChuaBan([cu, chinh], dots, ban({ "2026-04": 3, "2026-06": 4, "2026-08": 5 }), "2026-11");
    expect(out.get(cu)).toEqual({ onHand: 3, dinhMuc: 3 });
    expect(out.has(chinh)).toBe(false);
  });
  it("gives sales to the round expiring first", () => {
    const a = { loai: "cu", dot: 1, qty: 10 }; // hết 2026-07
    const b = { loai: "cu", dot: 2, qty: 10 }; // không có dòng đợt: không hết hạn
    const dots = info({ loai: "cu", dot: 1, thang: "2025-08", thoiGian: 12, coHd: true });
    const out = quotaHetHanChuaBan([a, b], dots, ban({ "2026-05": 8 }), "2026-11");
    expect(out.get(a).onHand).toBe(2);
    expect(out.has(b)).toBe(false);
  });
  it("keeps a round that is still valid this month, and old tenders without dates", () => {
    const a = { loai: "cu", dot: 1, qty: 10 }; // hết 2026-11 = tháng hiện tại
    const b = { loai: "cu", dot: 2, qty: 10 };
    const dots = info(
      { loai: "cu", dot: 1, thang: "2025-12", thoiGian: 12, coHd: true },
      { loai: "cu", dot: 2, thang: "", thoiGian: null, coHd: false },
    );
    expect(quotaHetHanChuaBan([a, b], dots, ban({}), "2026-11").size).toBe(0);
  });
  it("expires an unlinked old tender from its own dates, without the 3 extra months", () => {
    // Chưa khớp HĐ, 2025-09 + 12 tháng → hết 2026-08: bán 4 trong hạn, 5 sau hạn.
    const q = { loai: "cu", dot: 1, qty: 10 };
    const dots = info({ loai: "cu", dot: 1, thang: "2025-09", thoiGian: 12, coHd: false });
    const b = ban({ "2026-08": 4, "2026-09": 5 });
    expect(quotaHetHanChuaBan([q], dots, b, "2026-08").size).toBe(0);
    expect(quotaHetHanChuaBan([q], dots, b, "2026-09").get(q)).toEqual({ onHand: 6, dinhMuc: 6 });
  });
  it("caps a new tender that started before the FY at its in-year share", () => {
    // Chính 2025-10, 12 tháng, khớp HĐ: hết 2026-09, trong FY26 6/12 → sức chứa 60 của 120.
    const q = { loai: "chinh", dot: 1, qty: 120 };
    const dots = info({ loai: "chinh", dot: 1, thang: "2025-10", thoiGian: 12, coHd: true });
    const out = quotaHetHanChuaBan([q], dots, ban({ "2026-05": 50 }), "2026-11");
    expect(out.get(q)).toEqual({ onHand: 70, dinhMuc: 10 });
  });
});

describe("onHandTungDong", () => {
  it("splits on hand and expired per quota line and sums to the screen", () => {
    const k = { fy: "FY26", ps: "PS A", custId: "KH1", grp: "G", mset: "M", prod: "SP1", price: 100 };
    const dots = [
      { ...k, loai: "cu", dot: 1, thang: "2025-09", thoiGian: 12, coHd: false },
      { ...k, loai: "chinh", dot: 1, thang: "2026-05", thoiGian: 12, coHd: true },
      { ...k, loai: "chinh", dot: 2, thang: "2027-01", thoiGian: 12, coHd: false },
    ];
    const q = (loai, dot, qty, price = 100) => ({ ...k, loai, dot, qty, price });
    const quotas = [q("cu", 1, 10), q("chinh", 1, 20), q("chinh", 2, 30), q("chinh", 1, 5, 999)];
    const rows = [{ ...k, mo: "2026-06", act: 4 }, { ...k, mo: "2026-10", act: 6 }];
    const m = onHandTungDong(rows, dots, quotas, "2026-11");
    expect(m.get(khoaDongQuota(quotas[0]))).toEqual({ onHand: 4, het: 6 });
    expect(m.get(khoaDongQuota(quotas[1]))).toEqual({ onHand: 20, het: 0 });
    expect(m.get(khoaDongQuota(quotas[2]))).toEqual({ onHand: 0, het: 0 });
    expect(m.has(khoaDongQuota(quotas[3]))).toBe(false); // giá không còn trên kế hoạch
    const man = ganQuotaTheoDot(rows, dots, quotas, "2026-11")[0];
    const cong = [...m.values()].reduce((a, x) => [a[0] + x.onHand, a[1] + x.het], [0, 0]);
    expect(cong).toEqual([man._qOnHand, man._qHet]);
  });
});

describe("expired unsold quota in screens", () => {
  const k = { fy: "FY26", ps: "PS A", custId: "KH1", grp: "G", mset: "M", prod: "SP1", price: 100 };
  const dots = [{ ...k, loai: "cu", dot: 1, thang: "2025-08", thoiGian: 12, coHd: true }];
  const quotas = [{ ...k, loai: "cu", dot: 1, qty: 10 }];
  const rows = [
    { ...k, mo: "2026-04", act: 3 },
    { ...k, mo: "2026-06", act: 4 },
  ];
  it("ganQuotaTheoDot moves it from on hand and định mức to hết hiệu lực", () => {
    const out = ganQuotaTheoDot(rows, dots, quotas, "2026-11");
    expect(out[0]._qOnHand).toBe(7);
    expect(out[0]._qDinhMuc).toBe(7);
    expect(out[0]._qHet).toBe(3);
    expect(out[0]._qCu).toBe(10);
  });
  it("quotaSanPham does the same when given sales", () => {
    const dotsByGroup = new Map([["FY26||PS A||KH1||G", dots]]);
    const quotasByProduct = new Map([["FY26||PS A||KH1||G||M||SP1", quotas]]);
    const ban = new Map([["2026-04", 3], ["2026-06", 4]]);
    const q = quotaSanPham(dotsByGroup, quotasByProduct, rows[0], "M", "SP1", "2026-11", ban);
    expect(q.onHand).toBe(7);
    expect(q.mat).toBe(3);
    // Cột thầu cũ giữ số đã nhập; phần hết hạn chưa bán nằm ở het (tổng quota = cu + chinh + bs - het).
    expect(q.cu).toBe(10);
    expect(q.het).toBe(3);
    expect(quotaSanPham(dotsByGroup, quotasByProduct, rows[0], "M", "SP1", "2026-11").onHand).toBe(10);
  });
  it("quotaSanPham.dinhMuc matches ganQuotaTheoDot._qDinhMuc", () => {
    const dots2 = [
      ...dots,
      { ...k, loai: "chinh", dot: 1, thang: "2026-09", thoiGian: 12, coHd: false },
    ];
    const quotas2 = [...quotas, { ...k, loai: "chinh", dot: 1, qty: 120 }];
    const dotsByGroup = new Map([["FY26||PS A||KH1||G", dots2]]);
    const quotasByProduct = new Map([["FY26||PS A||KH1||G||M||SP1", quotas2]]);
    const ban = new Map([["2026-04", 3], ["2026-06", 4]]);
    const q = quotaSanPham(dotsByGroup, quotasByProduct, rows[0], "M", "SP1", "2026-11", ban);
    const g = ganQuotaTheoDot(rows, dots2, quotas2, "2026-11");
    // cũ: 7 còn trong hạn; chính 2026-09 chưa khớp HĐ: 2026-12..2027-11 → 4/12 của 120 = 40
    expect(q.dinhMuc).toBeCloseTo(47);
    expect(q.dinhMuc).toBeCloseTo(g[0]._qDinhMuc);
  });
});

describe("dongNhapQuota", () => {
  const items = [{ mset: "M", prod: "SP1", price: 100 }];
  it("hiện sản phẩm còn quota mà không có trên kế hoạch, sau các dòng kế hoạch", () => {
    const quotas = [
      { mset: "M", prod: "SP2", price: 50, loai: "cu", dot: 2, qty: 40 },
      { mset: "M", prod: "SP1", price: 90, loai: "cu", dot: 1, qty: 1 },
      { mset: "M", prod: "SP1", price: 100, loai: "cu", dot: 1, qty: 5 },
    ];
    expect(dongNhapQuota(items, quotas)).toEqual([
      { mset: "M", prod: "SP1", price: 100, tuKeHoach: true, spCoKeHoach: true },
      { mset: "M", prod: "SP1", price: 90, tuKeHoach: false, spCoKeHoach: true },
      { mset: "M", prod: "SP2", price: 50, tuKeHoach: false, spCoKeHoach: false },
    ]);
  });
  it("bỏ qua sản phẩm ngoài kế hoạch đã hết quota; không có quota vẫn chạy", () => {
    expect(dongNhapQuota(items, [{ mset: "M", prod: "SP2", price: 50, qty: 0 }])).toHaveLength(1);
    expect(dongNhapQuota(items, undefined)).toHaveLength(1);
    expect(dongNhapQuota(undefined, undefined)).toEqual([]);
  });
});

describe("dotKhopHopDong", () => {
  const hds = [{ ngayKy: "2026-06-23", thoiHan: "2027-06-23" }];
  it("chỉ khớp khi cả tháng thầu lẫn tháng hết hạn trùng hợp đồng", () => {
    expect(dotKhopHopDong("2026-06", 13, hds)).toBe(true);
    expect(dotKhopHopDong("2026-04", 12, hds)).toBe(false);
    expect(dotKhopHopDong("2026-06", 12, hds)).toBe(false);
  });
  it("thiếu thông tin đợt hoặc hạn hợp đồng thì không khớp", () => {
    expect(dotKhopHopDong("", "", hds)).toBe(false);
    expect(dotKhopHopDong("2026-06", 13, [{ ngayKy: "2026-06-23", thoiHan: null }])).toBe(false);
    expect(dotKhopHopDong("2026-06", 13, undefined)).toBe(false);
  });
});
