/**
 * 会员中心页（由「我的-会员中心」进入）：
 * 会员状态卡、套餐选择（先锋终身/年度/月度/终身）、免费版 vs 高级版权益对比、
 * 积分与每日签到（连续签到进度、里程碑）、积分商城（后端商品动态展示）、到期提醒、购买须知、
 * 底部固定开通按钮与积分明细弹层；支持状态预览切换各交互态
 */
import { router } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatBreakpoint } from '../utils/BeatBreakpoint';
import { BeatMembership } from '../service/BeatMembership';
import { BeatMembershipPoints } from '../service/BeatMembershipPoints';
import { BeatMembershipProducts } from '../service/BeatMembershipProducts';
import { BeatMembershipEntitlement } from '../service/BeatMembershipEntitlement';
import { BeatMembershipPurchase } from '../service/BeatMembershipPurchase';
import { BeatAccountGuard } from '../service/BeatAccountGuard';
import { BeatRequestGate } from '../api/BeatRequestGate';
import { AccountSheet } from './AccountSheet';
import { CheckInSuccessDialog } from './CheckInSuccessDialog';
import {
  BeatMembershipData, BeatPointsEntry, BeatPlanItem, BeatPlansResult,
  BeatEntitlementResult, BeatPurchaseOutcome, BeatPointsOverview, BeatPointsCheckInResult,
  BeatStoreProduct, BeatPointsStoreResult, BeatRedemptionResult
} from '../model/BeatMembership';

const BEAT_PRIMARY: string = '#3B55E6';
const BEAT_GRAD_START: string = '#4A5CE8';
const BEAT_GRAD_MID: string = '#5B50E6';
const BEAT_GRAD_END: string = '#6D46E2';
const LOG_TAG: string = 'MembershipPage';
const LOG_DOMAIN: number = 0x0001;
const POINTS_PAGE_SIZE: number = 20;

@Entry
@Component
struct MembershipPage {
  @State logged: boolean = false;
  @State nickname: string = '';
  @State avatarUrl: string = '';
  @State avatarEmoji: string = 'user';
  /** 会员权益查询态：guest / loading / failed / ok */
  @State entState: string = 'guest';
  @State entPermanent: boolean = false;
  @State entActive: boolean = false;
  @State entExpiresAt: number = 0;
  @State purchaseState: string = '';
  @State availablePoints: number = 0;
  @State frozenPoints: number = 0;
  @State streakDays: number = 0;
  @State checkedIn: boolean = false;
  @State history: BeatPointsEntry[] = [];
  /** 积分查询态：guest / loading / failed / ok */
  @State pointsState: string = 'guest';
  /** 积分商城查询态：guest / loading / failed / ok（独立于 pointsState，失败互不影响） */
  @State storeState: string = 'guest';
  @State storeItems: BeatStoreProduct[] = [];
  @State pointsPage: number = 1;
  @State pointsHasNext: boolean = false;
  @State pointsLoadingMore: boolean = false;
  @State checkinBusy: boolean = false;
  @State remind7: boolean = true;
  @State remind3: boolean = true;
  @State remind1: boolean = true;
  @State selectedPlanId: string = 'VIP_1Y';
  @State plans: BeatPlanItem[] = [];
  @State plansLoading: boolean = true;
  @State plansLoadedAt: number = 0;
  @State nowTick: number = 0;
  @State priceDegraded: boolean = false;
  @State pointsShow: boolean = false;
  @State accountShow: boolean = false;
  /** 签到成功窗口展示状态与展示数据（手动签到成功） */
  @State checkinDialogShow: boolean = false;
  @State checkinDialogPoints: number = 0;
  @State checkinDialogBalance: number = 0;
  @State checkinDialogCycleDay: number = 0;
  /** 积分兑换：当前兑换中的商品编码（空串表示空闲，非空禁用全部兑换按钮） */
  @State redeemBusyCode: string = '';
  /** 积分兑换确认弹窗展示状态与目标商品 */
  @State redeemConfirmShow: boolean = false;
  @State redeemTargetCode: string = '';
  @State redeemTargetName: string = '';
  @State redeemTargetCost: number = 0;
  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  @StorageLink('beatAccountSettledRev') @Watch('onAccountSettled') accountSettledRev: number = 0;
  @StorageLink('beatDark') darkTheme: boolean = false;
  @StorageLink('beatSafeTop') safeTop: number = 0;
  @StorageLink('beatSafeBottom') safeBottom: number = 0;
  @StorageLink('beatBp') beatBp: number = 0;

  private store: BeatStore = BeatStore.getInstance();
  private data: BeatMembershipData = new BeatMembershipData();
  private plansTimer: number = -1;
  private plansAlive: boolean = false;
  /** 会员权益请求序号与发起时账号标识：防旧账号晚到响应串号 */
  private entSeq: number = 0;
  private entAccountKey: string = '';
  /** 积分请求序号与发起时账号标识：防旧账号晚到响应串号 */
  private pointsSeq: number = 0;
  private pointsAccountKey: string = '';
  /** 积分商城请求序号与发起时账号标识：防旧账号晚到响应串号 */
  private storeSeq: number = 0;
  private storeAccountKey: string = '';
  /** 页面是否已展示过（首次 onPageShow 由 aboutToAppear 负责刷新，之后每次回到页面重新请求商城） */
  private pageShownOnce: boolean = false;
  /** 积分兑换：幂等键（同商品网络异常重试复用）与请求序号 */
  private redeemKeyProductCode: string = '';
  private redeemKeyValue: string = '';
  private redeemSeq: number = 0;

  aboutToAppear(): void {
    this.plansAlive = true;
    this.syncAccount();
    this.refreshData();
    this.loadPlans();
    this.refreshEntitlement();
    this.refreshPointsFirstPage();
    this.refreshStore();
  }

  aboutToDisappear(): void {
    this.plansAlive = false;
    this.stopPlansTimer();
  }

  /** 每次回到会员中心页（含从其他页返回/回到前台）都重新请求商城，避免沿用旧缓存 */
  onPageShow(): void {
    if (this.pageShownOnce) {
      this.refreshStoreSilently();
    } else {
      this.pageShownOnce = true;
    }
  }

  private stopPlansTimer(): void {
    if (this.plansTimer >= 0) {
      clearInterval(this.plansTimer);
      this.plansTimer = -1;
    }
  }

  onVersionChange(): void {
    this.syncAccount();
    this.refreshData();
    // 仅账号标识变化（登录/退出/切换账号）时重新查询权益、积分与商城，避免本地保存触发重复请求
    if (this.accountKey() !== this.entAccountKey) {
      this.resetRedeemState();
      this.refreshEntitlement();
      this.refreshPointsFirstPage();
      this.refreshStore();
    }
  }

  private syncAccount(): void {
    this.logged = this.store.isLogged();
    const acc = this.store.account;
    this.nickname = acc !== null ? acc.nickname : '';
    this.avatarUrl = acc !== null ? acc.avatarUrl : '';
    this.avatarEmoji = acc !== null ? acc.avatar : 'user';
  }

  /** 当前账号标识：游客为 guest，已登录为 u:<userId>#<authGeneration>（用于权益请求防串号/去重） */
  private accountKey(): string {
    if (!this.store.isLogged()) {
      return 'guest';
    }
    const acc = this.store.account;
    return 'u:' + (acc !== null ? acc.userId : '') + '#' + BeatRequestGate.currentAuthGeneration();
  }

  private clearEntitlementFields(): void {
    this.entPermanent = false;
    this.entActive = false;
    this.entExpiresAt = 0;
  }

  /**
   * 刷新会员权益：
   * - 游客不请求接口，置 guest；
   * - 账号切换/提交门禁期间置 switching，不发请求、不显示失败/未开通；
   * - 已登录先置 loading，再调用统一权益服务；响应返回校验请求序号、账号标识与页面存活；
   * - gated/stale 保持 switching/stale 语义，不覆盖为失败或真正非会员；
   * - 成功置 ok 并写入权益字段；失败置 failed。
   */
  private async refreshEntitlement(): Promise<void> {
    const key: string = this.accountKey();
    if (key !== this.entAccountKey) {
      // 账号变化（登录/退出/切换）时清空旧账号的页面内购买态
      this.purchaseState = '';
    }
    this.entAccountKey = key;
    const seq: number = ++this.entSeq;
    if (!this.store.isLogged()) {
      this.entState = 'guest';
      this.clearEntitlementFields();
      return;
    }
    if (BeatRequestGate.isMembershipQueryBlocked()) {
      this.entState = 'switching';
      this.clearEntitlementFields();
      return;
    }
    this.entState = 'loading';
    const res: BeatEntitlementResult = await BeatMembershipEntitlement.fetch();
    if (seq !== this.entSeq || key !== this.accountKey() || !this.plansAlive) {
      return;
    }
    if (res.status === 'gated' || res.status === 'stale') {
      this.entState = 'switching';
      this.clearEntitlementFields();
      return;
    }
    if (res.ok) {
      this.entState = 'ok';
      this.entPermanent = res.permanent;
      this.entActive = res.active;
      this.entExpiresAt = res.expiresAt;
      // 会员状态已刷新：通知「我的」页会员中心入口同步最新状态
      BeatMembershipEntitlement.notifyChanged();
    } else {
      this.entState = 'failed';
      this.clearEntitlementFields();
    }
  }

