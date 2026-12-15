/**
 * 城市参考数据 API（API-CFG-02，CFG-002 / TOOL-028）：
 * - 需登录接口 GET /api/v2/config/city-benchmarks?knownVersion=（Bearer，401 自动续期重试一次）
 * - 响应统一包装 { code, message, data }，data 为城市参考表（金额单位：分）
 * - knownVersion 与服务端版本一致时返回 HTTP 304，fetchBenchmarks 返回 null（未变更）
 * - 与接口文档的两处差异（以后端实现为准）：
 *   1. 不再返回 commuteCostCents 字段，通勤费用由用户输入的月通勤费用直接参与计算；
 *   2. cityCode 非数字串，而是「国家-省份-城市」格式（如 CN-GD-SZ）
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';
import { BeatAuthApi } from './BeatAuthApi';

/** 城市参考数据条目（金额单位：分） */
export class BeatCityBenchmark {
  /** 城市编码，「国家-省份-城市」格式（如 CN-GD-SZ） */
  cityCode: string = '';
  cityName: string = '';
  /** 参考月到手（分） */
  avgMonthlySalaryCents: number = 0;
  /** 月均生活开销（分） */
  livingCostCents: number = 0;

  constructor(cityCode: string, cityName: string, avgMonthlySalaryCents: number,
    livingCostCents: number) {
    this.cityCode = cityCode;
    this.cityName = cityName;
    this.avgMonthlySalaryCents = avgMonthlySalaryCents;
    this.livingCostCents = livingCostCents;
  }
}

/** 城市参考数据（响应 data 与本地缓存 JSON 同构） */
export class BeatCityBenchmarks {
  /** 服务端数据版本（knownVersion 比对用） */
  dataVersion: string = '';
  /** 服务端数据更新时间（毫秒） */
  updatedAt: number = 0;
  cities: BeatCityBenchmark[] = [];
  /** 客户端上次成功拉取时间（毫秒，缓存过期判定用，非后端字段） */
  fetchedAt: number = 0;
}

/** 统一响应包装（{ code, message, data }） */
class BeatCityEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatCityBenchmarks | null = null;
}

export class BeatCityApi {
  /**
   * 拉取城市参考数据（需登录）：
   * - 携带 knownVersion 时，服务端版本未变返回 HTTP 304，此时返回 null（调用方保留缓存）；
   * - code !== 0 或 data 为空抛 BeatApiError（沿用既有错误体系）；
   * - Access Token 过期（401）由 BeatAuthApi.authed 自动续期后重试一次。
   */
  static async fetchBenchmarks(knownVersion: string): Promise<BeatCityBenchmarks | null> {
    let path: string = '/config/city-benchmarks';
    if (knownVersion.length > 0) {
      path += '?knownVersion=' + encodeURIComponent(knownVersion);
    }
    let text: string = '';
    try {
      text = await BeatAuthApi.authed((): Promise<string> => {
        return BeatHttp.send(http.RequestMethod.GET, path, null, true, null, '/api/v2');
      });
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.httpStatus === 304) {
        return null;
      }
      throw err;
    }
    const env: BeatCityEnvelope = JSON.parse(text) as BeatCityEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-30, '城市参考数据为空', 200);
    }
    return env.data;
  }
}
