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

/** 积分流水项（后端归一化） */
export class BeatPointsRecord {
  id: string = '';
  changeType: string = '';
  pointsDelta: number = 0;
  balanceAfter: number = 0;
  description: string = '';
  createdAt: number = 0;
}

/** 积分流水分页（后端归一化） */
export class BeatPointsPage {
  items: BeatPointsRecord[] = [];
  page: number = 1;
  size: number = 20;
  total: number = 0;
  hasNext: boolean = false;
}

/** 积分概览查询结果：归一化后端 GET /api/v3/points */
export class BeatPointsOverview {
  ok: boolean = false;
  balance: number = 0;
  frozen: number = 0;
  available: number = 0;
  checkedInToday: boolean = false;
  cycleDay: number = 0;
  records: BeatPointsPage = new BeatPointsPage();
  errCode: number = 0;
  errMsg: string = '';
}

/** 每日签到结果：归一化后端 POST /api/v3/points/check-ins */
export class BeatPointsCheckInResult {
  ok: boolean = false;
  checkinDate: string = '';
  cycleDay: number = 0;
  dailyPoints: number = 0;
  milestonePoints: number = 0;
  totalPoints: number = 0;
  balance: number = 0;
  errCode: number = 0;
  errMsg: string = '';
}

/** 积分商城商品（后端归一化）：GET /api/v3/points/store 数组项 */
export class BeatStoreProduct {
  /** 商品编码 */
  productCode: string = '';
  /** 商品名称（为空时已用 productCode 兜底） */
  name: string = '';
  /** 商品类型：MEMBERSHIP_DURATION / UI_SKIN（未知类型原样保留） */
  type: string = '';
  /** 积分价格 */
  pointsCost: number = 0;
  /** 会员天数（皮肤为 0；负数/非法已归一为 0） */
  durationDays: number = 0;
  /** 皮肤标识（非字符串已归一为空串） */
  skinCode: string = '';
  /** 当前用户是否已拥有该皮肤（仅 owned===true 时为 true） */
  owned: boolean = false;
  /** 是否会员时长商品（type === 'MEMBERSHIP_DURATION'） */
  isMembership: boolean = false;
}

/** 积分商城查询结果：归一化后端 GET /api/v3/points/store */
export class BeatPointsStoreResult {
  /** 查询是否成功（失败时不展示商品，由页面展示失败态与重试） */
  ok: boolean = false;
  /** 商品列表（空数组合法，表示暂无可兑换商品） */
  items: BeatStoreProduct[] = [];
  errCode: number = 0;
  errMsg: string = '';

  constructor(ok: boolean = false, items: BeatStoreProduct[] = [], errCode: number = 0, errMsg: string = '') {
    this.ok = ok;
    this.items = items;
    this.errCode = errCode;
    this.errMsg = errMsg;
  }
}

/** 冷启动自动签到结果：done / already / skipped / failed */
export class BeatAutoCheckInOutcome {
  kind: string = '';
  /** done 时携带签到响应归一化结果 */
  checkin: BeatPointsCheckInResult | null = null;
  /** failed 时面向用户的提示文本 */
  message: string = '';

  constructor(kind: string = '', checkin: BeatPointsCheckInResult | null = null, message: string = '') {
    this.kind = kind;
    this.checkin = checkin;
    this.message = message;
  }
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
  /** ok / failed / gated / stale */
  status: string = '';

  constructor(ok: boolean = false, state: string = '', active: boolean = false, permanent: boolean = false,
    expiresAt: number = 0, errCode: number = 0, errMsg: string = '', status: string = '') {
    this.ok = ok;
    this.state = state;
    this.active = active;
    this.permanent = permanent;
    this.expiresAt = expiresAt;
    this.errCode = errCode;
    this.errMsg = errMsg;
    this.status = status;
  }
}

/** 积分兑换结果：归一化后端 POST /api/v3/points/redemptions */
export class BeatRedemptionResult {
  /** 兑换是否成功 */
  ok: boolean = false;
  /** 是否网络类错误（决定幂等键保留复用） */
  networkError: boolean = false;
  /** 兑换记录 ID（仅用于界面/日志，不持久化） */
  redemptionId: string = '';
  /** 兑换后积分余额 */
  balance: number = 0;
  /** 归一化会员权益（原始 membership 缺失时为 null） */
  membership: BeatEntitlementResult | null = null;
  errCode: number = 0;
  errMsg: string = '';

  constructor(ok: boolean = false, networkError: boolean = false, redemptionId: string = '',
    balance: number = 0, membership: BeatEntitlementResult | null = null,
    errCode: number = 0, errMsg: string = '') {
    this.ok = ok;
    this.networkError = networkError;
    this.redemptionId = redemptionId;
    this.balance = balance;
    this.membership = membership;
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
