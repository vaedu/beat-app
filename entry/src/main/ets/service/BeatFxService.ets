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
import { BeatFxApi, BeatFxRateTable } from '../api/BeatFxApi';
import { BeatFxCurrencies } from '../model/BeatFxCurrency';

const TAG: string = 'BeatFxService';
const DOMAIN: number = 0x0001;
/** 缓存过期阈值：6 小时 */
const FX_STALE_MS: number = 6 * 60 * 60 * 1000;
/** 定点缩放：10^12 */
const FX_SCALE: bigint = 1000000000000n;
/** 有效数字上限：6 位（FR-008 显示 4~6 位） */
const FX_SIG: number = 6;

/** 换算结果：ok 为 true 时 text 为换算结果（6 位有效数字定点格式化），否则 errMsg 为提示文案 */
export class FxConvertResult {
  ok: boolean = false;
  text: string = '';
  errMsg: string = '';
}

export class BeatFxService {
  /** 内存缓存（进程内单份） */
  private static memTable: BeatFxRateTable | null = null;
  /** 单飞：进行中的刷新 Promise（并发调用共享等待同一趟结果） */
  private static refreshingPromise: Promise<void> | null = null;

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