  onAccountSettled(): void {
    if (!this.plansAlive) {
      return;
    }
    if (this.entState === 'switching' || this.accountKey() !== this.entAccountKey) {
      this.refreshEntitlement();
    }
  }

  /** 状态卡头像兜底图标：游客用人物图标；已登录无头像 URL 时沿用账号头像表情 */
  private statusAvatarIcon(): Resource {
    if (!this.logged) {
      return $r('app.media.ic_mem_person_white');
    }
    return this.avatarEmoji === 'user'
      ? $r('app.media.ic_emoji_avatar_user')
      : $r('app.media.ic_emoji_avatar_smile');
  }

  /** 打开账号管理半模态：游客点击开通时引导登录，登录成功后留在会员页继续购买 */
  private openAccount(): void {
    if (!this.accountShow) {
      BeatAccountGuard.pause();
    }
    this.accountShow = true;
  }

  @Builder
  accountBuilder() {
    AccountSheet({
      onToast: (msg: string) => {
        this.toast(msg);
      },
      onStateChanged: () => {
        this.syncAccount();
        this.refreshData();
        if (this.accountKey() !== this.entAccountKey) {
          this.resetRedeemState();
          this.refreshEntitlement();
          this.refreshPointsFirstPage();
          this.refreshStore();
        }
      },
      onClose: () => {
        this.accountShow = false;
        BeatAccountGuard.resume();
      }
    })
  }

  private async refreshData(): Promise<void> {
    const d: BeatMembershipData = await BeatMembership.load();
    this.applyData(d);
  }

  /** 本地数据仅用于到期提醒开关；积分/签到字段不再读写本地模拟数据 */
  private applyData(d: BeatMembershipData): void {
    this.data = d;
    this.remind7 = d.remind7;
    this.remind3 = d.remind3;
    this.remind1 = d.remind1;
  }

  // ==================== 积分（后端） ====================

  /** 清空积分展示态（游客/失败/切换账号时使用，不误判为 0 积分成功态） */
  private resetPointsFields(): void {
    this.availablePoints = 0;
    this.frozenPoints = 0;
    this.streakDays = 0;
    this.checkedIn = false;
    this.history = [];
    this.pointsPage = 1;
    this.pointsHasNext = false;
  }

  /**
   * 刷新积分首屏：
   * - 游客不请求接口，积分区清零置 guest；
   * - 已登录置 loading，调用积分服务查询第一页；响应校验请求序号、账号标识与页面存活，丢弃过期/旧账号结果；
   * - 成功写入余额/冻结/连续天数/签到状态/流水映射并置 ok；失败置 failed（不展示本地模拟、不误判 0）。
   */
  private async refreshPointsFirstPage(): Promise<void> {
    const key: string = this.accountKey();
    this.pointsAccountKey = key;
    const seq: number = ++this.pointsSeq;
    this.pointsLoadingMore = false;
    this.checkinBusy = false;
    this.resetPointsFields();
    if (!this.store.isLogged()) {
      this.pointsState = 'guest';
      return;
    }
    this.pointsState = 'loading';
    const res: BeatPointsOverview = await BeatMembershipPoints.fetchOverview(1, POINTS_PAGE_SIZE);
    if (seq !== this.pointsSeq || key !== this.accountKey() || !this.plansAlive) {
      return;
    }
    this.applyPointsOverview(res);
  }

  private applyPointsOverview(res: BeatPointsOverview): void {
    this.pointsLoadingMore = false;
    if (!res.ok) {
      this.resetPointsFields();
      this.pointsState = 'failed';
      return;
    }
    this.pointsState = 'ok';
    this.availablePoints = res.available;
    this.frozenPoints = res.frozen;
    this.streakDays = res.cycleDay;
    this.checkedIn = res.checkedInToday;
    this.pointsPage = res.records.page;
    this.pointsHasNext = res.records.hasNext;
    this.history = BeatMembershipPoints.toEntries(res.records.items, res.records.page);
  }

  /**
   * 加载更多流水：仅 ok 且 hasNext 且非加载中时请求下一页；
   * 响应校验序号/账号/页面存活后追加；失败保留已有列表并提示重试。
   */
  private async loadMorePoints(): Promise<void> {
    if (this.pointsState !== 'ok' || !this.pointsHasNext || this.pointsLoadingMore) {
      return;
    }
    if (!this.store.isLogged()) {
      return;
    }
    const key: string = this.accountKey();
    const seq: number = this.pointsSeq;
    const nextPage: number = this.pointsPage + 1;
    this.pointsLoadingMore = true;
    const res: BeatPointsOverview = await BeatMembershipPoints.fetchOverview(nextPage, POINTS_PAGE_SIZE);
    if (seq !== this.pointsSeq || key !== this.pointsAccountKey || key !== this.accountKey() || !this.plansAlive) {
      return;
    }
    if (!res.ok) {
      this.pointsLoadingMore = false;
      this.toast('积分明细加载失败，请稍后重试');
      return;
    }
    const more: BeatPointsEntry[] = BeatMembershipPoints.toEntries(res.records.items, res.records.page);
    const merged: BeatPointsEntry[] = [];
    for (let i = 0; i < this.history.length; i++) {
      merged.push(this.history[i]);
    }
    for (let i = 0; i < more.length; i++) {
      merged.push(more[i]);
    }
    this.history = merged;
    this.pointsPage = res.records.page;
    this.pointsHasNext = res.records.hasNext;
    this.pointsLoadingMore = false;
  }

