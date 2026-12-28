/**
 * 工具箱二期 · 日期类工具（TOOL-008a 日期差 / TOOL-009a 倒计时 / TOOL-023a 年龄计算 / TOOL-020a 番茄钟）
 * 对齐 HTML 原型 bodyDateDiff / bodyCountdown / bodyAge / bodyPomo
 */
import { common } from '@kit.AbilityKit';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatReminder } from '../service/BeatReminder';
import { BeatPomo } from '../service/BeatPomo';
import { BeatPomoRing } from '../service/BeatPomoRing';
import { BeatNumField, BeatGroupTitle, BeatCalcButton, BeatResultText } from './ToolSheets';

/* ==================== TOOL-008a 日期差 ==================== */
@Component
export struct DateDiffTool {
  @State startDate: string = '';
  @State endDate: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        this.dateField('开始日期', this.startDate, true)
        this.dateField('结束日期', this.endDate, false)
      }
      .width('100%')
      BeatCalcButton({ label: '计算间隔', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  dateField(label: string, ymd: string, isStart: boolean) {
    Column({ space: 8 }) {
      Text(label)
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
      Row() {
        Text(ymd.length > 0 ? ymd : '选择日期')
          .fontSize(15)
          .fontColor(ymd.length > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
        Blank()
        Image($r('app.media.ic_emoji_calendar'))
          .width(16)
          .height(16)
      }
      .height(44)
      .width('100%')
      .padding({ left: 12, right: 12 })
      .backgroundColor(BeatTheme.BG)
      .borderRadius(12)
      .onClick(() => {
        this.pick(isStart);
      })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }

  private pick(isStart: boolean): void {
    DatePickerDialog.show({
      selected: new Date(),
      onDateAccept: (value: Date) => {
        if (isStart) {
          this.startDate = BeatFmt.fmtYmd(value);
        } else {
          this.endDate = BeatFmt.fmtYmd(value);
        }
      }
    });
  }

  private calc(): void {
    if (this.startDate.length === 0 || this.endDate.length === 0) {
      this.result = '请选择起止日期';
      return;
    }
    const a: Date = BeatFmt.parseYmd(this.startDate);
    const b: Date = BeatFmt.parseYmd(this.endDate);
    const diff: number = Math.round(Math.abs(b.getTime() - a.getTime()) / 86400000);
    this.result = '相差 ' + diff + ' 天';
  }
}

/* ==================== TOOL-009a 倒计时 ==================== */
@Component
export struct CountdownTool {
  @State targetDate: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 8 }) {
          Text('目标日期')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Row() {
            Text(this.targetDate.length > 0 ? this.targetDate : '选择日期')
              .fontSize(15)
              .fontColor(this.targetDate.length > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
            Blank()
            Image($r('app.media.ic_emoji_calendar'))
              .width(16)
              .height(16)
          }
          .height(44)
          .width('100%')
          .padding({ left: 12, right: 12 })
          .backgroundColor(BeatTheme.BG)
          .borderRadius(12)
          .onClick(() => {
            this.pick();
          })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      BeatCalcButton({ label: '计算剩余', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private pick(): void {
    DatePickerDialog.show({
      selected: new Date(),
      onDateAccept: (value: Date) => {
        this.targetDate = BeatFmt.fmtYmd(value);
      }
    });
  }

  private calc(): void {
    if (this.targetDate.length === 0) {
      this.result = '请选择目标日期';
      return;
    }
    const t: Date = BeatFmt.parseYmd(this.targetDate);
    const now: Date = new Date();
    const diff: number = Math.round((t.getTime() - now.getTime()) / 86400000);
    this.result = diff >= 0 ? '距离目标还有 ' + diff + ' 天' : '已过 ' + (-diff) + ' 天';
  }
}

/* ==================== TOOL-023a 年龄计算 ==================== */
@Component
export struct AgeTool {
  @State birthDate: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 8 }) {
          Text('出生日期')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Row() {
            Text(this.birthDate.length > 0 ? this.birthDate : '选择日期')
              .fontSize(15)
              .fontColor(this.birthDate.length > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
            Blank()
            Image($r('app.media.ic_emoji_birthday'))
              .width(16)
              .height(16)
          }
          .height(44)
          .width('100%')
          .padding({ left: 12, right: 12 })
          .backgroundColor(BeatTheme.BG)
          .borderRadius(12)
          .onClick(() => {
            this.pick();
          })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      BeatCalcButton({ label: '计算年龄', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private pick(): void {
    DatePickerDialog.show({
      selected: new Date(1995, 0, 1),
      start: new Date(1900, 0, 1),
      end: new Date(),
      onDateAccept: (value: Date) => {
        this.birthDate = BeatFmt.fmtYmd(value);
      }
    });
  }

  private calc(): void {
    if (this.birthDate.length === 0) {
      this.result = '请选择出生日期';
      return;
    }
    const birth: Date = BeatFmt.parseYmd(this.birthDate);
    const now: Date = new Date();
    if (birth.getTime() > now.getTime()) {
      this.result = '出生日期不能晚于今天';
      return;
    }
    let y: number = now.getFullYear() - birth.getFullYear();
    let m: number = now.getMonth() - birth.getMonth();
    if (now.getDate() < birth.getDate()) {
      m--;
    }
    if (m < 0) {
      y--;
      m += 12;
    }
    const days: number = Math.floor((now.getTime() - birth.getTime()) / 86400000);
    this.result = y + ' 岁 ' + m + ' 个月（共 ' + days + ' 天）';
  }
}

/* ==================== TOOL-020a 番茄钟 ==================== */
@Component
export struct PomoTool {
  onToast: (msg: string) => void = (msg: string) => {};
  @State workMinText: string = '25';
  @State remainSec: number = 25 * 60;
  @State running: boolean = false;
  @State mode: string = 'work';
  @State result: string = '';
  /** 完成提醒设置（响铃开关 / 响铃时长秒 / 振动开关，均为独立设置） */
  @State ringOn: boolean = true;
  @State ringSec: number = 10;
  @State vibOn: boolean = true;
  /** 当前正在响铃（显示「关闭响铃」按钮） */
  @State ringing: boolean = false;
  private pomo: BeatPomo = BeatPomo.getInstance();

  aboutToAppear(): void {
    // 绑定服务回调（秒级刷新 + 完成提示）；面板关闭仅解绑，不停止计时
    this.pomo.attach((): void => {
      this.syncFromService();
    }, (msg: string): void => {
      this.onToast(msg);
    });
    this.syncFromService();
    this.pomo.ensureRestored().then((): void => {
      this.workMinText = String(Math.round(this.pomo.workSec / 60));
      this.syncFromService();
    }).catch(() => {
    });
  }

  /** 面板关闭：仅解绑监听，计时由 BeatPomo 单例继续（状态栏通知秒级同步不中断） */
  aboutToDisappear(): void {
    this.pomo.detach();
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '工作时长（分钟）', text: this.workMinText, onInput: (v: string): void => {
          this.onWorkMinInput(v);
        } })
      }
      .width('100%')

      Text(this.display() + '　' + (this.mode === 'work' ? '专注中' : '休息中'))
        .width('100%')
        .fontSize(28)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.PRIMARY)
        .textAlign(TextAlign.Center)
        .padding(18)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(12)

      Button(this.running ? '暂停' : this.startLabel())
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .backgroundColor(BeatTheme.PRIMARY)
        .borderRadius(12)
        .onClick(() => {
          this.onToggle();
        })
      if (this.mode === 'work' && this.running) {
        Button('结束专注（本段作废）')
          .width('100%')
          .height(40)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(12)
          .onClick(() => {
            this.pomo.abandon();
          })
      }
      if (this.ringing) {
        Button('关闭响铃')
          .width('100%')
          .height(40)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(12)
        .onClick(() => {
          BeatPomoRing.stop();
          // 代理提醒响铃（后台完成）：撤销提醒与通知停止系统响铃
          if (this.pomo.isSystemRinging()) {
            this.pomo.stopSystemRing();
          }
          this.ringing = false;
        })
      }
      Button('重置')
        .width('100%')
        .height(40)
        .fontSize(14)
        .fontColor(BeatTheme.TEXT)
        .backgroundColor(BeatTheme.BG)
        .borderRadius(12)
        .onClick(() => {
          this.pomo.reset();
        })

      BeatGroupTitle({ title: '完成提醒设置' })
      Row() {
        Text('完成时响铃')
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.ringOn })
          .selectedColor(BeatTheme.PRIMARY)
          .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: BeatTheme.SWITCH_POINT })
          .onChange((value: boolean) => {
            this.ringOn = value;
            this.pomo.setRing(value);
          })
      }
      .width('100%')
      .height(36)
      if (this.ringOn) {
        Row() {
          Text('响铃时长')
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
          Blank()
          Text(this.ringSec + ' 秒')
            .fontSize(14)
            .fontColor(BeatTheme.PRIMARY)
        }
        .width('100%')
        Slider({ value: this.ringSec, min: 1, max: 60, step: 1, style: SliderStyle.OutSet })
          .width('100%')
          .blockColor(BeatTheme.PRIMARY)
          .selectedColor(BeatTheme.PRIMARY)
          .trackColor(BeatTheme.BG)
          .onChange((value: number, mode: SliderChangeMode) => {
            const sec: number = Math.round(value);
            if (sec !== this.ringSec) {
              this.ringSec = sec;
              this.pomo.setRingSec(sec);
            }
          })
      }
      Row() {
        Text('完成时振动（仅前台生效）')
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.vibOn })
          .selectedColor(BeatTheme.PRIMARY)
          .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: BeatTheme.SWITCH_POINT })
          .onChange((value: boolean) => {
            this.vibOn = value;
            this.pomo.setVib(value);
          })
      }
      .width('100%')
      .height(36)
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  /** 工作时长输入变化：交给服务处理（未开始的新专注轮次才同步倒计时） */
  private onWorkMinInput(v: string): void {
    this.workMinText = v;
    const m: number = Number(v);
    if (Number.isNaN(m) || m < 1) {
      return;
    }
    this.pomo.setWorkMin(m);
    this.syncFromService();
  }

  /** 开始前请求通知授权（仅首次弹窗）；拒绝则降级为无状态栏提醒，计时照常 */
  private async onToggle(): Promise<void> {
    if (!this.pomo.running) {
      const enabled: boolean = await BeatReminder.isNotificationEnabled();
      if (!enabled) {
        const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
        const granted: boolean = await BeatReminder.requestAuth(ctx);
        if (!granted) {
          this.onToast('通知未开启，状态栏将不显示专注提醒');
        }
      }
    }
    this.pomo.toggle();
  }

  private startLabel(): string {
    if (this.mode === 'break') {
      return this.remainSec > 0 && this.remainSec < 5 * 60 ? '继续休息' : '开始休息';
    }
    return this.remainSec > 0 && this.remainSec < this.pomo.workSec ? '继续专注' : '开始专注';
  }

  private display(): string {
    return BeatFmt.pad2(Math.floor(this.remainSec / 60)) + ':' + BeatFmt.pad2(this.remainSec % 60);
  }

  private syncFromService(): void {
    this.remainSec = this.pomo.remainSec;
    this.running = this.pomo.running;
    this.mode = this.pomo.mode;
    this.result = this.pomo.message;
    this.ringOn = this.pomo.ringOn;
    this.ringSec = this.pomo.ringSec;
    this.vibOn = this.pomo.vibOn;
    // 应用内响铃中，或代理提醒（后台完成）仍在响铃窗口内，均显示「关闭响铃」
    this.ringing = BeatPomoRing.isPlaying() || this.pomo.isSystemRinging();
  }
}
