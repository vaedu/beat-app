/**
 * 工具箱（本期 5 项，对齐需求 TOOL-024~029，本地计算为主）：
 * 加班工资 / 月薪反推时薪 / 工作日统计 / 工作性价比 / 到手工资
 * 工作性价比的城市参考数据由服务端下发（API-CFG-02，见 BeatCityService），本地内置基准表兜底
 */
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatStore } from '../data/BeatStore';
import { BeatPayCalc } from '../service/BeatPayCalc';
import { BeatHoliday } from '../service/BeatHoliday';
import { BeatHolidayService } from '../service/BeatHolidayService';
import { BeatCityService, BeatCityEntry } from '../service/BeatCityService';
import { BeatSettings } from '../model/BeatModels';

/** 通用数字输入行（标签与输入框统一左右边距，两列等宽对齐） */
@Component
export struct BeatNumField {
  label: string = '';
  @Prop text: string;
  onInput: (v: string) => void = (v: string) => {};

  build() {
    Column({ space: 8 }) {
      Text(this.label)
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
      TextInput({ text: this.text })
        .type(InputType.NUMBER_DECIMAL)
        .height(44)
        .fontSize(15)
        .fontColor(BeatTheme.TEXT)
        .placeholderColor(BeatTheme.TEXT2)
        .caretColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.BG)
        .borderRadius(12)
        .padding({ left: 12, right: 12 })
        .onChange((v: string) => {
          this.onInput(v);
        })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }
}

/** 通用分组标题（工作性价比等字段密集页按维度分组） */
@Component
export struct BeatGroupTitle {
  title: string = '';

  build() {
    Row({ space: 6 }) {
      Circle()
        .width(6)
        .height(6)
        .margin({ top: 2 })
        .fill(BeatTheme.PRIMARY)
      Text(this.title)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT)
    }
    .alignItems(VerticalAlign.Top)
  }
}

@Component
export struct BeatCalcButton {
  label: string = '计算';
  onRun: () => void = () => {};

  build() {
    Button(this.label)
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .backgroundColor(BeatTheme.PRIMARY)
      .borderRadius(12)
      .onClick(() => {
        this.onRun();
      })
  }
}

@Component
export struct BeatResultText {
  @Prop content: string;

  build() {
    if (this.content.length > 0) {
      Text(this.content)
        .width('100%')
        .fontSize(14)
        .lineHeight(22)
        .fontColor(BeatTheme.TEXT)
        .padding(14)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(12)
    }
  }
}

/** 简化个税：月度速算（对齐原型 taxCalc 分档） */
export class BeatTax {
  static taxOf(taxable: number): number {
    if (taxable <= 0) {
      return 0;
    }
    if (taxable <= 3000) {
      return taxable * 0.03;
    }
    if (taxable <= 12000) {
      return taxable * 0.10 - 210;
    }
    if (taxable <= 25000) {
      return taxable * 0.20 - 1410;
    }
    if (taxable <= 35000) {
      return taxable * 0.25 - 2660;
    }
    if (taxable <= 55000) {
      return taxable * 0.30 - 4410;
    }
    if (taxable <= 80000) {
      return taxable * 0.35 - 7160;
    }
    return taxable * 0.45 - 15160;
  }
}

/* ==================== TOOL-024 加班工资 ==================== */
@Component
export struct OtTool {
  @State normalH: string = '8';
  @State otH: string = '2';
  @State rate: string = '25';
  @State mul: string = '1.5';
  @State result: string = '';

  private store: BeatStore = BeatStore.getInstance();

