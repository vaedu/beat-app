/**
 * 设置页：计薪设置（模式/基准时薪/阈值/自定义费率）、提醒（时长/跨天/振动）、
 * 激励（开关/来源/自定义词库）、通用（欢迎页/月度简报/日历）、
 * 数据管理（导出 JSON/CSV、导入、清空记录、全部重置）、意见反馈、
 * 个人信息收集清单 / 第三方信息共享清单（PrivacyListSheet，依据《隐私政策》整理）、
 * 关于（router 跳转独立页 pages/About：图标+应用名+完整版本号、隐私政策/用户协议链接、ICP备案号）
 */
import { deviceInfo } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { window, router } from '@kit.ArkUI';
import { BeatStore } from '../data/BeatStore';
import { BeatPayCalc } from '../service/BeatPayCalc';
import { BeatReminder } from '../service/BeatReminder';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatBreakpoint } from '../utils/BeatBreakpoint';
import { BeatMembershipEntitlement } from '../service/BeatMembershipEntitlement';
import { BeatRequestGate } from '../api/BeatRequestGate';
import { BeatEntitlementResult } from '../model/BeatMembership';
import { BeatVibro } from '../utils/BeatVibro';
import { BeatFmt } from '../utils/BeatFormat';
import { ToolsManageSheet } from './ToolsManageSheet';
import { PrivacyListSheet } from './PrivacyListSheet';

const RATE_MODES: string[] = ['legal', 'custom'];
const RATE_MODE_NAMES: string[] = ['法定倍率（3x/2x/1.5x）', '自定义三档费率'];
const MOTIV_SOURCES: string[] = ['local', 'network', 'custom', 'mixed'];
const MOTIV_SOURCE_NAMES: string[] = ['本地词库', '网络一言', '自定义词库', '混合模式'];
const VIB_LEVELS: string[] = ['light', 'mid', 'strong'];
const VIB_LEVEL_NAMES: string[] = ['轻', '中', '强'];

@Component
export struct SettingsSheet {
  onToast: (msg: string) => void = (msg: string) => {};
  onOpenAccount: () => void = () => {};
  bottomPad: number = 36;
  /** 页面顶部插槽（如「我的」页账号卡片），随设置内容一起滚动 */
  @BuilderParam headerBuilder: () => void;

  @State rateModeIdx: number = 0;
  @State baseRateStr: string = '25';
  @State otThStr: string = '8';
  @State cOt: string = '1.5X';
  @State cRest: string = '2X';
  @State cHol: string = '3X';
  @State alertMinStr: string = '0';
  @State motivation: boolean = true;
  @State crossDay: boolean = true;
  @State vibrate: boolean = false;
  @State vibLevel: string = 'mid';
  @State silentNotify: boolean = false;
  @State darkMode: boolean = false;
  @State followSysDark: boolean = true;
  @State monthSummary: boolean = true;
  @State calendarOn: boolean = true;
  @State motivIdx: number = 0;
  @State customMotiv: string = '';
  /** 半模态：同一节点只能绑定一个 bindSheet，工具箱管理与两个隐私清单共用一个 Sheet，按 sheetMode 切换内容
   * sheetMode：'tools' 工具箱管理 / 'collect' 个人信息收集清单 / 'share' 第三方信息共享清单 */
  @State sheetShow: boolean = false;
  @State sheetMode: string = 'tools';
  @State accLogged: boolean = false;
  @State accNickname: string = '未登录';
  @State accEmoji: string = 'user';
  @State accAvatarUrl: string = '';
  /** 会员中心入口状态文案与状态（guest/loading/switching/ok/failed） */
  @State memberLabel: string = '未开通';
  @State memberState: string = 'guest';
  /** 通知授权状态与旧版本检测（TMR-023 提示） */
  @State notifEnabled: boolean = true;
  @State oldDevice: boolean = false;

  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  @StorageLink('beatAccountSettledRev') @Watch('onAccountSettled') accountSettledRev: number = 0;
  /** 会员状态刷新信号：会员页成功刷新后自动同步会员入口文案 */
  @StorageLink('beatMembershipRev') @Watch('onMembershipRevChange') membershipRev: number = 0;
  /** 「我的」页展示信号：切到我的 Tab 时自动刷新会员入口文案 */
  @StorageLink('beatMineVisibleTick') @Watch('onMineVisibleTickChange') mineVisibleTick: number = 0;
  /** 深色生效值：翻转时通过 if/else 分支销毁重建，重新读取 BeatTheme 调色板 */
  @StorageLink('beatDark') darkTheme: boolean = false;
  /** 窗口宽度断点：折叠屏展开态（md/lg）内容限宽居中 */
  @StorageLink('beatBp') beatBp: number = 0;
  /** 底部导航条安全区高度（vp）：滚动内容底部需避让导航条与悬浮页签栏 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  private store: BeatStore = BeatStore.getInstance();
  /** 设置页滚动控制器：深色翻转经 if/else 重建页面后恢复滚动位置，避免跳回顶端 */
  private themeScroller: Scroller = new Scroller();
  /** 会员权益请求序号与发起时账号标识：防串号与重复请求 */
  private entSeq: number = 0;
  private entAccountKey: string = '';
  private pageAlive: boolean = false;

