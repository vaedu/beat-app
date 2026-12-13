/**
 * 工具箱二期 · 汇率换算（TOOL-017a）：
 * - 打开即读本地缓存渲染，缓存过期触发后台单飞刷新并静默更新（无手动刷新按钮）
 * - 金额 + 源/目标币种（159 种全量、常用置顶），本地交叉汇率 BigInt 定点换算；⇄ 交换后两侧下拉选中/显示经 @Prop 联动立即互换（US2）
 * - 结果区下方仅标注一行次要文字：汇率更新于 yyyy-MM-dd HH:mm（取后端返回的 updatedAt）· 数据仅供参考（US3）
 * - 本地无缓存且拉取失败时展示空态说明，不崩溃不弹错（US4）
 */
import { BeatTheme } from '../utils/BeatTheme';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatNumField, BeatCalcButton, BeatResultText } from './ToolSheets';
import { BeatFxService, FxConvertResult } from '../service/BeatFxService';
import { BeatFxRateTable } from '../api/BeatFxApi';
import { BeatFxCurrency, BeatFxCurrencies } from '../model/BeatFxCurrency';

/** 币种下拉选择（与 BeatUnitPicker 同款外观；159 项靠限高滚动，展示「中文名 (代码)」）；
 *  selIdx 为 @Prop：父组件 @State fromIdx/toIdx 变化（含 ⇄ 交换）时单向同步重渲染，
 *  Select 的 selected/value 立即跟随刷新；currencies/label/onPick 初始化后不变，维持普通成员 */
@Component
struct BeatCurrencyPicker {
  label: string = '';
  currencies: BeatFxCurrency[] = [];
  @Prop selIdx: number = 0;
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
        .optionHeight(300)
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
    this.currencies.forEach((c: BeatFxCurrency) => {
      opts.push({ value: BeatFxCurrencies.displayName(c.code) });
    });
    return opts;
  }

  private nameOf(idx: number): string {
    if (idx >= 0 && idx < this.currencies.length) {
      return BeatFxCurrencies.displayName(this.currencies[idx].code);
    }
    return '';
  }
}

/* ==================== TOOL-017a 汇率换算 ==================== */
@Component
export struct ExchangeTool {
  @State amount: string = '100';
  @State fromIdx: number = 0;
  @State toIdx: number = 0;
  @State result: string = '';
  /** 缓存汇率表（null = 暂无数据，展示空态；刷新后整体替换触发重渲染） */
  @State table: BeatFxRateTable | null = null;

  /** 币种展示列表（常用置顶，其余按代码字母序；打开时构建一次） */
  private currencies: BeatFxCurrency[] = BeatFxCurrencies.displayList();

  aboutToAppear(): void {
    // 默认美元 → 人民币
    this.fromIdx = this.indexOfCode('USD');
    this.toIdx = this.indexOfCode('CNY');
    this.loadAndRefresh();
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '金额', text: this.amount, onInput: (v: string): void => {
          this.amount = v;
        } })
      }
      .width('100%')
      Row({ space: 10 }) {
        BeatCurrencyPicker({ label: '源币种', currencies: this.currencies, selIdx: this.fromIdx, onPick: (i: number): void => {
          this.fromIdx = i;
        } })
        // 交换按钮：下移对齐两侧输入框（上方留出标签高度）
        Text('⇄')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.PRIMARY)
          .width(34)
          .height(34)
          .textAlign(TextAlign.Center)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(17)
          .margin({ top: 26 })
          .onClick(() => {
            this.swap();
          })
        BeatCurrencyPicker({ label: '目标币种', currencies: this.currencies, selIdx: this.toIdx, onPick: (i: number): void => {
          this.toIdx = i;
        } })
      }
      .width('100%')
      BeatCalcButton({ label: '计算', onRun: (): void => {
        this.calc();
      } })
      if (this.table === null) {
        this.emptyState()
      }
      BeatResultText({ content: this.result })
      if (this.table !== null) {
        this.fxMeta()
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  /** 打开即读缓存渲染，随后后台刷新过期数据并静默更新（刷新失败沿用缓存，无感降级） */
  private async loadAndRefresh(): Promise<void> {
    try {
      const first: BeatFxRateTable | null = await BeatFxService.getCachedTable();
      if (first !== null) {
        this.table = first;
      }
      await BeatFxService.refreshIfStale();
      const second: BeatFxRateTable | null = await BeatFxService.getCachedTable();
      if (second !== null) {
        this.table = second;
      }
    } catch (e) {
      // kv 读取异常等罕见情况：保持当前状态（无缓存即空态，US4 降级不崩溃）
    }
  }

  private calc(): void {
    if (this.table === null) {
      this.result = '汇率数据尚未就绪，请稍后再试';
      return;
    }
    const from: string = this.codeOf(this.fromIdx);
    const to: string = this.codeOf(this.toIdx);
    const r: FxConvertResult = BeatFxService.convert(this.amount, from, to, this.table);
    if (!r.ok) {
      this.result = r.errMsg;
      return;
    }
    this.result = this.amount + ' ' + from + ' = ' + r.text + ' ' + to;
  }

  /** 一键交换源/目标币种 */
  private swap(): void {
    const t: number = this.fromIdx;
    this.fromIdx = this.toIdx;
    this.toIdx = t;
  }

  private indexOfCode(code: string): number {
    let idx: number = 0;
    this.currencies.forEach((c: BeatFxCurrency, i: number) => {
      if (c.code === code) {
        idx = i;
      }
    });
    return idx;
  }

  private codeOf(idx: number): string {
    if (idx >= 0 && idx < this.currencies.length) {
      return this.currencies[idx].code;
    }
    return 'USD';
  }

  /** 结果区标注（US3）：汇率更新于 yyyy-MM-dd HH:mm · 数据仅供参考；
   *  更新时间取后端接口返回的 table.updatedAt（非客户端缓存/拉取时间 fetchedAt） */
  private metaLine(): string {
    if (this.table === null) {
      return '';
    }
    const t: BeatFxRateTable = this.table;
    return '汇率更新于 ' + BeatFmt.fmtYmd(new Date(t.updatedAt)) + ' '
      + BeatFmt.fmtClock(t.updatedAt) + ' · 数据仅供参考';
  }

  /** 空态说明（US4）：无缓存且拉取失败时的友好降级，币种仍可浏览、计算给出提示 */
  @Builder
  emptyState() {
    Column({ space: 8 }) {
      Text('⏳')
        .fontSize(30)
      Text('汇率数据尚未就绪')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT)
      Text('正在后台获取最新汇率，稍后自动更新；也可检查网络后重新打开本工具')
        .fontSize(12)
        .fontColor(BeatTheme.TEXT2)
        .textAlign(TextAlign.Center)
        .lineHeight(18)
    }
    .width('100%')
    .padding({ top: 18, bottom: 18, left: 16, right: 16 })
    .borderRadius(12)
    .backgroundColor(BeatTheme.BG)
    .alignItems(HorizontalAlign.Center)
  }

  /** 结果旁信息标注（US3）：单行次要文字「汇率更新于 … · 数据仅供参考」，随缓存刷新静默更新 */
  @Builder
  fxMeta() {
    Text(this.metaLine())
      .fontSize(12)
      .fontColor(BeatTheme.TEXT2)
  }
}
