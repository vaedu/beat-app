/**
 * 汇率服务（TOOL-017a）：
 * - kv 缓存（键 fx_rate_table，JSON 含 fetchedAt 拉取时间戳）+ 内存缓存
 * - 过期判定：距 fetchedAt 超 6 小时，或表中 updatedAt 本地日期早于当天（ECB 工作日每日更新）
 * - 单飞后台刷新 refreshIfStale()（进行中不重入；成功且新表 updatedAt ≥ 旧表才替换，
 *   否则仅更新 fetchedAt 防反复重试；任何失败静默吞掉沿用缓存，无弹窗无 toast）
 * - BigInt 定点换算（内部缩放 10^12，不用浮点）：A→B = (CNY→B) ÷ (CNY→A)，
 *   除法四舍五入，结果 6 位有效数字格式化并去尾零
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';
import { BeatFxApi, BeatFxRateTable, BeatFxConvertData, BeatFxConvertError } from '../api/BeatFxApi';
import { BeatHttpCancel } from '../api/BeatHttp';
import { BeatFxCurrencies } from '../model/BeatFxCurrency';

const TAG: string = 'BeatFxService';
const DOMAIN: number = 0x0001;
/** 缓存过期阈值：6 小时 */
const FX_STALE_MS: number = 6 * 60 * 60 * 1000;
/** 定点缩放：10^12 */
const FX_SCALE: bigint = 1000000000000n;
/** 有效数字上限：6 位（FR-008 显示 4~6 位） */
const FX_SIG: number = 6;
/** 后端换算结果内存缓存时长：60 秒 */
const CONVERT_CACHE_MS: number = 60 * 1000;
/** 429 未带 Retry-After 时的默认退避时长：60 秒 */
const DEFAULT_RETRY_SEC: number = 60;

/** 换算结果：ok 为 true 时 text 为换算结果（6 位有效数字定点格式化），否则 errMsg 为提示文案 */
export class FxConvertResult {
  ok: boolean = false;
  text: string = '';
  errMsg: string = '';
}

/**
 * 汇率换算（含后端接口）结果，供界面渲染：
 * - ok=false 时 errMsg 为友好提示（如金额过小、暂不支持该币种）；
 * - remote=true 表示使用后端结果，local=true 表示降级为本地交叉汇率；
 * - cancelled=true 表示请求被更新的输入取消，调用方应丢弃。
 */
export class FxExchangeOutcome {
  ok: boolean = false;
  cancelled: boolean = false;
  text: string = '';
  errMsg: string = '';
  remote: boolean = false;
  local: boolean = false;
  updatedAt: number = 0;
}

/** 换算结果内存缓存条目 */
class FxConvertCacheEntry {
  data: BeatFxConvertData = new BeatFxConvertData();
  expiresAt: number = 0;
  /** 写入缓存的本地时间（用于跨天判断：非当日缓存不复用） */
  cachedAt: number = 0;
}

export class BeatFxService {
  /** 内存缓存（进程内单份） */
  private static memTable: BeatFxRateTable | null = null;
  /** 单飞：进行中的刷新 Promise（并发调用共享等待同一趟结果） */
  private static refreshingPromise: Promise<void> | null = null;
  /** 后端换算结果内存缓存：键 from|to|amount，60 秒有效 */
  private static convertCache: Map<string, FxConvertCacheEntry> = new Map<string, FxConvertCacheEntry>();
  /** 429 退避截止时间（毫秒）；该时刻前不再请求后端，直接用本地交叉汇率 */
  private static rateLimitUntil: number = 0;

