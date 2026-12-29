/**
 * 会员商品编排服务：
 * - 维护 productId → 本地文案/时长/参考价映射（后端与华为均不返回名称/时长/价格映射）
 * - 后端在售列表（/api/v3/membership/products）决定商品集合、顺序与停售时间
 * - 华为 IAP（@kit.IAPKit）按 kind 分组查询商品展示价格（localPrice 优先，空则 price）
 * - 华为取价失败或缺项时逐项降级本地参考价；后端失败/空/全未知时回退本地默认套餐
 * - 恒返回可用结果（不向页面抛错），降级原因通过 hilog 记录
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { iap } from '@kit.IAPKit';
import { BeatMembershipApi, MembershipProductItem, ProductListData } from '../api/BeatMembershipApi';
import { BeatPlanItem, BeatPlansResult } from '../model/BeatMembership';

const TAG: string = 'BeatMembershipProducts';
const DOMAIN: number = 0x0001;

/** 本地商品映射元数据（productId → 名称/徽标/说明/时长/是否终身类/参考价） */
class BeatProductMeta {
  productId: string = '';
  name: string = '';
  badge: string = '';
  desc: string = '';
  price: number = 0;
  priceText: string = '';
  duration: string = '';
  isLifetime: boolean = false;
  /** 后端商品类型：NON_RENEWING / NON_CONSUMABLE */
  kind: string = '';

  constructor(productId: string, name: string, badge: string, desc: string, price: number,
    duration: string, isLifetime: boolean, kind: string = '') {
    this.productId = productId;
    this.name = name;
    this.badge = badge;
    this.desc = desc;
    this.price = price;
    this.priceText = '¥' + price.toString();
    this.duration = duration;
    this.isLifetime = isLifetime;
    this.kind = kind;
  }
}

export class BeatMembershipProducts {
  /** 本地商品映射表：顺序不代表展示顺序，展示顺序以后端 sort 为准 */
  private static readonly METAS: BeatProductMeta[] = [
    new BeatProductMeta('VIP_XF', '先锋终身版', '限时30天', '限时30天 · 一次买断永久有效', 48, '永久', true,
      'NON_CONSUMABLE'),
    new BeatProductMeta('VIP_1Y', '年度版', '推荐', '折合 ¥2.5 / 月，全年记账无忧', 30, '1年', false,
      'NON_RENEWING'),
    new BeatProductMeta('VIP_1M', '月度版', '', '灵活体验完整高级版功能', 6, '1个月', false, 'NON_RENEWING'),
    new BeatProductMeta('VIP_Per', '终身版', '', '一次购买，永久解锁所有高级功能', 68, '永久', true,
      'NON_CONSUMABLE'),
    new BeatProductMeta('VIP_TEST', '测试版', '', '联调测试专用商品', 0.01, '1天', false, 'NON_RENEWING')
  ];

  /** 按 productId 查找本地商品映射，未知商品返回 null */
  private static findMeta(productId: string): BeatProductMeta | null {
    for (let i = 0; i < BeatMembershipProducts.METAS.length; i++) {
      if (BeatMembershipProducts.METAS[i].productId === productId) {
        return BeatMembershipProducts.METAS[i];
      }
    }
    return null;
  }

  /**
   * 本地默认四档套餐（后端失败回退）：先锋终身、年度、月度、终身；
   * id 统一使用 productId，价格为本地参考价文案，无倒计时。
   */
  static localFallbackPlans(): BeatPlanItem[] {
    const order: string[] = ['VIP_XF', 'VIP_1Y', 'VIP_1M', 'VIP_Per'];
    const out: BeatPlanItem[] = [];
    for (let i = 0; i < order.length; i++) {
      const meta: BeatProductMeta | null = BeatMembershipProducts.findMeta(order[i]);
      if (meta === null) {
        continue;
      }
      out.push(new BeatPlanItem(meta.productId, meta.name, meta.badge, meta.desc, meta.price,
        meta.duration, meta.isLifetime, meta.priceText, false, 0, 0, meta.kind));
    }
    return out;
  }

  private static pad2(n: number): string {
    return n < 10 ? '0' + n.toString() : n.toString();
  }

