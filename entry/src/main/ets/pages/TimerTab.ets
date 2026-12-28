/**
 * 计时页：计时圈圈（开始/暂停/分段/结束）+ 今日汇总 + 分段记录 + 沿用昨日
 * 计时状态持久化（应用重启自动恢复），跨天提醒 / 时长提醒 / 激励弹窗
 * 后台计时提醒（TMR-022/023）：开始/继续登记代理提醒，暂停/结束撤销，降级为前台提醒
 */
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BeatStore } from '../data/BeatStore';
import { BeatPayCalc } from '../service/BeatPayCalc';
import { BeatReminder, BeatReminderResult } from '../service/BeatReminder';
import { BeatLegacyReminder } from '../service/BeatLegacyReminder';
import { BeatTimerSync, BeatTimerRemoteEndPending, BeatTimerRegSeg } from '../service/BeatTimerSync';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatVibro } from '../utils/BeatVibro';
import { BeatWorkRecord, BeatLap, BeatTimerState } from '../model/BeatModels';
import { BeatApiTimerSession } from '../api/BeatApiModels';
import { BeatApiError } from '../api/BeatHttp';
import { BeatMigration } from '../service/BeatMigration';

const PAY_MODE_NAMES: string[] = ['法定倍率（3x/2x/1.5x）', '自定义三档费率'];

@Component
export struct TimerTab {
  onToast: (msg: string) => void = (msg: string) => {};
  onMotivation: () => void = () => {};

  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  /** 他端结束本地会话通知（TMR-025/030，Index 校验后置位） */
  @StorageLink('beatSessionEnded') @Watch('onSessionEndedRemote') sessionEnded: number = 0;
  /** 深色生效值：翻转时通过 if/else 分支销毁重建，重新读取 BeatTheme 调色板 */
  @StorageLink('beatDark') darkTheme: boolean = false;
  /** 窗口宽度断点：折叠屏展开态（md/lg）切换双栏布局 */
  @StorageLink('beatBp') beatBp: number = 0;
  /** 底部导航条安全区高度（vp）：底部内容/弹层需向上避让，避免被导航条遮挡 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State running: boolean = false;
  @State paused: boolean = false;
  @State elapsedMs: number = 0;
  @State laps: BeatLap[] = [];
  @State startYmd: string = '';
  @State todayHStr: string = '0.0h';
  @State todayEStr: string = '¥0.00';
  @State todayLapCount: number = 0;
  @State estimateStr: string = '¥0.00';
  @State rateStr: string = '';
  @State ringProgress: number = 0;
  /** 圆环点击弹出的计薪设置（确定后同步生效） */
  @State payShow: boolean = false;
  @State payModeIdx: number = 0;
  @State payRateStr: string = '25';
  @State payThStr: string = '8';
  @State payCOt: string = '1.5X';
  @State payCRest: string = '2X';
  @State payCHol: string = '3X';

  private store: BeatStore = BeatStore.getInstance();
  private intervalId: number = -1;
  private startTs: number = 0;
  private lapStartTs: number = 0;
  private crossWarned: boolean = false;
  private alertFired: boolean = false;
  private inited: boolean = false;
  /** 上次对齐后台提醒时使用的提醒时长（分钟），用于设置变化时重排/撤销 */
  private lastAlertMin: number = -1;
  /** 服务端计时会话 ID（API-TMR-02 登记用；'' 表示本地会话未关联服务端） */
  private sessionId: string = '';
  /** 交互式暂停/继续/结束请求在途（防并发点击竞态） */
  private opInFlight: boolean = false;
  /** 他端结束多计时间待决弹窗已展示（防重复弹窗） */
  private remoteEndPromptShown: boolean = false;
  /** 状态栏运行通知上次发布秒（秒级节流，tick 250ms 触发） */
  private lastNotifySec: number = -1;

  aboutToAppear(): void {
    this.restore();
  }

  aboutToDisappear(): void {
    this.stopTick();
  }

  private async restore(): Promise<void> {
    if (this.inited) {
      return;
    }
    this.inited = true;
    const st: BeatTimerState | null = await this.store.loadTimerState();
    if (st !== null) {
      this.running = st.running;
      this.paused = st.paused;
      this.startTs = st.startTs;
      this.elapsedMs = st.elapsed;
      this.lapStartTs = st.lapStartTs;
      this.laps = st.laps;
      this.startYmd = st.startYmd;
      this.crossWarned = st.crossWarned;
      this.alertFired = st.alertFired;
      this.sessionId = st.sessionId;
      if (this.running && !this.paused) {
        this.elapsedMs = Date.now() - this.startTs;
        this.startTick();
      }
    }
    // TMR-022：恢复时对齐后台提醒（系统仍持有重启前登记的提醒）
    await this.reconcileReminderOnRestore();
    this.lastAlertMin = this.store.settings.alertMin;
    this.refreshAll();
    // 他端结束多计时间待决（应用重启后仍需用户选择保存/丢弃）
    await this.promptRemoteEndPending();
  }

  /** 应用重启后对齐系统中的代理提醒：仍有剩余时间且未触发则保留，否则撤销 */
  private async reconcileReminderOnRestore(): Promise<void> {
    const alertMin: number = this.store.settings.alertMin;
    const keep: boolean = this.running && !this.paused && !this.alertFired
      && alertMin > 0 && this.elapsedMs < alertMin * 60000
      && await BeatReminder.hasScheduled();
    if (!keep) {
      await BeatReminder.cancel();
    }
  }

  private isIdle(): boolean {
    return !this.running && !this.paused;
  }

  /** 是否宽屏（md/lg）：计时页双栏布局 */
  private isWide(): boolean {
    return this.beatBp >= 1;
  }

