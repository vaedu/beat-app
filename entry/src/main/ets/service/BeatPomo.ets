/**
 * 番茄钟服务（TOOL-020a）：单例持有计时状态，工具面板关闭不停止计时。
 * - 时间戳倒计时：结束时刻 endTs 持久化（pomo_state），应用退出重启后按剩余时间续跑
 * - 应用退出期间由代理提醒（pomo_reminder_id 独立槽位）在结束时刻准点通知
 * - 状态栏通知秒级同步剩余倒计时（通知未授权时静默跳过）
 */
import { BeatStore } from '../data/BeatStore';
import { BeatReminder } from './BeatReminder';
import { BeatPomoRing } from './BeatPomoRing';
import { BeatVibro } from '../utils/BeatVibro';
import { BeatFmt } from '../utils/BeatFormat';

/** 番茄钟持久化状态（pomo_state 的 JSON 模型） */
class BeatPomoState {
  running: boolean = false;
  started: boolean = false;
  mode: string = 'work';
  remainSec: number = 0;
  workSec: number = 0;
  endTs: number = 0;
  ringOn: boolean = true;
  ringSec: number = 10;
  vibOn: boolean = true;
}

export class BeatPomo {
  private static inst: BeatPomo | null = null;

  static getInstance(): BeatPomo {
    if (BeatPomo.inst === null) {
      BeatPomo.inst = new BeatPomo();
    }
    return BeatPomo.inst;
  }

  /** 计时中（tick 每秒刷新） */
  running: boolean = false;
  /** 当前轮次已开始过（区分“开始”与“继续”） */
  started: boolean = false;
  /** 当前阶段：work 专注 / break 休息 */
  mode: string = 'work';
  /** 剩余秒数 */
  remainSec: number = 25 * 60;
  /** 工作时长（秒） */
  workSec: number = 25 * 60;
  /** 休息时长（秒，固定 5 分钟，对齐原型） */
  breakSec: number = 5 * 60;
  /** 最近一次完成/阶段切换提示（面板重开时回显） */
  message: string = '';
  /** 完成时响铃（独立设置；开启则循环响 ringSec 秒，可手动关闭） */
  ringOn: boolean = true;
  /** 响铃时长（秒，1~60 滑块） */
  ringSec: number = 10;
  /** 完成时振动（独立设置，默认开，可单独取消） */
  vibOn: boolean = true;
  /** 应用是否前台（EntryAbility 生命周期同步）：前台完成走应用内响铃，后台完成交由代理提醒响铃 */
  private appForeground: boolean = true;
  /** 代理提醒响铃窗口截止时刻（0 = 无）：后台完成/重启落地时登记，供「关闭响铃」判断 */
  private sysRingUntil: number = 0;

  private endTs: number = 0;
  private timerId: number = -1;
  /** UI 监听（面板打开时绑定，关闭时解绑；解绑不影响计时） */
  private onTick: (() => void) | null = null;
  private onEvent: ((msg: string) => void) | null = null;
  private restored: boolean = false;
  private notifyOk: boolean = true;

  private constructor() {
  }

  attach(onTick: () => void, onEvent: (msg: string) => void): void {
    this.onTick = onTick;
    this.onEvent = onEvent;
    this.notifyTick();
  }

  detach(): void {
    this.onTick = null;
    this.onEvent = null;
  }

  /** 剩余倒计时 mm:ss（通知与面板共用） */
  display(): string {
    return BeatFmt.pad2(Math.floor(this.remainSec / 60)) + ':' + BeatFmt.pad2(this.remainSec % 60);
  }

  /** 工作时长输入变化：未开始的新专注轮次同步倒计时（进行中/暂停轮次保持剩余时间） */
  setWorkMin(min: number): void {
    const sec: number = Math.round(BeatFmt.clamp(min, 1, 240) * 60);
    this.workSec = sec;
    if (!this.running && !this.started && this.mode === 'work') {
      this.remainSec = sec;
    }
    this.persist();
    this.notifyTick();
  }

  setRing(on: boolean): void {
    this.ringOn = on;
    this.persist();
  }

  setRingSec(sec: number): void {
    this.ringSec = Math.round(BeatFmt.clamp(sec, 1, 60));
    this.persist();
  }

  setVib(on: boolean): void {
    this.vibOn = on;
    this.persist();
  }

  /** 前后台标记（EntryAbility onForeground/onBackground 同步）：
   * 退后台改为不含剩余时间的提示（避免冻结的倒计时残留在通知栏），回前台恢复秒级倒计时 */
  setForeground(on: boolean): void {
    this.appForeground = on;
    if (this.running) {
      this.publishProgress();
    }
    if (on) {
      this.notifyTick();
    }
  }

