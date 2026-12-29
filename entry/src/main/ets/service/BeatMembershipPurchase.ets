/**
 * 会员购买服务（IAP 前期准备）：
 * - 默认关闭的功能开关 LAUNCH_ENABLED=false，关闭时任何路径均不调用 IAP 接口
 * - 开启时：环境检查 → 商品 kind 映射华为 ProductType → 构造 PurchaseParameter（developerPayload 用户标识，超长置空）
 *   → createPurchase → 解析 purchaseData.jwsPurchaseOrder → 上报后端购买凭证 → 按 orderStatus 返回结果
 * - 取消（1001860000）不改会员状态；常见错误码映射友好文案；恒返回 BeatPurchaseOutcome，不向页面抛错
 * - 本期不调用客户端 finishPurchase / queryPurchases（发货确认由后端完成）
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { iap } from '@kit.IAPKit';
import { BeatApiError } from '../api/BeatHttp';
import { BeatMembershipApi, PurchaseConfirmResult } from '../api/BeatMembershipApi';
import {
  BeatEntitlementResult, BeatPlanItem, BeatPurchaseOutcome
} from '../model/BeatMembership';
import { BeatMembershipEntitlement } from './BeatMembershipEntitlement';

const TAG: string = 'BeatMembershipPurchase';
const DOMAIN: number = 0x0001;
/** 支付拉起开关：默认关闭，本期不实际拉起收银台 */
const LAUNCH_ENABLED: boolean = false;
const MAX_DEVELOPER_PAYLOAD: number = 256;

/** createPurchase 返回的 purchaseData JSON 结构（仅取需要的字段） */
class BeatIapPurchaseData {
  jwsPurchaseOrder: string = '';
}

export class BeatMembershipPurchase {
  /** 支付功能开关（默认关闭） */
  static isLaunchEnabled(): boolean {
    return LAUNCH_ENABLED;
  }

  /** 服务内开关守卫：关闭时直接返回 disabled，不调用任何 IAP 接口 */
  private static disabledOutcome(): BeatPurchaseOutcome {
    return new BeatPurchaseOutcome('disabled', '支付功能暂未开放，敬请期待', null);
  }

  /** 商品 kind → 华为商品类型；未知 kind 返回 null 由调用方按失败处理 */
  private static productTypeOf(kind: string): iap.ProductType | null {
    if (kind === 'NON_RENEWING') {
      return iap.ProductType.NONRENEWABLE;
    }
    if (kind === 'NON_CONSUMABLE') {
      return iap.ProductType.NONCONSUMABLE;
    }
    return null;
  }