  private syncActive(): void {
    if (this.isIdle()) {
      this.store.activeTimer = null;
      return;
    }
    const st: BeatTimerState = new BeatTimerState();
    st.running = this.running;
    st.paused = this.paused;
    st.startTs = this.startTs;
    st.elapsed = this.elapsedMs;
    st.lapStartTs = this.lapStartTs;
    st.laps = this.laps;
    st.startYmd = this.startYmd;
    st.crossWarned = this.crossWarned;
    st.alertFired = this.alertFired;
    st.sessionId = this.sessionId;
    this.store.activeTimer = st;
  }

  private async persist(): Promise<void> {
    const st: BeatTimerState = new BeatTimerState();
    st.running = this.running;
    st.paused = this.paused;
    st.startTs = this.startTs;
    st.elapsed = this.elapsedMs;
    st.lapStartTs = this.lapStartTs;
    st.laps = this.laps;
    st.startYmd = this.startYmd;
    st.crossWarned = this.crossWarned;
    st.alertFired = this.alertFired;
    st.sessionId = this.sessionId;
    await this.store.saveTimerState(st);
  }

  onVersionChange(): void {
    this.refreshAll();
    this.onAlertMinChanged();
  }

  /** 提醒时长设置变化时对齐后台提醒：调为 0 或已提醒则撤销，否则按剩余时间重排 */
  private onAlertMinChanged(): void {
    const alertMin: number = this.store.settings.alertMin;
    if (alertMin === this.lastAlertMin) {
      return;
    }
    this.lastAlertMin = alertMin;
    if (!this.running || this.paused) {
      return;
    }
    if (this.alertFired || alertMin <= 0) {
      BeatReminder.cancel();
    } else {
      this.scheduleReminder();
    }
  }

  /**
   * TMR-022/023：登记/重排后台提醒并处理降级。
   * 提醒时间 = 当前时间 + (提醒时长 − 已累计时长)。
   */
  private async scheduleReminder(): Promise<void> {
    const alertMin: number = this.store.settings.alertMin;
    if (!this.running || this.paused || this.alertFired || alertMin <= 0) {
      return;
    }
    // TMR-028：旧版本（API 19 及之前）用 Calendar Kit 日程提醒，失败再回退代理提醒
    if (BeatLegacyReminder.isLegacyDevice()) {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const legacyOk: boolean = await BeatLegacyReminder.schedule(ctx, alertMin, this.elapsedMs);
      if (legacyOk) {
        return;
      }
    }
    const result: BeatReminderResult = await BeatReminder.schedule(alertMin, this.elapsedMs);    if (result === BeatReminderResult.NOTIFICATION_DISABLED) {
      // 1700001：通知未授权，且授权被拒后不会再弹窗，只能引导去系统通知设置（TMR-023）
      const ctx = getContext(this) as common.UIAbilityContext;
      AlertDialog.show({
        title: '开启后台提醒',
        message: '后台提醒需要通知权限。开启后应用退后台或被清理也能准点提醒；未开启时仅应用在前台提醒。',
        primaryButton: {
          value: '暂不',
          action: () => {
          }
        },
        secondaryButton: {
          value: '去开启',
          action: (): void => {
            BeatReminder.openNotificationSettings(ctx);
          }
        }
      });
    } else if (result === BeatReminderResult.NO_PERMISSION) {
      // 1700002：无代理提醒权限，本次降级为前台提醒（TMR-007），不重复重试
      this.onToast('当前设备不支持后台提醒，本次将以前台方式提醒');
    }
  }

  /**
   * 他端结束本地会话（TMR-025/030）：重置本地计时界面（清理已由
   * BeatTimerSync.handleRemoteEnded 统一完成：撤销提醒/删本机记录/清登记与计时状态），
   * 随后弹出多计时间待决（保存为独立记录/丢弃）。
   */
  onSessionEndedRemote(): void {
    if (!this.isIdle()) {
      this.running = false;
      this.paused = false;
      this.elapsedMs = 0;
      this.laps = [];
      this.startTs = 0;
      this.lapStartTs = 0;
      this.sessionId = '';
      this.crossWarned = false;
      this.alertFired = false;
      this.store.activeTimer = null;
      this.stopTick();
      BeatReminder.cancel();
      BeatReminder.cancelTimerNotification();
      this.lastNotifySec = -1;
      this.refreshAll();
    }
    this.promptRemoteEndPending().catch(() => {
    });
  }

  /**
   * 他端结束多计时间待决（timer_remote_end）：弹窗让用户选择保存为独立记录或丢弃。
   * remoteEndAt < 0 表示结束时间未知（会话被取消），此时保留的是本机全部已计时间。
   */
  private async promptRemoteEndPending(): Promise<void> {
    if (this.remoteEndPromptShown) {
      return;
    }
    const raw: string | null = await this.store.loadTimerRemoteEnd();
    if (raw === null || raw.length === 0) {
      return;
    }
    let pending: BeatTimerRemoteEndPending;
    try {
      pending = JSON.parse(raw) as BeatTimerRemoteEndPending;
    } catch (e) {
      await this.store.clearTimerRemoteEnd();
      return;
    }
    if (pending === null || pending === undefined || pending.segments === undefined
      || pending.segments.length === 0) {
      await this.store.clearTimerRemoteEnd();
      return;
    }
    let extraMs: number = 0;
    pending.segments.forEach((s: BeatTimerRegSeg) => {
      extraMs += s.endAt - s.startAt;
    });
    if (extraMs <= 0) {
      await this.store.clearTimerRemoteEnd();
      return;
    }
    this.remoteEndPromptShown = true;
    const cancelled: boolean = pending.remoteEndAt < 0;
    const mins: number = Math.max(1, Math.round(extraMs / 60000));
    AlertDialog.show({
      title: cancelled ? '计时已在其他设备取消' : '计时已在其他设备结束',
      message: cancelled
        ? '本机计时已在他端取消。本机已计 ' + mins + ' 分钟尚未保存，可保存为独立工时记录或丢弃。'
        : '本机计时已在他端结束，他端结束之后本机多计了 ' + mins
        + ' 分钟。可将多计时间保存为独立工时记录，或直接丢弃。',
      primaryButton: {
        value: '丢弃',
        action: (): void => {
          this.discardRemoteEndPending();
        }
      },
      secondaryButton: {
        value: '保存为独立记录',
        action: (): void => {
          this.saveRemoteEndPending(pending);
        }
      }
    });
  }

