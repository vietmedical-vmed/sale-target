import { describe, it, expect, afterEach } from 'vitest';
import {
  CURRENT_MONTH, FY_LABEL, MONTHS, NHAN_KD_DM, duKienThang, getCurIdx, isYtdMonth,
  setCurrentMonth, setNamTaiChinh, thangCuaNam,
} from './constants.js';
import { trangThaiDot, tyLeDinhMucDot } from '../lib/quota.js';

const goc = CURRENT_MONTH;
afterEach(() => setCurrentMonth(goc));

describe('duKienThang', () => {
  it('past month uses actual, future month uses KH update', () => {
    setCurrentMonth('2026-11');
    expect(duKienThang('2026-10', 3, 10)).toBe(3);
    expect(duKienThang('2026-12', 3, 10)).toBe(10);
  });

  it('current month uses KH update when actual is still below it', () => {
    setCurrentMonth('2026-11');
    expect(duKienThang('2026-11', 3, 10)).toBe(10);
    expect(duKienThang('2026-11', 0, 10)).toBe(10);
  });

  it('current month keeps actual when it already beats KH update (incl. out-of-plan rows)', () => {
    setCurrentMonth('2026-11');
    expect(duKienThang('2026-11', 12, 10)).toBe(12);
    expect(duKienThang('2026-11', 5, 0)).toBe(5);
  });
});

describe('fiscal year', () => {
  afterEach(() => setNamTaiChinh('FY26'));

  it('starts on FY26 with the same 12 months as before', () => {
    expect(FY_LABEL).toBe('FY26');
    expect(MONTHS).toEqual([
      '2026-04', '2026-05', '2026-06', '2026-07', '2026-08', '2026-09',
      '2026-10', '2026-11', '2026-12', '2027-01', '2027-02', '2027-03',
    ]);
  });

  it('switches months and labels together', () => {
    setNamTaiChinh('FY27');
    expect([MONTHS[0], MONTHS[8], MONTHS[9], MONTHS[11]]).toEqual(['2027-04', '2027-12', '2028-01', '2028-03']);
    expect(NHAN_KD_DM).toBe('Khả dụng FY27');
  });

  it('keeps the current year when the server sends nothing (old API) or a bad code', () => {
    setNamTaiChinh(undefined);
    setNamTaiChinh('2027');
    expect(FY_LABEL).toBe('FY26');
    expect(thangCuaNam('')).toBeNull();
  });

  it('follows quota defaults to the new year', () => {
    setNamTaiChinh('FY27');
    // Expired 2027-02, before FY27 starts.
    expect(trangThaiDot('2026-03', 9, '2027-04')).toBe('het');
    // Valid 2027-02 → 2028-01: 10 of 12 months fall in FY27.
    expect(tyLeDinhMucDot('2026-11', 12)).toBeCloseTo(10 / 12);
  });
});

describe('current month outside the year', () => {
  afterEach(() => setNamTaiChinh('FY26'));

  it('keeps the real month in April when the year is still FY26', () => {
    setCurrentMonth('2027-04');
    expect(CURRENT_MONTH).toBe('2027-04');
    expect(getCurIdx()).toBe(11);
    expect(isYtdMonth('2027-03')).toBe(true);
  });

  it('counts nothing as done for a year that has not started', () => {
    setNamTaiChinh('FY27');
    setCurrentMonth('2026-12');
    expect(getCurIdx()).toBe(-1);
    expect(isYtdMonth('2027-04')).toBe(false);
    expect(duKienThang('2027-04', 0, 10)).toBe(10);
  });

  it('ignores a malformed month', () => {
    setCurrentMonth('2026-11');
    setCurrentMonth('2026-13');
    setCurrentMonth(null);
    expect(CURRENT_MONTH).toBe('2026-11');
  });
});
