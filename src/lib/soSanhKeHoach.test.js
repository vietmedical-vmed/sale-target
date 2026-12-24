import { describe, it, expect } from 'vitest';
import { ghepTargetDauNam } from './soSanhKeHoach.js';

const k = { fy: 'FY26', mo: '2026-05', bu: 'chcs', region: 'MB', ps: 'PS A', custId: 'BV01', grp: 'G1' };
const ss = { ...k, cust: 'BV 1', dtA: 100, dtB: 120, khA: 100, khB: 120 };

describe('ghepTargetDauNam', () => {
  it('cộng SL đầu năm × đơn giá vào đúng khoá, giữ nguyên số 2 kỳ', () => {
    const r = ghepTargetDauNam([ss], [
      { ...k, rev: 2, price: 10 },
      { ...k, rev: '3', price: 20 },
    ]);
    expect(r).toEqual([{ ...ss, dn: 80 }]);
    expect(ss.dn).toBeUndefined();
  });

  it('target không có ở 2 kỳ thành dòng riêng', () => {
    const r = ghepTargetDauNam([ss], [{ ...k, grp: 'G2', cust: 'Tên hiển thị', custRaw: 'BV 1', rev: 1, price: 50 }]);
    expect(r).toHaveLength(2);
    expect(r[1]).toMatchObject({ grp: 'G2', cust: 'BV 1', dtA: 0, dtB: 0, dn: 50 });
  });

  it('bỏ năm tài chính khác, dòng không có target, và khi chưa có dữ liệu so sánh', () => {
    const kh = [{ ...k, fy: 'FY25', rev: 1, price: 50 }, { ...k, grp: 'G3', price: 50 }];
    expect(ghepTargetDauNam([ss], kh)).toEqual([{ ...ss, dn: 0 }]);
    expect(ghepTargetDauNam([], [{ ...k, rev: 1, price: 50 }])).toEqual([]);
  });

  it('miền / nhóm trống khớp giữa null và thiếu trường', () => {
    const r = ghepTargetDauNam([{ ...ss, region: null }], [{ ...k, region: undefined, rev: 1, price: 5 }]);
    expect(r).toHaveLength(1);
    expect(r[0].dn).toBe(5);
  });
});
