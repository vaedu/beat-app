/**
 * 工具箱二期 · 换算类工具（TOOL-002a~007a / 021a / 022a + 温度 TOOL-004a）：
 * 长度 / 重量 / 温度 / 体积 / 速度 / 时间 / 面积 / 数据量
 * 公式与单位因子对齐 HTML 原型 bodyConv / bodyTemp
 */
import { BeatTheme } from '../utils/BeatTheme';
import { BeatNumField, BeatCalcButton, BeatResultText } from './ToolSheets';

export class BeatUnitDef {
  name: string;
  factor: number;

  constructor(name: string, factor: number) {
    this.name = name;
    this.factor = factor;
  }
}

export class BeatUnits {
  static readonly LENGTH: BeatUnitDef[] = [
    new BeatUnitDef('mm', 1),
    new BeatUnitDef('cm', 10),
    new BeatUnitDef('m', 1000),
    new BeatUnitDef('km', 1000000),
    new BeatUnitDef('in', 25.4),
    new BeatUnitDef('ft', 304.8),
    new BeatUnitDef('mi', 1609344)
  ];

  static readonly WEIGHT: BeatUnitDef[] = [
    new BeatUnitDef('mg', 1),
    new BeatUnitDef('g', 1000),
    new BeatUnitDef('kg', 1000000),
    new BeatUnitDef('oz', 28349.5),
    new BeatUnitDef('lb', 453592)
  ];

  static readonly VOLUME: BeatUnitDef[] = [
    new BeatUnitDef('mL', 1),
    new BeatUnitDef('L', 1000),
    new BeatUnitDef('fl oz', 29.5735),
    new BeatUnitDef('gal', 3785.41)
  ];

  static readonly SPEED: BeatUnitDef[] = [
    new BeatUnitDef('m/s', 1),
    new BeatUnitDef('km/h', 3.6),
    new BeatUnitDef('mph', 2.23694)
  ];

  static readonly TIME: BeatUnitDef[] = [
    new BeatUnitDef('秒', 1),
    new BeatUnitDef('分', 60),
    new BeatUnitDef('时', 3600),
    new BeatUnitDef('天', 86400)
  ];

  static readonly AREA: BeatUnitDef[] = [
    new BeatUnitDef('cm²', 0.0001),
    new BeatUnitDef('m²', 1),
    new BeatUnitDef('公顷', 10000),
    new BeatUnitDef('亩', 666.667),
    new BeatUnitDef('平方英尺', 0.092903)
  ];

  static readonly DATA: BeatUnitDef[] = [
    new BeatUnitDef('B', 1),
    new BeatUnitDef('KB', 1024),
    new BeatUnitDef('MB', 1048576),
    new BeatUnitDef('GB', 1073741824),
    new BeatUnitDef('TB', 1099511627776)
  ];
}

/** 单位下拉选择（与 BeatNumField 同款外观） */
@Component
struct BeatUnitPicker {
  label: string = '';
  units: BeatUnitDef[] = [];
  selIdx: number = 0;
  onPick: (i: number) => void = (i: number) => {};

