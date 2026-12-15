/**
 * 节假日数据服务（API-CFG-01，后端数据校正/补充本地节假日）：
 * - kv 按年缓存（键 holiday_year_{year}，JSON 与 API-CFG-01 data 同构 + fetchedAt/noData 客户端字段）
 * - 内置 rawfile/holidays.json 兜底：无缓存 / 网络失败 / 服务端无数据时静默沿用内置数据（BeatHoliday.init 已加载）
 * - 24 小时重校验窗口：已缓存年份过期后携带缓存 dataVersion 作为 knownVersion 比对，
 *   版本未变后端返回 HTTP 304，零流量沿用缓存仅推进 fetchedAt（写回 kv 与内存镜像）
 * - 负缓存：HTTP 404 / 业务码 30002（服务端暂无该年份）按 24h 窗口记忆，窗口内不再请求；
 *   无既有数据写负缓存条目（noData=true 无 days），已有有效数据仅推进 fetchedAt（绝不覆盖数据条目）
 * - 失败退避：网络/服务端错误写内存 failedUntil（60 秒，不持久化），不覆盖/不清空已有有效缓存，
 *   恢复网络后下次触发自动重试
 * - 单飞：同一年份并发请求共享同一趟结果（inflight）；返回的 Promise 恒不拒绝（失败全部静默回退）
 * - 合并有实际变化时 BeatStore.bumpVersion() 触发全局刷新（CalendarTab 经
 *   @StorageLink('beatVersion') @Watch 自动重建格子），无变化不 bump 保证刷新链路终止
 * - 触发点：启动预取当年（prefetch，Index）、日历页可见年份含跨年边界格子（ensureYears，
 *   CalendarTab，fire-and-forget）、工作日统计工具区间年份（ensureYearsBetween，ToolSheets，await）
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';
import { BeatHoliday } from './BeatHoliday';
import { BeatHolidayApi, BeatHolidayDay, BeatHolidayYearData } from '../api/BeatHolidayApi';
import { BeatApiError } from '../api/BeatHttp';

const TAG: string = 'BeatHolidayService';
const DOMAIN: number = 0x0001;
/** 重校验窗口：已校验年份 24 小时内不重复请求（接口按 IP 限流，304 比对零流量但仍省请求） */
const HOLIDAY_STALE_MS: number = 24 * 60 * 60 * 1000;
/** 网络失败退避：60 秒内不重复请求（仅内存，防止断网翻页请求风暴；网络故障是瞬态，不阻碍恢复后更新） */
const HOLIDAY_FAIL_BACKOFF_MS: number = 60 * 1000;

export class BeatHolidayService {
  /** 本进程已合并进 BeatHoliday 的年份（重复 ensureYear 直接短路） */
  private static ensuredYears: Set<number> = new Set<number>();
  /** 年份 → 上次校验时间（内存镜像，与 kv fetchedAt 同源，避免重复读 kv） */
  private static checkedAt: Map<number, number> = new Map<number, number>();
  /** 单飞：年份 → 进行中的加载 Promise（同年并发共享同一趟结果） */
  private static inflight: Map<number, Promise<void>> = new Map<number, Promise<void>>();
  /** 年份 → 失败退避截止时间（网络/服务端错误，60 秒，仅内存不持久化） */
  private static failedUntil: Map<number, number> = new Map<number, number>();
  /** 年份 → 内存缓存（kv 条目镜像，含负缓存条目，避免重复读 kv） */
  private static memCache: Map<number, BeatHolidayYearData> = new Map<number, BeatHolidayYearData>();

  /** kv 缓存键（按年份独立键，键风格对齐 fx_rate_table / city_benchmarks） */
  private static kvKeyOf(year: number): string {
    return 'holiday_year_' + year;
  }

