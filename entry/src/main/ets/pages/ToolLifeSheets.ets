/**
 * 工具箱二期 · 生活类工具：
 * TOOL-010a BMI / TOOL-011a 基础代谢 / TOOL-012a 折扣 / TOOL-013a 小费 / TOOL-014a 百分比
 * TOOL-015a 个税估算 / TOOL-016a 贷款月供 / TOOL-027a 饮水建议 / TOOL-030a 储蓄复利 / TOOL-031a 房租分摊
 * 公式对齐 HTML 原型 bmiCalc / bmrCalc / discountCalc / tipCalc / percentCalc / taxCalc / loanCalc / waterCalc / compoundCalc / rentCalc
 */
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatNumField, BeatCalcButton, BeatResultText, BeatTax } from './ToolSheets';

/* ==================== TOOL-010a BMI 计算 ==================== */
@Component
export struct BmiTool {
  @State heightText: string = '';
  @State weightText: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '身高 cm', text: this.heightText, onInput: (v: string): void => {
          this.heightText = v;
        } })
        BeatNumField({ label: '体重 kg', text: this.weightText, onInput: (v: string): void => {
          this.weightText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算 BMI', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const h: number = Number(this.heightText) / 100;
    const w: number = Number(this.weightText);
    if (h <= 0 || w <= 0) {
      this.result = '请输入身高体重';
      return;
    }
    const b: number = w / (h * h);
    let tag: string = '肥胖';
    if (b < 18.5) {
      tag = '偏瘦';
    } else if (b < 24) {
      tag = '正常';
    } else if (b < 28) {
      tag = '超重';
    }
    this.result = 'BMI = ' + b.toFixed(1) + '（' + tag + '）';
  }
}

/* ==================== TOOL-011a 基础代谢 ==================== */
@Component
export struct BmrTool {
  @State sexMale: boolean = true;
  @State ageText: string = '';
  @State heightText: string = '';
  @State weightText: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 8 }) {
          Text('性别')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Row({ space: 0 }) {
            Text('男')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.sexMale ? Color.White : BeatTheme.TEXT)
              .height(40)
              .layoutWeight(1)
              .textAlign(TextAlign.Center)
              .backgroundColor(this.sexMale ? BeatTheme.PRIMARY : BeatTheme.BG)
              .borderRadius({ topLeft: 12, bottomLeft: 12 })
              .onClick(() => {
                this.sexMale = true;
              })
            Text('女')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(!this.sexMale ? Color.White : BeatTheme.TEXT)
              .height(40)
              .layoutWeight(1)
              .textAlign(TextAlign.Center)
              .backgroundColor(!this.sexMale ? BeatTheme.PRIMARY : BeatTheme.BG)
              .borderRadius({ topRight: 12, bottomRight: 12 })
              .onClick(() => {
                this.sexMale = false;
              })
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 8 }) {
          BeatNumField({ label: '年龄', text: this.ageText, onInput: (v: string): void => {
            this.ageText = v;
          } })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatNumField({ label: '身高 cm', text: this.heightText, onInput: (v: string): void => {
          this.heightText = v;
        } })
        BeatNumField({ label: '体重 kg', text: this.weightText, onInput: (v: string): void => {
          this.weightText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const age: number = Number(this.ageText);
    const h: number = Number(this.heightText);
    const w: number = Number(this.weightText);
    if (age <= 0 || h <= 0 || w <= 0) {
      this.result = '请输入完整信息';
      return;
    }
    // Mifflin-St Jeor 公式（原型 bmrCalc）
    const base: number = 10 * w + 6.25 * h - 5 * age;
    const b: number = this.sexMale ? base + 5 : base - 161;
    this.result = '每日基础代谢约 ' + Math.round(b) + ' 千卡';
  }
}

/* ==================== TOOL-012a 折扣计算 ==================== */
@Component
export struct DiscountTool {
  @State priceText: string = '';
  @State discText: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '原价', text: this.priceText, onInput: (v: string): void => {
          this.priceText = v;
        } })
        BeatNumField({ label: '折扣（如 8.5 折）', text: this.discText, onInput: (v: string): void => {
          this.discText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const p: number = Number(this.priceText);
    const d: number = Number(this.discText);
    if (p <= 0 || d <= 0) {
      this.result = '请输入原价与折扣';
      return;
    }
    const out: number = p * d / 10;
    this.result = '折后价 ' + BeatFmt.money(out) + '，共节省 ' + BeatFmt.money(p - out);
  }
}

/* ==================== TOOL-013a 小费计算 ==================== */
@Component
export struct TipTool {
  @State billText: string = '';
  @State rateText: string = '10';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '账单金额', text: this.billText, onInput: (v: string): void => {
          this.billText = v;
        } })
        BeatNumField({ label: '小费比例 %', text: this.rateText, onInput: (v: string): void => {
          this.rateText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const p: number = Number(this.billText);
    const r: number = Number(this.rateText);
    if (p <= 0) {
      this.result = '请输入账单金额';
      return;
    }
    const tip: number = p * r / 100;
    this.result = '小费 ' + BeatFmt.money(tip) + '，总计 ' + BeatFmt.money(p + tip);
  }
}

/* ==================== TOOL-014a 百分比 ==================== */
@Component
export struct PercentTool {
  @State aText: string = '';
  @State bText: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: 'A 数值', text: this.aText, onInput: (v: string): void => {
          this.aText = v;
        } })
        BeatNumField({ label: 'B 数值', text: this.bText, onInput: (v: string): void => {
          this.bText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: 'A 占 B 的百分比', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const a: number = Number(this.aText);
    const b: number = Number(this.bText);
    if (b === 0) {
      this.result = 'B 不能为 0';
      return;
    }
    if (Number.isNaN(a)) {
      this.result = '请输入 A 数值';
      return;
    }
    this.result = 'A 占 B 的 ' + (a / b * 100).toFixed(1) + '%';
  }
}

/* ==================== TOOL-015a 个税估算（与 TOOL-029 共用 BeatTax） ==================== */
@Component
export struct TaxTool {
  @State incomeText: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '月收入（元，未扣社保）', text: this.incomeText, onInput: (v: string): void => {
          this.incomeText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '估算个税', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
      Text('按月度速算简化估算，未含专项附加扣除，仅供参考')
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
    const income: number = Number(this.incomeText);
    if (income <= 0) {
      this.result = '请输入月收入';
      return;
    }
    const taxable: number = Math.max(0, income - 5000);
    const tax: number = BeatTax.taxOf(taxable);
    this.result = '应纳税所得 ' + BeatFmt.money(taxable) + '，预估个税 ' + BeatFmt.money(tax) +
      '，税后约 ' + BeatFmt.money(income - tax);
  }
}

/* ==================== TOOL-016a 贷款月供 ==================== */
@Component
export struct LoanTool {
  @State principalText: string = '';
  @State rateText: string = '4.9';
  @State yearsText: string = '20';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '本金（元）', text: this.principalText, onInput: (v: string): void => {
          this.principalText = v;
        } })
        BeatNumField({ label: '年利率 %', text: this.rateText, onInput: (v: string): void => {
          this.rateText = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatNumField({ label: '贷款年限', text: this.yearsText, onInput: (v: string): void => {
          this.yearsText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算月供', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const p: number = Number(this.principalText);
    const r: number = Number(this.rateText) / 12 / 100;
    const n: number = Math.round(Number(this.yearsText) * 12);
    if (p <= 0 || n <= 0) {
      this.result = '请输入有效本金年限';
      return;
    }
    // 等额本息（原型 loanCalc）：月利率为 0 时直接均摊
    const pow: number = Math.pow(1 + r, n);
    const m: number = r === 0 ? p / n : p * r * pow / (pow - 1);
    this.result = '等额本息月供 ' + BeatFmt.money(m) + '，总还款 ' + BeatFmt.money(m * n);
  }
}

/* ==================== TOOL-027a 饮水建议 ==================== */
@Component
export struct WaterTool {
  @State weightText: string = '';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '体重 kg', text: this.weightText, onInput: (v: string): void => {
          this.weightText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算饮水量', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const w: number = Number(this.weightText);
    if (w <= 0) {
      this.result = '请输入体重';
      return;
    }
    // 原型口径：35 mL/kg，限制在 1500~2500 mL
    const ml: number = Math.round(BeatFmt.clamp(w * 35, 1500, 2500));
    this.result = '每日建议饮水 ' + ml + ' mL，约 ' + Math.round(ml / 250) + ' 杯（250mL/杯）';
  }
}

/* ==================== TOOL-030a 储蓄复利 ==================== */
@Component
export struct CompoundTool {
  @State principalText: string = '10000';
  @State rateText: string = '3';
  @State yearsText: string = '5';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '本金（元）', text: this.principalText, onInput: (v: string): void => {
          this.principalText = v;
        } })
        BeatNumField({ label: '年利率 %', text: this.rateText, onInput: (v: string): void => {
          this.rateText = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatNumField({ label: '存放年数', text: this.yearsText, onInput: (v: string): void => {
          this.yearsText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算本息', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
      Text('按年复利估算，未计通胀与税费，仅供参考')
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
    const p: number = Math.max(0, Number(this.principalText));
    const r: number = Number(this.rateText) / 100;
    const n: number = Math.max(0, Number(this.yearsText));
    if (p <= 0 || Number.isNaN(n)) {
      this.result = '请输入有效本金与年数';
      return;
    }
    const total: number = p * Math.pow(1 + r, n);
    this.result = '本息合计 ' + BeatFmt.money(total) + ' · 其中利息 ' + BeatFmt.money(total - p);
  }
}

/* ==================== TOOL-031a 房租分摊 ==================== */
@Component
export struct RentTool {
  @State rentText: string = '1500';
  @State peopleText: string = '2';
  @State utilText: string = '0';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '月房租（元）', text: this.rentText, onInput: (v: string): void => {
          this.rentText = v;
        } })
        BeatNumField({ label: '同住人数', text: this.peopleText, onInput: (v: string): void => {
          this.peopleText = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatNumField({ label: '水电杂费（元，可选）', text: this.utilText, onInput: (v: string): void => {
          this.utilText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算人均', onRun: (): void => {
        this.calc();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private calc(): void {
    const rent: number = Math.max(0, Number(this.rentText));
    const people: number = Math.max(1, Math.round(Number(this.peopleText)));
    const util: number = Math.max(0, Number(this.utilText));
    const per: number = (rent + util) / people;
    this.result = '每人每月 ' + BeatFmt.money(per) + '（房租 ' + BeatFmt.money(rent) +
      ' + 水电 ' + BeatFmt.money(util) + '，共 ' + people + ' 人）';
  }
}
