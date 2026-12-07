/**
 * 云端数据只读查询 API（接口文档 6.6，API-DAT-01~07）：
 * - 全部为 GET + Bearer，天然幂等，网络失败可直接重试
 * - 只读定位：写入仍统一走 /sync/push 与 /timer/sessions/{id}/stop，
 *   查询结果不得直接覆盖本地数据（“从云端恢复”须明确的恢复功能且经用户确认）
 * - 响应模型复用 Pull 的服务端模型（BeatSyncServerRecord / BeatSyncSettingsPayload /
 *   BeatSyncServerGoal / BeatSyncServerSchedule / BeatSyncServerPayroll / BeatSyncServerNotification），
 *   不另建一套解析模型；新增统一响应包装 BeatDataEnvelope<T> 与分页模型 BeatDataPage<T>
 * - 客户端预检（请求不发出，本地按 10001 抛 BeatApiError）：
 *   size 夹取 1~100；dateFrom ≤ dateTo 且含头尾 ≤ 366 天；DAT-05 两个日期必填
 * - 业务错误透传：20009 由界面层先走云同步同意流程再重试；30002 提示“云端没有这条记录”
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';
import { BeatAuthApi } from './BeatAuthApi';
import {
  BeatSyncServerRecord, BeatSyncServerGoal, BeatSyncServerSchedule,
  BeatSyncServerPayroll, BeatSyncServerNotification, BeatSyncSettingsPayload
} from './BeatApiModels';

/** 统一响应包装（{ code, message, data }，data 泛型） */
export class BeatDataEnvelope<T> {
  code: number = -1;
  message: string = '';
  data: T | null = null;
}

/** 统一分页模型（items 元素类型由 T 决定；size 不超过 100） */
export class BeatDataPage<T> {
  items: T[] = [];
  page: number = 1;
  size: number = 20;
  total: number = 0;
  hasNext: boolean = false;
}

/** DAT-01 云端设置：Pull SETTINGS 载荷（BeatSyncSettingsPayload）+ 服务端 version/updatedAt；云端无设置时接口 data 为 null */
export class BeatDataSettings extends BeatSyncSettingsPayload {
  version: number = 0;
  updatedAt: number = 0;
}

/** DAT-02 查询参数（不传用默认值；空字符串 / 空数组不拼接进查询串） */
export class BeatDataWorkRecordQuery {
  page: number = 1;
  size: number = 20;
  /** 归属日期起（含）YYYY-MM-DD，空不传 */
  dateFrom: string = '';
  /** 归属日期止（含）YYYY-MM-DD，空不传 */
  dateTo: string = '';
  /** 标签精确匹配；多个时重复 tag 参数名（OR 关系） */
  tags: string[] = [];
  /** MORNING / MIDDLE / NIGHT / REST，空不筛 */
  shift: string = '';
  /** 关键字 q：匹配备注、标签、日期 */
  keyword: string = '';
  includeDeleted: boolean = false;
  /** workDate / startAt / totalEarnCents / updatedAt */
  sortField: string = 'workDate';
  /** asc / desc */
  sortDir: string = 'desc';
}

/** DAT-06 查询参数（默认 payMonth,desc） */
export class BeatDataPayrollQuery {
  page: number = 1;
  size: number = 20;
  /** YYYY-MM，空不传 */
  monthFrom: string = '';
  monthTo: string = '';
  /** 是否到账；null 不筛 */
  received: boolean | null = null;
  sortField: string = 'payMonth';
  sortDir: string = 'desc';
}

/** 查询串构建：跳过空值（不传空字符串），tag 重复参数名 */
class BeatDataQueryBuilder {
  private parts: string[] = [];

  add(key: string, value: string): BeatDataQueryBuilder {
    if (value.length > 0) {
      this.parts.push(key + '=' + encodeURIComponent(value));
    }
    return this;
  }

  addBool(key: string, value: boolean): BeatDataQueryBuilder {
    this.parts.push(key + '=' + (value ? 'true' : 'false'));
    return this;
  }

  build(): string {
    return this.parts.length > 0 ? '?' + this.parts.join('&') : '';
  }
}

export class BeatDataApi {
  /** 分页参数夹取：page ≥ 1；size 1~100（越界回退默认/上限） */
  private static clampPage(page: number, size: number): number[] {
    const p: number = page >= 1 ? Math.floor(page) : 1;
    let s: number = Math.floor(size);
    if (s !== s || s < 1) {
      s = 20;
    }
    if (s > 100) {
      s = 100;
    }
    return [p, s];
  }