  /** 启动预取当年（免登录游客可用；不阻塞启动、异常静默沿用内置 rawfile/holidays.json） */
  static async prefetch(): Promise<void> {
    try {
      await BeatHolidayService.ensureYear(new Date().getFullYear());
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '节假日数据预取异常（沿用内置数据）：%{public}s', JSON.stringify(e));
    }
  }

  /**
   * 确保某年份节假日数据已加载/校验（缓存优先；失败静默回退内置数据，恒不拒绝）：
   * - 同年份并发单飞（共享同一 Promise）；失败退避期内直接返回；
   * - 本进程已确保且 24h 内已校验 → 纯内存短路（零请求零读库）；
   * - 有 kv 缓存先合并进 BeatHoliday（界面/计薪立即可用），过期后携 knownVersion 重校验；
   * - 404/30002 负缓存记忆；网络/服务端错误不动有效缓存，仅内存退避。
   */
  static ensureYear(year: number): Promise<void> {
    const existing: Promise<void> | undefined = BeatHolidayService.inflight.get(year);
    if (existing !== undefined) {
      return existing;
    }
    const p: Promise<void> = BeatHolidayService.doEnsureYear(year);
    BeatHolidayService.inflight.set(year, p);
    p.then((): void => {
      if (BeatHolidayService.inflight.get(year) === p) {
        BeatHolidayService.inflight.delete(year);
      }
    }).catch((): void => {
      // doEnsureYear 全程 try/catch 恒不拒绝，此处仅防御性兜底
    });
    return p;
  }

  /** 单飞年份加载的实际执行体（全程 try/catch 静默，恒不拒绝） */
  private static async doEnsureYear(year: number): Promise<void> {
    try {
      if (isNaN(year) || year < 1 || year > 9999) {
        return;
      }
      // 1) 失败退避期内直接返回（仅内存 60 秒；网络故障是瞬态，不阻碍恢复后及时更新）
      const backoffUntil: number = BeatHolidayService.failedUntil.get(year) ?? 0;
      if (backoffUntil > Date.now()) {
        return;
      }
      // 2) 本进程已确保且 24h 内已校验：纯内存短路（零请求零读库）
      if (BeatHolidayService.ensuredYears.has(year)) {
        const last: number = BeatHolidayService.checkedAt.get(year) ?? 0;
        if (last > 0 && Date.now() - last < HOLIDAY_STALE_MS) {
          return;
        }
      }
      const store: BeatStore = BeatStore.getInstance();
      // 3) 读缓存（内存优先，其次 kv；JSON 损坏/结构非法按无缓存处理重新拉取）
      const cached: BeatHolidayYearData | null = await BeatHolidayService.readCache(store, year);
      if (cached !== null && cached.fetchedAt > 0) {
        BeatHolidayService.checkedAt.set(year, cached.fetchedAt);
      }
      if (cached !== null && !cached.noData) {
        // 4) 有有效数据缓存 → 先合并进 BeatHoliday（界面/计薪立即可用），有变化才全局刷新
        if (!BeatHolidayService.ensuredYears.has(year)) {
          const merged: boolean = BeatHoliday.applyRemoteYear(year, cached.days);
          BeatHolidayService.ensuredYears.add(year);
          if (merged) {
            store.bumpVersion();
          }
        }
        // 24h 窗口内：直接返回（零请求）
        const checked: number = BeatHolidayService.checkedAt.get(year) ?? 0;
        if (checked > 0 && Date.now() - checked < HOLIDAY_STALE_MS) {
          return;
        }
      } else if (cached !== null && cached.noData) {
        // 4b) 负缓存条目（服务端暂无该年份的记忆）：24h 窗口内不再请求，沿用内置数据
        const checked: number = BeatHolidayService.checkedAt.get(year) ?? 0;
        if (checked > 0 && Date.now() - checked < HOLIDAY_STALE_MS) {
          return;
        }
      }
      // 5) 请求远端（有缓存版本时携带 knownVersion，版本未变 304 零流量比对）
      const knownVersion: string = cached !== null && !cached.noData &&
        cached.dataVersion !== null && cached.dataVersion !== undefined ? cached.dataVersion : '';
      let fresh: BeatHolidayYearData | null;
      try {
        fresh = await BeatHolidayApi.fetchHolidays(year, knownVersion);
      } catch (e) {
        const err: BeatApiError = e as BeatApiError;
        if (err.httpStatus === 404 || err.code === 30002) {
          // 服务端暂无该年数据：负缓存记忆（24h 窗口），静默沿用内置 JSON
          await BeatHolidayService.markNoData(store, year, cached);
          return;
        }
        // 网络错误（code<0）/ 服务端错误（5xx/业务码非 0 等）：不动 kv 有效数据，仅写内存退避
        BeatHolidayService.failedUntil.set(year, Date.now() + HOLIDAY_FAIL_BACKOFF_MS);
        hilog.warn(DOMAIN, TAG,
          '节假日数据请求失败（沿用缓存/内置数据，60 秒退避）：%{public}d 年 code=%{public}d http=%{public}d',
          year, err.code, err.httpStatus);
        return;
      }
      if (fresh === null) {
        // 6) HTTP 304：版本未变，沿用缓存仅推进 fetchedAt（写回 kv 与内存镜像）
        if (cached !== null) {
          await BeatHolidayService.advanceFetchedAt(store, year, cached);
          hilog.info(DOMAIN, TAG, '节假日数据重校验 304 未变更：%{public}d 年', year);
        }
        return;
      }
      // 7) 200 响应校验：days 非空 + 逐条过滤（type 枚举、日期 YYYY-MM-DD 年份前缀，防跨年数据污染）
      const validDays: BeatHolidayDay[] = BeatHolidayService.validateDays(year, fresh.days);
      if (validDays.length === 0) {
        // 空 days / 全部条目非法视为无效响应：不缓存、不合并，按失败退避处理
        BeatHolidayService.failedUntil.set(year, Date.now() + HOLIDAY_FAIL_BACKOFF_MS);
        hilog.warn(DOMAIN, TAG, '节假日响应 days 为空或全部非法：%{public}d 年（60 秒退避）', year);
        return;
      }
      // 8) 写 kv 缓存（含 fetchedAt）→ 合并 → 有实际变化才全局刷新（保证刷新链路终止）
      fresh.year = year;
      fresh.days = validDays;
      fresh.fetchedAt = Date.now();
      fresh.noData = false;
      await store.kvTextSet(BeatHolidayService.kvKeyOf(year), JSON.stringify(fresh));
      BeatHolidayService.memCache.set(year, fresh);
      BeatHolidayService.checkedAt.set(year, fresh.fetchedAt);
      const changed: boolean = BeatHoliday.applyRemoteYear(year, fresh.days);
      BeatHolidayService.ensuredYears.add(year);
      if (changed) {
        store.bumpVersion();
      }
      hilog.info(DOMAIN, TAG,
        '节假日数据已更新：%{public}d 年 dataVersion=%{public}s 条目 %{public}d 个，合并%{public}s',
        year, fresh.dataVersion, fresh.days.length, changed ? '有变化已刷新' : '无变化');
    } catch (e) {
      // 兜底：任何异常静默（返回的 Promise 恒不拒绝），沿用内置 rawfile/holidays.json
      hilog.warn(DOMAIN, TAG, '节假日数据确保加载异常（沿用内置数据）：%{public}s', JSON.stringify(e));
    }
  }

  /**
   * 404 / 业务码 30002（服务端暂无该年份）负缓存记忆：
   * - 无既有有效数据：写负缓存条目 { year, fetchedAt, noData: true }（不含 days，24h 窗口内不再请求）；
   * - 已有有效数据缓存：仅推进 fetchedAt（绝不覆盖数据条目）。
   * 全程静默沿用内置 rawfile/holidays.json
   */
  private static async markNoData(store: BeatStore, year: number,
    cached: BeatHolidayYearData | null): Promise<void> {
    const now: number = Date.now();
    if (cached !== null && !cached.noData) {
      await BeatHolidayService.advanceFetchedAt(store, year, cached);
      hilog.info(DOMAIN, TAG,
        '服务端暂无 %{public}d 年节假日数据：保留既有缓存仅推进校验时间（24 小时窗口）', year);
      return;
    }
    const neg: BeatHolidayYearData = new BeatHolidayYearData();
    neg.year = year;
    neg.fetchedAt = now;
    neg.noData = true;
    await store.kvTextSet(BeatHolidayService.kvKeyOf(year), JSON.stringify(neg));
    BeatHolidayService.memCache.set(year, neg);
    BeatHolidayService.checkedAt.set(year, now);
    hilog.info(DOMAIN, TAG, '服务端暂无 %{public}d 年节假日数据：写负缓存（24 小时窗口）', year);
  }

  /** 推进缓存条目的 fetchedAt（写回 kv 与内存镜像；304 沿用缓存 / 404 保留数据仅推进校验时间共用） */
  private static async advanceFetchedAt(store: BeatStore, year: number,
    entry: BeatHolidayYearData): Promise<void> {
    entry.fetchedAt = Date.now();
    await store.kvTextSet(BeatHolidayService.kvKeyOf(year), JSON.stringify(entry));
    BeatHolidayService.memCache.set(year, entry);
    BeatHolidayService.checkedAt.set(year, entry.fetchedAt);
  }

  /** 读取年份缓存（内存优先，其次 kv；无缓存 / JSON 损坏 / 结构非法按无缓存返回 null） */
  private static async readCache(store: BeatStore, year: number): Promise<BeatHolidayYearData | null> {
    const mem: BeatHolidayYearData | undefined = BeatHolidayService.memCache.get(year);
    if (mem !== undefined) {
      return mem;
    }
    const raw: string | null = await store.kvTextGet(BeatHolidayService.kvKeyOf(year));
    if (raw === null || raw.length === 0) {
      return null;
    }
    try {
      const parsed: BeatHolidayYearData = JSON.parse(raw) as BeatHolidayYearData;
      if (parsed === null || parsed === undefined || parsed.year !== year) {
        return null;
      }
      if (parsed.noData !== true && !Array.isArray(parsed.days)) {
        // 数据条目缺 days：结构损坏按无缓存处理（重新拉取，不视为致命错误）
        return null;
      }
      BeatHolidayService.memCache.set(year, parsed);
      return parsed;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '节假日缓存 JSON 解析失败（按无缓存重新拉取）：%{public}d 年', year);
      return null;
    }
  }

  /** 200 响应 days 逐条校验：type 枚举过滤 + 日期 YYYY-MM-DD 年份前缀校验（防跨年数据污染） */
  private static validateDays(year: number, days: BeatHolidayDay[]): BeatHolidayDay[] {
    const out: BeatHolidayDay[] = [];
    if (days === null || days === undefined || !Array.isArray(days)) {
      return out;
    }
    const yearStr: string = year.toString();
    days.forEach((d: BeatHolidayDay) => {
      if (d === null || d === undefined) {
        return;
      }
      const type: string = d.type !== null && d.type !== undefined ? d.type : '';
      if (type !== 'HOLIDAY' && type !== 'MAKEUP_WORKDAY') {
        return;
      }
      const date: string = d.date !== null && d.date !== undefined ? d.date : '';
      if (!BeatHolidayService.validYmd(date, yearStr)) {
        return;
      }
      out.push(d);
    });
    return out;
  }

  /** 合法 YYYY-MM-DD 且年份前缀等于指定年份 */
  private static validYmd(date: string, yearStr: string): boolean {
    if (date.length !== 10 || date.charAt(4) !== '-' || date.charAt(7) !== '-') {
      return false;
    }
    if (date.substring(0, 4) !== yearStr) {
      return false;
    }
    for (let i = 0; i < 10; i++) {
      if (i === 4 || i === 7) {
        continue;
      }
      const ch: string = date.charAt(i);
      if (ch < '0' || ch > '9') {
        return false;
      }
    }
    const month: number = Number(date.substring(5, 7));
    const day: number = Number(date.substring(8, 10));
    return month >= 1 && month <= 12 && day >= 1 && day <= 31;
  }

  /** 批量确保（去重后逐个 ensureYear，各年份独立单飞） */
  static async ensureYears(years: number[]): Promise<void> {
    const seen: Set<number> = new Set<number>();
    for (let i = 0; i < years.length; i++) {
      const y: number = years[i];
      if (seen.has(y)) {
        continue;
      }
      seen.add(y);
      await BeatHolidayService.ensureYear(y);
    }
  }

  /**
   * 闭区间跨年展开后批量确保（工作日统计等区间场景）：
   * 起止为空 / 非 YYYY-MM-DD / 起始晚于结束时直接返回（区间非法）
   */
  static async ensureYearsBetween(startYmd: string, endYmd: string): Promise<void> {
    if (startYmd.length !== 10 || endYmd.length !== 10 || startYmd > endYmd) {
      return;
    }
    if (!BeatHolidayService.isDigits(startYmd.substring(0, 4)) ||
      !BeatHolidayService.isDigits(endYmd.substring(0, 4))) {
      return;
    }
    const first: number = Number(startYmd.substring(0, 4));
    const last: number = Number(endYmd.substring(0, 4));
    const years: number[] = [];
    for (let y = first; y <= last; y++) {
      years.push(y);
    }
    await BeatHolidayService.ensureYears(years);
  }

  /** 全部字符为数字（年份前缀解析前校验） */
  private static isDigits(s: string): boolean {
    if (s.length === 0) {
      return false;
    }
    for (let i = 0; i < s.length; i++) {
      const ch: string = s.charAt(i);
      if (ch < '0' || ch > '9') {
        return false;
      }
    }
    return true;
  }
}