  /**
   * 限时倒计时文案：
   * - 无 saleEndAt（<= 0）返回空串；
   * - 以服务端时间为基准：剩余 = saleEndAt - (serverTime + (now - loadedAt))，无服务端基准时退回本地 now；
   * - 已过期返回“活动已结束”，不出现负数。
   */
  static countdownText(plan: BeatPlanItem, loadedAt: number, now: number): string {
    if (plan.saleEndAt <= 0) {
      return '';
    }
    let serverNow: number = now;
    if (plan.serverTime > 0 && loadedAt > 0) {
      serverNow = plan.serverTime + (now - loadedAt);
    }
    const left: number = plan.saleEndAt - serverNow;
    if (left <= 0) {
      return '活动已结束';
    }
    const totalHours: number = Math.floor(left / (60 * 60 * 1000));
    const days: number = Math.floor(totalHours / 24);
    const hours: number = totalHours % 24;
    return '剩余 ' + days.toString() + ' 天 ' + BeatMembershipProducts.pad2(hours) + ' 小时';
  }

  private static localResult(): BeatPlansResult {
    return new BeatPlansResult(BeatMembershipProducts.localFallbackPlans(), false, 'LOCAL');
  }

  /** 归一化后端返回的 items（容错 JSON 缺失/非法字段） */
  private static normalizeItems(raw: MembershipProductItem[]): MembershipProductItem[] {
    const out: MembershipProductItem[] = [];
    if (!Array.isArray(raw)) {
      return out;
    }
    for (let i = 0; i < raw.length; i++) {
      const r: MembershipProductItem = raw[i];
      if (r === null || r === undefined) {
        continue;
      }
      if (typeof r.productId !== 'string' || r.productId.length === 0) {
        continue;
      }
      const it: MembershipProductItem = new MembershipProductItem();
      it.productId = r.productId;
      it.kind = typeof r.kind === 'string' ? r.kind : '';
      it.sort = typeof r.sort === 'number' ? r.sort : 0;
      it.endAt = typeof r.endAt === 'number' ? r.endAt : null;
      out.push(it);
    }
    return out;
  }

