/**
 * 主入口：初始化（BeatStore / BeatHoliday）、隐私政策弹窗（PRV-001）、
 * 顶部栏（通知铃铛）、五页 Tabs（计时 / 日历 / 统计 / 工具 / 我的）懒加载 +
 * 沉浸光感胶囊底部页签栏（系统沉浸式材质 + 安全区适配）、欢迎页全屏覆盖、新手引导、
 * 通知中心 Sheet、Toast 与激励词弹层
 */
import { window, uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';
import { BeatHoliday } from '../service/BeatHoliday';
import { BeatMotiv } from '../service/BeatMotiv';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatBreakpoint } from '../utils/BeatBreakpoint';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatNotification } from '../model/BeatModels';
import { BeatAutoCheckInOutcome, BeatPointsCheckInResult } from '../model/BeatMembership';
import { BeatAuthApi } from '../api/BeatAuthApi';
import { BeatApiConfig } from '../api/BeatApiConfig';
import { BeatSync } from '../service/BeatSync';
import { BeatSessionVerify } from '../service/BeatSessionVerify';
import { BeatTimerSync } from '../service/BeatTimerSync';
import { BeatMigration } from '../service/BeatMigration';
import { BeatPomo } from '../service/BeatPomo';
import { BeatPomoRing } from '../service/BeatPomoRing';
import { BeatFxService } from '../service/BeatFxService';
import { BeatMembershipEntitlement } from '../service/BeatMembershipEntitlement';
import { BeatCityService } from '../service/BeatCityService';
import { BeatHolidayService } from '../service/BeatHolidayService';
import { BeatMembershipPoints } from '../service/BeatMembershipPoints';
import { CheckInSuccessDialog } from './CheckInSuccessDialog';
import { TimerTab } from './TimerTab';
import { CalendarTab } from './CalendarTab';
import { StatsTab } from './StatsTab';
import { ToolsTab } from './ToolsTab';
import { MineTab } from './MineTab';

const GUIDE_STEPS: string[] = [
  '第一步：在「计时」页开始计时，支持暂停、分段计时与结束结算，也可手动补录。',
  '第二步：在「日历」页查看排班与节假日，编辑/复制/删除工时记录。',
  '第三步：「统计」页查看收入与存钱目标，「工具」箱提供加班费等 5 个实用计算器。'
];

const DOMAIN = 0x0000;
const TAG = 'beat';
/** 底部安全区避让下限（vp）：UX 规范要求导航条底部避让不小于 28vp */
const MIN_SAFE_BOTTOM_VP: number = 28;

/**
 * 底部页签栏样式适配：
 * - API 26+ 使用沉浸光感悬浮胶囊页签栏（barFloatingStyle + uiMaterial 系统材质）；
 * - 低版本系统不支持上述 API，降级为普通底部页签栏（纯色背景），避免直接访问
 *   uiMaterial.ImmersiveStyle / barFloatingStyle 导致启动闪退。
 */
class TabsFloatingModifier implements AttributeModifier<TabsAttribute> {
  private supported: boolean = false;
  private margin: number = 0;
  private fallbackBg: string = '#FFFFFF';

  constructor(supported: boolean, margin: number, fallbackBg: string) {
    this.supported = supported;
    this.margin = margin;
    this.fallbackBg = fallbackBg;
  }

  applyNormalAttribute(instance: TabsAttribute): void {
    if (!this.supported) {
      instance.barBackgroundColor(this.fallbackBg);
      return;
    }
    instance.barBackgroundColor(Color.Transparent);
    instance.barFloatingStyle({
      barBottomMargin: this.margin,
      barWidth: { mediumBarWidth: 560, largeBarWidth: 600 },
      systemMaterial: new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.REGULAR,
        applyShadow: true,
        interactive: true
      })
    });
  }
}

