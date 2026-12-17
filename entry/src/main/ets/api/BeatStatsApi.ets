/**
 * 云端统计对账 API（API-STA-01，需求 STA-007）：
 * - GET /api/v2/stats/summary?dateFrom=YYYY-MM-DD&dateTo=YYYY-MM-DD[&tag=...]
 * - 需登录且已同意云同步；结果仅用于与本地统计核对，绝不写回本地数据
 * - 客户端预检：日期格式/先后顺序/范围（含头尾最多 366 天），不合法按 10001 抛出
 * - 401 由 BeatAuthApi.authed 自动续期重试一次；403/20009 交由界面走云同步同意流程
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';
import { BeatAuthApi } from './BeatAuthApi';
import { BeatStatsSummaryData, BeatStatsSummaryEnvelope } from './BeatApiModels';

export class BeatStatsApi {
  /** YYYY-MM-DD → 毫秒（本地时区当日 0 点）；格式/日期非法返回 -1 */
  static parseYmd(s: string): number {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(s)) {
      return -1;
    }
    const y: number = Number(s.substring(0, 4));
    const m: number = Number(s.substring(5, 7));
    const d: number = Number(s.substring(8, 10));
    const date: Date = new Date(y, m - 1, d);
    if (date.getFullYear() !== y || date.getMonth() !== m - 1 || date.getDate() !== d) {
      return -1;
    }
    return date.getTime();
  }

  /** 日期范围预检：返回 null 通过，否则为错误消息（范围含头尾最多 366 天） */
  static checkRange(dateFrom: string, dateTo: string): string | null {
    if (dateFrom.length === 0 || dateTo.length === 0) {
      return '必须同时提供 dateFrom 和 dateTo（YYYY-MM-DD）';
    }
    const from: number = BeatStatsApi.parseYmd(dateFrom);
    const to: number = BeatStatsApi.parseYmd(dateTo);
    if (from < 0) {
      return 'dateFrom 格式应为 YYYY-MM-DD';
    }
    if (to < 0) {
      return 'dateTo 格式应为 YYYY-MM-DD';
    }
    if (from > to) {
      return 'dateFrom 不能晚于 dateTo';
    }
    const days: number = Math.floor((to - from) / 86400000) + 1;
    if (days > 366) {
      return '日期范围不能超过一个自然年';
    }
    return null;
  }

  /** API-STA-01：查询云端对账统计（tag 为空表示全部标签） */
  static async getSummary(dateFrom: string, dateTo: string, tag: string): Promise<BeatStatsSummaryData> {
    const rangeErr: string | null = BeatStatsApi.checkRange(dateFrom, dateTo);
    if (rangeErr !== null) {
      throw new BeatApiError(10001, rangeErr);
    }
    let path: string = '/stats/summary?dateFrom=' + encodeURIComponent(dateFrom) +
      '&dateTo=' + encodeURIComponent(dateTo);
    if (tag.length > 0) {
      path += '&tag=' + encodeURIComponent(tag);
    }
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.GET, path, null, true, null, '/api/v2');
    });
    const env: BeatStatsSummaryEnvelope = JSON.parse(text) as BeatStatsSummaryEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-30, '响应数据为空');
    }
    return BeatStatsApi.normalize(env.data);
  }

  /** 补零：响应字段可能缺省，统一归一到数值 */
  private static normalize(d: BeatStatsSummaryData): BeatStatsSummaryData {
    const out: BeatStatsSummaryData = new BeatStatsSummaryData();
    if (typeof d.totalDurationMs === 'number') {
      out.totalDurationMs = d.totalDurationMs;
    }
    if (typeof d.totalEarnCents === 'number') {
      out.totalEarnCents = d.totalEarnCents;
    }
    if (typeof d.workDays === 'number') {
      out.workDays = d.workDays;
    }
    if (typeof d.recordCount === 'number') {
      out.recordCount = d.recordCount;
    }
    if (typeof d.overtimeMs === 'number') {
      out.overtimeMs = d.overtimeMs;
    }
    return out;
  }
}