  /** 丢弃他端结束多计时间 */
  private async discardRemoteEndPending(): Promise<void> {
    await this.store.clearTimerRemoteEnd();
    this.onToast('已丢弃多计时间');
  }

  /** 多计时间保存为独立记录（按会话分段与开始时刻规则快照重新计价） */
  private async saveRemoteEndPending(pending: BeatTimerRemoteEndPending): Promise<void> {
    try {
      await BeatTimerSync.saveIndependentRecord(pending);
    } catch (e) {
      this.onToast('保存失败，请稍后重试');
      return;
    }
    await this.store.clearTimerRemoteEnd();
    this.refreshAll();
    this.onToast('已保存为独立记录');
  }

  private refreshAll(): void {
    this.refreshToday();
    this.refreshRate();
    this.refreshEstimate();
    this.syncActive();
  }

  private refreshToday(): void {
    const today: string = BeatFmt.todayYmd();
    const list: BeatWorkRecord[] = this.store.recordsOf(today);
    let ms: number = 0;
    let earn: number = 0;
    let cnt: number = 0;
    list.forEach((r: BeatWorkRecord) => {
      ms += r.duration;
      earn += r.totalEarn;
      cnt += r.laps.length;
    });
    if (!this.isIdle()) {
      ms += this.elapsedMs;
      const sp = BeatPayCalc.splitEarn(this.store.settings, today, this.store.recordsH(today), this.elapsedMs);
      earn += sp.totalEarn;
      cnt += this.laps.length;
    }
    this.todayHStr = BeatFmt.hourOf(ms).toFixed(1) + 'h';
    this.todayEStr = BeatFmt.money(earn);
    this.todayLapCount = cnt;
    // 圆环展示本次会话进度（相对加班阈值），结束/未开始归零（与圆环中心会话时长口径一致）
    const th: number = this.store.settings.overtimeThreshold > 0 ? this.store.settings.overtimeThreshold : 8;
    const progress: number = this.isIdle() ? 0 : Math.min(100, BeatFmt.hourOf(this.elapsedMs) / th * 100);
    this.ringProgress = progress;
  }

  private refreshRate(): void {
    const today: string = BeatFmt.todayYmd();
    const extraH: number = this.isIdle() ? 0 : BeatFmt.hourOf(this.elapsedMs);
    const rate: number = BeatPayCalc.rateFor(this.store.settings, today, this.store.recordsH(today) + extraH);
    this.rateStr = '¥' + rate.toFixed(2) + '/h';
  }

  private refreshEstimate(): void {
    if (this.isIdle()) {
      this.estimateStr = '¥0.00';
      return;
    }
    const today: string = BeatFmt.todayYmd();
    const sp = BeatPayCalc.splitEarn(this.store.settings, this.startYmd, this.store.recordsH(today), this.elapsedMs);
    this.estimateStr = BeatFmt.money(sp.totalEarn);
  }

  private startTick(): void {
    if (this.intervalId >= 0) {
      return;
    }
    this.intervalId = setInterval(() => {
      this.tick();
    }, 250);
  }

  private stopTick(): void {
    if (this.intervalId >= 0) {
      clearInterval(this.intervalId);
      this.intervalId = -1;
    }
  }

  private tick(): void {
    if (!this.running || this.paused) {
      return;
    }
    this.elapsedMs = Date.now() - this.startTs;
    if (this.store.settings.crossDay) {
      const nowYmd: string = BeatFmt.todayYmd();
      if (nowYmd !== this.startYmd && !this.crossWarned) {
        this.crossWarned = true;
        this.persist();
        AlertDialog.show({
          title: '跨天提醒',
          message: '计时已跨天，本次工时将整体计入开始日期 ' + this.startYmd + '。',
          confirm: {
            value: '知道了',
            action: () => {
            }
          }
        });
      }
    }
    const alertMin: number = this.store.settings.alertMin;
    if (alertMin > 0 && !this.alertFired && this.elapsedMs >= alertMin * 60000) {
      this.alertFired = true;
      // 前台已达提醒时长：撤销尚未触发的后台提醒，避免双重打扰
      BeatReminder.cancel();
      this.persist();
      this.onToast('已计时 ' + alertMin + ' 分钟');
      // 同步写入通知中心，提醒留痕可回看（铃铛红点）
      this.store.pushNotification('计时提醒', '已计时 ' + alertMin + ' 分钟，来看看成果吧');
      BeatVibro.buzz(this.store.settings.vibrate, this.store.settings.vibLevel);
      if (this.store.settings.motivation) {
        this.onMotivation();
      }
    }
    this.refreshEstimate();
    this.refreshToday();
    this.syncActive();
    this.notifyProgress();
  }