  build() {
    Column({ space: 8 }) {
      Text(this.label)
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
      Select(this.options())
        .selected(this.selIdx)
        .value(this.nameOf(this.selIdx))
        .fontColor(BeatTheme.TEXT)
        .font({ size: 15 })
        .backgroundColor(BeatTheme.BG)
        .height(44)
        .width('100%')
        .borderRadius(12)
        .optionWidth(OptionWidthMode.FIT_TRIGGER)
        .optionHeight(240)
        .menuAlign(MenuAlignType.START, { dx: 0, dy: 6 })
        .onSelect((index: number) => {
          this.onPick(index);
        })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }

  private options(): SelectOption[] {
    const opts: SelectOption[] = [];
    this.units.forEach((u: BeatUnitDef) => {
      opts.push({ value: u.name });
    });
    return opts;
  }

  private nameOf(idx: number): string {
    if (idx >= 0 && idx < this.units.length) {
      return this.units[idx].name;
    }
    return '';
  }
}

/** 通用单位换算：out = v × from.factor ÷ to.factor（原型 convCalc） */
@Component
export struct ConvTool {
  units: BeatUnitDef[] = [];
  @State valText: string = '1';
  @State fromIdx: number = 0;
  @State toIdx: number = 1;
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '数值', text: this.valText, onInput: (v: string): void => {
          this.valText = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatUnitPicker({ label: '源单位', units: this.units, selIdx: this.fromIdx, onPick: (i: number): void => {
          this.fromIdx = i;
        } })
        BeatUnitPicker({ label: '换算为', units: this.units, selIdx: this.toIdx, onPick: (i: number): void => {
          this.toIdx = i;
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
    const v: number = Number(this.valText);
    if (Number.isNaN(v)) {
      this.result = '请输入有效数值';
      return;
    }
    if (this.fromIdx >= this.units.length || this.toIdx >= this.units.length) {
      return;
    }
    const from: BeatUnitDef = this.units[this.fromIdx];
    const to: BeatUnitDef = this.units[this.toIdx];
    const out: number = v * from.factor / to.factor;
    this.result = v + ' ' + from.name + ' = ' + ConvTool.fmtNum(out) + ' ' + to.name;
  }

  /** 有效数字 8 位（对齐原型 toPrecision(8)），去掉多余尾零 */
  static fmtNum(n: number): string {
    if (n === 0) {
      return '0';
    }
    const abs: number = Math.abs(n);
    if (abs >= 1e12 || abs < 1e-7) {
      return n.toExponential(4);
    }
    let s: string = n.toPrecision(8);
    if (s.indexOf('.') >= 0) {
      while (s.length > 0 && s.charAt(s.length - 1) === '0') {
        s = s.substring(0, s.length - 1);
      }
      if (s.length > 0 && s.charAt(s.length - 1) === '.') {
        s = s.substring(0, s.length - 1);
      }
    }
    return s;
  }
}

/* ==================== TOOL-002a 长度换算 ==================== */
@Component
export struct LengthTool {
  build() {
    ConvTool({ units: BeatUnits.LENGTH })
  }
}

/* ==================== TOOL-003a 重量换算 ==================== */
@Component
export struct WeightTool {
  build() {
    ConvTool({ units: BeatUnits.WEIGHT })
  }
}

/* ==================== TOOL-005a 体积换算 ==================== */
@Component
export struct VolumeTool {
  build() {
    ConvTool({ units: BeatUnits.VOLUME })
  }
}

/* ==================== TOOL-006a 速度换算 ==================== */
@Component
export struct SpeedTool {
  build() {
    ConvTool({ units: BeatUnits.SPEED })
  }
}

/* ==================== TOOL-007a 时间换算 ==================== */
@Component
export struct TimeTool {
  build() {
    ConvTool({ units: BeatUnits.TIME })
  }
}

/* ==================== TOOL-021a 面积换算 ==================== */
@Component
export struct AreaTool {
  build() {
    ConvTool({ units: BeatUnits.AREA })
  }
}

/* ==================== TOOL-022a 数据量换算 ==================== */
@Component
export struct DataSizeTool {
  build() {
    ConvTool({ units: BeatUnits.DATA })
  }
}

/* ==================== TOOL-004a 温度换算（非线性，单独实现） ==================== */
@Component
export struct TemperatureTool {
  private static readonly NAMES: string[] = ['摄氏度 (°C)', '华氏度 (°F)', '开尔文 (K)'];
  @State valText: string = '20';
  @State fromIdx: number = 0;
  @State toIdx: number = 1;
  @State result: string = '';

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '数值', text: this.valText, onInput: (v: string): void => {
          this.valText = v;
        } })
      }
      .width('100%')
      Row({ space: 12 }) {
        BeatUnitPicker({ label: '源单位', units: this.tempUnits(), selIdx: this.fromIdx, onPick: (i: number): void => {
          this.fromIdx = i;
        } })
        BeatUnitPicker({ label: '换算为', units: this.tempUnits(), selIdx: this.toIdx, onPick: (i: number): void => {
          this.toIdx = i;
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

  private tempUnits(): BeatUnitDef[] {
    const units: BeatUnitDef[] = [];
    TemperatureTool.NAMES.forEach((n: string) => {
      units.push(new BeatUnitDef(n, 1));
    });
    return units;
  }

  private calc(): void {
    const v: number = Number(this.valText);
    if (Number.isNaN(v)) {
      this.result = '请输入有效数值';
      return;
    }
    // 先折算为摄氏度（原型 tempCalc）
    let c: number = v;
    if (this.fromIdx === 1) {
      c = (v - 32) * 5 / 9;
    } else if (this.fromIdx === 2) {
      c = v - 273.15;
    }
    let out: number = c;
    if (this.toIdx === 1) {
      out = c * 9 / 5 + 32;
    } else if (this.toIdx === 2) {
      out = c + 273.15;
    }
    this.result = v + ' ' + TemperatureTool.NAMES[this.fromIdx] + ' = ' +
      out.toFixed(2) + ' ' + TemperatureTool.NAMES[this.toIdx];
  }
}