  aboutToAppear(): void {
    // 默认值取计薪设置：时薪 = 基础时薪（未设置为 25）；倍率法定 1.5，自定义取加班费率倍数
    const s: BeatSettings = this.store.settings;
    this.rate = String(s.baseRate > 0 ? s.baseRate : 25);
    let mul: number = 1.5;
    if (s.rateMode === 'custom') {
      const customRate: number = BeatPayCalc.parseRateInput(s.customOvertime, s.baseRate);
      if (customRate > 0 && s.baseRate > 0) {
        mul = customRate / s.baseRate;
      }
    }
    this.mul = String(mul);
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '正常工时（小时）', text: this.normalH, onInput: (v: string): void => {
          this.normalH = v;
        } })
        BeatNumField({ label: '加班工时（小时）', text: this.otH, onInput: (v: string): void => {
          this.otH = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatNumField({ label: '时薪（元/时）', text: this.rate, onInput: (v: string): void => {
          this.rate = v;
        } })
        BeatNumField({ label: '加班倍率', text: this.mul, onInput: (v: string): void => {
          this.mul = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算加班工资', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const nH: number = Number(this.normalH);
    const oH: number = Number(this.otH);
    const r: number = Number(this.rate);
    const m: number = Number(this.mul);
    if (r < 0 || m <= 0) {
      this.result = '请输入有效时薪与倍率';
      return;
    }
    const nPay: number = nH * r;
    const oPay: number = oH * r * m;
    this.result = '正常 ' + BeatFmt.money(nPay) + ' + 加班 ' + BeatFmt.money(oPay) +
      ' = 合计 ' + BeatFmt.money(nPay + oPay);
  }
}

/* ==================== TOOL-025 月薪反推时薪 ==================== */
@Component
export struct HourlyTool {
  @State monthly: string = '';
  @State days: string = '21.75';
  @State hoursPerDay: string = '8';
  @State result: string = '';

  private store: BeatStore = BeatStore.getInstance();

  build() {
    Column({ space: 14 }) {
      // 包一层 Row：BeatNumField 自带 layoutWeight(1)，直接放在 Column 里会沿纵向拉伸占满剩余高度
      Row({ space: 12 }) {
        BeatNumField({ label: '月薪（元）', text: this.monthly, onInput: (v: string): void => {
          this.monthly = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatNumField({ label: '月工作天数', text: this.days, onInput: (v: string): void => {
          this.days = v;
        } })
        BeatNumField({ label: '每日工时（小时）', text: this.hoursPerDay, onInput: (v: string): void => {
          this.hoursPerDay = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '反推时薪', onRun: (): void => {
        this.calc();
      } })
      Button('设为基础时薪')
        .width('100%')
        .height(40)
        .fontSize(14)
        .fontColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(12)
        .onClick(() => {
          this.applyBase();
        })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const m: number = Number(this.monthly);
    const d: number = Number(this.days);
    const h: number = Number(this.hoursPerDay);
    if (m <= 0 || d <= 0 || h <= 0) {
      this.result = '请输入完整信息';
      return;
    }
    const dayPay: number = m / d;
    const hourPay: number = dayPay / h;
    this.result = '日薪 ' + BeatFmt.money(dayPay) + '，时薪 ' + BeatFmt.money(hourPay) + '/小时';
  }

  /** 一键将反推出的时薪写入计薪设置的基础时薪（TOOL-025） */
  private async applyBase(): Promise<void> {
    const m: number = Number(this.monthly);
    const d: number = Number(this.days);
    const h: number = Number(this.hoursPerDay);
    if (m <= 0 || d <= 0 || h <= 0) {
      this.result = '请输入完整信息';
      return;
    }
    const hourPay: number = m / d / h;
    this.store.settings.baseRate = Math.round(hourPay * 100) / 100;
    await this.store.saveSettings();
    this.result = '时薪 ' + BeatFmt.money(hourPay) + '/小时 已设为基础时薪';
  }
}

/* ==================== TOOL-026 工作日统计 ==================== */
@Component
export struct WorkdaysTool {
  @State startDate: string = '';
  @State endDate: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 8 }) {
          Text('开始日期')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Row() {
            Text(this.startDate.length > 0 ? this.startDate : '选择日期')
              .fontSize(15)
              .fontColor(this.startDate.length > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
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
            this.pick(true);
          })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 8 }) {
          Text('结束日期')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Row() {
            Text(this.endDate.length > 0 ? this.endDate : '选择日期')
              .fontSize(15)
              .fontColor(this.endDate.length > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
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
            this.pick(false);
          })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      BeatCalcButton({ label: '统计工作日', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private pick(isStart: boolean): void {
    DatePickerDialog.show({
      selected: isStart ? new Date() : new Date(),
      onDateAccept: (value: Date) => {
        if (isStart) {
          this.startDate = BeatFmt.fmtYmd(value);
        } else {
          this.endDate = BeatFmt.fmtYmd(value);
        }
      }
    });
  }

  private async calc(): Promise<void> {
    if (this.startDate.length === 0 || this.endDate.length === 0) {
      this.result = '请选择起止日期';
      return;
    }
    const a: Date = BeatFmt.parseYmd(this.startDate);
    const b: Date = BeatFmt.parseYmd(this.endDate);
    const s: Date = a.getTime() <= b.getTime() ? a : b;
    const e: Date = a.getTime() <= b.getTime() ? b : a;
    // 节假日数据按需确保（API-CFG-01）：统计前确保区间各年份节假日数据已加载
    // （已有缓存/已确保时零延迟；失败静默，用现有数据继续计算），使法定节假日/调休补班
    // 的逐年判定与日历一致
    await BeatHolidayService.ensureYearsBetween(BeatFmt.fmtYmd(s), BeatFmt.fmtYmd(e));
    let wk: number = 0;
    let we: number = 0;
    let holidayDays: number = 0;
    let makeupDays: number = 0;
    const cursor: Date = new Date(s.getFullYear(), s.getMonth(), s.getDate());
    while (cursor.getTime() <= e.getTime()) {
      const day: number = cursor.getDay();
      const ymd: string = BeatFmt.fmtYmd(cursor);
      // 原型口径：周一至周五计工作日，周六日计周末
      if (day === 0 || day === 6) {
        we++;
      } else {
        wk++;
      }
      // 5.2 口径：节假日 → 休息日；调休补班 → 工作日（即使周末）；其余周末 → 休息日
      if (BeatHoliday.isHoliday(ymd)) {
        holidayDays++;
      } else if (BeatHoliday.isMakeupWorkday(ymd)) {
        makeupDays++;
      }
      cursor.setDate(cursor.getDate() + 1);
    }
    const realWk: number = wk + makeupDays;
    const realRest: number = we - makeupDays + holidayDays;
    this.result = '工作日 ' + wk + ' 天，周末 ' + we + ' 天，共 ' + (wk + we) + ' 天' +
      '\n考虑法定节假日与调休后：工作日 ' + realWk + ' 天，休息日 ' + realRest + ' 天';
  }
}

/* ==================== TOOL-028 工作性价比 ==================== */
@Component
export struct WorthTool {
  @State cityIdx: number = 0;
  @State cities: BeatCityEntry[] = [];
  @State pay: string = '';
  @State hoursPerDay: string = '8';
  @State daysPerWeek: string = '5';
  @State commute: string = '0';
  @State commuteCost: string = '0';
  @State result: string = '';

  aboutToAppear(): void {
    // 先同步渲染内置基准城市表，再异步加载缓存并刷新（失败沿用现有数据）
    this.cities = BeatCityService.getDefaults();
    this.loadCities();
  }

  /** 打开即读缓存渲染，随后后台刷新过期数据并静默更新（刷新失败沿用现有数据，无感降级） */
  private async loadCities(): Promise<void> {
    try {
      const first: BeatCityEntry[] = await BeatCityService.getEntries();
      this.applyCities(first);
      await BeatCityService.refreshIfStale();
      const second: BeatCityEntry[] = await BeatCityService.getEntries();
      this.applyCities(second);
    } catch (e) {
      // kv 读取异常等罕见情况：保持内置基准
    }
  }

  /** 应用新城市表（空表忽略；选中项越界时重置为“不选择城市”） */
  private applyCities(list: BeatCityEntry[]): void {
    if (list.length === 0) {
      return;
    }
    this.cities = list;
    if (this.cityIdx > list.length) {
      this.cityIdx = 0;
    }
  }

  build() {
    Column({ space: 14 }) {
      // 收入
      Column({ space: 10 }) {
        BeatGroupTitle({ title: '收入' })
        Column({ space: 8 }) {
          Text('所在城市（参考当地薪资与开销）')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Select(this.cityOptions())
            .selected(this.cityIdx)
            .value(this.cityName(this.cityIdx))
            .fontColor(BeatTheme.TEXT)
            .font({ size: 15 })
            .backgroundColor(BeatTheme.BG)
            .height(44)
            .width('100%')
            .borderRadius(12)
            // 菜单与输入框同宽、限高后从字段正下方向下展开（默认按内容收缩且高度超限会向上翻转）
            .optionWidth(OptionWidthMode.FIT_TRIGGER)
            .optionHeight(320)
            .menuAlign(MenuAlignType.START, { dx: 0, dy: 6 })
            .onSelect((index: number) => {
              this.cityIdx = index;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        Row({ space: 12 }) {
          BeatNumField({ label: '月到手收入（元）', text: this.pay, onInput: (v: string): void => {
            this.pay = v;
          } })
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      // 工时
      Column({ space: 10 }) {
        BeatGroupTitle({ title: '工时' })
        Row({ space: 12 }) {
          BeatNumField({ label: '每日工时（小时）', text: this.hoursPerDay, onInput: (v: string): void => {
            this.hoursPerDay = v;
          } })
          BeatNumField({ label: '每周工作天数', text: this.daysPerWeek, onInput: (v: string): void => {
            this.daysPerWeek = v;
          } })
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      // 通勤
      Column({ space: 10 }) {
        BeatGroupTitle({ title: '通勤' })
        Row({ space: 12 }) {
          BeatNumField({ label: '每日往返通勤（分钟）', text: this.commute, onInput: (v: string): void => {
            this.commute = v;
          } })
          BeatNumField({ label: '每日通勤费用（元）', text: this.commuteCost, onInput: (v: string): void => {
            this.commuteCost = v;
          } })
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      BeatCalcButton({ label: '测算工作性价比', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private cityOptions(): SelectOption[] {
    const opts: SelectOption[] = [{ value: '不选择城市' }];
    this.cities.forEach((c: BeatCityEntry) => {
      opts.push({ value: c.name });
    });
    return opts;
  }

  private cityName(idx: number): string {
    if (idx <= 0 || idx > this.cities.length) {
      return '不选择城市';
    }
    return this.cities[idx - 1].name;
  }

  private calc(): void {
    const pay: number = Number(this.pay);
    const h: number = Number(this.hoursPerDay);
    const days: number = Number(this.daysPerWeek);
    const commute: number = Number(this.commute);
    // 通勤费用为负数时按 0 处理（输入框允许输入负号）
    let commuteCost: number = Number(this.commuteCost);
    if (isNaN(commuteCost) || commuteCost < 0) {
      commuteCost = 0;
    }
    if (pay <= 0 || h <= 0 || days <= 0) {
      this.result = '请填写收入、工时与工作天数';
      return;
    }
    const monthH: number = h * days * 52 / 12;
    // 附录 E.1：输入为“每日往返通勤分钟”，不再乘 2（修正原型重复计算）
    const monthCommuteH: number = commute * days * 52 / 12 / 60;
    const monthCommuteCost: number = commuteCost * days * 52 / 12;
    const rate: number = pay / monthH;
    // 含通勤口径：到手收入先扣月通勤费用，分母加上通勤时长
    const realRate: number = (monthCommuteH > 0 || monthCommuteCost > 0) ?
      (pay - monthCommuteCost) / (monthH + monthCommuteH) : rate;
    let score: string = '';
    let verdict: string = '';
    if (realRate >= 50) {
      score = '很值';
      verdict = '单位时间回报高，继续保持。';
    } else if (realRate >= 30) {
      score = '不错';
      verdict = '收入与付出较匹配，性价比可以。';
    } else if (realRate >= 20) {
      score = '一般';
      verdict = '中规中矩，可结合成长空间再判断。';
    } else if (realRate >= 12) {
      score = '偏低';
      verdict = '时薪偏低，可考虑提升效率或寻找更好机会。';
    } else {
      score = '不太值';
      verdict = '单位时间回报较低，建议重新评估这份工作。';
    }
    let out: string = '月工时 ' + monthH.toFixed(1) + ' 小时';
    if (monthCommuteH > 0) {
      out += '，月通勤 ' + monthCommuteH.toFixed(1) + ' 小时';
    }
    if (monthCommuteCost > 0) {
      out += '，月通勤费用 ' + BeatFmt.money(monthCommuteCost);
    }
    out += '\n工作时薪 ' + BeatFmt.money(rate) + '/小时';
    if (monthCommuteH > 0 || monthCommuteCost > 0) {
      out += '\n含通勤实际时薪 ' + BeatFmt.money(realRate) + '/小时';
    }
    if (this.cityIdx > 0 && this.cityIdx <= this.cities.length) {
      const c: BeatCityEntry = this.cities[this.cityIdx - 1];
      const cityRate: number = c.pay / monthH;
      const diff: number = (rate - cityRate) / cityRate * 100;
      out += '\n—— ' + c.name + ' 参考（公开水平估算，仅供参考）——';
      out += '\n参考月到手 ' + BeatFmt.money(c.pay) + '，月均生活开销 ' + BeatFmt.money(c.cost);
      out += '\n你每月估算结余 ' + BeatFmt.money(pay - c.cost) + '；你的时薪较当地参考' +
        (diff >= 0 ? '高 ' : '低 ') + Math.abs(diff).toFixed(0) + '%';
    }
    out += '\n性价比：' + score + ' —— ' + verdict;
    if (h > 10) {
      out += '\n注意：每日工时偏长，强度较高。';
    }
    this.result = out;
  }
}

/* ==================== TOOL-029 到手工资 ==================== */
@Component
export struct NetPayTool {
  @State gross: string = '8000';
  @State ratePct: string = '22.5';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '税前月薪（元）', text: this.gross, onInput: (v: string): void => {
          this.gross = v;
        } })
        BeatNumField({ label: '五险一金比例 %', text: this.ratePct, onInput: (v: string): void => {
          this.ratePct = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '估算到手', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
      Text('按常见比例简化估算，未含专项附加扣除，仅供参考')
        .fontSize(12)
        .fontColor(BeatTheme.TEXT)
        .opacity(0.75)
        .width('100%')
        .margin({ top: 2 })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const gross: number = Math.max(0, Number(this.gross));
    const rate: number = BeatFmt.clamp(Number(this.ratePct) || 0, 0, 60) / 100;
    const social: number = gross * rate;
    const taxable: number = Math.max(0, gross - social - 5000);
    const tax: number = BeatTax.taxOf(taxable);
    const net: number = gross - social - tax;
    this.result = '税前 ' + BeatFmt.money(gross) + ' · 五险一金 ' + BeatFmt.money(social) +
      ' · 个税 ' + BeatFmt.money(tax) + '\n到手约 ' + BeatFmt.money(net);
  }
}