  /** 计时运行中：状态栏通知秒级刷新，时长显示分钟级（向下取整，不四舍五入） */
  private notifyProgress(): void {
    const sec: number = Math.floor(Date.now() / 1000);
    if (sec === this.lastNotifySec) {
      return;
    }
    this.lastNotifySec = sec;
    BeatReminder.publishTimerNotification('计时进行中',
      '已计 ' + this.fmtMin(this.elapsedMs) + ' · 本段预计 ' + this.estimateStr);
  }

  /** 计时分钟文案：不足 1 分钟显示“小于 1 分钟”，其余向下取整（1:00~1:59 都算 1 分钟） */
  private fmtMin(ms: number): string {
    const min: number = Math.floor(ms / 60000);
    return min < 1 ? '小于 1 分钟' : min + ' 分钟';
  }

  private async startTimer(): Promise<void> {
    // MIG-012：本地存在未完成的游客数据迁移时拦截新一轮计时（暂停后继续不受影响）
    if (!this.paused && await BeatMigration.isMigrationBlocking()) {
      this.onToast('游客数据迁移进行中，暂不能开始新计时');
      return;
    }
    if (this.paused) {
      // 继续：API 优先（已登记会话先调 TMR-04，成功/离线入队后才落本地继续）
      if (this.opInFlight) {
        return;
      }
      this.opInFlight = true;
      const nowR: number = Date.now();
      BeatTimerSync.resumeSessionInteractive(nowR).then((r: string): void => {
        this.opInFlight = false;
        this.applyResumeResult(nowR, r);
      }).catch((): void => {
        this.opInFlight = false;
        this.onToast('继续失败，仍处于暂停，请稍后重试');
      });
      return;
    }
    this.startTs = Date.now();
    this.elapsedMs = 0;
    this.lapStartTs = this.startTs;
    this.laps = [];
    this.startYmd = BeatFmt.todayYmd();
    this.crossWarned = false;
    this.alertFired = false;
    this.running = true;
    // 云端互斥（TMR-02）：本地先开始，sessionId 客户端生成；在线立即登记，
    // 离线入待补报队列；409/50001 他端占用走 TMR-031 三选项冲突流
    this.sessionId = util.generateRandomUUID();
    // 新一轮计时：重置会话降级标志并登记后台提醒
    BeatReminder.resetSession();
    this.scheduleReminder();
    this.persist();
    BeatTimerSync.onSessionStarted(this.sessionId, this.startTs, this.startYmd,
      (other: BeatApiTimerSession): void => {
        this.showStartConflict(other);
      }).catch(() => {
      });
    this.startTick();
    this.refreshAll();
    BeatVibro.buzz(this.store.settings.vibrate, this.store.settings.vibLevel);
  }

  /** 继续结果落地：REMOTE_ENDED 由信号重置界面；DONE/OFFLINE/LOCAL_ONLY 落本地继续 */
  private applyResumeResult(now: number, r: string): void {
    if (r === 'REMOTE_ENDED') {
      return;
    }
    if (r === 'REJECTED') {
      this.onToast('继续请求被拒绝，仍处于暂停');
      return;
    }
    if (r === 'RETRY_FAIL' || r === 'OTHER') {
      this.onToast('继续失败，仍处于暂停，请稍后重试');
      return;
    }
    // DONE / OFFLINE / LOCAL_ONLY：落本地继续
    this.startTs = now - this.elapsedMs;
    this.lapStartTs = now;
    this.paused = false;
    this.running = true;
    // 继续：按剩余时间重排后台提醒（TMR-022）
    this.scheduleReminder();
    this.persist();
    this.startTick();
    this.refreshAll();
    BeatVibro.buzz(this.store.settings.vibrate, this.store.settings.vibLevel);
  }

  /**
   * TMR-031 开始冲突三选项（409/50001 他端占用互斥）：
   * - 保留本机：远程结束他端会话（需求 10.4，结束时间默认取本机开始时间，与他端无重叠；
   *   默认时间不合法时由 showKeepLocalTimeChoice 让用户改选），他端记录由服务端落库经 Pull 拉回
   * - 保留对方：放弃本机计时，丢弃待补报操作
   */
  private showStartConflict(other: BeatApiTimerSession): void {
    const otherName: string = other.startDeviceName.length > 0 ? other.startDeviceName : '其他设备';
    AlertDialog.show({
      title: '其他设备正在计时',
      message: '“' + otherName + '”正在计时中，同一账号同时只能有一个计时会话。请选择保留哪一个：',
      primaryButton: {
        value: '保留对方，取消本机',
        action: (): void => {
          BeatTimerSync.abandonLocalSession().then((): void => {
            this.resetLocalSession();
            this.onToast('已取消本机计时');
          }).catch(() => {
          });
        }
      },
      secondaryButton: {
        value: '保留本机，结束他端',
        action: (): void => {
          this.keepLocalFlow(other);
        }
      }
    });
  }

  /** 冲突选项 2 流程：远程结束他端会话；默认结束时间（本机开始时间）不合法时让用户改选 */
  private keepLocalFlow(other: BeatApiTimerSession): void {
    BeatTimerSync.keepLocalSession(other, null).then((r: string): void => {
      if (r === 'NEED_TIME') {
        this.showKeepLocalTimeChoice(other);
        return;
      }
      this.onToast('已结束他端计时，本机继续');
    }).catch((e: object): void => {
      const err: BeatApiError = e as BeatApiError;
      if (err.code === 50004) {
        // 本机开始时间早于对方最后一次操作：提示改选结束时间或其他选项
        this.showKeepLocalTimeChoice(other);
        return;
      }
      this.onToast('结束他端计时失败，本机计时保留待重试');
    });
  }

