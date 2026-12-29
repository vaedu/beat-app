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
}