  aboutToAppear(): void {
    this.pageAlive = true;
    this.syncFromStore();
    this.syncAccount();
    this.syncMembership();
    this.tryGstTip();
    this.refreshNotifState();
  }

  aboutToDisappear(): void {
    this.pageAlive = false;
  }

  /** 当前账号标识：游客为 guest，已登录为 u:<userId>#<authGeneration> */
  private accountKey(): string {
    if (!this.store.isLogged()) {
      return 'guest';
    }
    const acc = this.store.account;
    return 'u:' + (acc !== null ? acc.userId : '') + '#' + BeatRequestGate.currentAuthGeneration();
  }

  /**
   * 会员入口文案同步：
   * - 游客/未登录显示“未开通”；
   * - 账号切换/提交门禁期间显示“切换中…”，不发请求；
   * - 已登录查询中/失败区分状态，失败显示“会员中心”；
   * - 成功仅有后端 active=false/permanent=false 时才显示“未开通”；
   * - 按请求序号与账号标识校验，丢弃旧账号晚到响应。
   */
  private async syncMembership(): Promise<void> {
    const key: string = this.accountKey();
    this.entAccountKey = key;
    const seq: number = ++this.entSeq;
    if (!this.store.isLogged()) {
      this.memberLabel = '未开通';
      this.memberState = 'guest';
      return;
    }
    if (BeatRequestGate.isMembershipQueryBlocked()) {
      this.memberLabel = '切换中…';
      this.memberState = 'switching';
      return;
    }
    this.memberLabel = '查询中…';
    this.memberState = 'loading';
    const res: BeatEntitlementResult = await BeatMembershipEntitlement.fetch();
    if (!this.pageAlive || seq !== this.entSeq || key !== this.accountKey()) {
      return;
    }
    if (res.status === 'gated' || res.status === 'stale') {
      this.memberLabel = '切换中…';
      this.memberState = 'switching';
      return;
    }
    if (res.ok) {
      this.memberState = 'ok';
      this.memberLabel = BeatMembershipEntitlement.entryLabel(res);
    } else {
      this.memberState = 'failed';
      this.memberLabel = '会员中心';
    }
  }

  onAccountSettled(): void {
    if (!this.pageAlive) {
      return;
    }
    if (this.memberState === 'switching' || this.accountKey() !== this.entAccountKey) {
      this.syncMembership();
    }
  }

  /** 通知授权状态刷新 + 旧版本设备识别（HarmonyOS 5.1.1(19) 及之前） */
  private async refreshNotifState(): Promise<void> {
    this.notifEnabled = await BeatReminder.isNotificationEnabled();
    this.oldDevice = deviceInfo.sdkApiVersion <= 19;
  }

  onVersionChange(): void {
    this.syncFromStore();
    this.syncAccount();
    // 仅账号标识变化（登录/退出/切换账号）时重新查询会员状态，避免本地保存触发重复请求
    if (this.accountKey() !== this.entAccountKey) {
      this.syncMembership();
    }
  }

  /** 会员页刷新权益后自动同步入口文案 */
  onMembershipRevChange(): void {
    if (this.pageAlive) {
      this.syncMembership();
    }
  }

  /** 切换到「我的」页时自动刷新入口文案，避免停留旧状态 */
  onMineVisibleTickChange(): void {
    if (this.pageAlive) {
      this.syncMembership();
    }
  }

  /** 账号信息同步（头像/昵称随登录态刷新） */
  private syncAccount(): void {
    const acc = this.store.account;
    this.accLogged = acc !== null;
    if (acc !== null) {
      this.accEmoji = acc.avatar;
      this.accNickname = acc.nickname;
      this.accAvatarUrl = acc.avatarUrl;
    } else {
      this.accEmoji = 'user';
      this.accNickname = '未登录';
      this.accAvatarUrl = '';
    }
  }