  /**
   * 默认结束时间被拒（本机开始时间早于对方最后一次操作 / 跨度超 48 小时）：
   * 让用户改选不早于对方最后操作时间的结束时间（该时间晚于本机开始时间，
   * 两段工时会部分重叠），或保留对方并取消本机。
   */
  private showKeepLocalTimeChoice(other: BeatApiTimerSession): void {
    const lastOp: number = BeatTimerSync.lastOpTimeOf(other);
    AlertDialog.show({
      title: '结束时间需调整',
      message: '本机开始时间早于他端最后一次计时操作，不能以本机开始时间结束他端。' +
        '可以他端最后操作时间作为结束时间（该时间晚于本机开始时间，两段工时会部分重叠），' +
        '或保留对方并取消本机计时。',
      primaryButton: {
        value: '保留对方，取消本机',
        action: (): void => {
          BeatTimerSync.abandonLocalSession().then((): void => {
            this.resetLocalSession();
            this.onToast('已取消本机计时');
          }).catch(() => {
          });
        }
      },
      secondaryButton: {
        value: '以他端最后操作时间结束',
        action: (): void => {
          BeatTimerSync.keepLocalSession(other, lastOp).then((r: string): void => {
            if (r === 'NEED_TIME') {
              this.onToast('结束时间仍不合法，请保留对方或稍后重试');
              return;
            }
            this.onToast('已结束他端计时，本机继续');
          }).catch(() => {
            this.onToast('结束他端计时失败，本机计时保留待重试');
          });
        }
      }
    });
  }

  /** 冲突后放弃本机计时：重置本地计时状态（不动他端会话） */
  private resetLocalSession(): void {
    this.running = false;
    this.paused = false;
    this.elapsedMs = 0;
    this.laps = [];
    this.startTs = 0;
    this.lapStartTs = 0;
    this.sessionId = '';
    this.crossWarned = false;
    this.alertFired = false;
    this.store.activeTimer = null;
    this.stopTick();
    this.store.clearTimerState();
    BeatReminder.cancel();
    BeatReminder.cancelTimerNotification();
    this.lastNotifySec = -1;
    this.refreshAll();
  }

  private pauseTimer(): void {
    if (!this.running || this.paused || this.opInFlight) {
      return;
    }
    this.opInFlight = true;
    const now: number = Date.now();
    // 暂停：API 优先（已登记会话先调 TMR-03，成功/离线入队后才落本地暂停）
    BeatTimerSync.pauseSessionInteractive(now).then((r: string): void => {
      this.opInFlight = false;
      this.applyPauseResult(now, r);
    }).catch((): void => {
      this.opInFlight = false;
      this.onToast('暂停失败，计时继续，请稍后重试');
    });
  }

  /** 暂停结果落地：REMOTE_ENDED 由信号重置界面；DONE/OFFLINE/LOCAL_ONLY 落本地暂停 */
  private applyPauseResult(now: number, r: string): void {
    if (r === 'REMOTE_ENDED') {
      return;
    }
    if (r === 'REJECTED') {
      this.onToast('暂停请求被拒绝，计时继续');
      return;
    }
    if (r === 'RETRY_FAIL' || r === 'OTHER') {
      this.onToast('暂停失败，计时继续，请稍后重试');
      return;
    }
    // DONE / OFFLINE / LOCAL_ONLY：落本地暂停
    this.elapsedMs = now - this.startTs;
    // 暂停即分段：结束当前运行段并入分段记录（段时长不含暂停时间），
    // 停表时该段不再重复计入，保证各分段时长之和 = 记录 durationMs
    const segMs: number = now - this.lapStartTs;
    if (segMs > 0) {
      const segSp = BeatPayCalc.splitEarn(this.store.settings, this.startYmd,
        this.store.recordsH(this.startYmd), segMs);
      const next: BeatLap[] = [];
      this.laps.forEach((l: BeatLap) => {
        next.push(l);
      });
      next.push(new BeatLap(segMs, segSp.normalRate, segSp.totalEarn));
      this.laps = next;
      this.lapStartTs = now;
    }
    this.paused = true;
    // 暂停：撤销后台提醒，继续时按剩余时间重排（TMR-022）
    BeatReminder.cancel();
    // 状态栏通知切换为已暂停（保留成果可见），继续后恢复秒级刷新
    this.lastNotifySec = -1;
    BeatReminder.publishTimerNotification('计时已暂停', '已计 ' + this.fmtMin(this.elapsedMs) + '，可继续或结束');
    this.stopTick();
    this.persist();
    this.refreshAll();
    BeatVibro.buzz(this.store.settings.vibrate, this.store.settings.vibLevel);
  }

  private addLap(): void {
    if (!this.running || this.paused) {
      return;
    }
    const now: number = Date.now();
    const lapMs: number = now - this.lapStartTs;
    if (lapMs <= 0) {
      return;
    }
    const sp = BeatPayCalc.splitEarn(this.store.settings, this.startYmd, this.store.recordsH(this.startYmd), lapMs);
    const lap: BeatLap = new BeatLap(lapMs, sp.normalRate, sp.totalEarn);
    const next: BeatLap[] = [];
    this.laps.forEach((l: BeatLap) => {
      next.push(l);
    });
    next.push(lap);
    this.laps = next;
    this.lapStartTs = now;
    this.persist();
    this.refreshToday();
    BeatVibro.buzz(this.store.settings.vibrate, this.store.settings.vibLevel);
  }

