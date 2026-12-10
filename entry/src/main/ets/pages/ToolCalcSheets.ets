/**
 * 工具箱二期 · 计算类工具（TOOL-001a 计算器 / TOOL-018a 随机数 / TOOL-019a 进制转换）
 * 对齐 HTML 原型 bodyCalc / bodyRandom / bodyBase
 */
import { BeatTheme } from '../utils/BeatTheme';
import { BeatNumField, BeatCalcButton, BeatResultText } from './ToolSheets';

/** 四则运算表达式求值（递归下降，替代原型 Function 求值，避免动态执行） */
class BeatCalcParser {
  private src: string;
  private pos: number;

  constructor(src: string) {
    this.src = src;
    this.pos = 0;
  }

  parse(): number | null {
    this.skipSpace();
    const v: number | null = this.parseExpr();
    if (v === null) {
      return null;
    }
    this.skipSpace();
    if (this.pos < this.src.length) {
      return null;
    }
    return v;
  }

  private skipSpace(): void {
    while (this.pos < this.src.length && this.src.charAt(this.pos) === ' ') {
      this.pos++;
    }
  }

  private parseExpr(): number | null {
    let left: number | null = this.parseTerm();
    if (left === null) {
      return null;
    }
    while (this.pos < this.src.length) {
      this.skipSpace();
      const c: string = this.src.charAt(this.pos);
      if (c === '+' || c === '-') {
        this.pos++;
        const right: number | null = this.parseTerm();
        if (right === null) {
          return null;
        }
        left = c === '+' ? left + right : left - right;
      } else {
        break;
      }
    }
    return left;
  }

  private parseTerm(): number | null {
    let left: number | null = this.parseFactor();
    if (left === null) {
      return null;
    }
    while (this.pos < this.src.length) {
      this.skipSpace();
      const c: string = this.src.charAt(this.pos);
      if (c === '*' || c === '/') {
        this.pos++;
        const right: number | null = this.parseFactor();
        if (right === null) {
          return null;
        }
        if (c === '*') {
          left = left * right;
        } else {
          if (right === 0) {
            return null;
          }
          left = left / right;
        }
      } else {
        break;
      }
    }
    return left;
  }

  private parseFactor(): number | null {
    this.skipSpace();
    if (this.pos >= this.src.length) {
      return null;
    }
    const c: string = this.src.charAt(this.pos);
    if (c === '(') {
      this.pos++;
      const v: number | null = this.parseExpr();
      if (v === null) {
        return null;
      }
      this.skipSpace();
      if (this.pos >= this.src.length || this.src.charAt(this.pos) !== ')') {
        return null;
      }
      this.pos++;
      return v;
    }
    if (c === '-') {
      this.pos++;
      const v: number | null = this.parseFactor();
      return v === null ? null : -v;
    }
    if (c === '+') {
      this.pos++;
      return this.parseFactor();
    }
    const start: number = this.pos;
    while (this.pos < this.src.length) {
      const ch: string = this.src.charAt(this.pos);
      if ((ch >= '0' && ch <= '9') || ch === '.') {
        this.pos++;
      } else {
        break;
      }
    }
    if (start === this.pos) {
      return null;
    }
    const num: number = Number(this.src.substring(start, this.pos));
    if (Number.isNaN(num)) {
      return null;
    }
    return num;
  }
}

/* ==================== TOOL-001a 计算器 ==================== */
@Component
export struct CalculatorTool {
  private static readonly KEYS: string[] = ['7', '8', '9', '÷', '4', '5', '6', '×', '1', '2', '3', '−', '0', '.', 'C', '+'];
  @State screen: string = '';
  @State result: string = '';

  build() {
    Column({ space: 12 }) {
      TextInput({ text: this.screen.length > 0 ? this.screen : '0', placeholder: '输入或点击下方按键' })
        .height(52)
        .fontSize(22)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT)
        .placeholderColor(BeatTheme.TEXT2)
        .caretColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.BG)
        .borderRadius(12)
        .padding({ left: 12, right: 12 })
        .onChange((v: string) => {
          this.screen = v;
        })

