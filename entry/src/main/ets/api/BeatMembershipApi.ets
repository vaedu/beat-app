/**
 * 会员商品列表 API（API-VIP-03）：
 * - 公开接口 GET /api/v3/membership/products（needAuth=false、apiPrefix='/api/v3'）
 * - 响应统一包装 { code, message, data }，data 含 serverTime 与在售商品项 items[]
 * - 停售过滤（先锋限时、测试商品默认停用）由后端完成，客户端信任返回集合
 * - code !== 0 或 data 为空抛 BeatApiError（沿用既有错误体系），由服务层降级本地套餐
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';

/** 在售会员商品项（后端列表项，不含名称/时长/价格） */
export class MembershipProductItem {
  /** 商品标识（与 AGC 一致，区分大小写） */
  productId: string = '';
  /** 商品类型：NON_RENEWING 非续期订阅 / NON_CONSUMABLE 非消耗型 */
  kind: string = '';
  /** 展示顺序（升序） */
  sort: number = 0;
  /** 停售时间（毫秒），可空 */
  endAt: number | null = null;
}

/** 在售商品列表 data */
export class ProductListData {
  /** 服务端时间（毫秒），倒计时基准 */
  serverTime: number = 0;
  /** 在售商品项列表 */
  items: MembershipProductItem[] = [];
}

/** 统一响应包装（{ code, message, data }） */
class BeatMembershipEnvelope {
  code: number = -1;
  message: string = '';
  data: ProductListData | null = null;
}

/** 会员权益状态 data（GET /api/v3/membership） */
export class MembershipStatusData {
  /** 当前是否享有高级权益 */
  active: boolean = false;
  /** 是否终身 */
  permanent: boolean = false;
  /** 到期毫秒时间戳；终身或从未开通为 null */
  expiresAt: number | null = null;
}

/** 会员权益响应包装 */
class MembershipEnvelope {
  code: number = -1;
  message: string = '';
  data: MembershipStatusData | null = null;
}

/** 购买凭证上报结果 data（POST /api/v3/membership/purchase-confirmations） */
export class PurchaseConfirmResult {
  /** PAID / DELIVERED / REFUNDED */
  orderStatus: string = '';
  membership: MembershipStatusData = new MembershipStatusData();
  /** 本单发放积分 */
  pointsAwarded: number = 0;
}

/** 购买凭证上报响应包装 */
class PurchaseConfirmEnvelope {
  code: number = -1;
  message: string = '';
  data: PurchaseConfirmResult | null = null;
}

/** 购买凭证上报请求体 */
class PurchaseConfirmBody {
  jwsPurchaseOrder: string = '';

  constructor(jwsPurchaseOrder: string) {
    this.jwsPurchaseOrder = jwsPurchaseOrder;
  }
}

export class BeatMembershipApi {
  /**
   * 拉取在售会员商品列表（免登录公开接口）：
   * - code !== 0 或 data 为空抛 BeatApiError；
   * - 网络异常/限流等由 BeatHttp 抛出 BeatApiError，由调用方按失败降级。
   */
  static async fetchProducts(): Promise<ProductListData> {
    const text: string = await BeatHttp.send(http.RequestMethod.GET,
      '/membership/products', null, false, null, '/api/v3');
    const env: BeatMembershipEnvelope = JSON.parse(text) as BeatMembershipEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-32, '商品列表数据为空', 200);
    }
    return env.data;
  }

  /**
   * 拉取当前账号会员权益（需登录，API-VIP-01）：
   * - GET /api/v3/membership?userId=<当前账号 userId>（needAuth=true）；
   * - 后端校验 userId 与 Token 中 userId 不一致返回 30001；
   * - code !== 0 或 data 为空抛 BeatApiError，由权益服务归一为失败结果。
   */
  static async fetchMembership(userId: string): Promise<MembershipStatusData> {
    const text: string = await BeatHttp.send(http.RequestMethod.GET,
      '/membership?userId=' + encodeURIComponent(userId), null, true, null, '/api/v3');
    const env: MembershipEnvelope = JSON.parse(text) as MembershipEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-33, '会员状态数据为空', 200);
    }
    return env.data;
  }

  /**
   * 上报购买凭证（需登录）：
   * - POST /api/v3/membership/purchase-confirmations，请求体 { jwsPurchaseOrder }；
   * - code !== 0 或 data 为空抛 BeatApiError（80001/80002 等由购买服务转 confirm_failed）。
   */
  static async confirmPurchase(jwsPurchaseOrder: string): Promise<PurchaseConfirmResult> {
    const body: PurchaseConfirmBody = new PurchaseConfirmBody(jwsPurchaseOrder);
    const text: string = await BeatHttp.send(http.RequestMethod.POST,
      '/membership/purchase-confirmations', JSON.stringify(body), true, null, '/api/v3');
    const env: PurchaseConfirmEnvelope = JSON.parse(text) as PurchaseConfirmEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    if (env.data === null || env.data === undefined) {
      throw new BeatApiError(-34, '购买凭证上报结果为空', 200);
    }
    return env.data;
  }
}