  /** 签到成功后静默重拉第一页流水覆盖（不切 loading）；失败保留签到结果并记录日志 */
  private async refreshPointsAfterCheckIn(): Promise<void> {
    if (!this.store.isLogged()) {
      return;
    }
    const key: string = this.accountKey();
    const seq: number = ++this.pointsSeq;
    this.pointsLoadingMore = false;
    const res: BeatPointsOverview = await BeatMembershipPoints.fetchOverview(1, POINTS_PAGE_SIZE);
    if (seq !== this.pointsSeq || key !== this.pointsAccountKey || key !== this.accountKey() || !this.plansAlive) {
      return;
    }
    if (!res.ok) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, '签到后刷新积分流水失败：code=%{public}d msg=%{public}s',
        res.errCode, res.errMsg);
      return;
    }
    this.applyPointsOverview(res);
  }

  /** 打开积分明细：游客引导先登录且不打开弹层 */
  private openPointsDetail(): void {
    if (!this.store.isLogged()) {
      this.toast('请先登录后查看积分明细');
      return;
    }
    this.pointsShow = true;
  }

  // ==================== 积分商城（后端） ====================

  /**
   * 刷新积分商城商品：
   * - 游客不请求接口，置 guest 并清空商品；
   * - 已登录先置 loading 并清空旧商品，调用积分商城服务；响应校验请求序号、账号标识与页面存活，丢弃过期/旧账号结果；
   * - 成功置 ok 并写入商品（空数组合法，页面展示空态）；失败置 failed 并清空商品（不展示硬编码）。
   */
  private async refreshStore(): Promise<void> {
    const key: string = this.accountKey();
    this.storeAccountKey = key;
    const seq: number = ++this.storeSeq;
    if (!this.store.isLogged()) {
      this.resetRedeemState();
      this.storeState = 'guest';
      this.storeItems = [];
      return;
    }
    this.storeState = 'loading';
    this.storeItems = [];
    const res: BeatPointsStoreResult = await BeatMembershipPoints.fetchStore();
    if (seq !== this.storeSeq || key !== this.storeAccountKey || key !== this.accountKey() || !this.plansAlive) {
      return;
    }
    if (res.ok) {
      this.storeState = 'ok';
      this.storeItems = res.items;
    } else {
      this.storeState = 'failed';
      this.storeItems = [];
    }
  }

  /**
   * 静默刷新积分商城（不切加载态、不清空当前列表）：
   * 用于兑换成功后/80006 已拥有/返回页面时重新请求 GET /points/store，刷新拥有状态；
   * 成功覆盖列表，失败保留当前列表（不影响已有展示）。
   */
  private async refreshStoreSilently(): Promise<void> {
    if (!this.store.isLogged()) {
      return;
    }
    const key: string = this.accountKey();
    this.storeAccountKey = key;
    const seq: number = ++this.storeSeq;
    const res: BeatPointsStoreResult = await BeatMembershipPoints.fetchStore();
    if (seq !== this.storeSeq || key !== this.storeAccountKey || key !== this.accountKey() || !this.plansAlive) {
      return;
    }
    if (res.ok) {
      this.storeState = 'ok';
      this.storeItems = res.items;
    } else if (this.storeState !== 'ok') {
      this.storeState = 'failed';
      this.storeItems = [];
    }
  }

  // ==================== 配色 ====================

  private primary(): string {
    return BEAT_PRIMARY;
  }

  private wellBg(): string {
    return BeatTheme.isDark() ? '#262A33' : '#F1F3F9';
  }

  private primarySoft(): string {
    return BeatTheme.isDark() ? 'rgba(59,85,230,0.24)' : '#ECEFFE';
  }

  private primarySoft60(): string {
    return BeatTheme.isDark() ? 'rgba(59,85,230,0.34)' : 'rgba(236,239,254,0.6)';
  }

  private primarySoft25(): string {
    return BeatTheme.isDark() ? 'rgba(59,85,230,0.14)' : 'rgba(236,239,254,0.25)';
  }

  private amberColor(): string {
    return BeatTheme.isDark() ? '#F5B74F' : '#9A4D00';
  }

  private amberSoft(): string {
    return BeatTheme.isDark() ? 'rgba(154,77,0,0.28)' : '#FEF3C7';
  }

  private dangerColor(): string {
    return BeatTheme.isDark() ? '#F87171' : '#C82828';
  }

  private dangerSoft(): string {
    return BeatTheme.isDark() ? 'rgba(200,40,40,0.22)' : '#FEE2E2';
  }

  private dividerColor(): string {
    return BeatTheme.isDark() ? '#2C3039' : '#F0F1F5';
  }

  // ==================== 状态 ====================

  private currentState(): string {
    if (!this.logged) {
      return 'guest';
    }
    if (this.purchaseState === 'processing') {
      return 'processing';
    }
    if (this.entState === 'guest' || this.entState === 'loading' || this.entState === 'switching') {
      return 'loading';
    }
    if (this.entState === 'failed') {
      return 'entFailed';
    }
    if (this.entState === 'ok') {
      if (this.entPermanent) {
        return 'lifetime';
      }
      if (this.entActive) {
        return 'subscriber';
      }
      if (this.purchaseState === 'failed') {
        return 'failed';
      }
    }
    return 'unsubscribed';
  }

  private isLifetimeState(): boolean {
    return this.currentState() === 'lifetime';
  }

  private isMemberState(): boolean {
    const st: string = this.currentState();
    return st === 'subscriber' || st === 'lifetime';
  }

  private statusNickname(): string {
    const st: string = this.currentState();
    if (st === 'guest') {
      return '游客';
    }
    if (this.logged && this.nickname.length > 0) {
      return this.nickname;
    }
    return 'Beat 用户';
  }

  private statusBadge(): string {
    const st: string = this.currentState();
    if (st === 'guest') {
      return '未登录';
    }
    if (this.entState === 'switching') {
      return '切换中';
    }
    if (st === 'loading') {
      return '加载中';
    }
    if (st === 'entFailed') {
      return '未获取';
    }
    if (st === 'lifetime') {
      return '终身会员';
    }
    if (st === 'subscriber') {
      return '高级会员';
    }
    if (st === 'processing') {
      return '支付处理中';
    }
    return '未开通';
  }

  /** 到期日期文案：expiresAt 非法/缺失时降级为“有效期信息暂缺” */
  private expiryDateText(): string {
    const ts: number = this.entExpiresAt;
    if (ts <= 0) {
      return '有效期信息暂缺';
    }
    const d: Date = new Date(ts);
    if (isNaN(d.getTime())) {
      return '有效期信息暂缺';
    }
    return BeatMembership.ymdOf(ts);
  }

  private expiryText(): string {
    const st: string = this.currentState();
    if (st === 'guest') {
      return '可先浏览权益与价格，登录后开通绑定账号';
    }
    if (st === 'loading') {
      return '正在查询会员状态…';
    }
    if (st === 'entFailed') {
      return '会员状态获取失败，请重试';
    }
    if (st === 'subscriber') {
      return '有效期至 ' + this.expiryDateText();
    }
    if (st === 'lifetime') {
      return '已拥有终身权益 · 永久有效';
    }
    if (st === 'processing') {
      return '订单确认中，请稍候';
    }
    if (st === 'failed') {
      return '上次支付未完成，可重新发起';
    }
    return '开通高级版，解锁补贴自动计算与工资条识别';
  }

  // ==================== 套餐 ====================

  private async loadPlans(): Promise<void> {
    this.plansLoading = true;
    this.priceDegraded = false;
    let res: BeatPlansResult = new BeatPlansResult(BeatMembershipProducts.localFallbackPlans(), false, 'LOCAL');
    try {
      const hostCtx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      res = await BeatMembershipProducts.loadPlans(hostCtx);
    } catch (e) {
      // loadPlans 恒不抛错；此处极端兜底，确保商品区不空白
      res = new BeatPlansResult(BeatMembershipProducts.localFallbackPlans(), false, 'LOCAL');
    }
    if (!this.plansAlive) {
      return;
    }
    this.applyPlans(res);
  }

  private applyPlans(res: BeatPlansResult): void {
    const list: BeatPlanItem[] = res.plans;
    this.plans = list;
    this.priceDegraded = res.priceDegraded;
    this.plansLoadedAt = Date.now();
    this.nowTick = this.plansLoadedAt;
    this.plansLoading = false;
    let next: string = '';
    if (list.length > 0) {
      let selectedExists: boolean = false;
      for (let i = 0; i < list.length; i++) {
        if (list[i].id === this.selectedPlanId) {
          selectedExists = true;
          break;
        }
      }
      if (selectedExists) {
        next = this.selectedPlanId;
      } else {
        let annualExists: boolean = false;
        for (let i = 0; i < list.length; i++) {
          if (list[i].id === 'VIP_1Y') {
            annualExists = true;
            break;
          }
        }
        next = annualExists ? 'VIP_1Y' : list[0].id;
      }
    }
    this.selectedPlanId = next;
    this.syncPlansTimer();
  }

  private hasSaleCountdown(): boolean {
    for (let i = 0; i < this.plans.length; i++) {
      if (this.plans[i].saleEndAt > 0) {
        return true;
      }
    }
    return false;
  }

  private syncPlansTimer(): void {
    this.stopPlansTimer();
    if (!this.plansAlive || !this.hasSaleCountdown()) {
      return;
    }
    this.plansTimer = setInterval(() => {
      this.nowTick = Date.now();
    }, 60000);
  }

  private isPioneerPlan(plan: BeatPlanItem): boolean {
    return plan.id === 'VIP_XF';
  }

  private planDescText(plan: BeatPlanItem): string {
    if (this.isPioneerPlan(plan)) {
      const cd: string = BeatMembershipProducts.countdownText(plan, this.plansLoadedAt, this.nowTick);
      if (cd.length > 0) {
        return cd + ' · 一次买断永久有效';
      }
      return '限时30天 · 一次买断永久有效';
    }
    return plan.desc;
  }

  private selectedPlan(): BeatPlanItem {
    const list: BeatPlanItem[] = this.plans;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === this.selectedPlanId) {
        return list[i];
      }
    }
    if (list.length > 0) {
      return list[0];
    }
    return new BeatPlanItem('', '', '', '', 0, '', false);
  }

  private isPlanSelected(planId: string): boolean {
    return this.selectedPlanId === planId;
  }

  private selectPlan(planId: string): void {
    this.selectedPlanId = planId;
  }

  private planSummary(): string {
    if (this.plans.length === 0) {
      return this.plansLoading ? '套餐加载中...' : '暂无可用套餐';
    }
    const p: BeatPlanItem = this.selectedPlan();
    return p.name + ' · ' + p.duration;
  }

  private planPriceText(): string {
    if (this.plans.length === 0) {
      return this.plansLoading ? '--' : '';
    }
    return this.selectedPlan().priceText;
  }

  /** 购买功能全局开关（关闭时底部按钮显示“尚未开放”并置灰禁用） */
  private ctaLaunchOpen(): boolean {
    return BeatMembershipPurchase.isLaunchEnabled();
  }

  private ctaEnabled(): boolean {
    if (!this.ctaLaunchOpen()) {
      return false;
    }
    return this.currentState() !== 'processing';
  }

  private ctaFgColor(): string {
    if (!this.ctaLaunchOpen()) {
      return BeatTheme.isDark() ? '#A3AAB8' : '#6B7280';
    }
    return '#FFFFFF';
  }

  private ctaBgColor(): string {
    if (!this.ctaLaunchOpen()) {
      return BeatTheme.isDark() ? '#3A3F4A' : '#D8DBE2';
    }
    return this.primary();
  }

  private ctaShadowColor(): string {
    if (!this.ctaLaunchOpen()) {
      return 'rgba(0,0,0,0)';
    }
    return 'rgba(59,85,230,0.32)';
  }

  private ctaOpacity(): number {
    if (!this.ctaLaunchOpen()) {
      return 1;
    }
    return this.currentState() === 'processing' ? 0.6 : 1;
  }

  private ctaLabel(): string {
    if (!this.ctaLaunchOpen()) {
      return '尚未开放';
    }
    const st: string = this.currentState();
    if (st === 'guest') {
      return '登录后开通';
    }
    if (st === 'processing') {
      return '订单处理中...';
    }
    if (this.plans.length === 0) {
      return this.plansLoading ? '套餐加载中...' : '立即开通';
    }
    const price: string = this.selectedPlan().priceText;
    if (st === 'subscriber') {
      return '立即续购 ' + price;
    }
    if (st === 'failed') {
      return '重新支付 ' + price;
    }
    return '立即开通 ' + price;
  }

  private showUpgradeTip(): boolean {
    const p: BeatPlanItem = this.selectedPlan();
    return this.currentState() === 'subscriber' && p.isLifetime;
  }

  private showFailedBanner(): boolean {
    return this.currentState() === 'failed';
  }

  private dismissFailedBanner(): void {
    // 购买态仅由页面内流程驱动，不再读写本地会员数据
    this.purchaseState = '';
  }

  // ==================== 操作 ====================

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({
      message: msg,
      duration: 2200,
      bottom: this.safeBottom + 80
    });
  }

  /**
   * 每日签到（后端）：
   * - 游客提示先登录、不请求；
   * - checkinBusy 防重复；已签到不请求，仅提示；
   * - 成功按响应更新已签到/连续天数/可用积分（balance - frozen，允许负数），弹出签到成功窗口
   *   （积分 = dailyPoints + milestonePoints、余额 = balance、连续次数 = cycleDay），
   *   并静默重拉第一页流水覆盖（失败保留签到结果并记日志）；
   * - 失败 toast（errMsg 优先）且状态不变；恢复按钮。
   */
  private async doCheckIn(): Promise<void> {
    if (!this.store.isLogged()) {
      this.toast('请先登录后再进行每日签到');
      return;
    }
    if (this.checkinBusy) {
      return;
    }
    if (this.checkedIn) {
      this.toast('今日已签到，明天继续保持连续记录');
      return;
    }
    const key: string = this.accountKey();
    this.checkinBusy = true;
    const res: BeatPointsCheckInResult = await BeatMembershipPoints.checkIn(BeatMembership.todayYmd());
    if (!this.plansAlive) {
      return;
    }
    if (key !== this.accountKey()) {
      // 账号已切换：由账号刷新流程重置签到中状态，丢弃旧账号响应
      return;
    }
    this.checkinBusy = false;
    if (res.ok) {
      this.checkedIn = true;
      this.streakDays = res.cycleDay;
      this.availablePoints = res.balance - this.frozenPoints;
      this.checkinDialogPoints = res.dailyPoints + res.milestonePoints;
      this.checkinDialogBalance = res.balance;
      this.checkinDialogCycleDay = res.cycleDay;
      this.checkinDialogShow = true;
      this.refreshPointsAfterCheckIn();
    } else {
      const msg: string = res.errMsg.length > 0 ? res.errMsg : '签到失败，请稍后重试';
      this.toast(msg);
    }
  }

  /** 会员权益状态已知且为终身会员（权益已成功加载且为终身） */
  private isKnownLifetime(): boolean {
    return this.entState === 'ok' && this.entPermanent;
  }

  /** 皮肤商品且已拥有：仅 skinCode 非空的皮肤商品按 owned 判断；会员时长商品不受 owned 影响可重复兑换 */
  private isOwnedSkin(item: BeatStoreProduct): boolean {
    return item.skinCode.length > 0 && item.owned;
  }

  /** 按商品编码判断是否为皮肤商品（skinCode 非空） */
  private isSkinProductCode(productCode: string): boolean {
    for (let i = 0; i < this.storeItems.length; i++) {
      if (this.storeItems[i].productCode === productCode) {
        return this.storeItems[i].skinCode.length > 0;
      }
    }
    return false;
  }

  /** 皮肤兑换成功/已拥有后先行本地标记 owned=true，确保界面立即显示“已拥有”（随后仍会重新请求商城刷新） */
  private markSkinOwned(productCode: string): void {
    let changed: boolean = false;
    const next: BeatStoreProduct[] = [];
    for (let i = 0; i < this.storeItems.length; i++) {
      const src: BeatStoreProduct = this.storeItems[i];
      if (src.productCode === productCode && src.skinCode.length > 0 && !src.owned) {
        const p: BeatStoreProduct = new BeatStoreProduct();
        p.productCode = src.productCode;
        p.name = src.name;
        p.type = src.type;
        p.pointsCost = src.pointsCost;
        p.durationDays = src.durationDays;
        p.skinCode = src.skinCode;
        p.owned = true;
        p.isMembership = src.isMembership;
        next.push(p);
        changed = true;
      } else {
        next.push(src);
      }
    }
    if (changed) {
      this.storeItems = next;
    }
  }

  /**
   * 积分商城可见商品：
   * 终身会员直接隐藏全部会员时长商品（按 isMembership 过滤，后端以后新增的会员商品也不显示），
   * 仅保留皮肤等非会员商品；非终身会员展示后端返回的全部商品。
   */
  private visibleStoreItems(): BeatStoreProduct[] {
    if (!this.isKnownLifetime()) {
      return this.storeItems;
    }
    const out: BeatStoreProduct[] = [];
    for (let i = 0; i < this.storeItems.length; i++) {
      if (!this.storeItems[i].isMembership) {
        out.push(this.storeItems[i]);
      }
    }
    return out;
  }

  /** 商城卡片按钮文案（优先级：兑换中 / 已拥有皮肤 / 终身会员会员商品 / 积分不足 / 立即兑换） */
  private storeButtonLabel(item: BeatStoreProduct): string {
    if (this.redeemBusyCode === item.productCode) {
      return '兑换中...';
    }
    if (this.isOwnedSkin(item)) {
      return '已拥有';
    }
    if (item.isMembership && this.isKnownLifetime()) {
      return '终身会员无需兑换';
    }
    if (this.pointsState === 'ok' && this.availablePoints < item.pointsCost) {
      return '积分不足';
    }
    return '立即兑换';
  }

  /** 商城卡片按钮是否可用：有兑换在途、已拥有皮肤、终身会员会员商品、积分不足（仅状态已知时）均禁用；会员商品不按 owned 禁用 */
  private storeButtonEnabled(item: BeatStoreProduct): boolean {
    if (this.redeemBusyCode.length > 0) {
      return false;
    }
    if (this.isOwnedSkin(item)) {
      return false;
    }
    if (item.isMembership && this.isKnownLifetime()) {
      return false;
    }
    if (this.pointsState === 'ok' && this.availablePoints < item.pointsCost) {
      return false;
    }
    return true;
  }

  private storeButtonFg(item: BeatStoreProduct): string {
    if (this.storeButtonLabel(item) === '积分不足') {
      return this.dangerColor();
    }
    if (this.storeButtonLabel(item) === '已拥有') {
      return BeatTheme.TEXT;
    }
    return this.storeButtonEnabled(item) ? this.primary() : BeatTheme.TEXT2;
  }

  private storeButtonBg(item: BeatStoreProduct): string {
    if (this.storeButtonLabel(item) === '积分不足') {
      return this.dangerSoft();
    }
    if (this.storeButtonLabel(item) === '已拥有') {
      return this.primarySoft();
    }
    return this.storeButtonEnabled(item) ? '#FFFFFF' : this.wellBg();
  }

  private storeButtonShadowColor(item: BeatStoreProduct): string {
    return this.storeButtonEnabled(item) ? 'rgba(15,23,42,0.08)' : 'rgba(0,0,0,0)';
  }

  private storeButtonOpacity(item: BeatStoreProduct): number {
    if (this.storeButtonLabel(item) === '积分不足') {
      return 1;
    }
    if (this.storeButtonLabel(item) === '已拥有') {
      return 1;
    }
    return this.storeButtonEnabled(item) ? 1 : 0.6;
  }

  /**
   * 积分商城商品点击：
   * - 游客提示先登录后兑换商品、不打开确认弹窗；
   * - 按钮禁用（兑换在途/已拥有/终身会员/积分不足）不打开弹窗、不请求；
   * - 可兑换商品写入目标并弹出确认弹窗。
   */
  private doRedeemProduct(item: BeatStoreProduct): void {
    if (!this.store.isLogged()) {
      this.toast('请先登录后兑换商品');
      return;
    }
    if (!this.storeButtonEnabled(item)) {
      return;
    }
    this.redeemTargetCode = item.productCode;
    this.redeemTargetName = item.name;
    this.redeemTargetCost = item.pointsCost;
    this.redeemConfirmShow = true;
  }

  /** 关闭确认弹窗（取消/遮罩点击） */
  private closeRedeemConfirm(): void {
    this.redeemConfirmShow = false;
  }

  /** 确认弹窗当前可用积分文案：积分已加载显示数值，否则 “--” */
  private redeemAvailableText(): string {
    return this.pointsState === 'ok' ? this.availablePoints.toString() : '--';
  }

  /** 确认兑换：关闭弹窗并触发兑换请求 */
  private confirmRedeem(): void {
    this.closeRedeemConfirm();
    this.executeRedeem(this.redeemTargetCode, this.redeemTargetName, this.redeemTargetCost);
  }

  /** 清除当前幂等键（明确成功/业务错误后下次使用新 key） */
  private clearRedeemKey(): void {
    this.redeemKeyProductCode = '';
    this.redeemKeyValue = '';
  }

  /** 重置兑换相关状态：关闭确认弹窗、清空目标/忙状态/幂等键并递增序号作废在途响应 */
  private resetRedeemState(): void {
    this.redeemConfirmShow = false;
    this.redeemTargetCode = '';
    this.redeemTargetName = '';
    this.redeemTargetCost = 0;
    this.redeemBusyCode = '';
    this.redeemKeyProductCode = '';
    this.redeemKeyValue = '';
    this.redeemSeq++;
  }

  /**
   * 发起积分兑换（API-PTS-04）：
   * - 游客提示先登录、不请求；兑换在途时忽略（同一时刻仅允许一个请求）；
   * - 幂等键：同商品且已有键则复用（网络异常后重试），否则用 UUID 生成并保存；
   * - 响应校验页面存活/请求序号/账号标识，丢弃过期或旧账号响应（不 toast、不改数据）；
   * - 成功：清除幂等键、toast 成功提示、以返回 membership 即时更新权益、更新可用积分并刷新积分/商城/权益；
   * - 失败：网络错误保留幂等键并 toast errMsg；业务错误清除幂等键并按错误码映射提示与刷新。
   */
  private async executeRedeem(code: string, name: string, cost: number): Promise<void> {
    if (!this.store.isLogged()) {
      this.toast('请先登录后兑换商品');
      return;
    }
    if (this.redeemBusyCode.length > 0) {
      return;
    }
    let ikey: string = '';
    if (this.redeemKeyProductCode === code && this.redeemKeyValue.length > 0) {
      ikey = this.redeemKeyValue;
    } else {
      ikey = util.generateRandomUUID();
      this.redeemKeyProductCode = code;
      this.redeemKeyValue = ikey;
    }
    this.redeemBusyCode = code;
    const seq: number = ++this.redeemSeq;
    const key: string = this.accountKey();
    const res: BeatRedemptionResult = await BeatMembershipPoints.redeem(code, ikey);
    if (!this.plansAlive || seq !== this.redeemSeq || key !== this.accountKey()) {
      return;
    }
    this.redeemBusyCode = '';
    if (res.ok) {
      this.clearRedeemKey();
      // 皮肤兑换：立即标记已拥有（避免刷新前短暂显示可兑换），并重新请求商城刷新拥有状态
      if (this.isSkinProductCode(code)) {
        this.markSkinOwned(code);
      }
      this.toast('兑换成功：' + name + '，消耗 ' + cost + ' 积分');
      const mem: BeatEntitlementResult | null = res.membership;
      if (mem !== null && mem.ok) {
        this.entState = 'ok';
        this.entPermanent = mem.permanent;
        this.entActive = mem.active;
        this.entExpiresAt = mem.expiresAt;
        BeatMembershipEntitlement.notifyChanged();
      }
      this.availablePoints = res.balance - this.frozenPoints;
      hilog.info(LOG_DOMAIN, LOG_TAG,
        '积分兑换成功：productCode=%{public}s redemptionId=%{public}s balance=%{public}d',
        code, res.redemptionId, res.balance);
      // 重新请求 GET /points 与 GET /points/store，刷新余额、流水与商品拥有状态
      this.refreshPointsFirstPage();
      this.refreshStoreSilently();
      this.refreshEntitlement();
      return;
    }
    if (res.networkError) {
      // 网络异常：保留同商品幂等键以便重试，不自动重试
      const netMsg: string = res.errMsg.length > 0 ? res.errMsg : '网络异常，请稍后重试';
      this.toast(netMsg);
      hilog.warn(LOG_DOMAIN, LOG_TAG,
        '积分兑换网络异常：productCode=%{public}s code=%{public}d msg=%{public}s',
        code, res.errCode, netMsg);
      return;
    }
    // 业务错误：清除幂等键（下次使用新 key），按错误码映射提示与刷新
    this.clearRedeemKey();
    hilog.warn(LOG_DOMAIN, LOG_TAG,
      '积分兑换业务失败：productCode=%{public}s code=%{public}d msg=%{public}s',
      code, res.errCode, res.errMsg);
    if (res.errCode === 80003) {
      this.toast('可用积分不足');
      this.refreshPointsFirstPage();
      return;
    }
    if (res.errCode === 80004) {
      this.toast('商品不存在或已下架');
      this.refreshStoreSilently();
      return;
    }
    if (res.errCode === 80005) {
      this.toast('终身会员无需兑换会员');
      this.refreshEntitlement();
      return;
    }
    if (res.errCode === 80006) {
      this.toast('已拥有该皮肤');
      // 已拥有该皮肤：本地先标记已拥有并重新请求商城刷新列表
      if (this.isSkinProductCode(code)) {
        this.markSkinOwned(code);
      }
      this.refreshStoreSilently();
      return;
    }
    if (res.errCode === 10004) {
      this.toast('操作重复，请稍后重试');
      return;
    }
    const failMsg: string = res.errMsg.length > 0 ? res.errMsg : '兑换失败，请稍后重试';
    this.toast(failMsg);
  }

  private async setReminder(key: string, value: boolean): Promise<void> {
    if (key === 'remind7') {
      this.remind7 = value;
      this.data.remind7 = value;
    } else if (key === 'remind3') {
      this.remind3 = value;
      this.data.remind3 = value;
    } else {
      this.remind1 = value;
      this.data.remind1 = value;
    }
    await BeatMembership.save(this.data);
  }

  private reminderValue(key: string): boolean {
    if (key === 'remind7') {
      return this.remind7;
    }
    if (key === 'remind3') {
      return this.remind3;
    }
    return this.remind1;
  }

  /**
   * 购买主按钮：
   * 游客 → 打开账号登录引导（不触发支付）；
   * processing → 忽略（防重复）；套餐空 → 提示；
   * 开关关闭 → 仅提示暂未开放，不调用任何 IAP 接口；
   * 开关开启 → 置 processing、调用购买服务、按结果提示并刷新权益；异步结果校验页面存活。
   */
  private async onPrimaryCta(): Promise<void> {
    const st: string = this.currentState();
    if (st === 'guest') {
      this.openAccount();
      return;
    }
    if (st === 'processing' || this.purchaseState === 'processing') {
      return;
    }
    if (this.plans.length === 0) {
      this.toast(this.plansLoading ? '套餐加载中，请稍候' : '暂无可用套餐');
      return;
    }
    if (!BeatMembershipPurchase.isLaunchEnabled()) {
      this.toast('支付功能暂未开放，敬请期待');
      return;
    }
    const hostCtx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    const plan: BeatPlanItem = this.selectedPlan();
    const acc = this.store.account;
    const userId: string = acc !== null ? acc.userId : '';
    this.purchaseState = 'processing';
    const outcome: BeatPurchaseOutcome = await BeatMembershipPurchase.purchase(hostCtx, plan, userId);
    if (!this.plansAlive) {
      return;
    }
    this.applyPurchaseOutcome(outcome);
  }

  private applyPurchaseOutcome(outcome: BeatPurchaseOutcome): void {
    if (outcome.kind === 'cancelled') {
      // 用户取消支付：不改变会员状态、不提示失败，恢复原展示态
      this.purchaseState = '';
      return;
    }
    if (outcome.kind === 'disabled') {
      this.purchaseState = '';
      this.toast(outcome.message.length > 0 ? outcome.message : '支付功能暂未开放，敬请期待');
      return;
    }
    if (outcome.kind === 'delivered') {
      this.purchaseState = '';
      this.toast(outcome.message.length > 0 ? outcome.message : '会员已开通，权益已更新');
      this.refreshEntitlement();
      return;
    }
    if (outcome.kind === 'paid') {
      this.purchaseState = '';
      this.toast(outcome.message.length > 0 ? outcome.message : '订单处理中，请稍后查看会员状态');
      this.refreshEntitlement();
      return;
    }
    if (outcome.kind === 'refunded') {
      this.purchaseState = '';
      this.toast(outcome.message.length > 0 ? outcome.message : '订单已退款');
      this.refreshEntitlement();
      return;
    }
    if (outcome.kind === 'confirm_failed') {
      this.purchaseState = '';
      this.toast(outcome.message.length > 0 ? outcome.message : '支付已完成，会员状态确认中，请稍后查看会员状态');
      return;
    }
    // failed 或其他未知结果
    this.purchaseState = 'failed';
    this.toast(outcome.message.length > 0 ? outcome.message : '支付未完成，请稍后重试');
  }

  private streakPercentText(): string {
    const pct: number = Math.min(100, Math.round((this.streakDays / 30) * 100));
    return pct.toString() + '%';
  }

  private checkinRewardText(): string {
    if (this.checkinBusy) {
      return '签到中...';
    }
    if (this.checkedIn) {
      return '今日已签到';
    }
    if (this.pointsState === 'guest') {
      return '签到';
    }
    return this.isMemberState() ? '签到 +6分' : '签到 +5分';
  }

  private checkinIcon(): Resource {
    return this.checkedIn ? $r('app.media.ic_mem_calendar_check_primary')
      : $r('app.media.ic_mem_calendar_check_white');
  }

  // ==================== UI 构建 ====================

  @Builder
  headerBar() {
    Row() {
      Row() {
        Image($r('app.media.ic_mem_back'))
          .width(20)
          .height(20)
      }
      .width(36)
      .height(36)
      .borderRadius(18)
      .backgroundColor(BeatTheme.CARD)
      .justifyContent(FlexAlign.Center)
      .shadow({ radius: 6, color: 'rgba(15,23,42,0.08)', offsetY: 1 })
      .onClick(() => {
        router.back();
      })
      Text('会员中心')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
      Row() {
        Image($r('app.media.ic_mem_receipt'))
          .width(20)
          .height(20)
      }
      .width(36)
      .height(36)
      .borderRadius(18)
      .backgroundColor(BeatTheme.CARD)
      .justifyContent(FlexAlign.Center)
      .shadow({ radius: 6, color: 'rgba(15,23,42,0.08)', offsetY: 1 })
      .onClick(() => {
        this.openPointsDetail();
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.safeTop + 8, bottom: 10 })
    .border({ width: { bottom: 1 }, color: BeatTheme.BORDER })
  }

  @Builder
  bannerProcessing() {
    Row({ space: 12 }) {
      LoadingProgress()
        .width(22)
        .height(22)
        .color(this.primary())
      Column({ space: 2 }) {
        Text('订单处理中')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.primary())
        Text('正在确认支付结果，请勿重复点击提交')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.primarySoft())
    .borderRadius(16)
  }

  @Builder
  bannerFailed() {
    Row({ space: 10 }) {
      Image($r('app.media.ic_mem_error'))
        .width(22)
        .height(22)
      Column({ space: 2 }) {
        Text('支付未完成')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.dangerColor())
        Text('请稍后重试，取消支付后当前页面保持不变')
          .fontSize(12)
          .fontColor(this.dangerColor())
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text('知道了')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.dangerColor())
        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
        .borderRadius(14)
        .backgroundColor(BeatTheme.CARD)
        .shadow({ radius: 4, color: 'rgba(15,23,42,0.08)', offsetY: 1 })
        .onClick(() => {
          this.dismissFailedBanner();
        })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.dangerSoft())
    .borderRadius(16)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  statusCard() {
    Row() {
      Row({ space: 12 }) {
        if (this.logged && this.avatarUrl.length > 0) {
          Image(this.avatarUrl)
            .width(48)
            .height(48)
            .borderRadius(24)
            .autoResize(true)
            .border({ width: 2, color: 'rgba(255,255,255,0.5)' })
            .alt($r('app.media.startIcon'))
        } else {
          Row() {
            Image(this.statusAvatarIcon())
              .width(26)
              .height(26)
          }
          .width(48)
          .height(48)
          .borderRadius(24)
          .backgroundColor('rgba(255,255,255,0.2)')
          .border({ width: 2, color: 'rgba(255,255,255,0.5)' })
          .justifyContent(FlexAlign.Center)
        }
        Column({ space: 2 }) {
          Row({ space: 8 }) {
            Text(this.statusNickname())
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.statusBadge())
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.primary())
              .padding({ left: 10, right: 10, top: 2, bottom: 2 })
              .borderRadius(10)
              .backgroundColor('#FFFFFF')
          }
          Text(this.expiryText())
            .fontSize(12)
            .fontColor('rgba(255,255,255,0.92)')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.currentState() === 'entFailed') {
            Text('重试')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.primary())
              .padding({ left: 12, right: 12, top: 4, bottom: 4 })
              .borderRadius(12)
              .backgroundColor('#FFFFFF')
              .margin({ top: 4 })
              .onClick(() => {
                this.refreshEntitlement();
              })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)
      Image($r('app.media.ic_mem_medal_white'))
        .width(30)
        .height(30)
        .opacity(0.92)
    }
    .width('100%')
    .padding(16)
    .borderRadius(20)
    .linearGradient({
      angle: 90,
      colors: [[BEAT_GRAD_START, 0], [BEAT_GRAD_MID, 0.5], [BEAT_GRAD_END, 1]]
    })
    .shadow({ radius: 20, color: 'rgba(74,92,232,0.35)', offsetY: 6 })
  }

  @Builder
  lifetimeOwnedCard() {
    Row({ space: 12 }) {
      Row() {
        Image($r('app.media.ic_mem_verified'))
          .width(24)
          .height(24)
      }
      .width(44)
      .height(44)
      .borderRadius(22)
      .backgroundColor(this.primarySoft())
      .justifyContent(FlexAlign.Center)
      Column({ space: 2 }) {
        Text('已拥有终身权益')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Text('全部高级功能永久可用，无需再购买套餐或续期')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .border({ width: 1, color: 'rgba(59,85,230,0.2)' })
  }

  @Builder
  planCard(plan: BeatPlanItem) {
    Row() {
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(plan.name)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(BeatTheme.TEXT)
          if (plan.badge.length > 0) {
            Text(plan.badge)
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.isPioneerPlan(plan) ? this.amberColor() : this.primary())
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .borderRadius(10)
              .backgroundColor(this.isPioneerPlan(plan) ? this.amberSoft() : this.primarySoft())
          }
        }
        Text(this.planDescText(plan))
          .fontSize(12)
          .fontColor(this.isPioneerPlan(plan) ? this.amberColor() : BeatTheme.TEXT2)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Row() {
        Text(plan.priceText)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.primary())
        Text(' / ' + plan.duration)
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
          .margin({ bottom: 1 })
      }
      .alignItems(VerticalAlign.Bottom)
      .margin({ left: 8 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.isPlanSelected(plan.id) ? this.primarySoft60() : this.wellBg())
    .borderRadius(16)
    .border({ width: 1, color: this.isPlanSelected(plan.id) ? this.primary() : Color.Transparent })
    .onClick(() => {
      this.selectPlan(plan.id);
    })
  }

  @Builder
  plansLoadingView() {
    Row({ space: 10 }) {
      LoadingProgress()
        .width(20)
        .height(20)
        .color(this.primary())
      Text('正在获取在售套餐与价格...')
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 18, bottom: 18 })
    .backgroundColor(this.wellBg())
    .borderRadius(16)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  priceDegradedTip() {
    Row({ space: 8 }) {
      Image($r('app.media.ic_mem_info'))
        .width(16)
        .height(16)
        .margin({ top: 2 })
      Text('部分价格暂未从应用市场获取，当前展示为参考价，最终以支付页为准')
        .fontSize(12)
        .fontColor(this.amberColor())
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor(this.amberSoft())
    .borderRadius(12)
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  plansSection() {
    Column({ space: 12 }) {
      Row() {
        Text('选择会员套餐')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Text('单次购买')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
      .width('100%')
      if (this.plansLoading) {
        this.plansLoadingView()
      } else if (this.plans.length === 0) {
        Text('暂无可用套餐')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 20, bottom: 20 })
      } else {
        Column({ space: 10 }) {
          ForEach(this.plans, (plan: BeatPlanItem) => {
            this.planCard(plan)
          }, (plan: BeatPlanItem) => plan.id)
        }
        .width('100%')
      }
      if (this.priceDegraded) {
        this.priceDegradedTip()
      }
      if (this.showUpgradeTip()) {
        Row({ space: 8 }) {
          Image($r('app.media.ic_mem_info'))
            .width(16)
            .height(16)
            .margin({ top: 2 })
          Text('升级终身版时，当前月度/年度会员剩余时长不抵扣')
            .fontSize(12)
            .fontColor(this.amberColor())
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor(this.amberSoft())
        .borderRadius(12)
        .alignItems(VerticalAlign.Top)
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
    .shadow({ radius: 12, color: 'rgba(15,23,42,0.04)', offsetY: 2 })
  }

  @Builder
  benefitHeaderCell(leftText: string, midText: string, rightText: string) {
    Row() {
      Text(leftText)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT2)
        .padding({ left: 12 })
        .layoutWeight(1)
      Text(midText)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT2)
        .width(64)
        .textAlign(TextAlign.Center)
      Row() {
        Text(rightText)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.primary())
      }
      .width(80)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.primarySoft60())
    }
    .width('100%')
    .height(40)
    .backgroundColor(this.wellBg())
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  benefitRow(title: string, desc: string, freeText: string, vipText: string, vipCheck: boolean,
    rowH: number) {
    Row() {
      Column({ space: 2 }) {
        Text(title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
        Text(desc)
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding({ left: 12, right: 6 })
      Row() {
        Text(freeText)
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
      }
      .width(64)
      .justifyContent(FlexAlign.Center)
      Row() {
        if (vipCheck) {
          Image($r('app.media.ic_mem_check_circle'))
            .width(19)
            .height(19)
        } else {
          Text(vipText)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.primary())
        }
      }
      .width(80)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.primarySoft25())
    }
    .width('100%')
    .height(rowH)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  benefitsSection() {
    Column({ space: 12 }) {
      Row() {
        Text('高级版权益')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Text('免费版 vs 高级版')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.primary())
      }
      .width('100%')
      Column() {
        this.benefitHeaderCell('权益项目', '免费版', '高级版')
        Column() {
          this.benefitRow('四种补贴自动计算', '按月、按工作日、按班次、按工时', '—', '', true, 66)
        }
        .width('100%')
        .border({ width: { top: 1 }, color: this.dividerColor() })
        Column() {
          this.benefitRow('工资条图片识别与结果编辑', '智能提取明细并核对偏差', '—', '', true, 66)
        }
        .width('100%')
        .border({ width: { top: 1 }, color: this.dividerColor() })
        Column() {
          this.benefitRow('收入分类统计与对比趋势', '预计与实际工资对比趋势', '基础', '', true, 66)
        }
        .width('100%')
        .border({ width: { top: 1 }, color: this.dividerColor() })
        Column() {
          this.benefitRow('高级数据导出', '自定义时间范围与字段、年度收入汇总、工资条核对结果导出',
            '—', '', true, 84)
        }
        .width('100%')
        .border({ width: { top: 1 }, color: this.dividerColor() })
        Column() {
          this.benefitRow('每日签到基础积分加成20%', '会员每日签到可得 6 积分', '5分/天', '6分/天', false, 66)
        }
        .width('100%')
        .border({ width: { top: 1 }, color: this.dividerColor() })
      }
      .width('100%')
      .border({ width: 1, color: BeatTheme.BORDER })
      .borderRadius(14)
      .clip(true)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
    .shadow({ radius: 12, color: 'rgba(15,23,42,0.04)', offsetY: 2 })
  }

  @Builder
  milestone(dayText: string, rewardText: string, active: boolean) {
    Column({ space: 1 }) {
      Text(dayText)
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
      Text(rewardText)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(active ? this.primary() : BeatTheme.TEXT)
    }
    .layoutWeight(1)
    .padding({ top: 6, bottom: 6 })
    .borderRadius(12)
    .backgroundColor(active ? 'rgba(236,239,254,0.8)' : this.wellBg())
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  storeCard(item: BeatStoreProduct) {
    Column({ space: 10 }) {
      Column({ space: 4 }) {
        Text(item.name)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Row({ space: 6 }) {
          Text(item.pointsCost.toString() + ' 积分')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.primary())
          if (item.type === 'UI_SKIN') {
            Text('UI皮肤')
              .fontSize(12)
              .fontColor(BeatTheme.TEXT2)
          }
          if (item.isMembership && item.durationDays > 0) {
            Text(item.durationDays.toString() + ' 天')
              .fontSize(12)
              .fontColor(BeatTheme.TEXT2)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      Button(this.storeButtonLabel(item))
        .width('100%')
        .height(30)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.storeButtonFg(item))
        .backgroundColor(this.storeButtonBg(item))
        .borderRadius(15)
        .shadow({
          radius: 4,
          color: this.storeButtonShadowColor(item),
          offsetY: 1
        })
        .enabled(this.storeButtonEnabled(item))
        .opacity(this.storeButtonOpacity(item))
        .onClick(() => {
          this.doRedeemProduct(item);
        })
    }
    .width('48%')
    .padding(12)
    .backgroundColor(this.wellBg())
    .borderRadius(14)
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 10 })
  }

  @Builder
  storeSection() {
    Column({ space: 12 }) {
      Text('积分商城')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT)
        .width('100%')
      if (this.storeState === 'guest') {
        Text('登录后查看积分商城')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 16, bottom: 16 })
          .backgroundColor(this.wellBg())
          .borderRadius(14)
      } else if (this.storeState === 'loading') {
        Row({ space: 10 }) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.primary())
          Text('正在加载积分商城...')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 16, bottom: 16 })
        .backgroundColor(this.wellBg())
        .borderRadius(16)
        .alignItems(VerticalAlign.Center)
      } else if (this.storeState === 'failed') {
        Column({ space: 10 }) {
          Text('积分商城加载失败')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Text('重试')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.primary())
            .padding({ left: 18, right: 18, top: 6, bottom: 6 })
            .borderRadius(15)
            .backgroundColor(BeatTheme.CARD)
            .shadow({ radius: 4, color: 'rgba(15,23,42,0.08)', offsetY: 1 })
            .onClick(() => {
              this.refreshStore();
            })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 18, bottom: 18 })
        .backgroundColor(this.wellBg())
        .borderRadius(16)
        .alignItems(HorizontalAlign.Center)
      } else if (this.visibleStoreItems().length === 0) {
        Text('暂无可兑换商品')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 20, bottom: 20 })
      } else {
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
          ForEach(this.visibleStoreItems(), (item: BeatStoreProduct) => {
            this.storeCard(item)
          }, (item: BeatStoreProduct) => item.productCode + '-' +
            (item.skinCode.length > 0 && item.owned ? '1' : '0'))
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ top: 12 })
    .border({ width: { top: 1 }, color: this.dividerColor() })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  pointsLoadingView() {
    Row({ space: 10 }) {
      LoadingProgress()
        .width(20)
        .height(20)
        .color(this.primary())
      Text('正在查询积分数据...')
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 16, bottom: 16 })
    .backgroundColor(this.wellBg())
    .borderRadius(16)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  pointsFailedView() {
    Column({ space: 10 }) {
      Text('积分数据获取失败')
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
      Text('重试')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.primary())
        .padding({ left: 18, right: 18, top: 6, bottom: 6 })
        .borderRadius(15)
        .backgroundColor(BeatTheme.CARD)
        .shadow({ radius: 4, color: 'rgba(15,23,42,0.08)', offsetY: 1 })
        .onClick(() => {
          this.refreshPointsFirstPage();
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 18, bottom: 18 })
    .backgroundColor(this.wellBg())
    .borderRadius(16)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  pointsSection() {
    Column({ space: 12 }) {
      Row() {
        Text('我的积分')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Row({ space: 2 }) {
          Text('积分明细')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.primary())
          Image($r('app.media.ic_mem_chevron_right'))
            .width(16)
            .height(16)
        }
        .onClick(() => {
          this.openPointsDetail();
        })
      }
      .width('100%')

      if (this.pointsState === 'loading') {
        this.pointsLoadingView()
      } else if (this.pointsState === 'failed') {
        this.pointsFailedView()
      } else {
        Row() {
          Row({ space: 20 }) {
            Column({ space: 1 }) {
              Text('可用积分')
                .fontSize(12)
                .fontColor(BeatTheme.TEXT2)
              Text(this.availablePoints.toString())
                .fontSize(24)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.primary())
            }
            .alignItems(HorizontalAlign.Start)
            if (this.frozenPoints > 0 && this.pointsState !== 'guest') {
              Column({ space: 1 }) {
                Text('冻结积分')
                  .fontSize(12)
                  .fontColor(BeatTheme.TEXT2)
                Text(this.frozenPoints.toString())
                  .fontSize(18)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.amberColor())
              }
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 16 })
              .border({ width: { left: 1 }, color: BeatTheme.BORDER })
            }
          }
          .alignItems(VerticalAlign.Center)
          Blank()
          Row({ space: 5 }) {
            Image(this.checkinIcon())
              .width(17)
              .height(17)
            Text(this.checkinRewardText())
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.checkedIn ? this.primary() : '#FFFFFF')
          }
          .height(36)
          .padding({ left: 14, right: 14 })
          .borderRadius(18)
          .backgroundColor(this.checkedIn ? this.primarySoft() : this.primary())
          .shadow({
            radius: 12,
            color: this.checkedIn ? 'rgba(0,0,0,0)' : 'rgba(59,85,230,0.28)',
            offsetY: 4
          })
          .enabled(!this.checkinBusy)
          .opacity(this.checkinBusy ? 0.6 : 1)
          .onClick(() => {
            this.doCheckIn();
          })
        }
        .width('100%')
        .padding(14)
        .backgroundColor(this.wellBg())
        .borderRadius(16)

        Column({ space: 8 }) {
          Row() {
            Text('30天连续签到进度')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(BeatTheme.TEXT)
            Blank()
            Text('已连续 ' + this.streakDays.toString() + ' / 30 天')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.primary())
          }
          .width('100%')
          Row() {
            Row()
              .width(this.streakPercentText())
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.primary())
          }
          .width('100%')
          .height(8)
          .borderRadius(4)
          .backgroundColor(this.wellBg())
          .clip(true)
          Row({ space: 8 }) {
            this.milestone('第7天', '另加 10 分', this.streakDays >= 7)
            this.milestone('第15天', '另加 20 分', this.streakDays >= 15)
            this.milestone('第30天', '另加 30 分', this.streakDays >= 30)
          }
          .width('100%')
          Text('每天签到得5分（会员6分）；购买会员每实付1元得20积分')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
        }
        .width('100%')
      }
      this.storeSection()
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
    .shadow({ radius: 12, color: 'rgba(15,23,42,0.04)', offsetY: 2 })
  }

  @Builder
  reminderRow(label: string, key: string, showDivider: boolean) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontColor(BeatTheme.TEXT)
      Blank()
      Toggle({ type: ToggleType.Switch, isOn: this.reminderValue(key) })
        .selectedColor(this.primary())
        .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: '#FFFFFF' })
        .onChange((v: boolean) => {
          this.setReminder(key, v);
        })
    }
    .width('100%')
    .height(44)
    .border({ width: showDivider ? { top: 1 } : { top: 0 }, color: this.dividerColor() })
  }

  @Builder
  remindersSection() {
    Column({ space: 4 }) {
      Column({ space: 2 }) {
        Text('到期提醒')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Text('开启后将在会员到期前发送站内与通知提醒')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ bottom: 4 })
      this.reminderRow('到期前 7 天提醒', 'remind7', false)
      this.reminderRow('到期前 3 天提醒', 'remind3', true)
      this.reminderRow('到期前 1 天提醒', 'remind1', true)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
    .shadow({ radius: 12, color: 'rgba(15,23,42,0.04)', offsetY: 2 })
  }

  @Builder
  noticeItem(text: string) {
    Row({ space: 8 }) {
      Text('•')
        .fontSize(12)
        .fontColor(BeatTheme.TEXT2)
      Text(text)
        .fontSize(12)
        .lineHeight(18)
        .fontColor(BeatTheme.TEXT2)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  noticeSection() {
    Column({ space: 8 }) {
      Text('购买须知')
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
      this.noticeItem('本服务为单次手动购买，到期不默认扣款，可按需手动续购。')
      this.noticeItem('会员权益与当前 Beat 账号绑定，登录同一账号即可同步权益。')
      this.noticeItem('最终实付价格以支付页显示为准，积分将在订单确认后发放。')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
    .shadow({ radius: 12, color: 'rgba(15,23,42,0.04)', offsetY: 2 })
  }

  @Builder
  bottomBar() {
    Row({ space: 16 }) {
      Column({ space: 1 }) {
        Text(this.planSummary())
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
        Text(this.planPriceText())
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.primary())
      }
      .alignItems(HorizontalAlign.Start)
      Button(this.ctaLabel())
        .layoutWeight(1)
        .constraintSize({ maxWidth: 230 })
        .height(46)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ctaFgColor())
        .backgroundColor(this.ctaBgColor())
        .borderRadius(23)
        .enabled(this.ctaEnabled())
        .opacity(this.ctaOpacity())
        .shadow({ radius: 14, color: this.ctaShadowColor(), offsetY: 4 })
        .onClick(() => {
          this.onPrimaryCta();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: this.safeBottom + 12 })
    .backgroundColor(BeatTheme.CARD)
    .border({ width: { top: 1 }, color: BeatTheme.BORDER })
    .shadow({ radius: 20, color: 'rgba(15,23,42,0.06)', offsetY: -4 })
  }

  @Builder
  pointsDetailRow(entry: BeatPointsEntry, showDivider: boolean) {
    Row() {
      Column({ space: 2 }) {
        Text(entry.title)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
        Text(entry.timeText)
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (entry.frozen) {
        Text(entry.delta.toString() + ' (冻结)')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.amberColor())
      } else {
        Text((entry.delta >= 0 ? '+' : '') + entry.delta.toString())
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(entry.delta >= 0 ? this.primary() : BeatTheme.TEXT)
      }
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .border({ width: showDivider ? { top: 1 } : { top: 0 }, color: this.dividerColor() })
  }

  @Builder
  pointsModal() {
    Column() {
      Column({ space: 8 }) {
        Row() {
          Text('积分明细')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(BeatTheme.TEXT)
          Blank()
          Row() {
            Image($r('app.media.ic_mem_close'))
              .width(18)
              .height(18)
          }
          .width(32)
          .height(32)
          .borderRadius(16)
          .backgroundColor(this.wellBg())
          .justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.pointsShow = false;
          })
        }
        .width('100%')
        if (this.history.length === 0) {
          Text('暂无积分明细')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 32, bottom: 32 })
        } else {
          Scroll() {
            Column() {
              ForEach(this.history, (entry: BeatPointsEntry, idx: number) => {
                this.pointsDetailRow(entry, idx > 0)
              }, (entry: BeatPointsEntry) => entry.id)
            }
            .width('100%')
          }
          .width('100%')
          .constraintSize({ maxHeight: 320 })
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          if (this.pointsHasNext) {
            Button(this.pointsLoadingMore ? '加载中...' : '加载更多')
              .width('100%')
              .height(38)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.primary())
              .backgroundColor(this.wellBg())
              .borderRadius(19)
              .enabled(!this.pointsLoadingMore)
              .opacity(this.pointsLoadingMore ? 0.6 : 1)
              .margin({ top: 10 })
              .onClick(() => {
                this.loadMorePoints();
              })
          }
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: this.safeBottom + 20 })
      .backgroundColor(BeatTheme.CARD)
      .borderRadius({ topLeft: 24, topRight: 24 })
      .constraintSize({ maxWidth: BeatBreakpoint.dialogMax() })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(0,0,0,0.4)')
    .onClick(() => {
      this.pointsShow = false;
    })
  }

  @Builder
  redeemConfirmOverlay() {
    Column() {
      Column({ space: 14 }) {
        Text('确认兑换')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
          .width('100%')
          .textAlign(TextAlign.Center)
        Text(this.redeemTargetName)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
          .width('100%')
          .textAlign(TextAlign.Center)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Column({ space: 6 }) {
          Text('消耗积分：' + this.redeemTargetCost.toString() + ' 积分')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT)
            .width('100%')
          Text('当前可用积分：' + this.redeemAvailableText())
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
        }
        .width('100%')
        .padding(12)
        .backgroundColor(this.wellBg())
        .borderRadius(12)
        .alignItems(HorizontalAlign.Start)
        Row({ space: 12 }) {
          Button('取消')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(BeatTheme.TEXT)
            .backgroundColor(this.wellBg())
            .borderRadius(21)
            .onClick(() => {
              this.closeRedeemConfirm();
            })
          Button('确认兑换')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor(this.primary())
            .borderRadius(21)
            .onClick(() => {
              this.confirmRedeem();
            })
        }
        .width('100%')
      }
      .width('84%')
      .constraintSize({ maxWidth: 340 })
      .padding(20)
      .backgroundColor(BeatTheme.CARD)
      .borderRadius(20)
      .onClick(() => {
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('rgba(0,0,0,0.45)')
    .onClick(() => {
      this.closeRedeemConfirm();
    })
  }

  build() {
    Stack() {
      Column() {
        this.headerBar()
        Scroll() {
          Row() {
            Column({ space: 14 }) {
              if (this.currentState() === 'processing') {
                this.bannerProcessing()
              }
              if (this.showFailedBanner()) {
                this.bannerFailed()
              }
              this.statusCard()
              if (this.isLifetimeState()) {
                this.lifetimeOwnedCard()
              } else {
                this.plansSection()
              }
              this.benefitsSection()
              this.pointsSection()
              if (!this.isLifetimeState()) {
                this.remindersSection()
              }
              this.noticeSection()
            }
            .width('100%')
            .padding({
              left: 16,
              right: 16,
              top: 8,
              bottom: this.isLifetimeState() ? 28 : 12
            })
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .constraintSize({ maxWidth: BeatBreakpoint.contentMaxOf(this.beatBp) })
        if (!this.isLifetimeState()) {
          this.bottomBar()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(BeatTheme.BG)
      .constraintSize({ maxWidth: BeatBreakpoint.contentMaxOf(this.beatBp) })

      if (this.pointsShow) {
        this.pointsModal()
      }

      if (this.redeemConfirmShow) {
        this.redeemConfirmOverlay()
      }

      // 签到成功窗口（位于最上层）
      if (this.checkinDialogShow) {
        CheckInSuccessDialog({
          points: this.checkinDialogPoints,
          balance: this.checkinDialogBalance,
          cycleDay: this.checkinDialogCycleDay,
          onConfirm: () => {
            this.checkinDialogShow = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BeatTheme.BG)
    .bindSheet($$this.accountShow, this.accountBuilder(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: true,
      backgroundColor: BeatTheme.CARD
    })
  }
}
