/**
 * 会员中心本地数据模型（会员等级/到期时间/积分/签到/到期提醒）
 * 后端会员与积分接口尚未接入，当前以本地持久化模拟完整交互
 */
export class BeatPointsEntry {
  id: string = '';
  title: string = '';
  timeText: string = '';
  delta: number = 0;
  frozen: boolean = false;

  constructor(id: string, title: string, timeText: string, delta: number, frozen: boolean) {
    this.id = id;
    this.title = title;
    this.timeText = timeText;
    this.delta = delta;
    this.frozen = frozen;
  }
}

export class BeatMembershipData {
  /** none / monthly / annual / lifetime / pioneer */
  tier: string = 'none';
  /** 到期时间（毫秒）；终身会员为 0 */
  expireAt: number = 0;
  /** 购买订单状态：'' 无 / processing 支付处理中 / failed 支付失败 */
  purchaseState: string = '';
  availablePoints: number = 0;
  frozenPoints: number = 0;
  streakDays: number = 0;
  lastCheckInYmd: string = '';
  history: BeatPointsEntry[] = [];
  remind7: boolean = true;
  remind3: boolean = true;
  remind1: boolean = true;
}

export class BeatPlanItem {
  id: string = '';
  name: string = '';
  badge: string = '';
  desc: string = '';
  /** 本地参考价（数值），用于展示兜底与既有逻辑兼容 */
  price: number = 0;
  duration: string = '';
  isLifetime: boolean = false;
  /** 展示价格文本（华为 localPrice 原样，或本地参考价 ¥数字） */
  priceText: string = '';
  /** 该商品价格是否来自本地降级 */
  priceDegraded: boolean = false;
  /** 停售时间（毫秒），0 表示无倒计时 */
  saleEndAt: number = 0;
  /** 后端服务端时间（毫秒），0 表示无后端基准 */
  serverTime: number = 0;
  /** 商品类型：NON_RENEWING 非续期订阅 / NON_CONSUMABLE 非消耗型（用于映射华为 ProductType） */
  kind: string = '';

  constructor(id: string, name: string, badge: string, desc: string, price: number, duration: string,
    isLifetime: boolean, priceText: string = '', priceDegraded: boolean = false,
    saleEndAt: number = 0, serverTime: number = 0, kind: string = '') {
    this.id = id;
    this.name = name;
    this.badge = badge;
    this.desc = desc;
    this.price = price;
    this.duration = duration;
    this.isLifetime = isLifetime;
    this.priceText = priceText.length > 0 ? priceText : '¥' + price.toString();
    this.priceDegraded = priceDegraded;
    this.saleEndAt = saleEndAt;
    this.serverTime = serverTime;
    this.kind = kind;
  }
}

/** 商品编排结果：有序套餐列表 + 是否存在价格降级 + 数据来源（REMOTE 后端 / LOCAL 本地回退） */
export class BeatPlansResult {
  plans: BeatPlanItem[] = [];
  priceDegraded: boolean = false;
  source: string = '';

  constructor(plans: BeatPlanItem[], priceDegraded: boolean, source: string) {
    this.plans = plans;
    this.priceDegraded = priceDegraded;
    this.source = source;
  }
}

export class BeatCheckInResult {
  ok: boolean = false;
  already: boolean = false;
  reward: number = 0;
  message: string = '';
}

export class BeatRedeemResult {
  ok: boolean = false;
  message: string = '';
}

/** 会员权益查询结果：归一化后端 {active, permanent, expiresAt} */
export class BeatEntitlementResult {
  /** 查询是否成功（失败时不展示未开通，由页面展示失败态） */
  ok: boolean = false;
  /** lifetime / subscriber / unsubscribed（失败时为空串） */
  state: string = '';
  active: boolean = false;
  permanent: boolean = false;
  /** 到期毫秒时间戳；0 表示无/非法（界面降级展示“有效期信息暂缺”） */
  expiresAt: number = 0;
  errCode: number = 0;
  errMsg: string = '';

  constructor(ok: boolean = false, state: string = '', active: boolean = false, permanent: boolean = false,
    expiresAt: number = 0, errCode: number = 0, errMsg: string = '') {
    this.ok = ok;
    this.state = state;
    this.active = active;
    this.permanent = permanent;
    this.expiresAt = expiresAt;
    this.errCode = errCode;
    this.errMsg = errMsg;
  }
}

/** 购买流程结果：disabled / cancelled / failed / delivered / paid / refunded / confirm_failed */
export class BeatPurchaseOutcome {
  kind: string = '';
  /** 面向用户的提示文本 */
  message: string = '';
  /** 凭证上报返回的会员状态（无则 null） */
  membership: BeatEntitlementResult | null = null;

  constructor(kind: string = '', message: string = '', membership: BeatEntitlementResult | null = null) {
    this.kind = kind;
    this.message = message;
    this.membership = membership;
  }
}
