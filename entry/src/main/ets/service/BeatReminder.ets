/**
 * 后台代理提醒服务（需求 TMR-022 / 023 / 024）：
 * - 提醒时间 = 当前时间 + (提醒时长 − 已累计时长)；登记前先撤销旧提醒，同一时间只登记 1 条
 * - 开始/继续计时登记，暂停/结束/取消撤销；reminderId 持久化，应用重启后仍可撤销
 * - 错误码降级（TMR-023）：
 *   1700001 通知未授权——授权被拒后再调授权接口不会再弹窗，只能引导用户去系统通知设置；
 *   1700002 无代理提醒权限——本次会话降级为前台提醒，不重复重试；
 *   1700003/1700004/1700007 等按异常记录日志
 * - 提醒通知点击经 wantAgent 拉起本应用（uri = BEAT_REMINDER_URI），由入口校验会话状态
 */
import { reminderAgentManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';
import { BeatLegacyReminder } from './BeatLegacyReminder';

const DOMAIN = 0x0001;
const TAG = 'BeatReminder';

/** 与 AppScope/app.json5 的 bundleName 保持一致 */
const BUNDLE_NAME = 'com.vaedu.bate';
/** 提醒通知点击后拉起本应用的 uri 标识（TMR-024） */
export const BEAT_REMINDER_URI = 'beat://timer-reminder';
/** 代理提醒使用的通知 id（固定，便于识别与覆盖） */
const REMINDER_NOTIFICATION_ID = 1001;
/** 番茄钟进行中通知 id（普通通知，与代理提醒 1001 区分，专用覆盖/清除） */
const POMO_NOTIFICATION_ID = 1002;
/** 主页计时进行中通知 id（运行中每秒刷新已计时长与预计收入） */
const TIMER_NOTIFICATION_ID = 1003;
/** 目标达成等事件通知 id（NTF-005，站内通知之外的系统通知栏通知） */
const GOAL_NOTIFICATION_ID = 1004;

export enum BeatReminderResult {
  /** 无需登记（提醒时长为 0 或已达到提醒时长） */
  NONE = 0,
  /** 已登记后台提醒 */
  OK = 1,
  /** 1700001：通知未授权，需引导用户去系统通知设置 */
  NOTIFICATION_DISABLED = 2,
  /** 1700002：无代理提醒权限，本会话降级为前台提醒 */
  NO_PERMISSION = 3,
  /** 本会话已降级为前台提醒，不再重复尝试 */
  DEGRADED = 4
}

export class BeatReminder {
  /** 本会话是否已因 1700002 降级（进程内存，新一轮计时开始时重置） */
  private static degraded: boolean = false;

  /** 新计时会话开始：重置降级标志，允许再次尝试代理提醒 */
  static resetSession(): void {
    BeatReminder.degraded = false;
  }

  static isDegraded(): boolean {
    return BeatReminder.degraded;
  }

  /**
   * 登记倒计时代理提醒：先撤销旧的，保证同一时间只有 1 条。
   * alertMin 提醒时长（分钟，0 关闭）；elapsedMs 已累计时长（毫秒）。
   */
  static async schedule(alertMin: number, elapsedMs: number): Promise<BeatReminderResult> {
    if (BeatReminder.degraded) {
      return BeatReminderResult.DEGRADED;
    }
    if (alertMin <= 0) {
      return BeatReminderResult.NONE;
    }
    const remainingMs: number = alertMin * 60000 - elapsedMs;
    if (remainingMs <= 0) {
      return BeatReminderResult.NONE;
    }
    await BeatReminder.cancel();
    const req: reminderAgentManager.ReminderRequestTimer = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_TIMER,
      triggerTimeInSeconds: Math.ceil(remainingMs / 1000),
      title: '计时提醒',
      content: '已计时 ' + alertMin + ' 分钟，来看看成果吧',
      expiredContent: '计时提醒已结束',
      notificationId: REMINDER_NOTIFICATION_ID,
      // 内容资讯渠道：仅通知中心展示，无铃声/振动/横幅（去掉提醒铃声）
      slotType: notificationManager.SlotType.CONTENT_INFORMATION,
      // 0 = 不播代理提醒自带提示音，跟随通知渠道（该渠道静默）
      ringDuration: 0,
      tapDismissed: true,
      wantAgent: {
        pkgName: BUNDLE_NAME,
        abilityName: 'EntryAbility',
        uri: BEAT_REMINDER_URI
      }
    };
    try {
      const reminderId: number = await reminderAgentManager.publishReminder(req);
      await BeatStore.getInstance().saveAgentReminderId(reminderId);
      hilog.info(DOMAIN, TAG, 'publishReminder ok, id=%{public}d', reminderId);
      return BeatReminderResult.OK;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      if (err.code === 1700001) {
        hilog.warn(DOMAIN, TAG, 'publishReminder 1700001 notification disabled');
        return BeatReminderResult.NOTIFICATION_DISABLED;
      }
      if (err.code === 1700002) {
        BeatReminder.degraded = true;
        hilog.warn(DOMAIN, TAG, 'publishReminder 1700002 no permission, degrade to foreground');
        return BeatReminderResult.NO_PERMISSION;
      }
      // 1700003 提醒不存在 / 1700004 包名不存在 / 1700007 参数错误等：记录日志
      hilog.error(DOMAIN, TAG, 'publishReminder err %{public}d %{public}s', err.code, err.message);
      return BeatReminderResult.NONE;
    }
  }

  /** 撤销当前登记的后台提醒（暂停/结束/取消/前台已提醒时调用） */
  static async cancel(): Promise<void> {
    await BeatLegacyReminder.cancel();
    const store: BeatStore = BeatStore.getInstance();
    const reminderId: number = await store.loadAgentReminderId();
    if (reminderId < 0) {
      return;
    }
    await store.clearAgentReminderId();
    try {
      await reminderAgentManager.cancelReminder(reminderId);
      hilog.info(DOMAIN, TAG, 'cancelReminder ok, id=%{public}d', reminderId);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      // 1700003 提醒不存在（已触发或已被系统清理）属正常情况
      hilog.info(DOMAIN, TAG, 'cancelReminder %{public}d %{public}s', err.code, err.message);
    }
  }

  /** 当前是否已登记后台提醒 */
  static async hasScheduled(): Promise<boolean> {
    return await BeatStore.getInstance().loadAgentReminderId() >= 0;
  }

  /** 发布/覆盖番茄钟通知（开始、整分刷新、完成时调用；通知未授权时静默失败） */
  static async publishPomoNotification(title: string, text: string): Promise<void> {
    const request: notificationManager.NotificationRequest = {
      id: POMO_NOTIFICATION_ID,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: text
        }
      }
    };
    try {
      await notificationManager.publish(request);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'publishPomoNotification %{public}d %{public}s', err.code, err.message);
    }
  }

  /** NTF-005：发布目标达成等事件的系统通知栏通知（需已授权通知；未授权时静默失败） */
  static async publishGoalNotification(title: string, text: string): Promise<void> {
    const request: notificationManager.NotificationRequest = {
      id: GOAL_NOTIFICATION_ID,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: text
        }
      }
    };
    try {
      await notificationManager.publish(request);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'publishGoalNotification %{public}d %{public}s', err.code, err.message);
    }
  }

  /** 清除番茄钟通知（暂停/重置/组件销毁时调用） */
  static async cancelPomoNotification(): Promise<void> {    try {
      await notificationManager.cancel(POMO_NOTIFICATION_ID);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'cancelPomoNotification %{public}d %{public}s', err.code, err.message);
    }
  }

  /**
   * 登记番茄钟完成时刻的代理提醒（TOOL-020a）：独立槽位（pomo_reminder_id），
   * 与计时提醒互不影响；应用退后台被挂起/被杀后仍能在结束时刻收到完成提醒。
   * ringSec > 0：到点响自定义铃声（rawfile/pomo_ring.wav）ringSec 秒并伴随振动（闹钟级，系统代理播放）；
   * ringSec = 0：不响铃，仅通知栏展示（跟随内容资讯渠道静默）。
   * 触发时使用番茄钟通知 id 1002，覆盖倒计时通知，无双重打扰。
   */
  static async schedulePomoReminder(triggerSec: number, title: string, content: string, ringSec: number): Promise<void> {
    if (triggerSec <= 0) {
      return;
    }
    await BeatReminder.cancelPomoReminder();
    const req: reminderAgentManager.ReminderRequestTimer = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_TIMER,
      triggerTimeInSeconds: triggerSec,
      title: title,
      content: content,
      expiredContent: '番茄钟提醒已结束',
      notificationId: POMO_NOTIFICATION_ID,
      // 内容资讯渠道：仅通知中心展示，无铃声/振动/横幅（响铃由 ringDuration+customRingUri 提供）
      slotType: notificationManager.SlotType.CONTENT_INFORMATION,
      // 0 = 跟随渠道（静默）；>0 = 响 customRingUri 自定义铃声指定秒数并伴随振动
      ringDuration: ringSec > 0 ? Math.min(60, Math.round(ringSec)) : 0,
      customRingUri: 'pomo_ring.wav',
      tapDismissed: true,
      wantAgent: {
        pkgName: BUNDLE_NAME,
        abilityName: 'EntryAbility',
        uri: BEAT_REMINDER_URI
      }
    };
    try {
      const reminderId: number = await reminderAgentManager.publishReminder(req);
      await BeatStore.getInstance().savePomoReminderId(reminderId);
      hilog.info(DOMAIN, TAG, 'schedulePomoReminder ok, id=%{public}d', reminderId);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'schedulePomoReminder %{public}d %{public}s', err.code, err.message);
    }
  }

  /** 撤销番茄钟完成时刻的代理提醒（暂停/重置/阶段到点时调用） */
  static async cancelPomoReminder(): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    const reminderId: number = await store.loadPomoReminderId();
    if (reminderId < 0) {
      return;
    }
    await store.clearPomoReminderId();
    try {
      await reminderAgentManager.cancelReminder(reminderId);
      hilog.info(DOMAIN, TAG, 'cancelPomoReminder ok, id=%{public}d', reminderId);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      // 1700003 提醒不存在（已触发或已被系统清理）属正常情况
      hilog.info(DOMAIN, TAG, 'cancelPomoReminder %{public}d %{public}s', err.code, err.message);
    }
  }

  /** 发布/覆盖主页计时进行中通知（运行中每秒刷新；通知未授权时静默失败） */
  static async publishTimerNotification(title: string, text: string): Promise<void> {
    const request: notificationManager.NotificationRequest = {
      id: TIMER_NOTIFICATION_ID,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: text
        }
      }
    };
    try {
      await notificationManager.publish(request);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'publishTimerNotification %{public}d %{public}s', err.code, err.message);
    }
  }

  /** 清除主页计时进行中通知（结束/他端结束时调用） */
  static async cancelTimerNotification(): Promise<void> {
    try {
      await notificationManager.cancel(TIMER_NOTIFICATION_ID);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'cancelTimerNotification %{public}d %{public}s', err.code, err.message);
    }
  }

  /** 通知是否已授权 */
  static async isNotificationEnabled(): Promise<boolean> {
    try {
      return await notificationManager.isNotificationEnabled();
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'isNotificationEnabled %{public}d %{public}s', err.code, err.message);
      return false;
    }
  }

  /**
   * 请求通知授权（仅首次调用弹窗；用户拒绝后不会再弹窗）。
   * 返回请求后是否已授权。
   */
  static async requestAuth(ctx: common.UIAbilityContext): Promise<boolean> {
    const enabled: boolean = await BeatReminder.isNotificationEnabled();
    if (enabled) {
      return true;
    }
    try {
      await notificationManager.requestEnableNotification(ctx);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      // 1600004 用户拒绝授权：后续只能通过 openNotificationSettings 引导
      hilog.warn(DOMAIN, TAG, 'requestEnableNotification %{public}d %{public}s', err.code, err.message);
    }
    return await BeatReminder.isNotificationEnabled();
  }

  /**
   * 拉起通知管理设置半模态弹窗（授权被拒后的引导入口，TMR-023）。
   * 返回设置后是否已开启通知。
   */
  static async openNotificationSettings(ctx: common.UIAbilityContext): Promise<boolean> {
    try {
      await notificationManager.openNotificationSettingsWithResult(ctx);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'openNotificationSettings %{public}d %{public}s', err.code, err.message);
    }
    return await BeatReminder.isNotificationEnabled();
  }
}
