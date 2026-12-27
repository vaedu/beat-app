/**
 * 城市参考数据服务（CFG-002 / TOOL-028，API-CFG-02）：
 * - kv 缓存（键 city_benchmarks，JSON 与 API-CFG-02 data 同构，金额单位分）
 * - 内置基准城市表兜底：游客 / 首次启动 / 无缓存或网络失败时直接使用
 * - knownVersion 比对：版本未变后端返回 HTTP 304，保留缓存仅推进 fetchedAt
 * - 过期阈值 24 小时；单飞后台刷新；接口需登录（Bearer），未登录静默跳过
 * - 对界面暴露「元」单位的 BeatCityEntry（分 → 元在服务边界完成换算）
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';
import { BeatCityApi, BeatCityBenchmark, BeatCityBenchmarks } from '../api/BeatCityApi';
import { BeatRequestGate } from '../api/BeatRequestGate';

const TAG: string = 'BeatCityService';
const DOMAIN: number = 0x0001;
/** 缓存过期阈值：24 小时（版本未变时后端 304，比对成本低） */
const CITY_STALE_MS: number = 24 * 60 * 60 * 1000;
/** kv 缓存键 */
const CITY_KV_KEY: string = 'city_benchmarks';

/** 界面用城市条目（金额单位：元） */
export class BeatCityEntry {
  /** 城市编码，「国家-省份-城市」格式（如 CN-GD-SZ） */
  code: string = '';
  name: string = '';
  /** 参考月到手（元） */
  pay: number = 0;
  /** 月均生活开销（元） */
  cost: number = 0;
}

export class BeatCityService {
  /** 内存缓存（进程内单份） */
  private static memData: BeatCityBenchmarks | null = null;
  /** 单飞：进行中的刷新 Promise（并发调用共享等待同一趟结果） */
  private static refreshingPromise: Promise<void> | null = null;

  /**
   * 内置基准城市表（金额单位：分，与 API-CFG-02 数据同构；
   * cityCode 为「国家-省份-城市」格式），数据以需求文档附录 E.3 为准
   */
  private static readonly BUILTIN: BeatCityBenchmark[] = [
    new BeatCityBenchmark('CN-BJ-BJ', '北京', 1200000, 520000),
    new BeatCityBenchmark('CN-SH-SH', '上海', 1150000, 500000),
    new BeatCityBenchmark('CN-GD-SZ', '深圳', 1100000, 480000),
    new BeatCityBenchmark('CN-GD-GZ', '广州', 900000, 380000),
    new BeatCityBenchmark('CN-ZJ-HZ', '杭州', 950000, 400000),
    new BeatCityBenchmark('CN-SC-CD', '成都', 750000, 300000),
    new BeatCityBenchmark('CN-HB-WH', '武汉', 720000, 280000),
    new BeatCityBenchmark('CN-JS-NJ', '南京', 850000, 350000),
    new BeatCityBenchmark('CN-SN-XA', '西安', 680000, 250000),
    new BeatCityBenchmark('CN-CQ-CQ', '重庆', 700000, 260000),
    new BeatCityBenchmark('CN-JS-SZ', '苏州', 880000, 330000),
    new BeatCityBenchmark('CN-HN-CS', '长沙', 720000, 280000),
    new BeatCityBenchmark('CN-HA-ZZ', '郑州', 650000, 240000)
  ];

  /** 内置基准城市表（兜底数据，界面可直接同步渲染） */
  static getDefaults(): BeatCityEntry[] {
    return BeatCityService.toEntries(BeatCityService.BUILTIN);
  }