  private async stopTimer(): Promise<void> {
    if (this.isIdle() || this.opInFlight) {
      return;
    }
    this.opInFlight = true;
    try {
      const endTs: number = Date.now();
      if (this.running && !this.paused) {
        this.elapsedMs = endTs - this.startTs;
      }
      const sp = BeatPayCalc.splitEarn(this.store.settings, this.startYmd, this.store.recordsH(this.startYmd), this.elapsedMs);
      const laps: BeatLap[] = [];
      let prevEarn: number = 0;
      this.laps.forEach((l: BeatLap) => {
        laps.push(new BeatLap(l.ms, l.rate, l.earn));
        prevEarn += l.earn;
      });
      // 最后一段：运行中停表 = 当前段运行时长；暂停中停表 = 0（暂停时已并入分段，不含暂停时间）
      const lastMs: number = this.paused ? 0 : endTs - this.lapStartTs;
      if (lastMs > 0 && this.elapsedMs > 0) {
        // 尾段金额 = 总额 - 已分段金额，保证分段金额之和等于记录总额
        laps.push(new BeatLap(lastMs, sp.normalRate, Math.max(0, sp.totalEarn - prevEarn)));
      } else if (laps.length > 0 && sp.totalEarn > prevEarn) {
        // 无尾段时尾差并入最后一段
        const last: BeatLap = laps[laps.length - 1];
        laps[laps.length - 1] = new BeatLap(last.ms, last.rate, last.earn + (sp.totalEarn - prevEarn));
      }
      const shift: string = this.store.getShift(this.startYmd);
      // 更正（文档第三节）：记录 endAt = 会话最后一段的结束时间——
      // 运行中结束 = 结束时刻；暂停中结束 = 暂停时刻（最后一段早已在暂停时关闭），
      // 不是点击结束的时间；点击时间（occurredAt）随结束请求单独发送，两者不混用
      const recEnd: number = this.paused ? this.startTs + this.elapsedMs : endTs;
      const rec: BeatWorkRecord = new BeatWorkRecord(this.store.nextId(), this.startTs, recEnd,
        this.elapsedMs, sp.totalEarn, laps, shift, [], '');
      // 结束分流（文档 4.4）+ API 优先：已登记会话先调 TMR-05，成功才落本地；
      // 未登记会话（含未登录/离线未补报开始）→ TMR-015 本地记录直接走常规 Push
      const plan: string = await BeatTimerSync.stopPlan();
      let result: string;
      if (plan === 'TIMER_API') {
        result = await BeatTimerSync.stopSessionInteractive(endTs, rec);
      } else {
        await this.store.addRecord(this.startYmd, rec, 'TIMER');
        BeatTimerSync.onSessionStoppedLocal().catch(() => {
        });
        result = 'DONE';
      }
      if (result === 'REMOTE_ENDED') {
        // 他端已结束/取消：本地已统一清理（handleRemoteEnded），界面由信号重置
        return;
      }
      if (result === 'REJECTED') {
        this.onToast('结束请求被拒绝，计时继续');
        return;
      }
      if (result === 'RETRY_FAIL' || result === 'OTHER') {
        this.onToast('结束失败，计时继续，请稍后重试');
        return;
      }
      if (result === 'LOCAL_ONLY') {
        // 纯本地会话（服务端已无会话/未登记）：本地记录直接走常规 Push
        await this.store.addRecord(this.startYmd, rec, 'TIMER');
        BeatTimerSync.onSessionStoppedLocal().catch(() => {
        });
      }
      // DONE（服务端返回记录已覆盖本地）/ OFFLINE（已离线归档入待补报队列）：本地清理
      this.running = false;
      this.paused = false;
      this.elapsedMs = 0;
      this.laps = [];
      this.startTs = 0;
      this.lapStartTs = 0;
      this.sessionId = '';
      this.crossWarned = false;
      this.alertFired = false;
      this.store.activeTimer = null;
      await this.store.clearTimerState();
      // 结束：撤销后台提醒（TMR-022），清除状态栏运行通知
      await BeatReminder.cancel();
      await BeatReminder.cancelTimerNotification();
      this.lastNotifySec = -1;
      this.stopTick();
      this.refreshAll();
      this.onToast(result === 'OFFLINE' ? '工时已归档，联网后同步' : '工时已归档');
      BeatVibro.buzz(this.store.settings.vibrate, this.store.settings.vibLevel);
      if (this.store.settings.motivation) {
        this.onMotivation();
      }
      // GST-006：首次归档成功后一次性提示数据丢失风险
      const tip: boolean = await this.store.tryGstTipRecord();
      if (tip) {
        this.onToast('已保存。游客数据仅存本机，建议导出 JSON 备份');
      }
    } finally {
      this.opInFlight = false;
    }
  }

  private async reuseYesterday(): Promise<void> {
    const count: number = await this.store.reuseYesterday();
    if (count > 0) {
      this.onToast('已沿用昨日 ' + count + ' 段工时');
    } else {
      this.onToast('昨日暂无工时记录');
    }
  }

  /** 圆环点击：以当前计薪设置为草稿弹出独立设置页，确定后同步计时显示 */
  private openPaySheet(): void {
    const s = this.store.settings;
    this.payModeIdx = s.rateMode === 'custom' ? 1 : 0;
    this.payRateStr = s.baseRate.toString();
    this.payThStr = s.overtimeThreshold.toString();
    this.payCOt = s.customOvertime;
    this.payCRest = s.customRest;
    this.payCHol = s.customHoliday;
    this.payShow = true;
  }

