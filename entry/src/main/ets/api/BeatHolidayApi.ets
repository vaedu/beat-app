/**
 * 节假日数据 API（API-CFG-01）：
 * - 公开接口 GET /api/v2/config/holidays?year={年份}&knownVersion={可选}，
 *   免登录（游客可用，按 IP 限流），响应统一包装 { code, message, data }
 * - data 为按年份的节假日数据：days[] 含 HOLIDAY（法定节假日）/ MAKEUP_WORKDAY（调休补班）条目
 * - knownVersion 与服务端 dataVersion 一致时返回 HTTP 304，fetchHolidays 返回 null（未变更，调用方保留缓存）
 * - HTTP 404 / 业务码 30002（服务端暂无该年份）、网络错误、服务端错误原样上抛，
 *   由服务层（BeatHolidayService）区分"无数据"（负缓存）与"失败"（退避）
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatHttp, BeatApiError } from './BeatHttp';

const TAG: string = 'BeatHolidayApi';
const DOMAIN: number = 0x0001;

/** 节假日日期条目（响应 days[] 与本地缓存同构） */
export class BeatHolidayDay {
  /** 日期，YYYY-MM-DD（后端 LocalDate 序列化） */
  date: string = '';
  /** 类型：HOLIDAY 法定节假日 / MAKEUP_WORKDAY 调休补班 */
  type: string = '';
  /** 名称（如"春节"），空/缺失时名称回退本地 */
  name: string = '';
}

/** 年份节假日数据（响应 data 与本地缓存 JSON 同构） */
export class BeatHolidayYearData {
  year: number = 0;
  /** 服务端数据版本（knownVersion 比对键） */
  dataVersion: string = '';
  /** 数据来源说明 */
  source: string = '';
  /** 服务端更新时间（毫秒时间戳） */
  updatedAt: number = 0;
  days: BeatHolidayDay[] = [];
  /** 客户端上次成功校验时间（毫秒，24h 重校验窗口判定用，缓存序列化字段） */
  fetchedAt: number = 0;
  /** 负缓存标记：true 表示服务端暂无该年份（404/30002 记忆，无 days 数据） */
  noData: boolean = false;
}

/** 统一响应包装（{ code, message, data }） */
class BeatHolidayEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatHolidayYearData | null = null;
}

export class BeatHolidayApi {
  /**
   * 按年份拉取节假日数据（免登录）：
   * - knownVersion 非空时携带该参数（缓存版本比对），服务端版本未变返回 HTTP 304 → 返回 null；
   * - code !== 0 或 data 为空抛 BeatApiError（沿用既有错误体系）；
   * - 404 / 业务码 30002 / 网络错误 / 服务端错误原样上抛（由服务层区分"无数据"与"失败"）。
   */
  static async fetchHolidays(year: number, knownVersion: string): Promise<BeatHolidayYearData | null> {
    let path: string = '/config/holidays?year=' + year;
    if (knownVersion.length > 0) {
      path += '&knownVersion=' + encodeURIComponent(knownVersion);
    }
    let text: string = '';
    try {
      text = await BeatHttp.send(http.RequestMethod.GET, path, null, false, null, '/api/v2');
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.httpStatus === 304) {
        return null;
      }
      throw err;
    }
    const env: BeatHolidayEnvelope = JSON.parse(text) as BeatHolidayEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-31, '节假日数据为空', 200);
    }
    hilog.info(DOMAIN, TAG, '节假日数据获取成功：%{public}d 年 dataVersion=%{public}s 条目 %{public}d 个',
      env.data.year, env.data.dataVersion,
      Array.isArray(env.data.days) ? env.data.days.length : 0);
    return env.data;
  }
}