@Entry
@Component
struct Index {
  @State inited: boolean = false;
  @State tabIdx: number = 0;
  @State motivText: string = '';
  @State motivShow: boolean = false;
  @State @Watch('onOverlayVisibilityChange') welcomeShow: boolean = false;
  @State welcomeQuote: string = '';
  @State @Watch('onOverlayVisibilityChange') guideStep: number = 0;
  /** 签到成功窗口展示状态与展示数据 */
  @State checkinShow: boolean = false;
  @State checkinPoints: number = 0;
  @State checkinBalance: number = 0;
  @State checkinCycleDay: number = 0;
  /** 欢迎页/新手引导展示期间签到成功：暂存待展示 */
  @State checkinPending: boolean = false;
  private pendingCheckinPoints: number = 0;
  private pendingCheckinBalance: number = 0;
  private pendingCheckinCycleDay: number = 0;
  @State notifShow: boolean = false;
  @State notifList: BeatNotification[] = [];
  @State unread: number = 0;
  @State logged: boolean = false;
  @State accountNickname: string = '';
  @State loadedTabs: boolean[] = [true, false, false, false, false];
  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  @StorageLink('beatSafeTop') safeTop: number = 0;
  @StorageLink('beatSafeBottom') safeBottom: number = 0;
  @StorageLink('beatSafeBottomPx') @Watch('onSafeBottomPxChange') safeBottomPx: number = 0;
  /** 提醒通知点击拉起（TMR-024/025）：点击后立即校验会话状态 */
  @StorageLink('beatReminderClick') @Watch('onReminderClick') reminderClick: number = 0;
  /** 深色生效值：翻转时通过 if/else 分支重建主题化区域，重新读取 BeatTheme 调色板 */
  @StorageLink('beatDark') darkTheme: boolean = false;
  /** 窗口宽度断点（0=sm / 1=md / 2=lg）：折叠屏展开态触发限宽与双栏布局 */
  @StorageLink('beatBp') beatBp: number = 0;
  private reminderClickHandled: number = 0;

  private tabsController: TabsController = new TabsController();
  private store: BeatStore = BeatStore.getInstance();

  /** 主内容最大宽度（sm 不限宽，随窗口铺满，保持原手机布局） */
  private contentMaxWidth(): number {
    return BeatBreakpoint.contentMaxOf(this.beatBp);
  }

  /** 悬浮页签栏距底部避让高度：直板手机紧贴规范下限（30vp，≥28vp），大屏/折叠屏稍作抬高 */
  private barBottomMargin(): number {
    return this.safeBottom + (this.beatBp === 0 ? 30 : 36);
  }

  /** 页签栏动态样式：仅 API 26+ 启用沉浸光感悬浮样式，低版本降级为普通页签栏 */
  private tabsFloatingModifier(): TabsFloatingModifier {
    return new TabsFloatingModifier(deviceInfo.sdkApiVersion >= 26, this.barBottomMargin(), BeatTheme.CARD);
  }

  aboutToAppear(): void {
    this.syncSafeBottom();
    this.setupDarkListener();
    this.init();
  }

  onSafeBottomPxChange(): void {
    this.syncSafeBottom();
  }

  /** 用当前窗口的 UIContext.px2vp 换算底部避让 px，避免折叠屏内外屏密度差异导致换算偏小；并夹紧下限 28vp */
  private syncSafeBottom(): void {
    if (this.safeBottomPx > 0) {
      let vp: number = this.getUIContext().px2vp(this.safeBottomPx);
      if (!Number.isFinite(vp) || vp < MIN_SAFE_BOTTOM_VP) {
        vp = MIN_SAFE_BOTTOM_VP;
      }
      AppStorage.setOrCreate('beatSafeBottom', vp);
      hilog.info(DOMAIN, TAG, 'safeBottom sync px=%{public}d vp=%{public}s', this.safeBottomPx, String(vp));
    }
  }

