import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, display } from '@kit.ArkUI';
import { BEAT_REMINDER_URI } from '../service/BeatReminder';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatStore } from '../data/BeatStore';
import { BeatSync } from '../service/BeatSync';
import { BeatTimerSync } from '../service/BeatTimerSync';
import { BeatMigration } from '../service/BeatMigration';
import { BeatPomo } from '../service/BeatPomo';
import { BeatLegacyReminder } from '../service/BeatLegacyReminder';
import { BeatBreakpoint } from '../utils/BeatBreakpoint';

const DOMAIN = 0x0000;
/** 底部安全区避让下限（vp）：UX 规范要求导航条底部避让不小于 28vp */
const MIN_SAFE_BOTTOM_VP: number = 28;

export default class EntryAbility extends UIAbility {
  /** 主窗口引用：供 onConfigurationUpdate 刷新系统栏内容色 */
  private win: window.Window | null = null;
  /** 窗口尺寸变化监听引用（用于注销） */
  private sizeChangeCb: ((size: window.Size) => void) | null = null;
  /** 安全区变化监听引用（用于注销） */
  private avoidAreaCb: ((options: window.AvoidAreaOptions) => void) | null = null;
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    EntryAbility.markReminderClick(want);
    EntryAbility.seedSysDark(this.context.config);
    // TMR-028：旧版本日历提醒需要在重启后仍能撤销日程
    BeatLegacyReminder.init(this.context);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onNewWant');
    EntryAbility.markReminderClick(want);
  }

  /** 提醒通知点击拉起本应用（TMR-024）：置位计数标记，由 Index 立即校验会话状态 */
  private static markReminderClick(want: Want): void {
    if (want.uri === BEAT_REMINDER_URI) {
      const n: number | undefined = AppStorage.get<number>('beatReminderClick');
      AppStorage.setOrCreate('beatReminderClick', (n === undefined ? 0 : n) + 1);
    }
  }

  /** 启动期以 Ability 级配置初始化系统深浅色（beatSysDark）。
   * 卸载重装后系统已是深色时：窗口级 mediaquery 初值为滞后浅色（窗口配置尚未随系统刷新），
   * 且此后配置不再变化、onConfigurationUpdate 不触发，跟随系统深色因此失效；
   * Ability 级 config.colorMode 与 onConfigurationUpdate 同源（真机已验证可靠），
   * 在 onCreate 即为正确系统值，这里提前写入供 Index 启动取用 */
  private static seedSysDark(cfg: Configuration): void {
    if (cfg.colorMode === undefined ||
      cfg.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET) {
      return;
    }
    const sysDark: boolean = cfg.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    hilog.info(DOMAIN, 'testTag', 'seedSysDark=%{public}s (ability config)', String(sysDark));
    AppStorage.setOrCreate('beatSysDark', sysDark);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // 显式恢复"跟随系统深浅色"（官方文档要求，否则部分机型窗口级配置不随系统刷新，
    // mediaquery prefers-color-scheme 停留在启动初值）。
    // 必须在 loadContent 前：卸载重装后系统已是深色时，新装应用窗口配置默认浅色，
    // 先恢复跟随再加载页面，窗口才会在页面读 mediaquery 前同步为系统深色
    try {
      this.context.getApplicationContext()
        .setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'setColorMode NOT_SET failed: %{public}s', JSON.stringify(err));
    }
    EntryAbility.seedSysDark(this.context.config);

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });

    // 沉浸式：内容全屏延伸到状态栏 / 导航栏后面，系统栏透明
    windowStage.getMainWindow((err, win) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to get main window. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      try {
        this.win = win;
        win.setWindowLayoutFullScreen(true)
          .then(() => {
            this.updateSafeInsets(win);
          })
          .catch(() => {
          });
        this.applySystemBar(BeatTheme.isDark());
        // 折叠/展开、分屏、旋转均通过窗口尺寸变化驱动布局断点
        const sizeCb = (size: window.Size): void => {
          this.publishWindowMetrics(win);
        };
        this.sizeChangeCb = sizeCb;
        win.on('windowSizeChange', sizeCb);
        const avoidCb = (options: window.AvoidAreaOptions): void => {
          this.updateSafeInsets(win);
        };
        this.avoidAreaCb = avoidCb;
        win.on('avoidAreaChange', avoidCb);
        this.publishWindowMetrics(win);
      } catch (err) {
        hilog.error(DOMAIN, 'testTag', 'Failed to set immersive window. Cause: %{public}s', JSON.stringify(err));
      }
    });
  }

  /** 当前默认屏幕的像素密度（px/vp），作为兜底值；页面侧用 UIContext.px2vp 精确换算 */
  private currentDensity(): number {
    try {
      const disp: display.Display = display.getDefaultDisplaySync();
      if (disp.densityPixels > 0) {
        return disp.densityPixels;
      }
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to get default display. Cause: %{public}s', JSON.stringify(err));
    }
    return 3;
  }

  /** 计算窗口宽度（vp）并发布宽度与断点，同时兜底刷新安全区 */
  private publishWindowMetrics(win: window.Window): void {
    try {
      const scale: number = this.currentDensity();
      const props: window.WindowProperties = win.getWindowProperties();
      const widthVp: number = Math.round(props.windowRect.width / scale);
      AppStorage.setOrCreate('beatWinW', widthVp);
      AppStorage.setOrCreate('beatBp', BeatBreakpoint.bpValueOf(widthVp));
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to publish window metrics. Cause: %{public}s', JSON.stringify(err));
    }
    this.updateSafeInsets(win);
  }

  /** 系统深浅色变化（运行期唯一可靠驱动，真机日志证实）：
   * 切换主题调色板并全量刷新界面（跟随系统开时生效，否则用应用内深色开关） */
  onConfigurationUpdate(newConfig: Configuration): void {
    const sysDark: boolean = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    // 系统深色当前值存 AppStorage：SettingsSheet 等处复评用（运行期 mediaquery 为滞后值，不可信）
    AppStorage.setOrCreate('beatSysDark', sysDark);
    const store: BeatStore = BeatStore.getInstance();
    const dark: boolean = store.settings.followSystemDark ? sysDark : store.settings.darkMode;
    hilog.info(DOMAIN, 'testTag',
      'onConfigurationUpdate: sysDark=%{public}s followSystemDark=%{public}s darkMode=%{public}s effectiveDark=%{public}s',
      String(sysDark), String(store.settings.followSystemDark),
      String(store.settings.darkMode), String(dark));
    BeatTheme.applyDark(dark);
    store.bumpVersion();
    this.applySystemBar(dark);
  }

  /** 沉浸式系统栏：透明底，内容色随深浅色切换 */
  private applySystemBar(dark: boolean): void {
    if (this.win === null) {
      return;
    }
    try {
      this.win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: dark ? '#FFFFFF' : '#1F2329',
        navigationBarColor: '#00000000',
        navigationBarContentColor: dark ? '#FFFFFF' : '#1F2329'
      });
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set system bar. Cause: %{public}s', JSON.stringify(err));
    }
  }

  /** 读取状态栏 / 手势条安全区高度（vp），发布到 AppStorage 供页面沉浸式适配 */
  private updateSafeInsets(win: window.Window): void {
    try {
      const scale: number = this.currentDensity();
      const sys: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const nav: window.AvoidArea =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      AppStorage.setOrCreate('beatSafeTop', sys.topRect.height / scale);
      // 底部避让高度取系统导航区与手势指示条的最大值：
      // 手势导航取指示条高度，三键/虚拟导航条取系统导航区高度，保证各设备均 ≥28vp 抬高
      const bottomPx: number = Math.max(sys.bottomRect.height, nav.bottomRect.height);
      // 同时发布原始 px，由页面用 UIContext.px2vp 按当前窗口密度换算（折叠屏内外屏密度不同）
      AppStorage.setOrCreate('beatSafeBottomPx', bottomPx);
      // 折叠屏展开态等场景实际避让区可能略小于 28vp：夹紧到下限，确保导航条底部避让 ≥28vp
      let bottomVp: number = bottomPx / scale;
      if (!Number.isFinite(bottomVp) || bottomVp < MIN_SAFE_BOTTOM_VP) {
        bottomVp = MIN_SAFE_BOTTOM_VP;
      }
      AppStorage.setOrCreate('beatSafeBottom', bottomVp);
      hilog.info(DOMAIN, 'testTag', 'safeInsets bottomPx=%{public}d bottomVp=%{public}s', bottomPx, String(bottomVp));
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to get avoid area. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
    if (this.win !== null) {
      try {
        if (this.sizeChangeCb !== null) {
          this.win.off('windowSizeChange', this.sizeChangeCb);
        }
        if (this.avoidAreaCb !== null) {
          this.win.off('avoidAreaChange', this.avoidAreaCb);
        }
      } catch (err) {
        hilog.error(DOMAIN, 'testTag', 'Failed to unregister window listeners. Cause: %{public}s',
          JSON.stringify(err));
      }
    }
    this.sizeChangeCb = null;
    this.avoidAreaCb = null;
    this.win = null;
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    // 番茄钟前台标记：前台完成走应用内响铃，后台完成交由代理提醒系统响铃
    BeatPomo.getInstance().setForeground(true);
    // 回前台补推待同步队列（未初始化/未登录时同步循环自然退出）
    BeatSync.scheduleNow();
    // 回前台补报待补报计时操作（TMR-02 ~ 06；无待补报/未登录时循环自然退出）
    BeatTimerSync.flush(null).catch((e: object) => {
      hilog.error(DOMAIN, 'testTag', 'timer op replay failed: %{public}s', JSON.stringify(e));
    });
    // 游客数据迁移：回前台静默恢复未完成的迁移任务（MIG-011；冷启动早于初始化时自动跳过）
    BeatMigration.resumeSilently();
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
    BeatPomo.getInstance().setForeground(false);
  }
}