  /** GST-006：设置页一次性游客数据丢失提示 */
  private tryGstTip(): void {
    const show: boolean = this.store.account === null && !this.store.gstTipSettings;
    if (show) {
      this.store.tryGstTipSettings();
      this.onToast('游客数据仅存本机，卸载会丢失，建议导出 JSON 备份');
    }
  }

  private syncFromStore(): void {
    const s = this.store.settings;
    const rm: number = RATE_MODES.indexOf(s.rateMode);
    this.rateModeIdx = rm >= 0 ? rm : 0;
    this.baseRateStr = s.baseRate.toString();
    this.otThStr = s.overtimeThreshold.toString();
    this.cOt = s.customOvertime;
    this.cRest = s.customRest;
    this.cHol = s.customHoliday;
    this.alertMinStr = s.alertMin.toString();
    this.motivation = s.motivation;
    this.crossDay = s.crossDay;
    this.vibrate = s.vibrate;
    this.vibLevel = VIB_LEVELS.indexOf(s.vibLevel) >= 0 ? s.vibLevel : 'mid';
    this.silentNotify = s.silentNotify;
    this.darkMode = s.darkMode;
    this.followSysDark = s.followSystemDark;
    this.monthSummary = s.monthSummary;
    this.calendarOn = s.calendarOn;
    const ms: number = MOTIV_SOURCES.indexOf(s.motivSource);
    this.motivIdx = ms >= 0 ? ms : 0;
    this.customMotiv = s.customMotiv;
  }

  private opts(names: string[]): SelectOption[] {
    const out: SelectOption[] = [];
    names.forEach((n: string) => {
      out.push({ value: n });
    });
    return out;
  }

  /** 时长提醒标签：输入后动态提示 N 分钟 */
  private alertMinLabel(): string {
    const n: number = Number(this.alertMinStr);
    if (this.alertMinStr.trim().length > 0 && !isNaN(n) && n > 0) {
      return '时长提醒（' + Math.floor(n) + ' 分钟）';
    }
    return '时长提醒（分钟）';
  }

  /** 时长提醒说明：为 0（默认）时提示未开启 */
  private alertMinHint(): string {
    const n: number = Number(this.alertMinStr);
    if (this.alertMinStr.trim().length > 0 && !isNaN(n) && n > 0) {
      return '计时达到 ' + Math.floor(n) + ' 分钟将提醒一次，修改后自动保存生效';
    }
    return '当前未开启提醒，输入分钟数后自动保存生效';
  }

  /** 时长提醒失焦自动保存：避免忘记点「保存计薪设置」导致提醒不生效 */
  private async saveAlertMin(): Promise<void> {
    const raw: string = this.alertMinStr.trim();
    if (raw.length === 0) {
      this.alertMinStr = this.store.settings.alertMin.toString();
      return;
    }
    const n: number = Number(raw);
    if (isNaN(n) || n < 0) {
      this.alertMinStr = this.store.settings.alertMin.toString();
      this.onToast('时长提醒需为非负分钟数');
      return;
    }
    const am: number = Math.floor(n);
    if (am === this.store.settings.alertMin) {
      this.alertMinStr = am.toString();
      return;
    }
    this.store.settings.alertMin = am;
    await this.store.saveSettings();
    this.alertMinStr = am.toString();
    this.onToast(am > 0 ? '已开启：计时 ' + am + ' 分钟后提醒' : '时长提醒已关闭');
  }

  /** 深色模式开关：仅在关闭「跟随系统深色模式」时生效，强制应用内深色。
   * 直接驱动调色板/系统栏并全量刷新，不依赖 setColorMode 回调（部分系统不触发） */
  private async applyDarkMode(on: boolean): Promise<void> {
    this.darkMode = on;
    this.store.settings.darkMode = on;
    await this.store.saveSettings();
    this.applyEffectiveDark();
  }

  /** 「跟随系统深色模式」开关：开 = 随系统深浅色自动适配；关 = 使用应用内深色模式开关 */
  private async applyFollowSystem(on: boolean): Promise<void> {
    this.followSysDark = on;
    this.store.settings.followSystemDark = on;
    await this.store.saveSettings();
    this.applyEffectiveDark();
  }