  /** 代理提醒（系统响铃）是否仍在响铃窗口内：回前台面板显示「关闭响铃」 */
  isSystemRinging(): boolean {
    return this.sysRingUntil > 0 && Date.now() < this.sysRingUntil;
  }

  /** 关闭代理提醒响铃（手动）：撤销提醒与通知，清空响铃窗口 */
  stopSystemRing(): void {
    this.sysRingUntil = 0;
    BeatReminder.cancelPomoReminder();
    BeatReminder.cancelPomoNotification();
    this.notifyTick();
  }

  /** 主按钮：计时中暂停，否则开始/继续 */
  toggle(): void {
    if (this.running) {
      this.pause();
    } else {
      this.begin();
    }
  }

  /** 重置：停止计时回到未开始的专注轮次，清除状态栏通知与代理提醒 */
  reset(): void {
    this.stopInterval();
    this.running = false;
    this.started = false;
    this.mode = 'work';
    this.endTs = 0;
    this.message = '';
    this.remainSec = this.workSec;
    this.sysRingUntil = 0;
    BeatReminder.cancelPomoNotification();
    BeatReminder.cancelPomoReminder();
    this.persist();
    this.notifyTick();
  }

  /** 手动结束当前专注（作废）：不进入休息，回到未开始的专注轮次，并撤销已登记的完成提醒 */
  abandon(): void {
    this.stopInterval();
    this.running = false;
    this.started = false;
    this.mode = 'work';
    this.endTs = 0;
    this.remainSec = this.workSec;
    this.sysRingUntil = 0;
    this.message = '本段专注已作废';
    BeatReminder.cancelPomoNotification();
    BeatReminder.cancelPomoReminder();
    this.persist();
    this.notifyTick();
  }

  /** 应用启动/面板打开时恢复：按持久化的结束时刻续跑；退出期间已到点的落地阶段切换 */
  async ensureRestored(): Promise<void> {
    if (this.restored) {
      return;
    }
    this.restored = true;
    const st: BeatPomoState | null = await this.loadState();
    if (st === null) {
      return;
    }
    this.workSec = st.workSec > 0 ? st.workSec : 25 * 60;
    this.mode = st.mode === 'break' ? 'break' : 'work';
    this.started = st.started;
    this.remainSec = st.remainSec > 0 ? st.remainSec : this.workSec;
    this.endTs = st.endTs;
    // 旧版本记录无响铃/振动字段：typeof 校验后取默认值
    this.ringOn = typeof st.ringOn === 'boolean' ? st.ringOn : true;
    this.ringSec = typeof st.ringSec === 'number' && st.ringSec >= 1 ? Math.min(60, Math.round(st.ringSec)) : 10;
    this.vibOn = typeof st.vibOn === 'boolean' ? st.vibOn : true;
    if (st.running && this.endTs > 0) {
      const remain: number = Math.ceil((this.endTs - Date.now()) / 1000);
      if (remain > 0) {
        this.running = true;
        this.remainSec = remain;
        await this.startTicking();
        return;
      }
      // 退出期间已到点：代理提醒已准点响铃通知；仍在响铃窗口内则登记，回前台面板提供「关闭响铃」
      if (this.ringOn && this.endTs > 0) {
        this.sysRingUntil = this.endTs + this.ringSec * 1000;
      }
      this.finish(false);
      return;
    }
    this.running = false;
    this.notifyTick();
  }

  /** 开始/继续当前轮次：从剩余时间起跑（时间戳倒计时，退后台节流也不丢时） */
  private begin(): void {
    if (!(this.started && this.remainSec > 0)) {
      // 新轮次：专注用配置时长，休息固定 5 分钟
      this.remainSec = this.mode === 'work' ? this.workSec : this.breakSec;
      this.started = true;
    }
    this.endTs = Date.now() + this.remainSec * 1000;
    this.running = true;
    this.message = '';
    this.sysRingUntil = 0;
    this.startTicking();
    this.persist();
  }

  /** 暂停：保留剩余秒数，清除状态栏通知与代理提醒 */
  private pause(): void {
    this.running = false;
    this.remainSec = Math.max(1, Math.ceil((this.endTs - Date.now()) / 1000));
    this.endTs = 0;
    this.stopInterval();
    BeatReminder.cancelPomoNotification();
    BeatReminder.cancelPomoReminder();
    this.persist();
    this.notifyTick();
  }

  /** 启动秒表 + 状态栏通知授权检查 + 代理提醒登记 */
  private async startTicking(): Promise<void> {
    this.notifyOk = await BeatReminder.isNotificationEnabled();
    this.startInterval();
    this.publishProgress();
    this.scheduleFinishReminder();
    this.notifyTick();
  }

  private tick(): void {
    this.remainSec = Math.max(0, Math.ceil((this.endTs - Date.now()) / 1000));
    if (this.remainSec <= 0) {
      this.finish(true);
      return;
    }
    this.publishProgress();
    this.notifyTick();
  }

