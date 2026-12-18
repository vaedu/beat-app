/**
 * TMR-028：旧版本（HarmonyOS 5.1.1(19) 及之前）后台提醒降级。
 * 使用 Calendar Kit 在系统日历中创建带提醒的日程，代替代理提醒；
 * 新版本仍走 BeatReminder 的 reminderAgentManager。
 */
import { calendarManager } from '@kit.CalendarKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';

const DOMAIN: number = 0x0001;
const TAG: string = 'BeatLegacyReminder';
const CALENDAR_NAME: string = 'Beat计薪';

export class BeatLegacyReminder {
  private static calendar: calendarManager.Calendar | null = null;
  private static ctx: common.UIAbilityContext | null = null;

  /** 启动时注入 Ability 上下文，便于应用重启后撤销日历提醒 */
  static init(ctx: common.UIAbilityContext): void {
    BeatLegacyReminder.ctx = ctx;
  }

  /** 旧版本判定：HarmonyOS 5.1.1(19) 及之前 */
  static isLegacyDevice(): boolean {
    return deviceInfo.sdkApiVersion <= 19;
  }

  /**
   * 创建日历提醒；成功返回 true，失败/未授权返回 false（调用方回退代理提醒或前台提醒）。
   * alertMin 为提醒时长（分钟），elapsedMs 为已累计时长。
   */
  static async schedule(ctx: common.UIAbilityContext, alertMin: number, elapsedMs: number): Promise<boolean> {
    if (!BeatLegacyReminder.isLegacyDevice() || alertMin <= 0) {
      return false;
    }
    const remainingMs: number = alertMin * 60000 - elapsedMs;
    if (remainingMs <= 0) {
      return false;
    }
    BeatLegacyReminder.ctx = ctx;
    try {
      const granted: boolean = await BeatLegacyReminder.ensurePermission(ctx);
      if (!granted) {
        return false;
      }
      const calendar: calendarManager.Calendar | null = await BeatLegacyReminder.ensureCalendar(ctx);
      if (calendar === null) {
        return false;
      }
      await BeatLegacyReminder.cancel();
      const start: number = Date.now() + remainingMs;
      const event: calendarManager.Event = {
        title: '计时提醒',
        type: calendarManager.EventType.NORMAL,
        startTime: start,
        endTime: start + 60000,
        reminderTime: [0],
        description: '已计时 ' + alertMin + ' 分钟，来看看成果吧'
      };
      const id: number = await calendar.addEvent(event);
      await BeatStore.getInstance().saveLegacyReminderId(id);
      hilog.info(DOMAIN, TAG, 'calendar reminder created id=%{public}d', id);
      return true;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'calendar reminder failed %{public}d %{public}s', err.code, err.message);
      return false;
    }
  }

  /** 撤销已创建的日历提醒日程 */
  static async cancel(): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    const id: number = await store.loadLegacyReminderId();
    if (id < 0) {
      return;
    }
    await store.clearLegacyReminderId();
    try {
      const calendar: calendarManager.Calendar | null = await BeatLegacyReminder.ensureCalendar(
        BeatLegacyReminder.ctx);
      if (calendar !== null) {
        await calendar.deleteEvent(id);
      }
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.info(DOMAIN, TAG, 'calendar reminder cancel %{public}d %{public}s', err.code, err.message);
    }
  }

  private static async ensurePermission(ctx: common.UIAbilityContext): Promise<boolean> {
    const permissions: Permissions[] = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(ctx, permissions);
      const codes: number[] = result.authResults;
      for (let i: number = 0; i < codes.length; i++) {
        if (codes[i] !== 0) {
          return false;
        }
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  private static async ensureCalendar(ctx: common.UIAbilityContext | null): Promise<calendarManager.Calendar | null> {
    if (ctx === null) {
      return null;
    }
    if (BeatLegacyReminder.calendar !== null) {
      return BeatLegacyReminder.calendar;
    }
    const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
    const account: calendarManager.CalendarAccount = {
      name: CALENDAR_NAME,
      type: calendarManager.CalendarType.LOCAL,
      displayName: CALENDAR_NAME
    };
    try {
      const cal: calendarManager.Calendar = await mgr.getCalendar(account);
      BeatLegacyReminder.calendar = cal;
      return cal;
    } catch (e) {
      try {
        const cal: calendarManager.Calendar = await mgr.createCalendar(account);
        const config: calendarManager.CalendarConfig = {
          enableReminder: true,
          color: '#4F6EF7'
        };
        await cal.setConfig(config);
        BeatLegacyReminder.calendar = cal;
        return cal;
      } catch (e2) {
        return null;
      }
    }
  }
}