  /** 解析 purchaseData 中的 jwsPurchaseOrder，解析失败返回空串 */
  private static extractJws(purchaseData: string): string {
    if (purchaseData.length === 0) {
      return '';
    }
    try {
      const parsed: BeatIapPurchaseData = JSON.parse(purchaseData) as BeatIapPurchaseData;
      if (parsed !== null && parsed !== undefined && typeof parsed.jwsPurchaseOrder === 'string') {
        return parsed.jwsPurchaseOrder;
      }
      return '';
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'purchaseData 解析失败');
      return '';
    }
  }

  /** IAP 常见错误码 → 面向用户提示（取消单独处理） */
  private static errorMessageOf(code: number): string {
    if (code === 1001860001) {
      return '支付服务暂不可用，请稍后重试';
    }
    if (code === 1001860002) {
      return '应用未获得支付授权，请稍后重试';
    }
    if (code === 1001860003) {
      return '商品信息无效，请稍后重试';
    }
    if (code === 1001860004) {
      return '操作过于频繁，请稍后再试';
    }
    if (code === 1001860005) {
      return '网络异常，请检查网络后重试';
    }
    if (code === 1001860007) {
      return '当前地区暂不支持购买该商品';
    }
    if (code === 1001860050) {
      return '请先登录华为账号后再购买';
    }
    if (code === 1001860051) {
      return '您已拥有该商品，请稍后查看会员状态';
    }
    if (code === 1001860054) {
      return '当前账号所在国家或地区暂不支持应用内支付';
    }
    if (code === 1001860056) {
      return '当前账号暂不允许购买，请稍后重试';
    }
    if (code === 1001860059) {
      return '促销信息无效，请稍后重试';
    }
    if (code === 1001860060) {
      return '支付签名校验失败，请稍后重试';
    }
    if (code === 801) {
      return '当前设备暂不支持应用内支付';
    }
    return '支付未完成，请稍后重试';
  }

  /** 将 createPurchase 抛出的 BusinessError 转为结果（取消不改状态、不提示失败） */
  private static outcomeOfIapError(err: BusinessError): BeatPurchaseOutcome {
    const code: number = err !== null && err !== undefined && typeof err.code === 'number' ? err.code : -1;
    const rawMsg: string = err !== null && err !== undefined && typeof err.message === 'string' ? err.message : '';
    hilog.warn(DOMAIN, TAG, 'createPurchase 失败：code=%{public}d msg=%{public}s', code, rawMsg);
    if (code === 1001860000) {
      return new BeatPurchaseOutcome('cancelled', '', null);
    }
    return new BeatPurchaseOutcome('failed', BeatMembershipPurchase.errorMessageOf(code), null);
  }

  /**
   * 发起购买（前期准备：开关关闭直接返回 disabled）：
   * 恒返回 BeatPurchaseOutcome，不向页面抛错；结果 kind 为
   * disabled / cancelled / failed / delivered / paid / refunded / confirm_failed。
   */
  static async purchase(context: common.UIAbilityContext, plan: BeatPlanItem,
    userId: string): Promise<BeatPurchaseOutcome> {
    if (!LAUNCH_ENABLED) {
      return BeatMembershipPurchase.disabledOutcome();
    }
    try {
      // 1. IAP 环境检查
      try {
        await iap.queryEnvironmentStatus(context);
      } catch (e) {
        const err: BusinessError = e as BusinessError;
        const code: number = err !== null && err !== undefined && typeof err.code === 'number' ? err.code : -1;
        const rawMsg: string = err !== null && err !== undefined && typeof err.message === 'string' ? err.message : '';
        hilog.warn(DOMAIN, TAG, 'IAP 环境检查失败：code=%{public}d msg=%{public}s', code, rawMsg);
        return new BeatPurchaseOutcome('failed', BeatMembershipPurchase.errorMessageOf(code), null);
      }
      // 2. 商品类型映射
      const productType: iap.ProductType | null = BeatMembershipPurchase.productTypeOf(plan.kind);
      if (productType === null) {
        hilog.warn(DOMAIN, TAG, '商品 %{public}s 的 kind=%{public}s 无法映射华为商品类型，终止购买',
          plan.id, plan.kind);
        return new BeatPurchaseOutcome('failed', '当前商品暂不支持购买，请稍后重试', null);
      }
      if (plan.id.length === 0) {
        hilog.warn(DOMAIN, TAG, '商品 ID 为空，终止购买');
        return new BeatPurchaseOutcome('failed', '商品信息缺失，请稍后重试', null);
      }
      // 3. developerPayload 裁剪：长度需在 [0, 256] 内，超长置空并告警
      let developerPayload: string = typeof userId === 'string' ? userId : '';
      if (developerPayload.length > MAX_DEVELOPER_PAYLOAD) {
        hilog.warn(DOMAIN, TAG, 'developerPayload 长度 %{public}d 超过 256，已置空处理', developerPayload.length);
        developerPayload = '';
      }
      const parameter: iap.PurchaseParameter = {
        productType: productType,
        productId: plan.id,
        developerPayload: developerPayload
      };
      // 4. 拉起收银台
      let createResult: iap.CreatePurchaseResult;
      try {
        createResult = await iap.createPurchase(context, parameter);
      } catch (e) {
        const err: BusinessError = e as BusinessError;
        return BeatMembershipPurchase.outcomeOfIapError(err);
      }
      const purchaseData: string = createResult !== null && createResult !== undefined &&
        typeof createResult.purchaseData === 'string' ? createResult.purchaseData : '';
      const jws: string = BeatMembershipPurchase.extractJws(purchaseData);
      if (jws.length === 0) {
        hilog.warn(DOMAIN, TAG, '购买结果缺少 jwsPurchaseOrder，无法上报凭证');
        return new BeatPurchaseOutcome('failed', '支付结果解析失败，请稍后查看会员状态', null);
      }
      // 5. 上报购买凭证
      try {
        const confirm: PurchaseConfirmResult = await BeatMembershipApi.confirmPurchase(jws);
        let membership: BeatEntitlementResult | null = null;
        if (confirm.membership !== null && confirm.membership !== undefined) {
          membership = BeatMembershipEntitlement.normalize(confirm.membership);
        }
        const status: string = typeof confirm.orderStatus === 'string' ? confirm.orderStatus : '';
        hilog.info(DOMAIN, TAG, '购买凭证上报成功：orderStatus=%{public}s', status);
        if (status === 'DELIVERED') {
          return new BeatPurchaseOutcome('delivered', '会员已开通，权益已更新', membership);
        }
        if (status === 'PAID') {
          return new BeatPurchaseOutcome('paid', '订单处理中，请稍后查看会员状态', membership);
        }
        if (status === 'REFUNDED') {
          return new BeatPurchaseOutcome('refunded', '订单已退款', membership);
        }
        hilog.warn(DOMAIN, TAG, '未知 orderStatus=%{public}s，按处理中兜底提示', status);
        return new BeatPurchaseOutcome('paid', '订单处理中，请稍后查看会员状态', membership);
      } catch (e) {
        let errDetail: string = '';
        if (e instanceof BeatApiError) {
          errDetail = 'code=' + e.code.toString() + ' msg=' + e.msg;
        }
        hilog.warn(DOMAIN, TAG, '购买凭证上报失败：%{public}s', errDetail);
        return new BeatPurchaseOutcome('confirm_failed', '支付已完成，会员状态确认中，请稍后查看会员状态', null);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '购买流程异常');
      return new BeatPurchaseOutcome('failed', '支付未完成，请稍后重试', null);
    }
  }
}