  /**
   * 查询华为 IAP 商品展示价格（productId → 展示价格文本）：
   * - 先做环境检查 queryEnvironmentStatus，失败则整批降级（返回空 Map）；
   * - 按后端 kind 分组：NON_RENEWING → NONRENEWABLE，NON_CONSUMABLE → NONCONSUMABLE；
   * - 每组一次 queryProducts，价格优先取 localPrice（空则回退 price）；
   * - 单组查询失败仅影响该组商品（缺项由外层逐项降级）。
   */
  private static async queryPrices(context: common.UIAbilityContext,
    items: MembershipProductItem[]): Promise<Map<string, string>> {
    const prices: Map<string, string> = new Map<string, string>();
    try {
      await iap.queryEnvironmentStatus(context);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, '华为 IAP 环境检查失败，全部商品降级本地参考价：code=%{public}d msg=%{public}s',
        err.code, err.message);
      return prices;
    }
    const nonRenewIds: string[] = [];
    const nonConsumableIds: string[] = [];
    for (let i = 0; i < items.length; i++) {
      const it: MembershipProductItem = items[i];
      if (it.kind === 'NON_RENEWING') {
        nonRenewIds.push(it.productId);
      } else if (it.kind === 'NON_CONSUMABLE') {
        nonConsumableIds.push(it.productId);
      } else {
        hilog.warn(DOMAIN, TAG, '商品 %{public}s 的 kind=%{public}s 无法映射华为商品类型，降级本地参考价',
          it.productId, it.kind);
      }
    }
    await BeatMembershipProducts.queryGroup(context, iap.ProductType.NONRENEWABLE, nonRenewIds, prices);
    await BeatMembershipProducts.queryGroup(context, iap.ProductType.NONCONSUMABLE, nonConsumableIds, prices);
    return prices;
  }

  private static async queryGroup(context: common.UIAbilityContext, productType: iap.ProductType,
    productIds: string[], out: Map<string, string>): Promise<void> {
    if (productIds.length === 0) {
      return;
    }
    try {
      const param: iap.QueryProductsParameter = {
        productType: productType,
        productIds: productIds
      };
      const products: iap.Product[] = await iap.queryProducts(context, param);
      for (let i = 0; i < products.length; i++) {
        const p: iap.Product = products[i];
        if (p === null || p === undefined) {
          continue;
        }
        let price: string = '';
        if (p.localPrice !== undefined && p.localPrice.length > 0) {
          price = p.localPrice;
        } else if (p.price !== undefined && p.price.length > 0) {
          price = p.price;
        }
        if (price.length > 0) {
          out.set(p.id, price);
        }
      }
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, '华为 IAP 商品查询失败（类型 %{public}d），该批商品降级本地参考价：code=%{public}d msg=%{public}s',
        productType, err.code, err.message);
    }
  }

  /**
   * 编排在售套餐与展示价格：
   * 后端列表 → 忽略未知 productId → 按 sort 升序 → 本地文案映射 → 华为 IAP 按 kind 分组建价；
   * 后端失败/空/全未知 → 回退本地默认套餐；华为取价失败/缺项 → 逐项降级本地参考价。
   * 恒返回可用结果，不向页面抛错。
   */
  static async loadPlans(context: common.UIAbilityContext): Promise<BeatPlansResult> {
    let data: ProductListData | null = null;
    try {
      data = await BeatMembershipApi.fetchProducts();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '后端商品列表获取失败，回退本地套餐：%{public}s', JSON.stringify(e));
      return BeatMembershipProducts.localResult();
    }
    try {
      const rawItems: MembershipProductItem[] = BeatMembershipProducts.normalizeItems(data.items);
      const known: MembershipProductItem[] = [];
      for (let i = 0; i < rawItems.length; i++) {
        if (BeatMembershipProducts.findMeta(rawItems[i].productId) !== null) {
          known.push(rawItems[i]);
        }
      }
      if (known.length === 0) {
        hilog.warn(DOMAIN, TAG, '后端在售列表为空或全部为未知商品，回退本地套餐');
        return BeatMembershipProducts.localResult();
      }
      known.sort((a: MembershipProductItem, b: MembershipProductItem): number => a.sort - b.sort);
      const serverTime: number = typeof data.serverTime === 'number' ? data.serverTime : 0;
      const prices: Map<string, string> = await BeatMembershipProducts.queryPrices(context, known);
      const plans: BeatPlanItem[] = [];
      let anyDegraded: boolean = false;
      let degradedCount: number = 0;
      for (let i = 0; i < known.length; i++) {
        const item: MembershipProductItem = known[i];
        const meta: BeatProductMeta | null = BeatMembershipProducts.findMeta(item.productId);
        if (meta === null) {
          continue;
        }
        let priceText: string = '';
        let degraded: boolean = false;
        const iapPrice: string | undefined = prices.get(item.productId);
        if (iapPrice !== undefined && iapPrice.length > 0) {
          priceText = iapPrice;
        } else {
          priceText = meta.priceText;
          degraded = true;
          anyDegraded = true;
          degradedCount += 1;
          hilog.warn(DOMAIN, TAG, '商品 %{public}s 未获取到华为价格，降级本地参考价 %{public}s',
            item.productId, meta.priceText);
        }
        const saleEndAt: number = typeof item.endAt === 'number' ? item.endAt : 0;
        const kind: string = item.kind.length > 0 ? item.kind : meta.kind;
        plans.push(new BeatPlanItem(item.productId, meta.name, meta.badge, meta.desc, meta.price,
          meta.duration, meta.isLifetime, priceText, degraded, saleEndAt, serverTime, kind));
      }
      if (plans.length === 0) {
        hilog.warn(DOMAIN, TAG, '编排后无有效套餐，回退本地套餐');
        return BeatMembershipProducts.localResult();
      }
      if (anyDegraded) {
        hilog.warn(DOMAIN, TAG, '套餐价格存在降级（%{public}d / %{public}d 项），页面展示参考价提示',
          degradedCount, plans.length);
      }
      return new BeatPlansResult(plans, anyDegraded, 'REMOTE');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '套餐编排异常，回退本地套餐：%{public}s', JSON.stringify(e));
      return BeatMembershipProducts.localResult();
    }
  }
}
