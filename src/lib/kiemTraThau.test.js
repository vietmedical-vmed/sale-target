import { describe, it, expect } from "vitest";
import { slHdConThieu, chonSanChoViec, xepUngVien, loiThaoTacHd } from "./kiemTraThau.js";

const hdCu = { itemId: 1, cuaSo: "truoc", soLuong: 100, conLai: 40 };
const hdMoi = { itemId: 2, cuaSo: "trong", soLuong: 30, conLai: null };
const qChinh = { quotaId: 11, loai: "chinh", tt: "on", sl: 40 };
const qCu = { quotaId: 12, loai: "cu", tt: "cu", sl: 30 };

describe("slHdConThieu", () => {
  it("HĐ cũ tính SL còn lại đầu năm trừ quota 1.4, HĐ trong năm trừ quota on hand", () => {
    expect(slHdConThieu("truoc", [qChinh], [hdCu, hdMoi])).toBe(40);
    expect(slHdConThieu("truoc", [qCu], [hdCu, hdMoi])).toBe(10);
    expect(slHdConThieu("trong", [qChinh], [hdCu, hdMoi])).toBe(0);
  });
});

describe("chonSanChoViec", () => {
  it("thiếu quota: chỉ chọn dòng HĐ đúng cửa sổ, còn SL", () => {
    const viec = { nnMa: "hd_thieu_quota", cuaSo: "14" };
    expect(chonSanChoViec(viec, [], [{ ...hdCu, itemId: 9, conLai: 0 }, hdMoi, hdCu])).toEqual({ quotaId: null, itemId: 1 });
  });
  it("nhầm loại: thầu chính đi với HĐ cũ, thầu cũ đi với HĐ trong năm", () => {
    const viec = { nnMa: "nham_loai", cuaSo: "14" };
    expect(chonSanChoViec(viec, [qChinh], [hdCu])).toEqual({ quotaId: 11, itemId: 1 });
    expect(chonSanChoViec(viec, [qCu], [hdMoi])).toEqual({ quotaId: 12, itemId: 2 });
  });
  it("bộ bung linh kiện và nguyên nhân khác: không chọn sẵn", () => {
    const trong = { quotaId: null, itemId: null };
    expect(chonSanChoViec({ nnMa: "nham_loai", cuaSo: "14" }, [{ ...qChinh, bung: true }], [hdCu])).toEqual(trong);
    expect(chonSanChoViec({ nnMa: "lech_sl", cuaSo: "fy" }, [qChinh], [hdMoi])).toEqual(trong);
  });
});

describe("xepUngVien", () => {
  it("kế hoạch trước danh mục, đúng PS trên HĐ, rồi giá gần HĐ", () => {
    const ds = xepUngVien(
      [
        { nguon: "danh_muc", ps: "A", don_gia: null },
        { nguon: "ke_hoach", ps: "B", don_gia: 100 },
        { nguon: "ke_hoach", ps: "A", don_gia: 50 },
        { nguon: "ke_hoach", ps: "A", don_gia: 95 },
      ],
      { ps: "A", donGia: 100 },
    );
    expect(ds.map((x) => `${x.nguon}|${x.ps}|${x.don_gia}`)).toEqual([
      "ke_hoach|A|95", "ke_hoach|A|50", "ke_hoach|B|100", "danh_muc|A|null",
    ]);
  });
});

describe("loiThaoTacHd", () => {
  it("dịch mã lỗi đã biết, giữ nguyên lỗi lạ", () => {
    expect(loiThaoTacHd("sl_vuot_hop_dong: tối đa 40")).toBe("SL lớn hơn SL của dòng HĐ (tối đa 40)");
    expect(loiThaoTacHd("lỗi khác: x")).toBe("lỗi khác: x");
  });
});