  /** 读取缓存汇率表（内存优先，其次 kv；无缓存/解析失败返回 null） */
  static async getCachedTable(): Promise<BeatFxRateTable | null> {
    if (BeatFxService.memTable !== null) {
      return BeatFxService.memTable;
    }
    const store: BeatStore = BeatStore.getInstance();
    const raw: string | null = await store.kvTextGet('fx_rate_table');
    if (raw === null || raw.length === 0) {
      return null;
    }
    try {
      const parsed: BeatFxRateTable = JSON.parse(raw) as BeatFxRateTable;
      if (parsed === null || parsed === undefined || parsed.rates === null ||
        parsed.rates === undefined || parsed.base.length === 0) {
        return null;
      }
      BeatFxService.memTable = parsed;
      return parsed;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '汇率缓存 JSON 解析失败，忽略（沿用空缓存）');
      return null;
    }
  }

  /** 缓存是否过期：距上次拉取超 6 小时，或表中 updatedAt 本地日期早于当天 */
  private static isStale(t: BeatFxRateTable): boolean {
    const now: number = Date.now();
    if (t.fetchedAt <= 0 || now - t.fetchedAt > FX_STALE_MS) {
      return true;
    }
    const upd: Date = new Date(t.updatedAt);
    const today: Date = new Date();
    return upd.getFullYear() !== today.getFullYear() ||
      upd.getMonth() !== today.getMonth() ||
      upd.getDate() !== today.getDate();
  }

  /** 时间戳是否为本地当日（用于判断汇率表/换算缓存是否跨天） */
  private static isToday(ts: number): boolean {
    if (ts <= 0) {
      return false;
    }
    const d: Date = new Date(ts);
    const today: Date = new Date();
    return d.getFullYear() === today.getFullYear() &&
      d.getMonth() === today.getMonth() &&
      d.getDate() === today.getDate();
  }

  /**
   * 过期则后台单飞刷新（启动预取与工具打开共用入口，无手动刷新）：
   * - 单飞：进行中直接返回同一 Promise，调用方共享等待同一趟结果；
   * - 不过期立即返回（不发起网络请求）；
   * - 成功且新表 updatedAt ≥ 旧表才替换缓存；旧于缓存（后端回退）保留旧表、
   *   仅推进 fetchedAt 防反复重试；
   * - 任何失败（网络错误/70001）静默吞掉沿用缓存（返回的 Promise 恒不拒绝）
   */
  static refreshIfStale(): Promise<void> {
    if (BeatFxService.refreshingPromise !== null) {
      return BeatFxService.refreshingPromise;
    }
    const p: Promise<void> = BeatFxService.doRefreshIfStale();
    BeatFxService.refreshingPromise = p;
    p.then((): void => {
      if (BeatFxService.refreshingPromise === p) {
        BeatFxService.refreshingPromise = null;
      }
    });
    return p;
  }

  /** 单飞刷新的实际执行体（全程 try/catch，恒不拒绝） */
  private static async doRefreshIfStale(): Promise<void> {
    try {
      const cached: BeatFxRateTable | null = await BeatFxService.getCachedTable();
      if (cached !== null && !BeatFxService.isStale(cached)) {
        return;
      }
      const fresh: BeatFxRateTable = await BeatFxApi.fetchRateTable();
      fresh.fetchedAt = Date.now();
      let toStore: BeatFxRateTable = fresh;
      if (cached !== null && fresh.updatedAt < cached.updatedAt) {
        // 后端回退（新表 updatedAt 早于缓存）：保留旧表，仅更新 fetchedAt
        cached.fetchedAt = fresh.fetchedAt;
        toStore = cached;
      }
      const store: BeatStore = BeatStore.getInstance();
      await store.kvTextSet('fx_rate_table', JSON.stringify(toStore));
      BeatFxService.memTable = toStore;
      hilog.info(DOMAIN, TAG, '汇率表已更新：updatedAt=%{public}d 币种数=%{public}d',
        toStore.updatedAt, Object.keys(toStore.rates).length);
    } catch (e) {
      // 网络失败 / 业务错误 70001：静默沿用本地缓存
      hilog.warn(DOMAIN, TAG, '汇率表刷新失败（沿用缓存）：%{public}s', JSON.stringify(e));
    }
  }

  /** 启动预取入口（不阻塞启动、异常兜底不外抛，内部即 refreshIfStale） */
  static async prefetch(): Promise<void> {
    try {
      await BeatFxService.refreshIfStale();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '汇率表预取异常：%{public}s', JSON.stringify(e));
    }
  }

  // ==================== 后端换算（API-TOL-01）与降级 ====================

  /**
   * 汇率换算（TOOL-017a）：
   * 1. 本地校验金额 > 0；同币种直接回显原金额，不请求后端；
   * 2. 60 秒内存缓存命中直接返回（仅当汇率表日期为当日；跨天缓存不复用）；429 退避期内直接用本地交叉汇率；
   * 3. 请求后端，成功用 data.result；
   * 4. 失败按错误码降级：70001/10001/网络/其他 → 本地；70002 本地两币种都有 → 本地，
   *    否则提示“暂不支持该币种”；70003 提示金额过小不降级；429 记录 Retry-After 后降级。
   * 全程不自动重试；cancel 非空时请求可被中止，被取消返回 cancelled=true。
   */
  static async exchange(amount: string, from: string, to: string,
    table: BeatFxRateTable | null, cancel: BeatHttpCancel | null): Promise<FxExchangeOutcome> {
    const out: FxExchangeOutcome = new FxExchangeOutcome();
    const amt: bigint | null = BeatFxService.parsePositive(amount);
    if (amt === null) {
      out.errMsg = '请输入大于 0 的金额';
      return out;
    }
    if (from === to) {
      out.ok = true;
      out.text = amount;
      return out;
    }
    const now: number = Date.now();
    if (now < BeatFxService.rateLimitUntil) {
      return BeatFxService.localFallback(amount, from, to, table);
    }
    const key: string = from + '|' + to + '|' + amount;
    // 汇率表缓存日期非当日时，用户每次点击换算都直连后端，不复用 60 秒换算缓存
    const tableToday: boolean = table !== null && BeatFxService.isToday(table.updatedAt);
    if (tableToday) {
      const cached: BeatFxConvertData | null = BeatFxService.cacheGet(key, now);
      if (cached !== null) {
        return BeatFxService.remoteOutcome(cached);
      }
    }
    try {
      const data: BeatFxConvertData = await BeatFxApi.fetchConvert(from, to, amount, cancel);
      BeatFxService.cacheSet(key, data, Date.now());
      return BeatFxService.remoteOutcome(data);
    } catch (e) {
      if (cancel !== null && cancel.cancelled) {
        out.cancelled = true;
        return out;
      }
      if (!(e instanceof BeatFxConvertError)) {
        return BeatFxService.localFallback(amount, from, to, table);
      }
      const err: BeatFxConvertError = e;
      const code: number = err.code;
      if (code === 70003) {
        out.errMsg = '金额过小，请输入更大的金额';
        return out;
      }
      if (code === 60001) {
        const sec: number = err.retryAfterSec > 0 ? err.retryAfterSec : DEFAULT_RETRY_SEC;
        BeatFxService.rateLimitUntil = Date.now() + sec * 1000;
        hilog.warn(DOMAIN, TAG, '换算接口限流，%{public}d 秒内改用本地交叉汇率', sec);
        return BeatFxService.localFallback(amount, from, to, table);
      }
      if (code === 70002) {
        if (table !== null && BeatFxService.hasRate(from, table) && BeatFxService.hasRate(to, table)) {
          return BeatFxService.localFallback(amount, from, to, table);
        }
        out.errMsg = '暂不支持该币种';
        return out;
      }
      if (code === 10001) {
        hilog.warn(DOMAIN, TAG, '换算接口参数错误（10001），降级为本地交叉汇率');
        return BeatFxService.localFallback(amount, from, to, table);
      }
      // 70001 / 网络错误 / 其他非 0 code：降级为本地交叉汇率
      return BeatFxService.localFallback(amount, from, to, table);
    }
  }

  /** 后端成功结果 → 界面结果 */
  private static remoteOutcome(data: BeatFxConvertData): FxExchangeOutcome {
    const out: FxExchangeOutcome = new FxExchangeOutcome();
    out.ok = true;
    out.text = data.result;
    out.remote = true;
    out.updatedAt = data.updatedAt > 0 ? data.updatedAt : Date.now();
    return out;
  }

  /** 本地交叉汇率降级结果（无汇率表时给出就绪提示） */
  private static localFallback(amount: string, from: string, to: string,
    table: BeatFxRateTable | null): FxExchangeOutcome {
    const out: FxExchangeOutcome = new FxExchangeOutcome();
    if (table === null) {
      out.errMsg = '汇率数据尚未就绪，请稍后再试';
      return out;
    }
    const r: FxConvertResult = BeatFxService.convert(amount, from, to, table);
    if (!r.ok) {
      out.errMsg = r.errMsg;
      return out;
    }
    out.ok = true;
    out.text = r.text;
    out.local = true;
    out.updatedAt = table.updatedAt;
    return out;
  }

  /** 60 秒内存缓存读取（过期即删除） */
  private static cacheGet(key: string, now: number): BeatFxConvertData | null {
    const entry: FxConvertCacheEntry | undefined = BeatFxService.convertCache.get(key);
    if (entry === undefined) {
      return null;
    }
    if (now >= entry.expiresAt) {
      BeatFxService.convertCache.delete(key);
      return null;
    }
    if (!BeatFxService.isToday(entry.cachedAt)) {
      BeatFxService.convertCache.delete(key);
      return null;
    }
    return entry.data;
  }

  /** 写入缓存并顺带清理过期条目 */
  private static cacheSet(key: string, data: BeatFxConvertData, now: number): void {
    BeatFxService.convertCache.forEach((v: FxConvertCacheEntry, k: string) => {
      if (now >= v.expiresAt) {
        BeatFxService.convertCache.delete(k);
      }
    });
    const entry: FxConvertCacheEntry = new FxConvertCacheEntry();
    entry.data = data;
    entry.expiresAt = now + CONVERT_CACHE_MS;
    entry.cachedAt = now;
    BeatFxService.convertCache.set(key, entry);
  }

  /** 汇率表是否含该币种的有效汇率 */
  private static hasRate(code: string, table: BeatFxRateTable): boolean {
    return BeatFxService.rateOf(code, table) !== null;
  }

  /**
   * “1 A ≈ x B”展示行：始终用本地交叉汇率计算，不依赖后端换算结果；
   * 无汇率表或币种缺失时返回空串（界面隐藏该行）。
   */
  static unitRateLine(from: string, to: string, table: BeatFxRateTable | null): string {
    if (table === null) {
      return '';
    }
    if (from === to) {
      return '1 ' + from + ' ≈ 1 ' + to;
    }
    const r: FxConvertResult = BeatFxService.convert('1', from, to, table);
    if (!r.ok) {
      return '';
    }
    return '1 ' + from + ' ≈ ' + r.text + ' ' + to;
  }

  // ==================== BigInt 定点换算（FR-007/FR-008） ====================

  /**
   * 十进制字符串 → 缩放 10^12 定点 BigInt：
   * 校验 ^\d+(\.\d+)?$ 且 > 0（0/负数/非法返回 null）；小数超 12 位截断
   */
  private static parsePositive(s: string): bigint | null {
    if (!/^\d+(\.\d+)?$/.test(s)) {
      return null;
    }
    const dot: number = s.indexOf('.');
    let intPart: string = dot < 0 ? s : s.substring(0, dot);
    let fracPart: string = dot < 0 ? '' : s.substring(dot + 1);
    if (intPart.length === 0) {
      intPart = '0';
    }
    if (fracPart.length > FX_SIG + FX_SIG) {
      fracPart = fracPart.substring(0, FX_SIG + FX_SIG);
    }
    while (fracPart.length < FX_SIG + FX_SIG) {
      fracPart = fracPart + '0';
    }
    const v: bigint = BigInt(intPart + fracPart);
    if (v <= 0n) {
      return null;
    }
    return v;
  }

  /** 币种汇率（CNY 基准，1 CNY 兑该币数量）；表中缺失/非法/非正返回 null */
  private static rateOf(code: string, table: BeatFxRateTable): bigint | null {
    const rates: Record<string, string> = table.rates;
    const v: string | undefined = rates[code];
    if (v === undefined || v === null) {
      return null;
    }
    return BeatFxService.parsePositive(v);
  }

  /**
   * 本地交叉汇率换算（完全本地，不请求后端）：
   * A→B = (CNY→B) ÷ (CNY→A)，BigInt 定点（先乘后除，除法四舍五入）；
   * 金额为空/0/非法给明确提示；同币种结果=输入金额；
   * 币种在表中无数据（缺失或汇率非法）返回"该币种暂无汇率数据"类提示
   */
  static convert(amount: string, from: string, to: string, table: BeatFxRateTable): FxConvertResult {
    const out: FxConvertResult = new FxConvertResult();
    const amt: bigint | null = BeatFxService.parsePositive(amount);
    if (amt === null) {
      out.errMsg = '请输入大于 0 的金额';
      return out;
    }
    if (from === to) {
      out.ok = true;
      out.text = BeatFxService.fmtFixed(amt);
      return out;
    }
    const rateFrom: bigint | null = BeatFxService.rateOf(from, table);
    const rateTo: bigint | null = BeatFxService.rateOf(to, table);
    if (rateFrom === null || rateTo === null) {
      const missing: string = rateFrom === null ? from : to;
      out.errMsg = BeatFxCurrencies.displayName(missing) + ' 暂无汇率数据';
      return out;
    }
    // 结果 = 金额 × (CNY→B) ÷ (CNY→A)：均为缩放 10^12 的定点值，先乘后除保精度
    const num: bigint = amt * rateTo;
    const res: bigint = (num + rateFrom / 2n) / rateFrom;
    out.ok = true;
    out.text = BeatFxService.fmtFixed(res);
    return out;
  }

  /** 定点格式化：最多 6 位有效数字（四舍五入）并去尾零（FR-008） */
  static fmtFixed(v: bigint): string {
    if (v <= 0n) {
      return '0';
    }
    // 展开为十进制数字串（整数部分 + 12 位小数）
    const ipStr: string = (v / FX_SCALE).toString();
    let frac: string = (v % FX_SCALE).toString();
    while (frac.length < FX_SIG + FX_SIG) {
      frac = '0' + frac;
    }
    const digits: string = ipStr + frac;
    const decPos: number = ipStr.length;
    // 首个非零位（有效数字起点）
    let fs: number = -1;
    for (let i = 0; i < digits.length; i++) {
      if (digits.charAt(i) !== '0') {
        fs = i;
        break;
      }
    }
    if (fs < 0) {
      return '0';
    }
    // 取 6 位有效数字，第 7 位四舍五入进位（999999→1000000 正常进位）
    let kept: string = digits.substring(fs, fs + FX_SIG);
    if (kept.length < FX_SIG) {
      kept = digits.substring(fs);
    }
    const e: number = decPos - fs - kept.length;
    const roundPos: number = fs + kept.length;
    if (roundPos < digits.length && digits.charAt(roundPos) >= '5') {
      kept = (BigInt(kept) + 1n).toString();
    }
    let s: string = BeatFxService.renderSig(kept, e);
    // 去尾零（仅小数部分）
    if (s.indexOf('.') >= 0) {
      while (s.length > 0 && s.charAt(s.length - 1) === '0') {
        s = s.substring(0, s.length - 1);
      }
      if (s.length > 0 && s.charAt(s.length - 1) === '.') {
        s = s.substring(0, s.length - 1);
      }
    }
    return s;
  }

  /** 数字串按 10^e 缩放渲染为十进制文本（e 可为负；digits × 10^e） */
  private static renderSig(k: string, e: number): string {
    if (e >= 0) {
      let s: string = k;
      for (let i = 0; i < e; i++) {
        s = s + '0';
      }
      return s;
    }
    const point: number = k.length + e;
    if (point <= 0) {
      let s: string = '0.';
      for (let i = 0; i < -point; i++) {
        s = s + '0';
      }
      return s + k;
    }
    return k.substring(0, point) + '.' + k.substring(point);
  }
}