  /** 监听系统深浅色变化，全量刷新界面与系统栏（应用内强制开优先于系统）。
   * 真机日志证实（Mate 80 / HarmonyOS 6）：运行期 mediaquery prefers-color-scheme 的
   * change 回调返回滞后旧值（窗口级配置不随系统刷新），曾把 onConfigurationUpdate
   * 已正确应用的深色回退成浅色；而 EntryAbility.onConfigurationUpdate 两次取值均正确。
   * 故：初始值优先取 EntryAbility 以 Ability 级 config 预写的 beatSysDark
   * （卸载重装后系统已深色时，窗口级 mediaquery 初值为滞后浅色，不可信）；
   * 未预写时回退 mediaquery（窗口刚创建时正确）；
   * 运行期唯一驱动为 onConfigurationUpdate（同步更新 beatSysDark），不再订阅 change。 */
  private setupDarkListener(): void {
    let sysDark: boolean | undefined = AppStorage.get<boolean>('beatSysDark');
    if (sysDark === undefined) {
      sysDark = this.getUIContext().getMediaQuery()
        .matchMediaSync('(prefers-color-scheme: dark)').matches;
      hilog.info(DOMAIN, TAG, 'launch sysDark=%{public}s (mediaquery)', String(sysDark));
    } else {
      hilog.info(DOMAIN, TAG, 'launch sysDark=%{public}s (ability config)', String(sysDark));
    }
    AppStorage.setOrCreate('beatSysDark', sysDark);
    this.applyTheme(sysDark);
  }

  /** 生效深色 = 跟随系统开时取系统深浅色（beatSysDark），否则取应用内深色模式开关。
   * 生效值未变化时跳过（避免无谓全量重渲染） */
  private applyTheme(sysDark: boolean): void {
    const s = this.store.settings;
    const dark: boolean = s.followSystemDark ? sysDark : s.darkMode;
    if (BeatTheme.isDark() === dark) {
      return;
    }
    BeatTheme.applyDark(dark);
    this.store.bumpVersion();
    this.updateSystemBar(dark);
  }