      Column({ space: 10 }) {
        Row({ space: 10 }) {
          this.keyBtn('7')
          this.keyBtn('8')
          this.keyBtn('9')
          this.keyBtn('÷')
        }
        .width('100%')
        Row({ space: 10 }) {
          this.keyBtn('4')
          this.keyBtn('5')
          this.keyBtn('6')
          this.keyBtn('×')
        }
        .width('100%')
        Row({ space: 10 }) {
          this.keyBtn('1')
          this.keyBtn('2')
          this.keyBtn('3')
          this.keyBtn('−')
        }
        .width('100%')
        Row({ space: 10 }) {
          this.keyBtn('0')
          this.keyBtn('.')
          this.keyBtn('C')
          this.keyBtn('+')
        }
        .width('100%')
      }
      .width('100%')

      Button('= 等于')
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .backgroundColor(BeatTheme.PRIMARY)
        .borderRadius(12)
        .onClick(() => {
          this.evalExpr();
        })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  keyBtn(k: string) {
    Button(this.keyLabel(k))
      .layoutWeight(1)
      .height(44)
      .fontSize(17)
      .fontWeight(this.isOp(k) ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.isOp(k) ? BeatTheme.PRIMARY : BeatTheme.TEXT)
      .backgroundColor(this.isOp(k) ? BeatTheme.PRIMARY_SOFT : BeatTheme.BG)
      .borderRadius(12)
      .onClick(() => {
        this.onKey(k);
      })
  }

  private keyLabel(k: string): string {
    return k;
  }

  private isOp(k: string): boolean {
    return k === '÷' || k === '×' || k === '−' || k === '+';
  }

  /** 按键符号 → 表达式符号 */
  private symOf(k: string): string {
    if (k === '÷') {
      return '/';
    }
    if (k === '×') {
      return '*';
    }
    if (k === '−') {
      return '-';
    }
    return k;
  }

  private onKey(k: string): void {
    if (k === 'C') {
      this.screen = '';
      this.result = '';
      return;
    }
    this.screen += this.symOf(k);
  }

  private evalExpr(): void {
    const expr: string = this.screen.trim();
    if (expr.length === 0) {
      this.result = '请输入算式';
      return;
    }
    const parser: BeatCalcParser = new BeatCalcParser(expr);
    const v: number | null = parser.parse();
    if (v === null || Number.isNaN(v) || !Number.isFinite(v)) {
      this.result = '格式错误';
      return;
    }
    // 对齐原型：结果四舍五入到 6 位小数
    this.result = expr + ' = ' + String(Math.round(v * 1e6) / 1e6);
  }
}