  /** 读取缓存数据（内存优先，其次 kv；无缓存/解析失败返回 null） */
  static async getCachedData(): Promise<BeatCityBenchmarks | null> {
    if (BeatCityService.memData !== null) {
      return BeatCityService.memData;
    }
    const store: BeatStore = BeatStore.getInstance();
    const raw: string | null = await store.kvTextGet(CITY_KV_KEY);
    if (raw === null || raw.length === 0) {
      return null;
    }
    try {
      const parsed: BeatCityBenchmarks = JSON.parse(raw) as BeatCityBenchmarks;
      if (parsed === null || parsed === undefined || !Array.isArray(parsed.cities) ||
        parsed.cities.length === 0) {
        return null;
      }
      BeatCityService.memData = parsed;
      return parsed;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '城市参考数据缓存 JSON 解析失败，忽略（沿用内置基准）');
      return null;
    }
  }

  /**
   * 获取界面用城市表（元单位）：优先服务端下发缓存，无缓存时回退内置基准表；
   * 列表可能为空数组（数据异常时调用方自行兜底）
   */
  static async getEntries(): Promise<BeatCityEntry[]> {
    const cached: BeatCityBenchmarks | null = await BeatCityService.getCachedData();
    if (cached !== null) {
      return BeatCityService.toEntries(cached.cities);
    }
    return BeatCityService.getDefaults();
  }

  /**
   * 过期则后台单飞刷新（启动预取与工具打开共用入口，无手动刷新）：
   * - 单飞：进行中直接返回同一 Promise，调用方共享等待同一趟结果；
   * - 未登录（接口需 Bearer）或未过期立即返回（不发起网络请求）；
   * - 版本未变（HTTP 304）保留缓存仅推进 fetchedAt；
   * - 任何失败（网络错误/业务错误）静默吞掉，沿用缓存或内置基准（返回的 Promise 恒不拒绝）
   */
  static refreshIfStale(): Promise<void> {
    if (BeatCityService.refreshingPromise !== null) {
      return BeatCityService.refreshingPromise;
    }
    const p: Promise<void> = BeatCityService.doRefreshIfStale();
    BeatCityService.refreshingPromise = p;
    p.then((): void => {
      if (BeatCityService.refreshingPromise === p) {
        BeatCityService.refreshingPromise = null;
      }
    });
    return p;
  }

  /** 单飞刷新的实际执行体（全程 try/catch，恒不拒绝） */
  private static async doRefreshIfStale(): Promise<void> {
    try {
      const store: BeatStore = BeatStore.getInstance();
      if (BeatRequestGate.isBackgroundPaused() || store.hasOwnerMismatch()) {
        return;
      }
      if (!store.isLogged()) {
        return;
      }
      const cached: BeatCityBenchmarks | null = await BeatCityService.getCachedData();
      if (cached !== null && cached.fetchedAt > 0 &&
        Date.now() - cached.fetchedAt < CITY_STALE_MS) {
        return;
      }
      const knownVersion: string = cached !== null && cached.dataVersion !== null
        ? cached.dataVersion : '';
      const fresh: BeatCityBenchmarks | null = await BeatCityApi.fetchBenchmarks(knownVersion);
      if (fresh === null) {
        // HTTP 304：版本未变，保留缓存仅推进 fetchedAt，避免反复请求
        if (cached !== null) {
          cached.fetchedAt = Date.now();
          await store.kvTextSet(CITY_KV_KEY, JSON.stringify(cached));
          BeatCityService.memData = cached;
        }
        return;
      }
      if (!Array.isArray(fresh.cities) || fresh.cities.length === 0) {
        hilog.warn(DOMAIN, TAG, '服务端城市参考数据为空，保留现有缓存/内置基准');
        return;
      }
      fresh.fetchedAt = Date.now();
      await store.kvTextSet(CITY_KV_KEY, JSON.stringify(fresh));
      BeatCityService.memData = fresh;
      hilog.info(DOMAIN, TAG, '城市参考数据已更新：dataVersion=%{public}s 城市数=%{public}d',
        fresh.dataVersion, fresh.cities.length);
    } catch (e) {
      // 网络失败 / 业务错误：静默沿用缓存或内置基准
      hilog.warn(DOMAIN, TAG, '城市参考数据刷新失败（沿用缓存/内置基准）：%{public}s',
        JSON.stringify(e));
    }
  }

  /** 启动预取入口（不阻塞启动、异常兜底不外抛，内部即 refreshIfStale） */
  static async prefetch(): Promise<void> {
    try {
      await BeatCityService.refreshIfStale();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '城市参考数据预取异常：%{public}s', JSON.stringify(e));
    }
  }

  /** 分单位条目 → 元单位界面条目（过滤名称缺失/到手非正的无效城市） */
  private static toEntries(cities: BeatCityBenchmark[]): BeatCityEntry[] {
    const out: BeatCityEntry[] = [];
    cities.forEach((c: BeatCityBenchmark) => {
      if (c === null || c === undefined || c.cityName === null ||
        c.cityName === undefined || c.cityName.length === 0) {
        return;
      }
      // 参考到手非正数时当地参考时薪无法计算，过滤
      if (typeof c.avgMonthlySalaryCents !== 'number' || c.avgMonthlySalaryCents <= 0) {
        return;
      }
      const costCents: number = typeof c.livingCostCents === 'number' && c.livingCostCents > 0
        ? c.livingCostCents : 0;
      const e: BeatCityEntry = new BeatCityEntry();
      e.code = c.cityCode !== null && c.cityCode !== undefined ? c.cityCode : '';
      e.name = c.cityName;
      e.pay = c.avgMonthlySalaryCents / 100;
      e.cost = costCents / 100;
      out.push(e);
    });
    return out;
  }
}
