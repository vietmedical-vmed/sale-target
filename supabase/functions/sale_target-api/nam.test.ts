import { describe, it, expect } from "vitest";
import { thangCuaNam, chonNam, NAM_MAC_DINH } from "./nam.ts";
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