  /** 阶段结束：切到下一阶段并停止，等待用户开始（interactive=false 为退出期间到点的恢复落地） */
  private finish(interactive: boolean): void {
    this.stopInterval();
    this.running = false;
    this.endTs = 0;
    if (interactive && this.appForeground) {
      // 前台完成：撤销代理提醒，走应用内响铃/振动
      BeatReminder.cancelPomoReminder();
      this.sysRingUntil = 0;
      // 响铃/振动各自独立开关；无论开关与否，通知栏提示与应用内提醒都有
      if (this.ringOn) {
        BeatPomoRing.ring(this.ringSec);
      }
      if (this.vibOn) {
        BeatVibro.buzz(true, BeatStore.getInstance().settings.vibLevel);
      }
    } else if (interactive) {
      // 后台完成：不撤销代理提醒，系统随即按自定义铃声（pomo_ring.wav）响铃并伴随振动；
      // 登记响铃窗口，回前台时面板提供「关闭响铃」
      this.sysRingUntil = this.ringOn ? Date.now() + this.ringSec * 1000 : 0;
    } else {
      // 重启恢复落地（退出期间已到点，代理提醒已响过）：仅清理残留提醒
      BeatReminder.cancelPomoReminder();
    }
    if (this.mode === 'work') {
      this.mode = 'break';
      this.remainSec = this.breakSec;
      this.started = true;
      this.message = '专注时段完成，休息 5 分钟';
      if (this.notifyOk) {
        BeatReminder.publishPomoNotification('专注时段完成', '休息 5 分钟，起来活动一下吧');
      }
    } else {
      this.mode = 'work';
      this.remainSec = this.workSec;
      this.started = false;
      this.message = '休息结束，可开始下一个专注时段';
      if (this.notifyOk) {
        BeatReminder.publishPomoNotification('休息结束', '可以开始下一个专注时段');
      }
    }
    this.persist();
    this.notifyTick();
    if (interactive) {
      this.notifyEvent(this.message);
    }
  }

  /** 状态栏通知：前台秒级同步剩余倒计时；后台保留通知但只提示进行中（不显示冻结的剩余时间） */
  private publishProgress(): void {
    if (!this.notifyOk) {
      return;
    }
    const title: string = this.mode === 'work' ? '番茄钟专注中' : '番茄钟休息中';
    const text: string = this.appForeground
      ? (this.mode === 'work' ? '专注' : '休息') + '剩余 ' + this.display()
      : (this.mode === 'work' ? '专注进行中' : '休息进行中');
    BeatReminder.publishPomoNotification(title, text);
  }

  /** 登记结束时刻的代理提醒（独立槽位）：后台/退出后由系统在到点按设置响自定义铃声（伴随振动） */
  private scheduleFinishReminder(): void {
    const remainSec: number = Math.ceil((this.endTs - Date.now()) / 1000);
    if (remainSec <= 0) {
      return;
    }
    // 响铃开关关闭时 ringSec 传 0：代理提醒静默（仅通知栏），开启时响 pomo_ring.wav
    const ringSec: number = this.ringOn ? this.ringSec : 0;
    if (this.mode === 'work') {
      BeatReminder.schedulePomoReminder(remainSec, '专注时段完成', '休息 5 分钟，起来活动一下吧', ringSec);
    } else {
      BeatReminder.schedulePomoReminder(remainSec, '休息结束', '可以开始下一个专注时段', ringSec);
    }
  }

  private startInterval(): void {
    if (this.timerId >= 0) {
      return;
    }
    this.timerId = setInterval((): void => {
      this.tick();
    }, 1000);
  }

  private stopInterval(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  private notifyTick(): void {
    if (this.onTick !== null) {
      this.onTick();
    }
  }

  private notifyEvent(msg: string): void {
    if (this.onEvent !== null) {
      this.onEvent(msg);
    }
  }

  private persist(): void {
    const st: BeatPomoState = new BeatPomoState();
    st.running = this.running;
    st.started = this.started;
    st.mode = this.mode;
    st.remainSec = this.remainSec;
    st.workSec = this.workSec;
    st.endTs = this.endTs;
    st.ringOn = this.ringOn;
    st.ringSec = this.ringSec;
    st.vibOn = this.vibOn;
    BeatStore.getInstance().savePomoState(JSON.stringify(st)).catch(() => {
    });
  }

  private async loadState(): Promise<BeatPomoState | null> {
    const raw: string | null = await BeatStore.getInstance().loadPomoState();
    if (raw === null || raw.length === 0) {
      return null;
    }
    try {
      const st: BeatPomoState = JSON.parse(raw) as BeatPomoState;
      if (st === null || st === undefined) {
        return null;
      }
      return st;
    } catch (e) {
      return null;
    }
  }
}
