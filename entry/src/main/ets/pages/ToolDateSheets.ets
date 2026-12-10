/**
 * 工具箱二期 · 日期类工具（TOOL-008a 日期差 / TOOL-009a 倒计时 / TOOL-023a 年龄计算 / TOOL-020a 番茄钟）
 * 对齐 HTML 原型 bodyDateDiff / bodyCountdown / bodyAge / bodyPomo
 */
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatVibro } from '../utils/BeatVibro';
import { BeatStore } from '../data/BeatStore';
import { BeatNumField, BeatCalcButton, BeatResultText } from './ToolSheets';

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
        Text('📅')
          .fontSize(16)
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
            Text('📅')
              .fontSize(16)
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
            Text('🎂')
              .fontSize(16)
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
  private timerId: number = -1;
  private store: BeatStore = BeatStore.getInstance();

  aboutToDisappear(): void {
    this.stopTimer();
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '工作时长（分钟）', text: this.workMinText, onInput: (v: string): void => {
          this.workMinText = v;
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

      Button(this.running ? '暂停' : (this.remainSec < this.workSec() && this.mode === 'work' && this.remainSec > 0 ? '继续' : '开始专注'))
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .backgroundColor(BeatTheme.PRIMARY)
        .borderRadius(12)
        .onClick(() => {
          this.toggle();
        })
      Button('重置')
        .width('100%')
        .height(40)
        .fontSize(14)
        .fontColor(BeatTheme.TEXT)
        .backgroundColor(BeatTheme.BG)
        .borderRadius(12)
        .onClick(() => {
          this.reset();
        })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private workSec(): number {
    const m: number = Number(this.workMinText);
    if (Number.isNaN(m) || m < 1) {
      return 25 * 60;
    }
    return Math.round(m * 60);
  }

  private display(): string {
    return BeatFmt.pad2(Math.floor(this.remainSec / 60)) + ':' + BeatFmt.pad2(this.remainSec % 60);
  }

  private toggle(): void {
    if (this.running) {
      this.stopTimer();
      return;
    }
    this.timerId = setInterval((): void => {
      this.tick();
    }, 1000);
    this.running = true;
  }

  private stopTimer(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    this.running = false;
  }

  private tick(): void {
    this.remainSec--;
    if (this.remainSec <= 0) {
      this.finish();
      return;
    }
  }

  private finish(): void {
    this.stopTimer();
    BeatVibro.buzz(true, this.store.settings.vibLevel);
    if (this.mode === 'work') {
      this.mode = 'break';
      this.remainSec = 5 * 60;
      this.result = '专注时段完成，休息 5 分钟';
      this.onToast('专注时段完成，休息 5 分钟');
    } else {
      this.mode = 'work';
      this.remainSec = this.workSec();
      this.result = '休息结束，可开始下一个专注时段';
      this.onToast('休息结束，开始下一个专注时段');
    }
  }

  private reset(): void {
    this.stopTimer();
    this.mode = 'work';
    this.remainSec = this.workSec();
    this.result = '';
  }
}
