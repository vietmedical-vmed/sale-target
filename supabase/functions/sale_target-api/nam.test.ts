import { describe, it, expect } from "vitest";
import { thangCuaNam, chonNam, loiCauHinh, loiNamDaKhoa, loiSuaTheoNam, NAM_MAC_DINH } from "./nam.ts";
import { onlyMonths } from "./config.ts";

describe("thangCuaNam", () => {
  it("returns April to March of the next year", () => {
    expect(thangCuaNam("FY26")).toEqual([
      "2026-04", "2026-05", "2026-06", "2026-07", "2026-08", "2026-09",
      "2026-10", "2026-11", "2026-12", "2027-01", "2027-02", "2027-03",
    ]);
    const m27 = thangCuaNam("FY27");
    expect([m27[0], m27[11], m27.length]).toEqual(["2027-04", "2028-03", 12]);
  });

  it("rejects a malformed year instead of guessing", () => {
    expect(() => thangCuaNam("2027")).toThrow("nam_khong_hop_le");
  });
});

describe("chonNam", () => {
  const ds = [{ fy: "FY26", trang_thai: "dang_chay" }, { fy: "FY27", trang_thai: "dang_lap" }];

  it("uses the running year when the client sends none", () => {
    expect(chonNam(undefined, ds)).toBe("FY26");
    expect(chonNam("", ds)).toBe("FY26");
    expect(chonNam(undefined, NAM_MAC_DINH)).toBe("FY26");
  });

  it("follows the table when the running year changes", () => {
    expect(chonNam(undefined, [
      { fy: "FY26", trang_thai: "da_khoa" }, { fy: "FY27", trang_thai: "dang_chay" },
    ])).toBe("FY27");
  });

  it("accepts a known year and refuses an unknown one", () => {
    expect(chonNam("FY27", ds)).toBe("FY27");
    expect(chonNam("FY28", ds)).toBeNull();
    expect(chonNam({ fy: "FY27" }, ds)).toBeNull();
  });
});

describe("onlyMonths", () => {
  it("limits the query to the 12 months of the year", () => {
    const calls: unknown[] = [];
    const q = {
      gte: (...a: unknown[]) => { calls.push(["gte", ...a]); return q; },
      lte: (...a: unknown[]) => { calls.push(["lte", ...a]); return q; },
    };
    onlyMonths(q, thangCuaNam("FY27"));
    expect(calls).toEqual([["gte", "thang_ke_hoach", "2027-04"], ["lte", "thang_ke_hoach", "2028-03"]]);
  });
});

describe("loiNamDaKhoa", () => {
  const ds = [
    { fy: "FY26", trang_thai: "da_khoa" }, { fy: "FY27", trang_thai: "dang_chay" }, { fy: "FY28", trang_thai: "dang_lap" },
  ];

  it("refuses the whole write when any row belongs to a closed year", () => {
    expect(loiNamDaKhoa(["FY27", "FY26"], ds)).toBe("Kế hoạch FY26 đã khoá, chỉ xem được.");
  });

  it("lets the running year, the drafted year and rows without a year through", () => {
    expect(loiNamDaKhoa(["FY27", "FY28", undefined], ds)).toBeNull();
    expect(loiNamDaKhoa(["FY26"], NAM_MAC_DINH)).toBeNull();
  });
});

describe("loiSuaTheoNam", () => {
  const chay = { fy: "FY26", trang_thai: "dang_chay" };
  const lap = { fy: "FY27", trang_thai: "dang_lap", bu_da_khoa: ["cttm"] };
  const khoa = { fy: "FY25", trang_thai: "da_khoa" };

  it("opens the start-of-year quantity to sales only while the year is being drafted", () => {
    for (const r of ["ps", "area_manager"]) {
      expect(loiSuaTheoNam(r, ["rev"], "chcs", lap)).toBeNull();
      expect(loiSuaTheoNam(r, ["rev"], "chcs", chay)).toMatch("Chỉ quản lý");
      expect(loiSuaTheoNam(r, ["rev"], "chcs", undefined)).toMatch("Chỉ quản lý");
    }
  });

  it("keeps a locked team open for managers and admins only", () => {
    expect(loiSuaTheoNam("ps", ["rev"], "cttm", lap)).toMatch("đã khoá");
    expect(loiSuaTheoNam("manager", ["rev"], "cttm", lap)).toBeNull();
    expect(loiSuaTheoNam("admin", ["rev", "dt"], "cttm", lap)).toBeNull();
  });

  it("refuses the updated plan while drafting and everything once the year is closed", () => {
    expect(loiSuaTheoNam("admin", ["revUpd"], "chcs", lap)).toMatch("đang lập");
    expect(loiSuaTheoNam("ps", ["revUpd"], "chcs", chay)).toBeNull();
    expect(loiSuaTheoNam("ps", ["price"], "cttm", lap)).toBeNull();
    expect(loiSuaTheoNam("admin", ["price"], "chcs", khoa)).toMatch("chỉ xem");
  });

  it("works before the lock column exists", () => {
    expect(loiSuaTheoNam("ps", ["rev"], "chcs", { fy: "FY27", trang_thai: "dang_lap" })).toBeNull();
  });
});

describe("loiCauHinh", () => {
  const ds = [{ fy: "FY26", trang_thai: "da_khoa" }, { fy: "FY27", trang_thai: "dang_chay" }, { fy: "FY28", trang_thai: "dang_lap" }];

  it("only accepts a current month inside the running year", () => {
    expect(loiCauHinh("current_month", "2027-04", ds)).toBeNull();
    expect(loiCauHinh("current_month", "2028-03", ds)).toBeNull();
    for (const v of ["2027-03", "2028-04", "2027-4", "2027-13", "", null, undefined, 202704, ["2027-04"]]) {
      expect(loiCauHinh("current_month", v, ds)).toMatch("FY27");
    }
    expect(loiCauHinh("current_month", "2027-04", [])).toMatch("đang chạy");
  });

  it("only accepts a deadline day from 1 to 28", () => {
    for (const v of [1, 5, 28]) expect(loiCauHinh("deadline_day", v, [])).toBeNull();
    for (const v of [0, 29, 5.5, NaN, "5", null, true]) expect(loiCauHinh("deadline_day", v, [])).toMatch("1 đến 28");
  });

  it("only accepts text as help content", () => {
    expect(loiCauHinh("help_content", "", [])).toBeNull();
    for (const v of [null, {}, 1, "x".repeat(100_001)]) expect(loiCauHinh("help_content", v, [])).toMatch("phải là chữ");
  });

  it("refuses keys written by the database functions and unknown keys", () => {
    for (const k of ["sale_target_epoch", "gan_quota_hop_dong_lan_cuoi", "la", "__proto__"]) {
      expect(loiCauHinh(k, "x", [])).toMatch("Không có cấu hình");
    }
  });
});
