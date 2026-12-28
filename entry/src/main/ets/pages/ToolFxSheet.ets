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
import { BeatFxService, FxExchangeOutcome } from '../service/BeatFxService';
import { BeatFxRateTable } from '../api/BeatFxApi';
import { BeatHttpCancel } from '../api/BeatHttp';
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
  /** 换算结果文案（成功为完整等式，失败为友好提示） */
  @State resultLine: string = '';
  /** 缓存汇率表（null = 暂无数据，展示空态；刷新后整体替换触发重渲染） */
  @State table: BeatFxRateTable | null = null;

  /** 币种展示列表（常用置顶，其余按代码字母序；打开时构建一次） */
  private currencies: BeatFxCurrency[] = BeatFxCurrencies.displayList();
  /** 请求序号：新请求时自增，用于丢弃过期响应 */
  private calcSeq: number = 0;
  /** 进行中的后端请求句柄（点击再次换算时中止旧请求） */
  private activeCall: BeatHttpCancel | null = null;
  /** 在途请求对应的 from|to|amount，用于“相同输入重复点击”时复用在途请求 */
  private pendingKey: string = '';

  aboutToAppear(): void {
    // 默认美元 → 人民币
    this.fromIdx = this.indexOfCode('USD');
    this.toIdx = this.indexOfCode('CNY');
    this.loadAndRefresh();
  }

  aboutToDisappear(): void {
    if (this.activeCall !== null) {
      this.activeCall.cancel();
      this.activeCall = null;
    }
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        BeatNumField({ label: '金额', text: this.amount, onInput: (v: string): void => {
          this.onAmountInput(v);
        } })
      }
      .width('100%')
      Row({ space: 10 }) {
        BeatCurrencyPicker({ label: '源币种', currencies: this.currencies, selIdx: this.fromIdx, onPick: (i: number): void => {
          this.fromIdx = i;
        } })
        // 交换按钮：下移对齐两侧输入框（上方留出标签高度）
        Row() {
          Image($r('app.media.ic_emoji_swap'))
            .width(18)
            .height(18)
        }
        .width(34)
        .height(34)
        .justifyContent(FlexAlign.Center)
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
      BeatCalcButton({ label: '换算', onRun: (): void => {
        this.runExchange();
      } })
      if (this.table === null) {
        this.emptyState()
      }
      if (this.resultLine.length > 0) {
        BeatResultText({ content: this.resultLine })
      }
      if (this.table !== null) {
        Text(this.metaLine())
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  /** 金额输入：仅更新状态，不自动换算；由用户点击“换算”触发 */
  private onAmountInput(v: string): void {
    this.amount = v;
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

  /** 发起换算：取消上一个未完成请求，丢弃过期响应 */
  private async runExchange(): Promise<void> {
    const from: string = this.codeOf(this.fromIdx);
    const to: string = this.codeOf(this.toIdx);
    const key: string = from + '|' + to + '|' + this.amount;
    if (this.activeCall !== null && this.pendingKey === key) {
      // 相同输入已有请求在途：复用其结果，避免重复请求后端
      return;
    }
    const seq: number = ++this.calcSeq;
    if (this.activeCall !== null) {
      this.activeCall.cancel();
      this.activeCall = null;
    }
    const call: BeatHttpCancel = new BeatHttpCancel();
    this.activeCall = call;
    this.pendingKey = key;
    const outcome: FxExchangeOutcome = await BeatFxService.exchange(this.amount, from, to, this.table, call);
    if (seq !== this.calcSeq) {
      return;
    }
    this.activeCall = null;
    this.pendingKey = '';
    if (outcome.cancelled) {
      return;
    }
    this.applyOutcome(outcome, from, to);
  }

  /** 渲染换算结果（来源标注统一走 metaLine，仅展示汇率表更新时间） */
  private applyOutcome(outcome: FxExchangeOutcome, from: string, to: string): void {
    if (!outcome.ok) {
      this.resultLine = outcome.errMsg;
      return;
    }
    this.resultLine = this.amount + ' ' + from + ' = ' + outcome.text + ' ' + to;
  }

  /** 一键交换源/目标币种 */
  /** 一键交换源/目标币种（不自动换算，点击“换算”后生效） */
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

  /** 时间格式化（本地时区，yyyy-MM-dd HH:mm） */
  private fmtTime(ts: number): string {
    if (ts <= 0) {
      return '';
    }
    return BeatFmt.fmtYmd(new Date(ts)) + ' ' + BeatFmt.fmtClock(ts);
  }

  /** 结果区小字（恢复为对接新接口前的样式）：只显示汇率表更新时间与参考提示 */
  private metaLine(): string {
    const tableUpdated: number = this.table !== null ? this.table.updatedAt : 0;
    return '汇率更新于 ' + this.fmtTime(tableUpdated) + ' · 数据仅供参考';
  }

  /** 空态说明（US4）：无缓存且拉取失败时的友好降级，币种仍可浏览、计算给出提示 */
  @Builder
  emptyState() {
    Column({ space: 8 }) {
      Image($r('app.media.ic_emoji_hourglass'))
        .width(30)
        .height(30)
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
}