  /** 沉浸式系统栏：内容全屏延伸，状态栏/导航条透明，内容色随深浅色切换 */
  private updateSystemBar(dark: boolean): void {
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: dark ? '#FFFFFF' : '#1F2329',
        navigationBarColor: '#00000000',
        navigationBarContentColor: dark ? '#FFFFFF' : '#1F2329'
      });
    }).catch(() => {
    });
  }

  private async init(): Promise<void> {
    await BeatApiConfig.init(getContext(this));
    await BeatStore.init(getContext(this));
    await BeatHoliday.init(getContext(this));
    // 恢复持久化主题：应用内强制深色优先，否则跟随系统（设置已在 init 中加载）
    const sd: boolean | undefined = AppStorage.get<boolean>('beatSysDark');
    this.applyTheme(sd === true);
    this.onVersionChange();
    // 隐私同意由应用市场隐私托管承担，直接进入启动流程（欢迎页 / 引导 / 静默登录）
    await this.postPrivacyInit();
    // 番茄钟（TOOL-020a）：启动即恢复计时与状态栏秒级通知，无需先打开工具面板；
    // 响铃播放器注入上下文（完成响铃读取 rawfile 音频）
    BeatPomoRing.init(getContext(this));
    BeatPomo.getInstance().ensureRestored();
    this.inited = true;
    this.preloadTabs();
    this.handleReminderClick();
  }

  /** 分帧预加载其余页签：避免首次切换时整页构建带来的卡顿与延迟感 */
  private preloadTabs(): void {
    for (let i = 1; i < 5; i++) {
      const idx: number = i;
      setTimeout(() => {
        this.loadedTabs[idx] = true;
      }, 120 + idx * 120);
    }
  }

  /** 提醒通知点击后的会话校验（TMR-024/025） */
  onReminderClick(): void {
    this.handleReminderClick();
  }

  private async handleReminderClick(): Promise<void> {
    if (this.reminderClick <= this.reminderClickHandled) {
      return;
    }
    this.reminderClickHandled = this.reminderClick;
    const ended: boolean = await BeatSessionVerify.verifyEndedElsewhere();
    if (ended) {
      // 通知 TimerTab 停止本地计时界面
      const n: number | undefined = AppStorage.get<number>('beatSessionEnded');
      AppStorage.setOrCreate('beatSessionEnded', (n === undefined ? 0 : n) + 1);
      this.toast('该计时已在其他设备结束');
      this.onVersionChange();
    }
  }

  /** 启动流程（欢迎页仅首次启动显示 / 引导） */
  private async postPrivacyInit(): Promise<void> {
    this.welcomeQuote = BeatMotiv.randItem(BeatMotiv.WELCOME_QUOTES);
    if (!this.store.welcomed) {
      this.welcomeShow = true;
      await this.store.setWelcomed(true);
    }
    if (!this.store.onboarded) {
      this.guideStep = 1;
      await this.store.setOnboarded(true);
    }
    // AUTH-005/007：启动静默登录（Refresh Token 续期恢复登录态）
    const restored: boolean = await BeatAuthApi.restoreOnLaunch();
    if (restored) {
      this.onVersionChange();
    }
    // 账号归属隔离：本地数据归属与当前账号不一致时暂停云同步并明确提示用户处理
    if (this.store.hasOwnerMismatch()) {
      hilog.info(DOMAIN, TAG,
        '启动归属冲突：accountId=%{public}s dataOwnerId=%{public}s reason=ACCOUNT_OWNER_MISMATCH',
        this.store.getCurrentAccountId(), this.store.getLocalDataOwnerId());
      await this.store.pushNotification('云同步已暂停',
        '本机数据归属原账号，与当前登录账号不一致。请前往「我的-管理账号」选择保留原账号数据、清除本机数据或迁移数据。');
      this.toast('本机数据归属不一致，云同步已暂停');
    }
    // 云同步：注册入队回调并触发一轮推送（未登录/未同意/归属冲突时循环自然退出）
    BeatSync.init();
    BeatSync.scheduleNow();
    // 计时待补报队列：启动时补报一次（未登录/未同意/无待补报时循环自然退出）
    BeatTimerSync.flush(null).catch((e: object) => {
      hilog.error(DOMAIN, TAG, 'timer op replay failed: %{public}s', JSON.stringify(e));
    });
    // 游客数据迁移：启动时静默恢复未完成的迁移任务（MIG-011，未登录/无状态时自然跳过）
    BeatMigration.resumeSilently();
    // 汇率表启动预取（TOOL-017a）：后台静默刷新过期缓存，不阻塞启动、失败静默沿用缓存
    BeatFxService.prefetch();
    // 城市参考数据启动预取（CFG-002 / TOOL-028）：需登录，过期才请求，失败静默沿用缓存/内置基准
    BeatCityService.prefetch();
    // 节假日数据启动预取（API-CFG-01）：免登录游客可用，按年缓存 + 24h 窗口重校验，
    // 失败静默沿用内置 rawfile/holidays.json，不阻塞启动（fire-and-forget）
    BeatHolidayService.prefetch();
    // 每日首次启动自动签到（已登录且静默登录恢复后；异步执行不阻塞启动）
    this.runAutoCheckIn().catch((e: object) => {
      hilog.error(DOMAIN, TAG, 'auto checkin failed: %{public}s', JSON.stringify(e));
    });
  }

  onVersionChange(): void {
    const list: BeatNotification[] = [];
    this.store.notifications.forEach((n: BeatNotification) => {
      list.push(n);
    });
    // 通知中心：最新通知排在最顶端，依次往下
    list.sort((a: BeatNotification, b: BeatNotification): number => {
      if (b.time !== a.time) {
        return b.time - a.time;
      }
      return b.id - a.id;
    });
    this.notifList = list;
    this.unread = this.store.unreadCount();
    this.logged = this.store.isLogged();
    const acc = this.store.account;
    if (acc !== null) {
      this.accountNickname = acc.nickname;
    } else {
      this.accountNickname = '';
    }
  }

  /** 系统级 Toast：渲染在系统窗口层，永远位于 Sheet/弹窗之上 */
  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({
      message: msg,
      duration: 2200,
      bottom: this.safeBottom + 92
    });
  }

  /** 冷启动自动签到：成功立即展示或暂存待展示；失败 toast；已签到/跳过无动作 */
  private async runAutoCheckIn(): Promise<void> {
    const outcome: BeatAutoCheckInOutcome = await BeatMembershipPoints.autoCheckInOnLaunch();
    if (outcome.kind === 'done' && outcome.checkin !== null) {
      const res: BeatPointsCheckInResult = outcome.checkin;
      this.pendingCheckinPoints = res.dailyPoints + res.milestonePoints;
      this.pendingCheckinBalance = res.balance;
      this.pendingCheckinCycleDay = res.cycleDay;
      if (this.welcomeShow || this.guideStep > 0) {
        this.checkinPending = true;
      } else {
        this.showCheckinDialog();
      }
      return;
    }
    if (outcome.kind === 'failed') {
      this.toast(outcome.message.length > 0 ? outcome.message : '自动签到失败，请稍后重试');
    }
  }

  /** 用待展示数据展示签到成功窗口 */
  private showCheckinDialog(): void {
    this.checkinPoints = this.pendingCheckinPoints;
    this.checkinBalance = this.pendingCheckinBalance;
    this.checkinCycleDay = this.pendingCheckinCycleDay;
    this.checkinPending = false;
    this.checkinShow = true;
  }

  /** 欢迎页/新手引导关闭后：若存在待展示签到成功窗口且无覆盖层则弹出（仅一次） */
  /** 欢迎页/引导任意方式关闭（按钮、遮罩、手势/返回）后补弹待展示的签到窗口 */
  onOverlayVisibilityChange(): void {
    this.maybeShowPendingCheckin();
  }

  private maybeShowPendingCheckin(): void {
    if (this.checkinPending && !this.welcomeShow && this.guideStep === 0) {
      this.showCheckinDialog();
    }
  }

  private async showMotivation(): Promise<void> {
    if (!this.store.settings.motivation) {
      return;
    }
    const q: string = await BeatMotiv.pickMotiv(this.store.settings);
    if (q.length > 0) {
      this.motivText = q;
      this.motivShow = true;
    }
  }

  private async markAllRead(): Promise<void> {
    await this.store.markAllNotificationsRead();
    this.onVersionChange();
    this.toast('已全部标记为已读');
  }

  /** 左滑操作：单条标记已读（已读时置灰不可点） */
  private async markNotifRead(n: BeatNotification): Promise<void> {
    await this.store.markNotificationRead(n.id);
    this.onVersionChange();
  }

  /** 左滑操作：删除单条通知 */
  private async removeNotif(n: BeatNotification): Promise<void> {
    await this.store.removeNotification(n.id);
    this.onVersionChange();
    this.toast('通知已删除');
  }

  private fmtNotifTime(t: number): string {
    const d: Date = new Date(t);
    return BeatFmt.fmtYmd(d) + ' ' + BeatFmt.fmtClock(t);
  }

  /** 底部胶囊导航项（作为 Tabs 原生页签，选中态由 tabIdx 驱动） */
  @Builder
  navTab(icon: Resource, label: string, idx: number) {
    // 外层占满页签热区并垂直居中，内层固定高度避免高亮胶囊被页签栏顶部裁切
    Column() {
      Column({ space: 2 }) {
        Image(icon)
          .width(22)
          .height(22)
        Text(label)
          .fontSize(11)
          .fontColor(this.tabIdx === idx ? BeatTheme.PRIMARY : BeatTheme.TEXT2)
          .fontWeight(this.tabIdx === idx ? FontWeight.Medium : FontWeight.Normal)
      }
      .justifyContent(FlexAlign.Center)
      .width('100%')
      .height(40)
      .borderRadius(20)
      .backgroundColor(this.tabIdx === idx ? BeatTheme.PRIMARY_SOFT : Color.Transparent)
    }
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
    .padding({ left: 3, right: 3 })
  }

  @Builder
  welcomeBuilder() {
    Column({ space: 16 }) {
      Blank()
      Image($r('app.media.ic_emoji_money'))
        .width(64)
        .height(64)
      Text('bate计薪')
        .fontSize(30)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      Text('计时 · 计薪 · 目标，每一分钟都算数')
        .fontSize(14)
        .fontColor('rgba(255,255,255,0.85)')
      Text('“' + this.welcomeQuote + '”')
        .fontSize(15)
        .fontColor('#FFFFFF')
        .padding({ left: 32, right: 32 })
        .textAlign(TextAlign.Center)
      Blank()
      Column({ space: 12 }) {
        Button('开始使用')
          .width('70%')
          .height(48)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor('#FFFFFF')
          .borderRadius(24)
          // 折叠屏展开态：按钮限宽居中，保持适合点击的宽度
          .constraintSize({ maxWidth: BeatBreakpoint.dialogMax() })
          .onClick(() => {
            this.welcomeShow = false;
            this.maybeShowPendingCheckin();
          })
        Text('游客模式 · 数据仅保存在本机')
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.7)')
      }
      .padding({ bottom: this.safeBottom + 20 })
    }
    .width('100%')
    .height('100%')
    .linearGradient({
      angle: 135,
      colors: [['#4F6EF7', 0], ['#7C5CF5', 1]]
    })
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  notifBuilder() {
    // 折叠屏展开态：内容列限宽居中，避免正文行宽过长
    Column() {
    Column({ space: 12 }) {
      Row() {
        Text('通知中心')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        if (this.unread > 0) {
          Button('全部已读')
            .fontSize(13)
            .height(30)
            .padding({ left: 12, right: 12 })
            .fontColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.PRIMARY_SOFT)
            .borderRadius(15)
            .margin({ right: 36 })
            .onClick(() => {
              this.markAllRead();
            })
        }
      }
      .width('100%')

      if (this.notifList.length === 0) {
        Column({ space: 8 }) {
          Image($r('app.media.ic_emoji_bell'))
            .width(36)
            .height(36)
          Text('暂无通知')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
        }
        .width('100%')
        .padding({ top: 40, bottom: 40 })
      } else {
        List({ space: 10 }) {
          ForEach(this.notifList, (n: BeatNotification) => {
            ListItem() {
              Row({ space: 10 }) {
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    if (!n.read) {
                      Circle()
                        .width(7)
                        .height(7)
                        .backgroundColor(BeatTheme.RED)
                        .margin({ top: 6 })
                    }
                    Text(n.title)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(BeatTheme.TEXT)
                    Blank()
                    Text(this.fmtNotifTime(n.time))
                      .fontSize(11)
                      .fontColor(BeatTheme.TEXT2)
                  }
                  .width('100%')
                  Text(n.body)
                    .fontSize(13)
                    .fontColor(BeatTheme.TEXT2)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')
              .padding(12)
              .backgroundColor(BeatTheme.BG)
              .borderRadius(12)
            }
            // 左滑划出「标为已读 / 删除」操作区（end：向左滑时从右侧划出）
            .swipeAction({
              end: (): void => {
                this.notifSwipeEnd(n);
              },
              edgeEffect: SwipeEdgeEffect.Spring
            })
          }, (n: BeatNotification) => n.id.toString() + '-' + (n.read ? '1' : '0'))
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: this.safeBottom + 24 })
    .constraintSize({ maxWidth: BeatBreakpoint.sheetMax() })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(BeatTheme.CARD)
  }

  /** 通知条目左滑划出的操作按钮：标为已读 / 删除 */
  @Builder
  notifSwipeEnd(n: BeatNotification) {
    Row({ space: 8 }) {
      Button(n.read ? '已读' : '标为已读')
        .fontSize(13)
        .height('100%')
        .padding({ left: 14, right: 14 })
        .fontColor(n.read ? BeatTheme.TEXT2 : BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(12)
        .enabled(!n.read)
        .opacity(n.read ? 0.55 : 1)
        .onClick(() => {
          this.markNotifRead(n);
        })
      Button('删除')
        .fontSize(13)
        .height('100%')
        .padding({ left: 14, right: 14 })
        .fontColor(Color.White)
        .backgroundColor(BeatTheme.RED)
        .borderRadius(12)
        .onClick(() => {
          this.removeNotif(n);
        })
    }
    .height('100%')
  }

  /** 顶部栏（沉浸式：避开状态栏安全区）；深色翻转时经 if/else 分支重建刷新配色 */
  @Builder
  topBar() {
    Row({ space: 14 }) {
      Column({ space: 1 }) {
      Text('Beat计薪')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Text(this.logged ? '已登录 · ' + this.accountNickname : '游客模式 · 本地记录')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
      }
      .alignItems(HorizontalAlign.Start)
      Blank()
      Badge({
        count: this.unread,
        maxCount: 99,
        position: BadgePosition.RightTop,
        style: { badgeSize: 14, badgeColor: BeatTheme.RED, color: '#FFFFFF' }
      }) {
        Image($r('app.media.ic_emoji_bell'))
          .width(22)
          .height(22)
          .onClick(() => {
            this.onVersionChange();
            this.notifShow = true;
          })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: this.safeTop + 10, bottom: 8 })
  }

  build() {
    Stack() {
      // ===== 主内容（全高，延伸到导航条后面，实现玻璃模糊） =====
      Column() {
        // 顶部栏（沉浸式：避开状态栏安全区）
        if (this.darkTheme) {
          this.topBar()
        } else {
          this.topBar()
        }

        if (this.inited) {
          Tabs({ barPosition: BarPosition.End, controller: this.tabsController }) {
            TabContent() {
              if (this.loadedTabs[0]) {
                TimerTab({
                  onToast: (msg: string) => {
                    this.toast(msg);
                  },
                  onMotivation: () => {
                    this.showMotivation();
                  }
                })
              }
            }
            .tabBar(this.navTab($r('app.media.ic_emoji_timer'), '计时', 0))
            .linearGradientBlur(80, {
              fractionStops: [[0, 0.84], [1, 0.96]],
              direction: GradientDirection.Bottom
            })
            TabContent() {
              if (this.loadedTabs[1]) {
                CalendarTab({
                  onToast: (msg: string) => {
                    this.toast(msg);
                  }
                })
              }
            }
            .tabBar(this.navTab($r('app.media.ic_emoji_calendar'), '日历', 1))
            .linearGradientBlur(80, {
              fractionStops: [[0, 0.84], [1, 0.96]],
              direction: GradientDirection.Bottom
            })
            TabContent() {
              if (this.loadedTabs[2]) {
                StatsTab({
                  onToast: (msg: string) => {
                    this.toast(msg);
                  }
                })
              }
            }
            .tabBar(this.navTab($r('app.media.ic_emoji_chart'), '统计', 2))
            .linearGradientBlur(80, {
              fractionStops: [[0, 0.84], [1, 0.96]],
              direction: GradientDirection.Bottom
            })
            TabContent() {
              if (this.loadedTabs[3]) {
                ToolsTab({
                  onToast: (msg: string) => {
                    this.toast(msg);
                  }
                })
              }
            }
            .tabBar(this.navTab($r('app.media.ic_emoji_calculator'), '工具', 3))
            .linearGradientBlur(80, {
              fractionStops: [[0, 0.84], [1, 0.96]],
              direction: GradientDirection.Bottom
            })
            TabContent() {
              if (this.loadedTabs[4]) {
                MineTab({
                  onToast: (msg: string) => {
                    this.toast(msg);
                  }
                })
              }
            }
            .tabBar(this.navTab($r('app.media.ic_emoji_avatar_user'), '我的', 4))
            .linearGradientBlur(80, {
              fractionStops: [[0, 0.84], [1, 0.96]],
              direction: GradientDirection.Bottom
            })
          }
          .barPosition(BarPosition.End)
          .barMode(BarMode.Fixed)
          .barHeight(60)
          // 内容延伸到页签栏之后，由沉浸材质做实时模糊
          .barOverlap(true)
          // 沉浸光感：API 26+ 悬浮胶囊页签栏 + 系统材质；低版本降级纯色页签栏
          .attributeModifier(this.tabsFloatingModifier())
          .scrollable(false)
          .layoutWeight(1)
          // 点击页签立即更新选中态，避免高亮跟随切换动画延迟
          .onTabBarClick((index: number) => {
            this.tabIdx = index;
            this.loadedTabs[index] = true;
          })
          .onChange((index: number) => {
            this.tabIdx = index;
            this.loadedTabs[index] = true;
            // 切换到「我的」页：通知会员中心入口刷新会员状态
            if (index === 4) {
              BeatMembershipEntitlement.notifyMineVisible();
            }
          })
        } else {
          Column() {
            LoadingProgress()
              .width(36)
              .height(36)
              .color(BeatTheme.PRIMARY)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        }
      }
      .width('100%')
      .height('100%')
      // 折叠屏展开态：主内容限宽并水平居中（sm 档上限远大于屏幕宽度，保持原手机布局）
      .constraintSize({ maxWidth: this.contentMaxWidth() })

      // Toast 已改为系统级提示（getPromptAction().showToast），位于弹窗/Sheet 之上

      // 激励词弹层
      if (this.motivShow) {
        Column() {
          Column({ space: 14 }) {
            Image($r('app.media.ic_emoji_sparkle'))
              .width(34)
              .height(34)
            Text(this.motivText)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(BeatTheme.TEXT)
              .textAlign(TextAlign.Center)
            Button('继续加油')
              .width('60%')
              .height(38)
              .fontSize(14)
              .fontColor('#FFFFFF')
              .backgroundColor(BeatTheme.PRIMARY)
              .borderRadius(19)
              .onClick(() => {
                this.motivShow = false;
              })
          }
          .width('72%')
          .padding({ left: 22, right: 22, top: 26, bottom: 24 })
          .backgroundColor(BeatTheme.CARD)
          .borderRadius(20)
          .alignItems(HorizontalAlign.Center)
          // 折叠屏展开态：激励词卡片限宽居中
          .constraintSize({ maxWidth: BeatBreakpoint.dialogMax() })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('rgba(0,0,0,0.35)')
        .onClick(() => {
          this.motivShow = false;
        })
      }

      // 新手引导
      if (this.guideStep > 0) {
        Column() {
          Column({ space: 16 }) {
            Text('欢迎使用 · ' + this.guideStep + '/3')
              .fontSize(13)
              .fontColor(BeatTheme.PRIMARY)
            Text(GUIDE_STEPS[this.guideStep - 1])
              .fontSize(15)
              .fontColor(BeatTheme.TEXT)
              .textAlign(TextAlign.Center)
            Button(this.guideStep >= 3 ? '开始使用' : '下一步')
              .width('70%')
              .height(40)
              .fontSize(14)
              .fontColor('#FFFFFF')
              .backgroundColor(BeatTheme.PRIMARY)
              .borderRadius(20)
              .onClick(() => {
                if (this.guideStep >= 3) {
                  this.guideStep = 0;
                  this.maybeShowPendingCheckin();
                } else {
                  this.guideStep++;
                }
              })
          }
          .width('78%')
          .padding({ left: 22, right: 22, top: 28, bottom: 26 })
          .backgroundColor(BeatTheme.CARD)
          .borderRadius(20)
          .alignItems(HorizontalAlign.Center)
          // 折叠屏展开态：引导卡片限宽居中
          .constraintSize({ maxWidth: BeatBreakpoint.dialogMax() })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('rgba(0,0,0,0.35)')
        .onClick(() => {
          this.guideStep = 0;
          this.maybeShowPendingCheckin();
        })
      }

      // 签到成功窗口（位于最上层）
      if (this.checkinShow) {
        CheckInSuccessDialog({
          points: this.checkinPoints,
          balance: this.checkinBalance,
          cycleDay: this.checkinCycleDay,
          onConfirm: () => {
            this.checkinShow = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Bottom)
    .backgroundColor(this.darkTheme ? BeatTheme.BG : BeatTheme.BG)
    .bindContentCover($$this.welcomeShow, this.welcomeBuilder(), {
      modalTransition: ModalTransition.DEFAULT
    })
    .bindSheet($$this.notifShow, this.notifBuilder(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: true,
      backgroundColor: this.darkTheme ? BeatTheme.CARD : BeatTheme.CARD
    })
  }
}