/* ==================== TOOL-018a 随机数 ==================== */
@Component
export struct RandomTool {
  @State minText: string = '1';
  @State maxText: string = '100';
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '最小值', text: this.minText, onInput: (v: string): void => {
          this.minText = v;
        } })
        BeatNumField({ label: '最大值', text: this.maxText, onInput: (v: string): void => {
          this.maxText = v;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '生成随机数', onRun: (): void => {
        this.roll();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private roll(): void {
    const a: number = Math.min(Number(this.minText), Number(this.maxText));
    const b: number = Math.max(Number(this.minText), Number(this.maxText));
    if (Number.isNaN(a) || Number.isNaN(b)) {
      this.result = '请输入有效区间';
      return;
    }
    const lo: number = Math.ceil(a);
    const hi: number = Math.floor(b);
    if (hi < lo) {
      this.result = '区间内没有整数';
      return;
    }
    const out: number = Math.floor(Math.random() * (hi - lo + 1)) + lo;
    this.result = '随机整数：' + out;
  }
}

/* ==================== TOOL-019a 进制转换 ==================== */
@Component
export struct BaseTool {
  private static readonly BASES: string[] = ['十进制', '二进制', '八进制', '十六进制'];
  private static readonly BASE_VALS: number[] = [10, 2, 8, 16];
  @State inputText: string = '10';
  @State fromIdx: number = 0;
  @State toIdx: number = 1;
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '输入数字', text: this.inputText, onInput: (v: string): void => {
          this.inputText = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        Column({ space: 8 }) {
          Text('原进制')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Select(this.baseOptions())
            .selected(this.fromIdx)
            .value(BaseTool.BASES[this.fromIdx])
            .fontColor(BeatTheme.TEXT)
            .font({ size: 15 })
            .backgroundColor(BeatTheme.BG)
            .height(44)
            .width('100%')
            .borderRadius(12)
            .optionWidth(OptionWidthMode.FIT_TRIGGER)
            .optionHeight(180)
            .menuAlign(MenuAlignType.START, { dx: 0, dy: 6 })
            .onSelect((index: number) => {
              this.fromIdx = index;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 8 }) {
          Text('目标进制')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Select(this.baseOptions())
            .selected(this.toIdx)
            .value(BaseTool.BASES[this.toIdx])
            .fontColor(BeatTheme.TEXT)
            .font({ size: 15 })
            .backgroundColor(BeatTheme.BG)
            .height(44)
            .width('100%')
            .borderRadius(12)
            .optionWidth(OptionWidthMode.FIT_TRIGGER)
            .optionHeight(180)
            .menuAlign(MenuAlignType.START, { dx: 0, dy: 6 })
            .onSelect((index: number) => {
              this.toIdx = index;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      BeatCalcButton({ label: '转换', onRun: (): void => {
        this.convert();
      } })
      BeatResultText({ content: this.result })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  private baseOptions(): SelectOption[] {
    const opts: SelectOption[] = [];
    BaseTool.BASES.forEach((n: string) => {
      opts.push({ value: n });
    });
    return opts;
  }

  private convert(): void {
    const raw: string = this.inputText.trim();
    const from: number = BaseTool.BASE_VALS[this.fromIdx];
    const to: number = BaseTool.BASE_VALS[this.toIdx];
    if (raw.length === 0) {
      this.result = '请输入数字';
      return;
    }
    const n: number | null = BaseTool.parseBase(raw, from);
    if (n === null) {
      this.result = '数字与进制不匹配';
      return;
    }
    this.result = raw + '（' + from + ' 进制）= ' + BaseTool.toBase(n, to) + '（' + to + ' 进制）';
  }

  /** 按进制解析整数（支持负号，替代原型 parseInt） */
  static parseBase(s: string, base: number): number | null {
    let body: string = s;
    let neg: boolean = false;
    if (body.length > 0 && (body.charAt(0) === '-' || body.charAt(0) === '+')) {
      neg = body.charAt(0) === '-';
      body = body.substring(1);
    }
    if (body.length === 0) {
      return null;
    }
    const digits: string = '0123456789ABCDEF';
    let v: number = 0;
    for (let i: number = 0; i < body.length; i++) {
      const ch: string = body.charAt(i).toUpperCase();
      const d: number = digits.indexOf(ch);
      if (d < 0 || d >= base) {
        return null;
      }
      v = v * base + d;
    }
    return neg ? -v : v;
  }

  /** 整数转目标进制字符串（大写十六进制，替代原型 toString(radix)） */
  static toBase(n: number, base: number): string {
    if (n === 0) {
      return '0';
    }
    const neg: boolean = n < 0;
    let v: number = Math.abs(Math.floor(n));
    const digits: string = '0123456789ABCDEF';
    let out: string = '';
    while (v > 0) {
      out = digits.charAt(v % base) + out;
      v = Math.floor(v / base);
    }
    return neg ? '-' + out : out;
  }
}