  /** 按当前设置计算生效深色并全量刷新（跟随系统优先，否则取应用内深色开关）。
   * 系统深色取 beatSysDark（启动初值/运行期由 onConfigurationUpdate 维护）：
   * 真机证实运行期 mediaquery prefers-color-scheme 为滞后值，不可直接读 */
  private applyEffectiveDark(): void {
    // 深色翻转经 if/else 分支销毁重建 pageBody（新 Scroll 从 0 开始），
    // 先记录当前滚动位置，重建完成后恢复，避免手动切深色时页面跳回顶端
    const prevY: number = this.themeScroller.currentOffset().yOffset;
    const sd: boolean | undefined = AppStorage.get<boolean>('beatSysDark');
    const sysDark: boolean = sd === true;
    const dark: boolean = this.store.settings.followSystemDark ? sysDark : this.store.settings.darkMode;
    BeatTheme.applyDark(dark);
    this.store.bumpVersion();
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: dark ? '#FFFFFF' : '#1F2329',
        navigationBarColor: '#00000000',
        navigationBarContentColor: dark ? '#FFFFFF' : '#1F2329'
      });
    }).catch(() => {
    });
    this.restoreScrollAfterThemeFlip(prevY);
  }

  /** 深色翻转重建后恢复滚动位置（重渲染/布局异步完成，多帧重试至到位） */
  private restoreScrollAfterThemeFlip(y: number): void {
    if (y <= 0) {
      return;
    }
    let tries: number = 0;
    const timer: number = setInterval(() => {
      tries++;
      const cur: number = this.themeScroller.currentOffset().yOffset;
      if (cur >= y - 1 || tries > 40) {
        clearInterval(timer);
        return;
      }
      this.themeScroller.scrollTo({ xOffset: 0, yOffset: y });
    }, 32);
  }

  /** 选择振动幅度档位：立即保存并试震一次 */
  private async pickVibLevel(level: string): Promise<void> {
    if (this.vibLevel === level) {
      return;
    }
    this.vibLevel = level;
    this.store.settings.vibLevel = level;
    await this.store.saveSettings();
    BeatVibro.buzz(true, level);
  }

  private async commitBool(): Promise<void> {
    const s = this.store.settings;
    s.motivation = this.motivation;
    s.crossDay = this.crossDay;
    s.vibrate = this.vibrate;
    s.silentNotify = this.silentNotify;
    s.darkMode = this.darkMode;
    s.monthSummary = this.monthSummary;
    s.calendarOn = this.calendarOn;
    await this.store.saveSettings();
  }

  private async savePaySettings(): Promise<void> {
    const base: number = Number(this.baseRateStr);
    if (isNaN(base) || base <= 0) {
      this.onToast('请输入有效基准时薪');
      return;
    }
    const th: number = Number(this.otThStr);
    if (isNaN(th) || th <= 0 || th > 24) {
      this.onToast('加班阈值需为 0-24 的小时数');
      return;
    }
    const am: number = Number(this.alertMinStr);
    if (isNaN(am) || am < 0) {
      this.onToast('时长提醒需为非负分钟数');
      return;
    }
    const oldAlertMin: number = this.store.settings.alertMin;
    const s = this.store.settings;
    s.rateMode = RATE_MODES[this.rateModeIdx];
    s.baseRate = base;
    s.overtimeThreshold = th;
    s.alertMin = am;
    if (s.rateMode === 'custom') {
      if (BeatPayCalc.parseRateInput(this.cOt, base) <= 0 ||
        BeatPayCalc.parseRateInput(this.cRest, base) <= 0 ||
        BeatPayCalc.parseRateInput(this.cHol, base) <= 0) {
        this.onToast('自定义费率格式：37.5 或 1.5X');
        return;
      }
      s.customOvertime = this.cOt.trim();
      s.customRest = this.cRest.trim();
      s.customHoliday = this.cHol.trim();
    }
    await this.store.saveSettings();
    this.onToast('计薪设置已保存');
    // TMR-023：第一次把提醒时长调成非 0 时才请求通知授权（不在启动时弹窗）
    if (oldAlertMin <= 0 && am > 0) {
      const enabled: boolean = await BeatReminder.isNotificationEnabled();
      if (!enabled) {
        const ctx = getContext(this) as common.UIAbilityContext;
        const granted: boolean = await BeatReminder.requestAuth(ctx);
        this.notifEnabled = await BeatReminder.isNotificationEnabled();
        if (!granted) {
          this.onToast('未开启通知权限，后台提醒不可用；应用在前台时仍会提醒');
        }
      }
    }
  }

  /** 设置页跳转通知管理（授权被拒后 requestEnableNotification 不会再弹窗，TMR-023） */
  private async openNotifSettings(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const enabled: boolean = await BeatReminder.openNotificationSettings(ctx);
    this.notifEnabled = enabled;
    if (enabled) {
      this.onToast('通知权限已开启，退后台也能提醒');
    }
  }

  private async saveMotivSettings(): Promise<void> {
    const s = this.store.settings;
    s.motivSource = MOTIV_SOURCES[this.motivIdx];
    s.customMotiv = this.customMotiv;
    await this.store.saveSettings();
    this.onToast('激励设置已保存');
  }

  private async doExportJson(): Promise<void> {
    const ok: boolean = await this.store.exportBackupFile();
    this.onToast(ok ? '备份已导出' : '已取消导出');
  }

  private async doExportCsv(): Promise<void> {
    const ok: boolean = await this.store.exportCsvFile();
    this.onToast(ok ? 'CSV 已导出' : '已取消导出');
  }

  private async doImport(): Promise<void> {
    const r: string = await this.store.importBackupFile();
    if (r === 'ok') {
      this.syncFromStore();
      this.onToast('备份已导入');
    } else if (r !== 'cancel') {
      this.onToast(r);
    }
  }

  private confirmClearRecords(): void {
    AlertDialog.show({
      title: '清空工时记录',
      message: '将删除全部工时记录（保留目标与台账），此操作不可恢复。建议先导出备份。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: BeatTheme.RED,
        action: () => {
          this.store.clearRecords();
          this.onToast('工时记录已清空');
        }
      }
    });
  }

  private confirmResetAll(): void {
    AlertDialog.show({
      title: '全部重置',
      message: '将清空工时记录与存钱目标（保留设置），此操作不可恢复。建议先导出备份。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '重置',
        fontColor: BeatTheme.RED,
        action: () => {
          this.store.resetAll();
          this.onToast('已全部重置');
        }
      }
    });
  }

  private showFeedback(): void {
    router.pushUrl({ url: 'pages/Feedback' });
  }

  @Builder
  sectionTitle(text: string) {
    Text(text)
      .fontSize(15)
      .fontWeight(FontWeight.Bold)
      .fontColor(BeatTheme.TEXT)
      .width('100%')
  }

  @Builder
  toggleRow(label: string, isOn: boolean, onFlip: (v: boolean) => void) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontColor(BeatTheme.TEXT)
      Blank()
      Toggle({ type: ToggleType.Switch, isOn: isOn })
        .selectedColor(BeatTheme.PRIMARY)
        .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: BeatTheme.SWITCH_POINT })
        .onChange((value: boolean) => {
          onFlip(value);
        })
    }
    .width('100%')
    .height(40)
  }

  @Builder
  actionRow(label: string, labelColor: string, onTap: () => void) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontColor(labelColor)
      Blank()
      Text('>')
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT2)
    }
    .width('100%')
    .height(44)
    .onClick(() => {
      onTap();
    })
  }

  @Builder
  accountAvatarView() {
    if (this.accLogged && this.accAvatarUrl.length > 0) {
      Image(this.accAvatarUrl)
        .width(24)
        .height(24)
        .borderRadius(12)
        .autoResize(true)
        .alt($r('app.media.startIcon'))
    } else {
      Image(this.accLogged && this.accEmoji !== 'user'
        ? $r('app.media.ic_emoji_avatar_smile')
        : $r('app.media.ic_emoji_avatar_user'))
        .width(20)
        .height(20)
    }
  }

  build() {
    Column() {
      if (this.darkTheme) {
        this.pageBody()
      } else {
        this.pageBody()
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.sheetShow, this.sheetBuilder(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: true,
      backgroundColor: this.darkTheme ? BeatTheme.CARD : BeatTheme.CARD
    })
  }

  /** 页面主体：深色翻转时经 if/else 分支重建刷新配色；md/lg 内容限宽居中 */
  @Builder
  pageBody() {
    Scroll(this.themeScroller) {
      Row() {
        Column({ space: 12 }) {
        this.headerBuilder()
        // 会员中心
        Column({ space: 10 }) {
          this.sectionTitle('会员中心')
          Row({ space: 10 }) {
            Row() {
              Image($r('app.media.ic_mem_medal_blue'))
                .width(18)
                .height(18)
            }
            .width(32)
            .height(32)
            .borderRadius(16)
            .backgroundColor(BeatTheme.PRIMARY_SOFT)
            .justifyContent(FlexAlign.Center)
            Text(this.memberLabel)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(BeatTheme.TEXT)
              .layoutWeight(1)
            Text('进入')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(BeatTheme.PRIMARY)
            Text('>')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(BeatTheme.PRIMARY)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .backgroundColor(BeatTheme.BG)
          .borderRadius(14)
          .onClick(() => {
            router.pushUrl({ url: 'pages/Membership' });
          })
          Text('开通高级版，解锁补贴自动计算、工资条识别等功能')
            .fontSize(12)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)

        // 计薪设置
        Column({ space: 10 }) {
          this.sectionTitle('计薪设置')
          Row() {
            Text('计薪模式')
              .fontSize(14)
              .fontColor(BeatTheme.TEXT)
            Blank()
            Select(this.opts(RATE_MODE_NAMES))
              .selected(this.rateModeIdx)
              .value(RATE_MODE_NAMES[this.rateModeIdx])
              .fontColor(BeatTheme.TEXT)
              .font({ size: 13 })
              .height(34)
              .backgroundColor(BeatTheme.BG)
              .borderRadius(17)
              .onSelect((index: number) => {
                this.rateModeIdx = index;
              })
          }
          .width('100%')
          Row({ space: 12 }) {
            Column({ space: 6 }) {
              Text('基准时薪（元/时）')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
              TextInput({ text: this.baseRateStr })
                .height(40)
                .fontSize(14)
                .type(InputType.NUMBER_DECIMAL)
                .fontColor(BeatTheme.TEXT)
                .placeholderColor(BeatTheme.TEXT2)
                .caretColor(BeatTheme.PRIMARY)
                .backgroundColor(BeatTheme.BG)
                .onChange((v: string) => {
                  this.baseRateStr = v;
                })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Column({ space: 6 }) {
              Text('每日加班阈值（小时）')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
              TextInput({ text: this.otThStr })
                .height(40)
                .fontSize(14)
                .type(InputType.NUMBER_DECIMAL)
                .fontColor(BeatTheme.TEXT)
                .placeholderColor(BeatTheme.TEXT2)
                .caretColor(BeatTheme.PRIMARY)
                .backgroundColor(BeatTheme.BG)
                .onChange((v: string) => {
                  this.otThStr = v;
                })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')

          if (this.rateModeIdx === 1) {
            Row({ space: 12 }) {
              Column({ space: 6 }) {
                Text('工作日加班')
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
                TextInput({ text: this.cOt })
                  .height(40)
                  .fontSize(14)
                  .fontColor(BeatTheme.TEXT)
                  .placeholderColor(BeatTheme.TEXT2)
                  .caretColor(BeatTheme.PRIMARY)
                  .backgroundColor(BeatTheme.BG)
                  .onChange((v: string) => {
                    this.cOt = v;
                  })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Column({ space: 6 }) {
                Text('周末休息日')
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
                TextInput({ text: this.cRest })
                  .height(40)
                  .fontSize(14)
                  .fontColor(BeatTheme.TEXT)
                  .placeholderColor(BeatTheme.TEXT2)
                  .caretColor(BeatTheme.PRIMARY)
                  .backgroundColor(BeatTheme.BG)
                  .onChange((v: string) => {
                    this.cRest = v;
                  })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Column({ space: 6 }) {
                Text('法定节假日')
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
                TextInput({ text: this.cHol })
                  .height(40)
                  .fontSize(14)
                  .fontColor(BeatTheme.TEXT)
                  .placeholderColor(BeatTheme.TEXT2)
                  .caretColor(BeatTheme.PRIMARY)
                  .backgroundColor(BeatTheme.BG)
                  .onChange((v: string) => {
                    this.cHol = v;
                  })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            Text('费率支持直接单价（如 37.5）或基础时薪倍数（如 1.5X）')
              .fontSize(11)
              .fontColor(BeatTheme.TEXT2)
              .width('100%')
          }

          Button('保存计薪设置')
            .width('100%')
            .height(40)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor(BeatTheme.PRIMARY)
            .borderRadius(20)
            .onClick(() => {
              this.savePaySettings();
            })
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)

        // 提醒
        Column({ space: 4 }) {
          this.sectionTitle('提醒')
          Row({ space: 12 }) {
            Text(this.alertMinLabel())
              .fontSize(14)
              .fontColor(BeatTheme.TEXT)
              .layoutWeight(1)
            TextInput({ text: this.alertMinStr })
              .height(38)
              .fontSize(14)
              .type(InputType.Number)
              .fontColor(BeatTheme.TEXT)
              .placeholderColor(BeatTheme.TEXT2)
              .caretColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.BG)
              .width(88)
              .onChange((v: string) => {
                this.alertMinStr = v;
              })
              .onBlur(() => {
                this.saveAlertMin();
              })
          }
          .width('100%')
          Text(this.alertMinHint())
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
          if (!this.notifEnabled) {
            this.actionRow('开启通知权限后后台也能提醒', BeatTheme.PRIMARY, () => {
              this.openNotifSettings();
            })
          }
          if (this.oldDevice) {
            Text('旧版本将通过系统日历日程提醒（首次使用需授权日历）')
              .fontSize(11)
              .fontColor(BeatTheme.TEXT2)
              .width('100%')
          }
          this.toggleRow('跨天计时提醒', this.crossDay, (v: boolean) => {
            this.crossDay = v;
            this.commitBool();
          })
          this.toggleRow('操作振动反馈', this.vibrate, (v: boolean) => {
            this.vibrate = v;
            this.commitBool();
          })
          if (this.vibrate) {
            Row() {
              Text('振动幅度')
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
              Blank()
              Row({ space: 8 }) {
                Button(VIB_LEVEL_NAMES[0])
                  .fontSize(13)
                  .height(30)
                  .padding({ left: 14, right: 14 })
                  .fontColor(this.vibLevel === VIB_LEVELS[0] ? '#FFFFFF' : BeatTheme.PRIMARY)
                  .backgroundColor(this.vibLevel === VIB_LEVELS[0] ? BeatTheme.PRIMARY : BeatTheme.PRIMARY_SOFT)
                  .borderRadius(15)
                  .onClick(() => {
                    this.pickVibLevel(VIB_LEVELS[0]);
                  })
                Button(VIB_LEVEL_NAMES[1])
                  .fontSize(13)
                  .height(30)
                  .padding({ left: 14, right: 14 })
                  .fontColor(this.vibLevel === VIB_LEVELS[1] ? '#FFFFFF' : BeatTheme.PRIMARY)
                  .backgroundColor(this.vibLevel === VIB_LEVELS[1] ? BeatTheme.PRIMARY : BeatTheme.PRIMARY_SOFT)
                  .borderRadius(15)
                  .onClick(() => {
                    this.pickVibLevel(VIB_LEVELS[1]);
                  })
                Button(VIB_LEVEL_NAMES[2])
                  .fontSize(13)
                  .height(30)
                  .padding({ left: 14, right: 14 })
                  .fontColor(this.vibLevel === VIB_LEVELS[2] ? '#FFFFFF' : BeatTheme.PRIMARY)
                  .backgroundColor(this.vibLevel === VIB_LEVELS[2] ? BeatTheme.PRIMARY : BeatTheme.PRIMARY_SOFT)
                  .borderRadius(15)
                  .onClick(() => {
                    this.pickVibLevel(VIB_LEVELS[2]);
                  })
              }
            }
            .width('100%')
            .height(40)
          }
          this.toggleRow('静默通知', this.silentNotify, (v: boolean) => {
            this.silentNotify = v;
            this.commitBool();
          })
          Text('开启后新通知不再亮红点提醒，仅保留在通知列表中；关闭后从下一条通知起恢复提醒')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)

        // 激励
        Column({ space: 8 }) {
          this.sectionTitle('激励')
          this.toggleRow('开启激励词', this.motivation, (v: boolean) => {
            this.motivation = v;
            this.commitBool();
          })
          Row() {
            Text('激励来源')
              .fontSize(14)
              .fontColor(BeatTheme.TEXT)
            Blank()
            Select(this.opts(MOTIV_SOURCE_NAMES))
              .selected(this.motivIdx)
              .value(MOTIV_SOURCE_NAMES[this.motivIdx])
              .fontColor(BeatTheme.TEXT)
              .font({ size: 13 })
              .height(34)
              .backgroundColor(BeatTheme.BG)
              .borderRadius(17)
              .onSelect((index: number) => {
                this.motivIdx = index;
              })
          }
          .width('100%')
          Text('自定义词库（每行一条）')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
          TextArea({ text: this.customMotiv, placeholder: '如：干完这段就休息！' })
            .height(84)
            .fontSize(13)
            .fontColor(BeatTheme.TEXT)
            .placeholderColor(BeatTheme.TEXT2)
            .caretColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.BG)
            .onChange((v: string) => {
              this.customMotiv = v;
            })
          Button('保存激励设置')
            .width('100%')
            .height(40)
            .fontSize(14)
            .fontColor('#FFFFFF')
            .backgroundColor(BeatTheme.PRIMARY)
            .borderRadius(20)
            .onClick(() => {
              this.saveMotivSettings();
            })
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)

        // 通用
        Column({ space: 4 }) {
          this.sectionTitle('通用')
          this.toggleRow('跟随系统深色模式', this.followSysDark, (v: boolean) => {
            this.applyFollowSystem(v);
          })
          Text('开启后应用随系统深浅色自动切换（默认开启），关闭后使用下方「深色模式」开关')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
          Row() {
            Text('深色模式')
              .fontSize(14)
              .fontColor(BeatTheme.TEXT)
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.darkMode })
              .selectedColor(BeatTheme.PRIMARY)
              .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: BeatTheme.SWITCH_POINT })
              .enabled(!this.followSysDark)
              .onChange((value: boolean) => {
                this.applyDarkMode(value);
              })
          }
          .width('100%')
          .height(40)
          Text('仅在关闭「跟随系统深色模式」时生效：开启后应用内始终深色')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
          this.toggleRow('月度简报', this.monthSummary, (v: boolean) => {
            this.monthSummary = v;
            this.commitBool();
          })
          this.toggleRow('日历排班视图', this.calendarOn, (v: boolean) => {
            this.calendarOn = v;
            this.commitBool();
          })
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)

        // 工具箱
        Column({ space: 6 }) {
          this.sectionTitle('工具箱')
          this.actionRow('工具箱管理（恢复已删除工具）', BeatTheme.TEXT, () => {
            this.sheetMode = 'tools';
            this.sheetShow = true;
          })
          Text('长按工具卡片可删除或拖动排序，已删除的工具可在此恢复')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)

        // 数据管理
        Column({ space: 4 }) {
          this.sectionTitle('数据管理')
          Row({ space: 10 }) {
            Button('导出备份')
              .fontSize(13)
              .height(36)
              .layoutWeight(1)
              .fontColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.PRIMARY_SOFT)
              .borderRadius(18)
              .onClick(() => {
                this.doExportJson();
              })
            Button('导出 CSV')
              .fontSize(13)
              .height(36)
              .layoutWeight(1)
              .fontColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.PRIMARY_SOFT)
              .borderRadius(18)
              .onClick(() => {
                this.doExportCsv();
              })
            Button('导入备份')
              .fontSize(13)
              .height(36)
              .layoutWeight(1)
              .fontColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.PRIMARY_SOFT)
              .borderRadius(18)
              .onClick(() => {
                this.doImport();
              })
          }
          .width('100%')
          .margin({ top: 6, bottom: 6 })
          this.actionRow('清空工时记录', BeatTheme.RED, () => {
            this.confirmClearRecords();
          })
          this.actionRow('全部重置（记录+目标）', BeatTheme.RED, () => {
            this.confirmResetAll();
          })
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)

        // 其他
        Column({ space: 4 }) {
          this.sectionTitle('其他')
          this.actionRow('意见反馈', BeatTheme.TEXT, () => {
            this.showFeedback();
          })
          this.actionRow('个人信息收集清单', BeatTheme.TEXT, () => {
            this.openPrivacyList('collect');
          })
          this.actionRow('第三方信息共享清单', BeatTheme.TEXT, () => {
            this.openPrivacyList('share');
          })
          this.actionRow('关于', BeatTheme.TEXT, () => {
            router.pushUrl({ url: 'pages/About' });
          })
          Text('本地数据保存在设备数据库，可随时导出备份。登录账号后可开启云同步，实现云备份与多设备同步。')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(20)
        .alignItems(HorizontalAlign.Start)
      }
      .padding({ left: 16, right: 16, top: 12, bottom: this.safeBottom + this.bottomPad })
      .width('100%')
      .constraintSize({ maxWidth: BeatBreakpoint.sheetMax() })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(BeatTheme.BG)
  }

  /** 半模态内容：按 sheetMode 切换（tools 工具箱管理 / collect 收集清单 / share 共享清单） */
  @Builder
  sheetBuilder() {
    // 折叠屏展开态：二级 Sheet 内容列限宽居中
    Column() {
      Column() {
        if (this.sheetMode === 'tools') {
          ToolsManageSheet({
            onToast: (msg: string) => {
              this.onToast(msg);
            }
          })
        } else if (this.sheetMode === 'share') {
          PrivacyListSheet({ mode: 'share' })
        } else {
          PrivacyListSheet({ mode: 'collect' })
        }
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: BeatBreakpoint.sheetMax() })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
  }

  /** 打开隐私清单 Sheet（mode：'collect' 收集清单 / 'share' 共享清单），先切内容再弹层 */
  private openPrivacyList(mode: string): void {
    this.sheetMode = mode;
    this.sheetShow = true;
  }
}
