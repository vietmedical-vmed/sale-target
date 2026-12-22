import { describe, it, expect } from "vitest";
import { slHdConThieu, chonSanChoViec, xepUngVien, loiThaoTacHd, deXuatHangLoat, soThang, chiaLo } from "./kiemTraThau.js";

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

describe("soThang / chiaLo", () => {
  it("tính cả tháng ký và tháng hết hạn, từ chối hạn sai", () => {
    expect(soThang("2025-08", "2027-07")).toBe(24);
    expect(soThang("2026-06", "2017-12")).toBe(null);
  });
  it("chia đủ phần tử", () => {
    expect(chiaLo([1, 2, 3, 4, 5], 2)).toEqual([[1, 2], [3, 4], [5]]);
    expect(chiaLo([], 2)).toEqual([]);
  });
});

describe("deXuatHangLoat", () => {
  const viec = (nnMa, cuaSo) => ({ buoc: "hd", nnMa, cuaSo, row: { kh: "K", khoa: "C:1", tenSp: "SP" } });
  const hd = (o) => ({ itemId: 1, soHd: "1", ps: "A", ngayKy: "2025-08-01", thoiHan: "2027-07-01", cuaSo: "truoc", soLuong: 100, conLai: 40, donGia: 105, ...o });
  const uv = (o) => ({ nguon: "ke_hoach", ps: "A", nhom: "G", bo_vat_tu: "L", san_pham: "SP", don_gia: 100, ...o });
  const q = (o) => ({ quotaId: 11, ps: "A", loai: "chinh", dot: 1, tt: "on", nhom: "G", sp: "SP", soLuong: 50, sl: 50, donGia: 100, bung: false, ...o });
  const chay = (v, d) => deXuatHangLoat(v, new Map([["K|C:1", { quota: [], hopDong: [], ungVien: [], ...d }]]));

  it("thiếu quota: chia phần thiếu theo từng dòng HĐ, giá lệch 5% VAT vẫn sẵn sàng", () => {
    const r = chay([viec("hd_thieu_quota", "14")], {
      quota: [q({ loai: "cu", tt: "cu", sl: 20 })], hopDong: [hd(), hd({ itemId: 2, conLai: 30 })], ungVien: [uv()],
    });
    expect(r.dong.map((x) => [x.payload.itemId, x.sl, x.loai, x.canXem.length])).toEqual([[1, 40, "cu", 0], [2, 10, "cu", 0]]);
    expect(r.dong[0].payload).toMatchObject({ viec: "them", kh: "K", khoa: "C:1", thang: "2025-08", hieuLuc: 24, donGia: 100 });
  });
  it("thiếu quota: SP ngoài kế hoạch, giá lệch, nhiều PS phải xem lại", () => {
    const mot = (ungVien, h) => chay([viec("hd_thieu_quota", "14")], { hopDong: [hd(h)], ungVien }).dong[0];
    expect(mot([uv({ nguon: "danh_muc", don_gia: null })])).toMatchObject({ donGia: 105, canXem: ["SP chưa có trong kế hoạch"] });
    expect(mot([uv({ don_gia: 60 })]).canXem).toEqual(["giá kế hoạch lệch giá HĐ"]);
    expect(mot([uv({ ps: "B" }), uv({ ps: "C" })]).canXem).toEqual(["nhiều PS, chưa rõ PS nào"]);
    expect(mot([uv({ ps: "B" }), uv()]).canXem).toEqual([]);
  });
  it("không lập được thì báo lý do", () => {
    const v = [viec("hd_thieu_quota", "14")];
    expect(chay(v, { hopDong: [hd()] }).boQua).toHaveLength(1);
    expect(chay(v, { hopDong: [hd({ thoiHan: null })], ungVien: [uv()] }).boQua[0].lyDo).toMatch(/thời hạn/);
    expect(deXuatHangLoat(v, new Map()).boQua).toHaveLength(1);
    expect(chay(v, { hopDong: [hd({ donGia: -1 })], ungVien: [uv({ don_gia: null })] }).boQua[0].lyDo).toMatch(/đơn giá/);
  });
  it("nhầm loại: chỉ chuyển phần dư, 2 việc cùng khoá làm 1 lần", () => {
    const moi = hd({ itemId: 3, cuaSo: "trong", soLuong: 30, conLai: null, ngayKy: "2026-05-01" });
    const r = chay([viec("nham_loai", "14"), viec("nham_loai", "fy")], { quota: [q()], hopDong: [hd(), moi] });
    expect(r.dong.map((x) => [x.viec, x.loai, x.sl, x.payload.quotaId, x.payload.itemId])).toEqual([["chuyen", "cu", 20, 11, 1]]);
    expect(r.dong[0].canXem).toHaveLength(1);
  });
  it("nhầm loại chiều 1.4 → chính; upcoming và bộ bung thì bỏ qua", () => {
    const moi = hd({ itemId: 3, cuaSo: "trong", soLuong: 30, conLai: null, ngayKy: "2026-05-01" });
    const v = [viec("nham_loai", "fy")];
    expect(chay(v, { quota: [q({ loai: "cu", tt: "cu" })], hopDong: [moi] }).dong[0]).toMatchObject({ loai: "chinh", sl: 30, canXem: [] });
    expect(chay(v, { quota: [q({ tt: "up" })], hopDong: [hd()] }).boQua).toHaveLength(1);
    expect(chay(v, { quota: [q({ bung: true })], hopDong: [hd()] }).boQua).toHaveLength(1);
  });
});