  /** YYYY-MM-DD → 毫秒（本地时区当日 0 点）；格式/日期非法返回 -1 */
  static parseYmd(s: string): number {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(s)) {
      return -1;
    }
    const y: number = Number(s.substring(0, 4));
    const m: number = Number(s.substring(5, 7));
    const d: number = Number(s.substring(8, 10));
    const date: Date = new Date(y, m - 1, d);
    // 溢出日期（如 2026-02-30）判定非法
    if (date.getFullYear() !== y || date.getMonth() !== m - 1 || date.getDate() !== d) {
      return -1;
    }
    return date.getTime();
  }

  /** YYYY-MM 格式校验 */
  static isYm(s: string): boolean {
    return /^\d{4}-(0[1-9]|1[0-2])$/.test(s);
  }

  /**
   * 日期范围预检（DAT-02 可单传；DAT-05 bothRequired=true 两者必填）：
   * 返回 null 表示通过；否则为错误消息（调用方以本地 10001 抛出，请求不发出）
   */
  private static checkDateRange(dateFrom: string, dateTo: string, bothRequired: boolean): string | null {
    if (bothRequired && (dateFrom.length === 0 || dateTo.length === 0)) {
      return '必须同时提供 dateFrom 和 dateTo（YYYY-MM-DD）';
    }
    if (dateFrom.length > 0 && BeatDataApi.parseYmd(dateFrom) < 0) {
      return 'dateFrom 格式应为 YYYY-MM-DD';
    }
    if (dateTo.length > 0 && BeatDataApi.parseYmd(dateTo) < 0) {
      return 'dateTo 格式应为 YYYY-MM-DD';
    }
    if (dateFrom.length > 0 && dateTo.length > 0) {
      const from: number = BeatDataApi.parseYmd(dateFrom);
      const to: number = BeatDataApi.parseYmd(dateTo);
      if (from > to) {
        return 'dateFrom 不能晚于 dateTo';
      }
      const days: number = Math.floor((to - from) / 86400000) + 1;
      if (days > 366) {
        return '日期范围不能超过 366 天';
      }
    }
    return null;
  }

  /** 统一 GET（Bearer；401 自动续期重试由 BeatAuthApi.authed 提供） */
  private static async get(path: string): Promise<string> {
    return BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.GET, path, null, true);
    });
  }

  /** 拆统一包装：code !== 0 抛业务错误（含 20009/30002/10001）；data 为 null/undefined 抛本地错误 */
  private static unwrap<T>(text: string): T {
    const env: BeatDataEnvelope<T> = JSON.parse(text) as BeatDataEnvelope<T>;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-30, '响应数据为空');
    }
    return env.data;
  }

  /** API-DAT-01：查询云端设置；云端无设置（data=null）返回 null，不报错 */
  static async getSettings(): Promise<BeatDataSettings | null> {
    const text: string = await BeatDataApi.get('/settings');
    const env: BeatDataEnvelope<BeatDataSettings> = JSON.parse(text) as BeatDataEnvelope<BeatDataSettings>;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      return null;
    }
    return env.data;
  }

  /** API-DAT-02：分页查询工时记录（含 segments、ruleSnapshot；默认排除墓碑） */
  static async getWorkRecords(q: BeatDataWorkRecordQuery): Promise<BeatDataPage<BeatSyncServerRecord>> {
    const rangeErr: string | null = BeatDataApi.checkDateRange(q.dateFrom, q.dateTo, false);
    if (rangeErr !== null) {
      throw new BeatApiError(10001, rangeErr);
    }
    const ps: number[] = BeatDataApi.clampPage(q.page, q.size);
    const b: BeatDataQueryBuilder = new BeatDataQueryBuilder();
    b.add('page', String(ps[0]));
    b.add('size', String(ps[1]));
    b.add('dateFrom', q.dateFrom);
    b.add('dateTo', q.dateTo);
    q.tags.forEach((t: string) => {
      b.add('tag', t);
    });
    b.add('shift', q.shift);
    b.add('q', q.keyword);
    if (q.includeDeleted) {
      b.addBool('includeDeleted', true);
    }
    if (q.sortField.length > 0 && q.sortDir.length > 0) {
      b.add('sort', q.sortField + ',' + q.sortDir);
    }
    const text: string = await BeatDataApi.get('/work-records' + b.build());
    return BeatDataApi.unwrap<BeatDataPage<BeatSyncServerRecord>>(text);
  }

  /** API-DAT-03：查询单条工时记录（含分段）；不存在或不属于当前用户 → 30002 */
  static async getWorkRecord(recordId: string): Promise<BeatSyncServerRecord> {
    if (recordId.length === 0) {
      throw new BeatApiError(10001, 'recordId 不能为空');
    }
    const text: string = await BeatDataApi.get('/work-records/' + encodeURIComponent(recordId));
    return BeatDataApi.unwrap<BeatSyncServerRecord>(text);
  }

  /** API-DAT-04：分页查询存钱目标（默认排除墓碑） */
  static async getGoals(page: number, size: number, includeDeleted: boolean):
    Promise<BeatDataPage<BeatSyncServerGoal>> {
    const ps: number[] = BeatDataApi.clampPage(page, size);
    const b: BeatDataQueryBuilder = new BeatDataQueryBuilder();
    b.add('page', String(ps[0]));
    b.add('size', String(ps[1]));
    if (includeDeleted) {
      b.addBool('includeDeleted', true);
    }
    const text: string = await BeatDataApi.get('/goals' + b.build());
    return BeatDataApi.unwrap<BeatDataPage<BeatSyncServerGoal>>(text);
  }

  /** API-DAT-05：按日期范围查询排班（两者必填、≤366 天；返回数组，不分页） */
  static async getSchedules(dateFrom: string, dateTo: string): Promise<BeatSyncServerSchedule[]> {
    const rangeErr: string | null = BeatDataApi.checkDateRange(dateFrom, dateTo, true);
    if (rangeErr !== null) {
      throw new BeatApiError(10001, rangeErr);
    }
    const b: BeatDataQueryBuilder = new BeatDataQueryBuilder();
    b.add('dateFrom', dateFrom);
    b.add('dateTo', dateTo);
    const text: string = await BeatDataApi.get('/schedules' + b.build());
    return BeatDataApi.unwrap<BeatSyncServerSchedule[]>(text);
  }

  /** API-DAT-06：分页查询薪资台账（默认 payMonth,desc） */
  static async getPayrolls(q: BeatDataPayrollQuery): Promise<BeatDataPage<BeatSyncServerPayroll>> {
    if (q.monthFrom.length > 0 && !BeatDataApi.isYm(q.monthFrom)) {
      throw new BeatApiError(10001, 'monthFrom 格式应为 YYYY-MM');
    }
    if (q.monthTo.length > 0 && !BeatDataApi.isYm(q.monthTo)) {
      throw new BeatApiError(10001, 'monthTo 格式应为 YYYY-MM');
    }
    const ps: number[] = BeatDataApi.clampPage(q.page, q.size);
    const b: BeatDataQueryBuilder = new BeatDataQueryBuilder();
    b.add('page', String(ps[0]));
    b.add('size', String(ps[1]));
    b.add('monthFrom', q.monthFrom);
    b.add('monthTo', q.monthTo);
    if (q.received !== null) {
      b.addBool('received', q.received);
    }
    if (q.sortField.length > 0 && q.sortDir.length > 0) {
      b.add('sort', q.sortField + ',' + q.sortDir);
    }
    const text: string = await BeatDataApi.get('/payrolls' + b.build());
    return BeatDataApi.unwrap<BeatDataPage<BeatSyncServerPayroll>>(text);
  }

  /** API-DAT-07：分页查询通知（read 为 null 不筛；已读状态修改仍走同步 Push） */
  static async getNotifications(page: number, size: number, read: boolean | null):
    Promise<BeatDataPage<BeatSyncServerNotification>> {
    const ps: number[] = BeatDataApi.clampPage(page, size);
    const b: BeatDataQueryBuilder = new BeatDataQueryBuilder();
    b.add('page', String(ps[0]));
    b.add('size', String(ps[1]));
    if (read !== null) {
      b.addBool('read', read);
    }
    const text: string = await BeatDataApi.get('/notifications' + b.build());
    return BeatDataApi.unwrap<BeatDataPage<BeatSyncServerNotification>>(text);
  }
}
