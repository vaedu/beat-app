/**
 * 会员权益服务：
 * - 调用 GET /api/v3/membership?userId=...（API-VIP-01）获取当前账号真实会员权益
 * - 统一账号切换/提交门禁：门禁期间返回 gated，不发请求
 * - 请求发起记录 userId + epoch + authGeneration，响应返回重新校验，不匹配返回 stale
 * - 区分 ok（含真正 unsubscribed 非会员）、failed（请求失败）、gated/stale（切换中/已过期）
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatApiError, BeatLocalErr } from '../api/BeatHttp';
import { BeatRequestGate } from '../api/BeatRequestGate';
import { BeatMembershipApi, MembershipStatusData } from '../api/BeatMembershipApi';
import { BeatStore } from '../data/BeatStore';
import { BeatEntitlementResult } from '../model/BeatMembership';

const TAG: string = 'BeatMembershipEntitlement';
const DOMAIN: number = 0x0001;

export class BeatMembershipEntitlement {
  /** 会员状态刷新信号键（会员页成功获取后递增，驱动其他入口同步） */
  static readonly CHANGED_KEY: string = 'beatMembershipRev';
  /** 「我的」页展示信号键（切到我的 Tab 时递增，触发入口会员状态刷新） */
  static readonly MINE_VISIBLE_KEY: string = 'beatMineVisibleTick';
  /** 账号切换/提交完成信号键（关闭门禁后驱动页面离开 switching 并重查） */
  static readonly ACCOUNT_SETTLED_KEY: string = 'beatAccountSettledRev';

  /** 通知会员状态已刷新：驱动「我的」页会员入口等位置自动同步 */
  static notifyChanged(): void {
    const cur: number | undefined = AppStorage.get<number>(BeatMembershipEntitlement.CHANGED_KEY);
    AppStorage.setOrCreate(BeatMembershipEntitlement.CHANGED_KEY, (cur ?? 0) + 1);
  }

  /** 通知「我的」页已展示：触发会员入口重新查询会员状态 */
  static notifyMineVisible(): void {
    const cur: number | undefined = AppStorage.get<number>(BeatMembershipEntitlement.MINE_VISIBLE_KEY);
    AppStorage.setOrCreate(BeatMembershipEntitlement.MINE_VISIBLE_KEY, (cur ?? 0) + 1);
  }

  /** 通知账号切换/登录/退出已完成：驱动页面离开 switching 并重查当前账号 */
  static notifyAccountSettled(): void {
    const cur: number | undefined = AppStorage.get<number>(BeatMembershipEntitlement.ACCOUNT_SETTLED_KEY);
    AppStorage.setOrCreate(BeatMembershipEntitlement.ACCOUNT_SETTLED_KEY, (cur ?? 0) + 1);
  }

  /** 归一化后端会员状态：permanent 优先判终身，其次 active 判高级会员，其余未开通 */
  static normalize(data: MembershipStatusData | null | undefined): BeatEntitlementResult {
    if (data === null || data === undefined) {
      return new BeatEntitlementResult(false, '', false, false, 0, -33, '会员状态数据为空', 'failed');
    }
    const permanent: boolean = data.permanent === true;
    const active: boolean = data.active === true;
    let expiresAt: number = 0;
    if (typeof data.expiresAt === 'number' && Number.isFinite(data.expiresAt) && data.expiresAt > 0) {
      expiresAt = data.expiresAt;
    }
    let state: string = 'unsubscribed';
    if (permanent) {
      state = 'lifetime';
    } else if (active) {
      state = 'subscriber';
    }
    return new BeatEntitlementResult(true, state, active, permanent, expiresAt, 0, '', 'ok');
  }

  private static gatedResult(): BeatEntitlementResult {
    return new BeatEntitlementResult(false, '', false, false, 0, BeatLocalErr.CANCELLED,
      '账号切换中，会员状态待刷新', 'gated');
  }

  private static staleResult(): BeatEntitlementResult {
    return new BeatEntitlementResult(false, '', false, false, 0, BeatLocalErr.CANCELLED,
      '账号已变化，会员状态响应作废', 'stale');
  }

  private static identityMatches(userId: string, epoch: number, authGeneration: string): boolean {
    const store: BeatStore = BeatStore.getInstance();
    return !BeatRequestGate.isMembershipQueryBlocked() &&
      BeatRequestGate.currentEpoch() === epoch &&
      BeatRequestGate.currentAuthGeneration() === authGeneration &&
      store.isLogged() &&
      store.getCurrentAccountId() === userId;
  }

  /** 拉取会员权益：恒返回结果，不向调用方抛错；门禁/身份不匹配返回 gated/stale */
  static async fetch(): Promise<BeatEntitlementResult> {
    if (BeatRequestGate.isMembershipQueryBlocked()) {
      return BeatMembershipEntitlement.gatedResult();
    }
    const store: BeatStore = BeatStore.getInstance();
    if (!store.isLogged()) {
      return new BeatEntitlementResult(false, '', false, false, 0, BeatLocalErr.NOT_LOGGED_IN,
        '未登录', 'failed');
    }
    const userId: string = store.getCurrentAccountId();
    if (userId.length === 0) {
      return new BeatEntitlementResult(false, '', false, false, 0, -39, '账号信息未完整', 'failed');
    }
    const epoch: number = BeatRequestGate.currentEpoch();
    const authGeneration: string = BeatRequestGate.currentAuthGeneration();
    try {
      const data: MembershipStatusData = await BeatMembershipApi.fetchMembership(userId);
      if (!BeatMembershipEntitlement.identityMatches(userId, epoch, authGeneration)) {
        if (BeatRequestGate.isMembershipQueryBlocked()) {
          return BeatMembershipEntitlement.gatedResult();
        }
        return BeatMembershipEntitlement.staleResult();
      }
      const res: BeatEntitlementResult = BeatMembershipEntitlement.normalize(data);
      hilog.info(DOMAIN, TAG,
        '会员权益查询成功：userId=%{public}s state=%{public}s active=%{public}s permanent=%{public}s expiresAt=%{public}d',
        userId, res.state, String(res.active), String(res.permanent), res.expiresAt);
      return res;
    } catch (e) {
      if (!BeatMembershipEntitlement.identityMatches(userId, epoch, authGeneration)) {
        if (BeatRequestGate.isMembershipQueryBlocked()) {
          return BeatMembershipEntitlement.gatedResult();
        }
        return BeatMembershipEntitlement.staleResult();
      }
      let code: number = -1;
      let msg: string = '会员状态获取失败';
      if (e instanceof BeatApiError) {
        code = e.code;
        if (e.msg.length > 0) {
          msg = e.msg;
        }
      }
      hilog.warn(DOMAIN, TAG, '会员权益查询失败：userId=%{public}s code=%{public}d msg=%{public}s',
        userId, code, msg);
      return new BeatEntitlementResult(false, '', false, false, 0, code, msg, 'failed');
    }
  }

  /** 展示态文案：终身会员 / 高级会员 / 未开通 */
  static stateLabel(state: string): string {
    if (state === 'lifetime') {
      return '终身会员';
    }
    if (state === 'subscriber') {
      return '高级会员';
    }
    return '未开通';
  }

  /** 设置页会员入口文案：查询失败/加载等非成功态显示中性文案“会员中心” */
  static entryLabel(result: BeatEntitlementResult): string {
    if (!result.ok) {
      return '会员中心';
    }
    return BeatMembershipEntitlement.stateLabel(result.state);
  }
}
