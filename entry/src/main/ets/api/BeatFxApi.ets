/**
 * 汇率表 API（API-CFG-03，TOOL-017a）：
 * - 免登录公开接口 GET /api/v2/config/exchange-rates（needAuth=false、apiPrefix='/api/v2'）
 * - 响应统一包装 { code, message, data }，data 为 CNY 基准汇率表
 * - 业务错误 70001（EXCHANGE_UNAVAILABLE，Redis 暂无数据）走既有 BeatApiError 错误体系，
 *   由调用方（BeatFxService）降级沿用本地缓存
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';

/**
 * CNY 基准汇率表（响应 data 与本地缓存 JSON 同构）：
 * rates 键为 3 位货币代码，值为字符串定点数，含义为 1 CNY 可兑换该币种的数量；
 * fetchedAt 为客户端上次成功拉取时间（缓存 JSON 内字段，非后端字段，6 小时过期判定用）
 */
export class BeatFxRateTable {
  /** 基准币种，固定 CNY */
  base: string = 'CNY';
  /** 上游数据日期 yyyy-MM-dd（可选） */
  rateDate: string | null = null;
  /** 后端最近一次成功拉取上游时间（毫秒） */
  updatedAt: number = 0;
  /** 数据来源，如 'ECB via Frankfurter' */
  source: string = '';
  /** 币种代码 → 汇率字符串（1 CNY 兑该币数量） */
  rates: Record<string, string> = {};
  /** 客户端上次成功拉取时间（毫秒，缓存过期判定用） */
  fetchedAt: number = 0;
}

/** 统一响应包装（{ code, message, data }） */
export class BeatFxEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatFxRateTable | null = null;
}

export class BeatFxApi {
  /**
   * 拉取 CNY 基准汇率表（免登录），成功返回 data；
   * code !== 0 或 data 为空抛 BeatApiError（含 70001 业务错误，沿用既有错误体系）
   */
  static async fetchRateTable(): Promise<BeatFxRateTable> {
    const text: string = await BeatHttp.send(http.RequestMethod.GET,
      '/config/exchange-rates', null, false, null, '/api/v2');
    const env: BeatFxEnvelope = JSON.parse(text) as BeatFxEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-30, '汇率数据为空', 200);
    }
    return env.data;
  }
}
