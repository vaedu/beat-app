/**
 * 积分 API：
 * - GET /api/v3/points?page=&size=（积分余额/冻结/可用/签到状态/连续周期/分页流水，needAuth=true）
 * - POST /api/v3/points/check-ins（每日签到，needAuth=true，请求体 { clientDate } 可省略）
 * - 响应统一包装 { code, message, data }；code !== 0 或 data 为空抛 BeatApiError（沿用既有错误体系）
 * - 原始响应模型与归一化结果模型分离：归一化结果模型见 model/BeatMembership.ets
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';
import { MembershipStatusData } from './BeatMembershipApi';

/** 积分流水项（后端原始项，id 可选） */
export class PointsRecordItem {
  /** 流水唯一标识（后端若返回则用于列表键） */
  id: string = '';
  /** 变动类型：CHECK_IN / CONSECUTIVE_BONUS / PURCHASE / REFUND / REDEMPTION */
  changeType: string = '';
  /** 积分变动值（正数入账 / 负数扣减） */
  pointsDelta: number = 0;
  /** 变动后余额（可为负） */
  balanceAfter: number = 0;
  /** 说明（可空） */
  description: string = '';
  /** 流水时间（毫秒时间戳） */
  createdAt: number = 0;
}

/** 流水分页结构 */
export class PointsRecordPage {
  items: PointsRecordItem[] = [];
  page: number = 1;
  size: number = 20;
  total: number = 0;
  hasNext: boolean = false;
}

/** 积分概览 data（GET /api/v3/points） */
export class PointsOverviewData {
  /** 总额（可为负） */
  balance: number = 0;
  /** 冻结积分 */
  frozen: number = 0;
  /** 可用积分（可为负） */
  available: number = 0;
  /** 今日是否已签到 */
  checkedInToday: boolean = false;
  /** 连续签到周期天数 */
  cycleDay: number = 0;
  /** 分页流水 */
  records: PointsRecordPage = new PointsRecordPage();
}

/** 每日签到结果 data（POST /api/v3/points/check-ins） */
export class PointsCheckInData {
  checkinDate: string = '';
  cycleDay: number = 0;
  dailyPoints: number = 0;
  milestonePoints: number = 0;
  totalPoints: number = 0;
  balance: number = 0;
}

/** 积分商城商品（后端原始项，GET /api/v3/points/store 数组元素） */
export class PointsStoreItem {
  /** 商品编码 */
  productCode: string = '';
  /** 商品名称 */
  name: string = '';
  /** 商品类型：MEMBERSHIP_DURATION / UI_SKIN */
  type: string = '';
  /** 积分价格 */
  pointsCost: number = 0;
  /** 会员天数（皮肤为空/0） */
  durationDays: number = 0;
  /** 皮肤标识（会员商品为空/null，归一为 ''） */
  skinCode: string = '';
  /** 当前用户是否已拥有该皮肤（会员商品 false） */
  owned: boolean = false;
}

/** 每日签到请求体（clientDate 仅作记录） */
export class PointsCheckInBody {
  clientDate: string = '';

  constructor(clientDate: string) {
    this.clientDate = clientDate;
  }
}

/** 积分兑换请求体（POST /api/v3/points/redemptions） */
export class PointsRedemptionBody {
  /** 商品编码（≤64） */
  productCode: string = '';
  /** 幂等键（≤64，UUID） */
  idempotencyKey: string = '';

  constructor(productCode: string, idempotencyKey: string) {
    this.productCode = productCode;
    this.idempotencyKey = idempotencyKey;
  }
}

/** 积分兑换结果 data（POST /api/v3/points/redemptions） */
export class PointsRedemptionData {
  /** 兑换记录 ID（仅用于界面/日志，不持久化） */
  redemptionId: string = '';
  /** 兑换后积分余额 */
  balance: number = 0;
  /** 兑换后的会员权益状态（原始模型，由服务归一化） */
  membership: MembershipStatusData = new MembershipStatusData();
}

/** 积分兑换响应包装 */
class PointsRedemptionEnvelope {
  code: number = -1;
  message: string = '';
  data: PointsRedemptionData | null = null;
}

/** 积分概览响应包装 */
class PointsOverviewEnvelope {
  code: number = -1;
  message: string = '';
  data: PointsOverviewData | null = null;
}

/** 每日签到响应包装 */
class PointsCheckInEnvelope {
  code: number = -1;
  message: string = '';
  data: PointsCheckInData | null = null;
}

/** 积分商城响应包装（data 直接为数组，无分页） */
class PointsStoreEnvelope {
  code: number = -1;
  message: string = '';
  data: PointsStoreItem[] | null = null;
}

export class BeatPointsApi {
  /**
   * 拉取积分概览与流水分页（需登录）：
   * - GET /api/v3/points?page=&size=；
   * - code !== 0 或 data 为空抛 BeatApiError，由积分服务归一为失败结果。
   */
  static async fetchPoints(page: number, size: number): Promise<PointsOverviewData> {
    const headers: Record<string, string> = { 'Cache-Control': 'no-cache', 'Pragma': 'no-cache' };
    const text: string = await BeatHttp.send(http.RequestMethod.GET,
      '/points?page=' + page.toString() + '&size=' + size.toString(), null, true, headers, '/api/v3');
    const env: PointsOverviewEnvelope = JSON.parse(text) as PointsOverviewEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-35, '积分数据为空', 200);
    }
    return env.data;
  }

  /**
   * 每日签到（需登录）：
   * - POST /api/v3/points/check-ins，请求体 { clientDate }；
   * - code !== 0 或 data 为空抛 BeatApiError，由积分服务归一为失败结果。
   */
  static async checkIn(clientDate: string): Promise<PointsCheckInData> {
    const body: PointsCheckInBody = new PointsCheckInBody(clientDate);
    const text: string = await BeatHttp.send(http.RequestMethod.POST,
      '/points/check-ins', JSON.stringify(body), true, null, '/api/v3');
    const env: PointsCheckInEnvelope = JSON.parse(text) as PointsCheckInEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-36, '签到结果数据为空', 200);
    }
    return env.data;
  }

  /**
   * 拉取积分商城商品（需登录）：
   * - GET /api/v3/points/store（数组，无分页）；
   * - code !== 0 或 data 为 null/undefined 抛 BeatApiError，空数组合法返回；
   * - 原始数组由积分服务归一化，页面不直接处理脏数据。
   */
  static async fetchStore(): Promise<PointsStoreItem[]> {
    const headers: Record<string, string> = { 'Cache-Control': 'no-cache', 'Pragma': 'no-cache' };
    const text: string = await BeatHttp.send(http.RequestMethod.GET,
      '/points/store', null, true, headers, '/api/v3');
    const env: PointsStoreEnvelope = JSON.parse(text) as PointsStoreEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-37, '积分商城数据为空', 200);
    }
    return env.data;
  }

  /**
   * 积分兑换（需登录）：
   * - POST /api/v3/points/redemptions，请求体 { productCode, idempotencyKey }；
   * - code !== 0 或 data 为空抛 BeatApiError，由积分服务归一为失败结果。
   */
  static async redeem(productCode: string, idempotencyKey: string): Promise<PointsRedemptionData> {
    const body: PointsRedemptionBody = new PointsRedemptionBody(productCode, idempotencyKey);
    const text: string = await BeatHttp.send(http.RequestMethod.POST,
      '/points/redemptions', JSON.stringify(body), true, null, '/api/v3');
    const env: PointsRedemptionEnvelope = JSON.parse(text) as PointsRedemptionEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-38, '兑换结果数据为空', 200);
    }
    return env.data;
  }
}
