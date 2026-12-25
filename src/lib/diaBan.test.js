import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { CURRENT_MONTH, setCurrentMonth } from '../config/constants.js';
import {
  doanhThuTheoKh, dungCay, dbCustKey, MIEN_RONG, doiChieuKeHoach, giaoThoiGian, sapHetHan, toHopChongLan,
} from './diaBan.js';

const goc = CURRENT_MONTH;
beforeAll(() => setCurrentMonth('2026-06'));
afterAll(() => setCurrentMonth(goc));

describe('doanhThuTheoKh', () => {
  const r = (o) => ({ custId: 'BV1', cust: 'A', grp: 'G1', price: 10, ...o });

  it('splits revenue into YTD, target and full-year outlook', () => {
    const k = doanhThuTheoKh([
      r({ mo: '2026-04', rev: 5, revUpd: 4, dtAct: 30 }),
      r({ mo: '2026-06', rev: 5, revUpd: 6, dtAct: 20 }),
      r({ mo: '2026-07', rev: 5, revUpd: '', dtAct: 0 }),
    ]).get('BV1');
    expect(k.thYtd).toBe(50);
    expect(k.khYtd).toBe(100);
    expect(k.target).toBe(150);
    expect(k.duKien).toBe(30 + 60 + 50);
  });

  it('counts out-of-plan rows as actual only and skips other fiscal years', () => {
    const k = doanhThuTheoKh([
      r({ mo: '2026-05', grp: 'G2', rev: 9, dtAct: 70, _oop: true }),
      r({ mo: '2025-05', dtAct: 999, _oop: true }),
    ]).get('BV1');
    expect(k).toMatchObject({ thYtd: 70, khYtd: 0, target: 0, duKien: 70 });
    expect([...k.nhom.keys()]).toEqual(['G2']);
  });

  it('keys customers without a code by their raw name', () => {
    expect(doanhThuTheoKh([{ mo: '2026-04', cust: 'Bv X', custRaw: 'BỆNH VIỆN X', dtAct: 1 }]).has('BỆNH VIỆN X')).toBe(true);
    expect(dbCustKey(' BV1 ', 'A')).toBe('BV1');
  });
});

describe('dungCay', () => {
  const d = (custId, mienCay, grp, ps = 'P') => ({ custId, cust: custId, ten: custId, grp, ps, mienCay });
  const dong = [
    d('BV3', 'Miền Nam', 'G1'),
    d('BV2', 'Miền Bắc', 'G2'),
    d('BV2', 'Miền Bắc', 'G1'),
    d('BV1', 'Miền Bắc', 'G1'),
    d('BV4', '', 'G1'),
  ];
  const dt = { BV1: 1, BV2: 5, BV3: 9 };

  it('nests region, hospital and product group in reading order', () => {
    const cay = dungCay(dong);
    expect(cay.map((m) => m.mien)).toEqual(['Miền Bắc', 'Miền Nam', MIEN_RONG]);
    expect(cay[0].kh.map((k) => k.key)).toEqual(['BV1', 'BV2']);
    expect(cay[0].kh[1].dong.map((x) => x.grp)).toEqual(['G1', 'G2']);
    expect(cay[0].soDong).toBe(3);
  });

  it('sorts by revenue and totals each region once per hospital', () => {
    const cay = dungCay(dong, { sapXep: 'dt', dtCua: (k) => dt[k] || 0 });
    expect(cay[0].kh.map((k) => k.key)).toEqual(['BV2', 'BV1']);
    expect(cay[0].dt).toBe(6);
  });
});

describe('validity ranges', () => {
  const kb = (ps, tuThang, denThang = '', them = {}) => ({ k: 'x', ps, tuThang, denThang, ...them });

  it('treats an empty end month as open-ended', () => {
    expect(giaoThoiGian(kb('A', '2026-04'), kb('B', '2027-04'))).toBe(true);
    expect(giaoThoiGian(kb('A', '2026-04', '2027-03'), kb('B', '2027-04'))).toBe(false);
    expect(giaoThoiGian(kb('B', '2027-04'), kb('A', '2026-04', '2027-04'))).toBe(true);
  });

  it('flags only PS that share a month', () => {
    const khoa = (d) => d.k;
    expect(toHopChongLan([kb('A', '2026-04', '2027-03'), kb('B', '2027-04')], khoa).size).toBe(0);
    expect([...toHopChongLan([kb('A', '2026-04', '2027-03'), kb('B', '2027-03')], khoa)]).toEqual(['x']);
    expect(toHopChongLan([kb('A', '2026-04'), kb('A', '2027-04')], khoa).size).toBe(0);
    expect(toHopChongLan([kb('A', '2026-04'), kb('B', '2026-04', '', { active: false })], khoa).size).toBe(0);
  });

  it('lists expiring records that nobody takes over', () => {
    const khoa = (d) => d.k;
    const ps = (ds) => sapHetHan(ds, '2027-03', khoa).map((d) => d.ps);
    expect(ps([kb('A', '2026-04', '2026-09'), kb('B', '2026-10', '2027-03')])).toEqual(['B']);
    expect(ps([kb('A', '2026-04', '2027-03'), kb('B', '2027-04')])).toEqual([]);
    expect(ps([kb('A', '2026-04', '2027-03'), kb('B', '2026-10', '2027-03')])).toEqual(['A', 'B']);
    expect(ps([kb('A', '2026-04'), kb('B', '2026-04', '2028-03', { k: 'y' })])).toEqual([]);
  });

  it('compares a record with the plan only inside its range', () => {
    const plan = new Map([['2026-09', new Set(['A'])], ['2026-10', new Set(['B'])]]);
    expect(doiChieuKeHoach(kb('A', '2026-04', '2026-09'), 'A', plan).status).toBe('ok');
    expect(doiChieuKeHoach(kb('B', '2026-10'), 'B', plan).status).toBe('ok');
    expect(doiChieuKeHoach(kb('A', '2026-04'), 'A', plan)).toEqual({ status: 'diff', planPs: ['B'] });
    expect(doiChieuKeHoach(kb('A', '2027-04'), 'A', plan).status).toBe('noplan');
    expect(doiChieuKeHoach(kb('A', '2026-04'), 'A', undefined).status).toBe('noplan');
  });
});
