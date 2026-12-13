/**
 * 汇率表 API（API-CFG-03，TOOL-017a）：
 * - 免登录公开接口 GET /api/v2/config/exchange-rates（needAuth=false、apiPrefix='/api/v2'）
 * - 响应统一包装 { code, message, data }，data 为 CNY 基准汇率表
 * - 业务错误 70001（EXCHANGE_UNAVAILABLE，Redis 暂无数据）走既有 BeatApiError 错误体系，
 *   由调用方（BeatFxService）降级沿用本地缓存
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError, BeatHttpCancel, BeatHttpRawResp, BeatLocalErr } from './BeatHttp';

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

  /**
   * 汇率换算结果（API-TOL-01，免登录、游客可用、按 IP 限流）：
   * GET /api/v2/tools/exchange?from=&to=&amount=
   * - 超时 5 秒，不自动重试；cancel 可中止进行中的请求；
   * - 非 2xx 也先解析 body.code，再抛 BeatFxConvertError（携带 Retry-After 秒数）；
   * - 网络异常/取消归一为 BeatFxConvertError（本地码 CODE_NETWORK/CODE_CANCELLED）。
   */
  static async fetchConvert(from: string, to: string, amount: string,
    cancel: BeatHttpCancel | null): Promise<BeatFxConvertData> {
    const path: string = '/tools/exchange?from=' + encodeURIComponent(from)
      + '&to=' + encodeURIComponent(to) + '&amount=' + encodeURIComponent(amount);
    let raw: BeatHttpRawResp = new BeatHttpRawResp();
    try {
      raw = await BeatHttp.sendRaw(http.RequestMethod.GET, path, false, '/api/v2', 5000, 5000, cancel);
    } catch (e) {
      if (cancel !== null && cancel.cancelled) {
        throw new BeatFxConvertError(BeatLocalErr.CANCELLED, '请求已取消', 0, 0);
      }
      throw new BeatFxConvertError(BeatLocalErr.NETWORK, '网络异常', 0, 0);
    }
    let env: BeatFxConvertEnvelope | null = null;
    try {
      env = JSON.parse(raw.text) as BeatFxConvertEnvelope;
    } catch (e) {
      env = null;
    }
    if (env === null || typeof env.code !== 'number') {
      throw new BeatFxConvertError(BeatLocalErr.HTTP_FAIL, '请求失败', raw.status, raw.retryAfterSec);
    }
    if (env.code !== 0) {
      throw new BeatFxConvertError(env.code, env.message, raw.status, raw.retryAfterSec);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatFxConvertError(-30, '换算结果为空', raw.status, raw.retryAfterSec);
    }
    return env.data;
  }
}

/** 换算结果 data（API-TOL-01；无 rate 字段，不要用 result ÷ amount 反推汇率） */
export class BeatFxConvertData {
  from: string = '';
  to: string = '';
  amount: string = '';
  /** 换算结果字符串（最多 6 位小数，无多余 0、无科学计数法） */
  result: string = '';
  /** 数据更新时间（毫秒，UTC），可能缺省 */
  updatedAt: number = 0;
  /** 数据来源，固定 ExchangeRate-API */
  source: string = '';
}

/** 换算接口统一包装 { code, message, data } */
class BeatFxConvertEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatFxConvertData | null = null;
}

/** 换算接口错误：code 为后端业务码（或本地负码），retryAfterSec 来自 429 响应头 */
export class BeatFxConvertError extends Error {
  code: number = -1;
  msg: string = '';
  httpStatus: number = 0;
  retryAfterSec: number = 0;

  constructor(code: number, msg: string, httpStatus: number = 0, retryAfterSec: number = 0) {
    super(msg);
    this.name = 'BeatFxConvertError';
    this.code = code;
    this.msg = msg;
    this.httpStatus = httpStatus;
    this.retryAfterSec = retryAfterSec;
  }
}