  private payModeOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    PAY_MODE_NAMES.forEach((n: string) => {
      out.push({ value: n });
    });
    return out;
  }

  /** 计薪设置草稿确定：校验后写回设置并同步刷新计时/圆环/预计收入 */
  private async confirmPaySheet(): Promise<void> {
    const base: number = Number(this.payRateStr);
    if (isNaN(base) || base <= 0) {
      this.onToast('请输入有效基准时薪');
      return;
    }
    const th: number = Number(this.payThStr);
    if (isNaN(th) || th <= 0 || th > 24) {
      this.onToast('加班阈值需为 0-24 的小时数');
      return;
    }
    if (this.payModeIdx === 1 &&
      (BeatPayCalc.parseRateInput(this.payCOt, base) <= 0 ||
      BeatPayCalc.parseRateInput(this.payCRest, base) <= 0 ||
      BeatPayCalc.parseRateInput(this.payCHol, base) <= 0)) {
      this.onToast('自定义费率格式：37.5 或 1.5X');
      return;
    }
    const s = this.store.settings;
    s.rateMode = this.payModeIdx === 1 ? 'custom' : 'legal';
    s.baseRate = base;
    s.overtimeThreshold = th;
    if (s.rateMode === 'custom') {
      s.customOvertime = this.payCOt.trim();
      s.customRest = this.payCRest.trim();
      s.customHoliday = this.payCHol.trim();
    }
    await this.store.saveSettings();
    this.refreshAll();
    this.payShow = false;
    this.onToast('计薪设置已同步');
  }

  private statusLabel(): string {
    if (this.running && !this.paused) {
      return '计时中';
    }
    if (this.paused) {
      return '已暂停';
    }
    return '未开始';
  }

  private statusColor(): string {
    if (this.running && !this.paused) {
      return BeatTheme.SUCCESS;
    }
    if (this.paused) {
      return BeatTheme.WARN;
    }
    return BeatTheme.TEXT2;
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
    .bindSheet($$this.payShow, this.payDraftBuilder(), {
      detents: [SheetSize.FIT_CONTENT],
      dragBar: true,
      showClose: true,
      backgroundColor: this.darkTheme ? BeatTheme.CARD : BeatTheme.CARD
    })
  }

  /** 计薪设置独立页：计薪模式/基准时薪/加班阈值（自定义模式追加三档费率），确定后同步 */
  @Builder
  payDraftBuilder() {
    Column({ space: 14 }) {
      Text('计薪设置')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
        .margin({ top: 4, bottom: 2 })
      Column({ space: 14 }) {
        Row() {
          Text('计薪模式')
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
          Blank()
          Select(this.payModeOptions())
            .selected(this.payModeIdx)
            .value(PAY_MODE_NAMES[this.payModeIdx])
            .fontColor(BeatTheme.TEXT)
            .font({ size: 13 })
            .height(34)
            .backgroundColor(BeatTheme.BG)
            .borderRadius(17)
            .onSelect((index: number) => {
              this.payModeIdx = index;
            })
        }
        .width('100%')

        Row({ space: 12 }) {
          Column({ space: 6 }) {
            Text('基准时薪（元/时）')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            TextInput({ text: this.payRateStr })
              .height(40)
              .fontSize(14)
              .type(InputType.NUMBER_DECIMAL)
              .fontColor(BeatTheme.TEXT)
              .placeholderColor(BeatTheme.TEXT2)
              .caretColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.BG)
              .onChange((v: string) => {
                this.payRateStr = v;
              })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Column({ space: 6 }) {
            Text('每日加班阈值（小时）')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            TextInput({ text: this.payThStr })
              .height(40)
              .fontSize(14)
              .type(InputType.NUMBER_DECIMAL)
              .fontColor(BeatTheme.TEXT)
              .placeholderColor(BeatTheme.TEXT2)
              .caretColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.BG)
              .onChange((v: string) => {
                this.payThStr = v;
              })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')

        if (this.payModeIdx === 1) {
          Row({ space: 8 }) {
            Column({ space: 6 }) {
              Text('工作日加班')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
              TextInput({ text: this.payCOt })
                .height(40)
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
                .placeholderColor(BeatTheme.TEXT2)
                .caretColor(BeatTheme.PRIMARY)
                .backgroundColor(BeatTheme.BG)
                .onChange((v: string) => {
                  this.payCOt = v;
                })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Column({ space: 6 }) {
              Text('周末休息日')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
              TextInput({ text: this.payCRest })
                .height(40)
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
                .placeholderColor(BeatTheme.TEXT2)
                .caretColor(BeatTheme.PRIMARY)
                .backgroundColor(BeatTheme.BG)
                .onChange((v: string) => {
                  this.payCRest = v;
                })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Column({ space: 6 }) {
              Text('法定节假日')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
              TextInput({ text: this.payCHol })
                .height(40)
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
                .placeholderColor(BeatTheme.TEXT2)
                .caretColor(BeatTheme.PRIMARY)
                .backgroundColor(BeatTheme.BG)
                .onChange((v: string) => {
                  this.payCHol = v;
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

        Button('确 定')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .backgroundColor(BeatTheme.PRIMARY)
          .borderRadius(22)
          .margin({ top: 4 })
          .onClick(() => {
            this.confirmPaySheet();
          })
        Text('点击计时圆环可随时修改计薪设置，确定后立即同步计时与收入')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .width('100%')
          .textAlign(TextAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 20, right: 20, top: 4, bottom: this.safeBottom + 24 })
      .width('100%')
    }
    .width('100%')
  }

  /** 计时卡：状态标签、进度圆环、当前时薪、开始/暂停/分段/结束、沿用昨日 */
  @Builder
  timerCard() {
    Column({ space: 16 }) {
      Text(this.statusLabel())
        .fontSize(13)
        .fontColor(this.statusColor())
        .padding({ left: 12, right: 12, top: 4, bottom: 4 })
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(12)
      Stack() {
        Progress({ value: this.ringProgress, total: 100, type: ProgressType.Ring })
          .width(216)
          .height(216)
          .style({ strokeWidth: 12 })
          .color(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.BORDER)
        Column({ space: 6 }) {
          Text(BeatFmt.fmtDuration(this.elapsedMs))
            .fontSize(38)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.store.settings.timeColor.length > 0 ? this.store.settings.timeColor : BeatTheme.TEXT)
            .fontFamily('monospace')
          Text('预计 ' + this.estimateStr)
            .fontSize(15)
            .fontColor(this.store.settings.moneyColor.length > 0 ? this.store.settings.moneyColor : BeatTheme.PRIMARY)
            .fontWeight(FontWeight.Medium)
        }
      }
      .width(216)
      .height(216)
      .onClick(() => {
        this.openPaySheet();
      })
      Text('当前时薪 ' + this.rateStr)
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)

      Row({ space: 10 }) {
        if (this.isIdle()) {
          Button('开 始')
            .width('100%')
            .height(48)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(BeatTheme.PRIMARY)
            .borderRadius(24)
            .onClick(() => {
              this.startTimer();
            })
        } else {
          Button(this.paused ? '继 续' : '暂 停')
            .layoutWeight(1)
            .height(48)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(this.paused ? BeatTheme.PRIMARY : BeatTheme.CARD)
            .fontColor(this.paused ? Color.White : BeatTheme.TEXT)
            .borderRadius(24)
            .border({ width: 1, color: BeatTheme.BORDER })
            .onClick(() => {
              if (this.paused) {
                this.startTimer();
              } else {
                this.pauseTimer();
              }
            })
          Button('分段')
            .layoutWeight(1)
            .height(48)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(this.running && !this.paused ? BeatTheme.CARD : BeatTheme.BG)
            .fontColor(BeatTheme.TEXT2)
            .borderRadius(24)
            .border({ width: 1, color: BeatTheme.BORDER })
            .onClick(() => {
              this.addLap();
            })
          Button('结束')
            .layoutWeight(1)
            .height(48)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(BeatTheme.RED)
            .fontColor(Color.White)
            .borderRadius(24)
            .onClick(() => {
              this.stopTimer();
            })
        }
      }
      .width('100%')

      Button('沿用昨日工时')
        .width('100%')
        .height(40)
        .fontSize(13)
        .fontColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(20)
        .onClick(() => {
          this.reuseYesterday();
        })
    }
    .width('100%')
    .padding(18)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Center)
  }

  /** 今日汇总卡：今日工时 / 今日收入 / 分段数 */
  @Builder
  todayCard() {
    Row() {
      Column({ space: 4 }) {
        Text(this.todayHStr)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Text('今日工时')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
      .layoutWeight(1)

      Column({ space: 4 }) {
        Text(this.todayEStr)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.PRIMARY)
        Text('今日收入')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
      .layoutWeight(1)

      Column({ space: 4 }) {
        Text(this.todayLapCount.toString())
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Text('分段数')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
      .layoutWeight(1)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
  }

  /** 分段记录卡 */
  @Builder
  lapsCard() {
    Column({ space: 10 }) {
      Text('分段记录')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT)
      if (this.laps.length === 0) {
        Column({ space: 8 }) {
          Row() {
            Image($r('app.media.ic_emoji_timer'))
              .width(24)
              .height(24)
          }
          .width(46)
          .height(46)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(23)
          Text('开始计时后，点击「分段」记录每一段')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT)
            .textAlign(TextAlign.Center)
          Text('每段会按当前时薪自动计算收入，结束后自动汇总')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 18, bottom: 18 })
        .backgroundColor(BeatTheme.BG)
        .borderRadius(14)
      } else {
        ForEach(this.laps, (l: BeatLap, idx: number) => {
          Row() {
            Column({ space: 2 }) {
              Text(BeatFmt.fmtDuration(l.ms))
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
                .fontFamily('monospace')
              Text('¥' + l.rate.toFixed(2) + '/h')
                .fontSize(11)
                .fontColor(BeatTheme.TEXT2)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text(BeatFmt.money(l.earn))
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(BeatTheme.PRIMARY)
          }
          .width('100%')
          .padding({ top: 8, bottom: 8 })
          .border({ width: { bottom: 1 }, color: BeatTheme.BORDER })
        }, (l: BeatLap, idx: number) => idx.toString() + '-' + l.ms.toString())
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 计时引导小贴士：分段为空时补充说明，避免宽屏右侧留白 */
  @Builder
  tipsCard() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Image($r('app.media.ic_emoji_tip'))
          .width(14)
          .height(14)
        Text('计时小贴士')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
      }
      Text('· 开始计时后，按当前时薪实时估算收入')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .lineHeight(18)
      Text('· 点击「分段」记录关键时间点，可记录多次')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .lineHeight(18)
      Text('· 结束计时后自动保存为当天工时记录')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .lineHeight(18)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 页面主体：深色翻转时经 if/else 分支重建刷新配色；md/lg 双栏、sm 单列 */
  @Builder
  pageBody() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.isWide()) {
          Row({ space: 14 }) {
            Column({ space: 14 }) {
              this.timerCard()
            }
            .layoutWeight(1)

            Column({ space: 14 }) {
              this.todayCard()
              this.lapsCard()
              if (this.laps.length === 0) {
                this.tipsCard()
              }
            }
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        } else {
          this.timerCard()
          this.todayCard()
          this.lapsCard()
          if (this.laps.length === 0) {
            this.tipsCard()
          }
        }
      }
      .padding({ left: 16, right: 16, top: 8, bottom: this.safeBottom + 88 })
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(BeatTheme.BG)
  }
}
