/**
 * 工具箱页：搜索 + 工具卡片；长按卡片进入编辑模式（TOOL-002）：
 * 长按后拖动换位排序（TOOL-004）、点 × 删除（隐藏）；
 * 排序/隐藏状态持久化于计薪设置（TOOL-003），点击卡片以半模态打开计算器
 */
import { BeatStore } from '../data/BeatStore';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatBreakpoint } from '../utils/BeatBreakpoint';
import { BeatVibro } from '../utils/BeatVibro';
import { BeatToolItem, BeatToolCatalog } from './ToolCatalog';
import { OtTool, HourlyTool, WorkdaysTool, WorthTool, NetPayTool } from './ToolSheets';
import { LengthTool, WeightTool, VolumeTool, SpeedTool, TimeTool, AreaTool, DataSizeTool, TemperatureTool } from './ToolUnits';
import { CalculatorTool, RandomTool, BaseTool } from './ToolCalcSheets';
import { DateDiffTool, CountdownTool, AgeTool, PomoTool } from './ToolDateSheets';
import { BmiTool, BmrTool, DiscountTool, TipTool, PercentTool, TaxTool, LoanTool, WaterTool, CompoundTool, RentTool } from './ToolLifeSheets';
import { ExchangeTool } from './ToolFxSheet';

const CARD_ROW_GAP: number = 10; // 卡片底部间距（与 margin.bottom 一致）
/** 卡片右侧间距（百分比，与 margin.right 一致） */
const CARD_COL_GAP_PCT: number = 3.33;
/** 宽屏多列时整行占宽上限（留 0.6% 余量，避免百分比取整导致换行） */
const GRID_ROW_FILL_PCT: number = 99.4;

@Component
export struct ToolsTab {
  onToast: (msg: string) => void = (msg: string) => {};

  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  /** 深色生效值：翻转时通过 if/else 分支销毁重建，重新读取 BeatTheme 调色板 */
  @StorageLink('beatDark') darkTheme: boolean = false;
  /** 窗口宽度断点：折叠屏展开态（md/lg）增加网格列数 */
  @StorageLink('beatBp') beatBp: number = 0;
  /** 底部导航条安全区高度（vp）：底部内容/弹层需向上避让，避免被导航条遮挡 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State query: string = '';
  @State showTool: boolean = false;
  @State activeId: string = '';
  @State editMode: boolean = false;
  @State tools: BeatToolItem[] = [];
  @State dragId: string = '';
  @State dragFromIdx: number = -1;
  @State dragCurIdx: number = -1;
  @State dragOffX: number = 0;
  @State dragOffY: number = 0;
  @State gridW: number = 0;
  @State cellH: number = 0;
  /** 拖拽会话中冻结的列数（开合/断点变化不改变本次拖拽的几何基准） */
  @State dragCols: number = 0;

  private store: BeatStore = BeatStore.getInstance();

  aboutToAppear(): void {
    this.rebuild();
  }

  onVersionChange(): void {
    if (this.dragId.length === 0) {
      this.rebuild();
    }
  }

  /** 按设置中的排序/隐藏重建可见工具列表 */
  private rebuild(): void {
    const s = this.store.settings;
    const order: string[] = s.toolsOrder.length > 0 ? s.toolsOrder : BeatToolCatalog.defaultIds();
    const hidden: string[] = s.toolsHidden;
    const list: BeatToolItem[] = [];
    order.forEach((id: string) => {
      if (hidden.indexOf(id) < 0) {
        const item: BeatToolItem | null = BeatToolCatalog.byId(id);
        if (item !== null) {
          list.push(item);
        }
      }
    });
    // 目录升级：新增工具不在旧排序中时补到末尾，保证老用户也能看到新工具
    BeatToolCatalog.defaultIds().forEach((id: string) => {
      if (order.indexOf(id) < 0 && hidden.indexOf(id) < 0) {
        const item: BeatToolItem | null = BeatToolCatalog.byId(id);
        if (item !== null) {
          list.push(item);
        }
      }
    });
    this.tools = list;
  }

  private visibleTools(): BeatToolItem[] {
    const q: string = this.query.trim().toLowerCase();
    if (q.length === 0 || this.editMode) {
      return this.tools;
    }
    const out: BeatToolItem[] = [];
    this.tools.forEach((t: BeatToolItem) => {
      if (t.name.toLowerCase().indexOf(q) >= 0 || t.desc.toLowerCase().indexOf(q) >= 0) {
        out.push(t);
      }
    });
    return out;
  }

  private indexOfId(id: string): number {
    let idx: number = -1;
    this.tools.forEach((t: BeatToolItem, i: number) => {
      if (t.id === id) {
        idx = i;
      }
    });
    return idx;
  }

  // ==================== 槽位几何 ====================

  /** 当前网格列数：拖拽会话进行中冻结为会话开始时的列数 */
  private activeCols(): number {
    if (this.dragId.length > 0 && this.dragCols > 0) {
      return this.dragCols;
    }
    return BeatBreakpoint.toolColsOf(this.beatBp);
  }

  /** 单个槽位占宽（百分比）：sm 保持 1/3，宽屏多列按整行占宽均分 */
  private colPitchPct(): number {
    const cols: number = this.activeCols();
    return cols <= 3 ? 100 / 3 : GRID_ROW_FILL_PCT / cols;
  }

  /** 卡片宽度（百分比）：sm 沿用 30%，宽屏按列数均分并预留卡间距 */
  private cardWidthPct(): string {
    const cols: number = this.activeCols();
    if (cols <= 3) {
      return '30%';
    }
    const w: number = (GRID_ROW_FILL_PCT - CARD_COL_GAP_PCT * cols) / cols;
    return w.toFixed(2) + '%';
  }

  private pitchX(): number {
    return this.gridW > 0 ? this.gridW * this.colPitchPct() / 100 : 0;
  }

  private pitchY(): number {
    return this.cellH > 0 ? this.cellH + CARD_ROW_GAP : 0;
  }

  private slotX(i: number): number {
    const cols: number = this.activeCols();
    return (i % cols) * this.pitchX();
  }

  private slotY(i: number): number {
    const cols: number = this.activeCols();
    return Math.floor(i / cols) * this.pitchY();
  }

  /** 拖拽中卡片位移 = 手指偏移 + 起始槽位 - 当前槽位（保持视觉连续） */
  private transX(t: BeatToolItem): number {
    if (this.dragId !== t.id || this.dragFromIdx < 0 || this.dragCurIdx < 0) {
      return 0;
    }
    return this.dragOffX + this.slotX(this.dragFromIdx) - this.slotX(this.dragCurIdx);
  }

  private transY(t: BeatToolItem): number {
    if (this.dragId !== t.id || this.dragFromIdx < 0 || this.dragCurIdx < 0) {
      return 0;
    }
    return this.dragOffY + this.slotY(this.dragFromIdx) - this.slotY(this.dragCurIdx);
  }

  // ==================== 拖拽编排 ====================

  /** 长按卡片：进入编辑模式并抬起卡片进入拖拽会话（TOOL-002/004）。
   * 每次长按都开启全新会话并复位旧状态，避免异常中断残留的 dragId 拦截删除/串卡拖动 */
  private beginDrag(t: BeatToolItem): void {
    if (this.dragId === t.id) {
      return;
    }
    const idx: number = this.indexOfId(t.id);
    if (idx < 0) {
      return;
    }
    this.dragId = t.id;
    this.dragFromIdx = idx;
    this.dragCurIdx = idx;
    this.dragOffX = 0;
    this.dragOffY = 0;
    // 冻结本次拖拽会话的列数：会话中开合设备不改变槽位基准
    this.dragCols = BeatBreakpoint.toolColsOf(this.beatBp);
    if (!this.editMode) {
      this.editMode = true;
      this.query = '';
    }
    BeatVibro.buzz(this.store.settings.vibrate, this.store.settings.vibLevel);
  }

  /** 拖动位移更新：仅响应发起会话的那张卡，防止残留会话串动其他卡片 */
  private updateDrag(t: BeatToolItem, offX: number, offY: number): void {
    if (this.dragId !== t.id || this.dragFromIdx < 0) {
      return;
    }
    this.dragOffX = offX;
    this.dragOffY = offY;
    const px: number = this.pitchX();
    const py: number = this.pitchY();
    if (px <= 0 || py <= 0) {
      return;
    }
    // 目标槽位：起始槽位 + 手指偏移折算
    const cols: number = this.activeCols();
    const col: number = Math.round((this.slotX(this.dragFromIdx) + offX) / px);
    const row: number = Math.round((this.slotY(this.dragFromIdx) + offY) / py);
    let target: number = row * cols + col;
    if (target < 0) {
      target = 0;
    }
    const maxIdx: number = this.tools.length - 1;
    if (target > maxIdx) {
      target = maxIdx;
    }
    if (target !== this.dragCurIdx) {
      const cur: number = this.dragCurIdx;
      const item: BeatToolItem = this.tools[cur];
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
        const next: BeatToolItem[] = [];
        this.tools.forEach((x: BeatToolItem, i: number) => {
          if (i !== cur) {
            next.push(x);
          }
        });
        next.splice(target, 0, item);
        this.tools = next;
        this.dragCurIdx = target;
      });
    }
  }

  /** 松手落卡：复位浮起态并持久化排序 */
  private endDrag(): void {
    if (this.dragId.length === 0) {
      return;
    }
    this.getUIContext().animateTo({ duration: 200, curve: Curve.Friction }, () => {
      this.dragId = '';
      this.dragFromIdx = -1;
      this.dragCurIdx = -1;
      this.dragOffX = 0;
      this.dragOffY = 0;
      this.dragCols = 0;
    });
    this.persistLayout();
  }

  /** 删除（隐藏）工具：可在 我的 → 工具箱管理 恢复（TOOL-002）。
   * 若存在未正常结束的拖拽会话先结束它，避免残留 dragId 导致点击无响应 */
  private hideTool(t: BeatToolItem): void {
    if (!this.editMode) {
      return;
    }
    if (this.dragId.length > 0) {
      this.endDrag();
    }
    const s = this.store.settings;
    if (s.toolsHidden.indexOf(t.id) >= 0) {
      return;
    }
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      const next: BeatToolItem[] = [];
      this.tools.forEach((x: BeatToolItem) => {
        if (x.id !== t.id) {
          next.push(x);
        }
      });
      this.tools = next;
    });
    const nh: string[] = [];
    s.toolsHidden.forEach((id: string) => {
      nh.push(id);
    });
    nh.push(t.id);
    s.toolsHidden = nh;
    this.persistLayout();
    this.onToast('已删除「' + t.name + '」，可在 我的 → 工具箱管理 恢复');
  }

  /** 将当前可见顺序回填到设置（隐藏工具保留原槽位，TOOL-003 参与备份） */
  private persistLayout(): void {
    const s = this.store.settings;
    const order: string[] = s.toolsOrder.length > 0 ? s.toolsOrder : BeatToolCatalog.defaultIds();
    const hidden: string[] = s.toolsHidden;
    const visIds: string[] = [];
    this.tools.forEach((t: BeatToolItem) => {
      visIds.push(t.id);
    });
    const merged: string[] = [];
    let k: number = 0;
    order.forEach((id: string) => {
      if (hidden.indexOf(id) >= 0) {
        merged.push(id);
      } else {
        if (k < visIds.length) {
          merged.push(visIds[k]);
        }
        k++;
      }
    });
    while (k < visIds.length) {
      merged.push(visIds[k]);
      k++;
    }
    BeatToolCatalog.defaultIds().forEach((id: string) => {
      if (merged.indexOf(id) < 0) {
        merged.push(id);
      }
    });
    s.toolsOrder = merged;
    this.store.saveSettings();
  }

  private activeName(): string {
    const item: BeatToolItem | null = BeatToolCatalog.byId(this.activeId);
    return item !== null ? item.name : '工具';
  }

  @Builder
  toolCard(t: BeatToolItem) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column({ space: 8 }) {
        Row() {
          Image(t.icon)
            .width(26)
            .height(26)
        }
        .width(48)
        .height(48)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(24)
        Text(t.name)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
        Text(t.desc)
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .textAlign(TextAlign.Center)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      if (this.editMode) {
        Text('×')
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
          .backgroundColor(BeatTheme.RED)
          .borderRadius(9)
          .offset({ x: 7, y: -7 })
          .onClick(() => {
            this.hideTool(t);
          })
      }
    }
    .width(this.cardWidthPct())
    .padding({ top: 14, bottom: 12, left: 4, right: 4 })
    .margin({ right: '3.33%', bottom: CARD_ROW_GAP })
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(16)
    .scale(this.dragId === t.id ? { x: 1.06, y: 1.06 } : { x: 1, y: 1 })
    .translate({ x: this.transX(t), y: this.transY(t) })
    .zIndex(this.dragId === t.id ? 9 : 0)
    .onAreaChange((oldArea: Area, newArea: Area) => {
      if (this.cellH <= 0) {
        this.cellH = Number(newArea.height);
      }
    })
    .onClick(() => {
      if (this.editMode) {
        return;
      }
      this.activeId = t.id;
      this.showTool = true;
    })
    .gesture(
      GestureGroup(GestureMode.Sequence,
        LongPressGesture({ duration: 500 })
          .onAction((e: GestureEvent) => {
            this.beginDrag(t);
          })
          .onActionEnd((e: GestureEvent) => {
            this.endDrag();
          })
          .onActionCancel(() => {
            this.endDrag();
          }),
        PanGesture({ fingers: 1, distance: 5 })
          .onActionUpdate((e: GestureEvent) => {
            this.updateDrag(t, e.offsetX, e.offsetY);
          })
          .onActionEnd((e: GestureEvent) => {
            this.endDrag();
          })
          .onActionCancel(() => {
            this.endDrag();
          })
      )
    )
  }

  @Builder
  toolSheetBuilder() {
    Column() {
      Text(this.activeName())
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
        .margin({ top: 8, bottom: 8 })
      Scroll() {
        Column({ space: 4 }) {
          if (this.activeId === 'ot') {
            OtTool()
          } else if (this.activeId === 'hourly') {
            HourlyTool()
          } else if (this.activeId === 'workdays') {
            WorkdaysTool()
          } else if (this.activeId === 'worth') {
            WorthTool()
          } else if (this.activeId === 'netpay') {
            NetPayTool()
          } else if (this.activeId === 'calculator') {
            CalculatorTool()
          } else if (this.activeId === 'length') {
            LengthTool()
          } else if (this.activeId === 'weight') {
            WeightTool()
          } else if (this.activeId === 'temperature') {
            TemperatureTool()
          } else if (this.activeId === 'volume') {
            VolumeTool()
          } else if (this.activeId === 'speed') {
            SpeedTool()
          } else if (this.activeId === 'timeUnit') {
            TimeTool()
          } else if (this.activeId === 'dateDiff') {
            DateDiffTool()
          } else if (this.activeId === 'countdown') {
            CountdownTool()
          } else if (this.activeId === 'bmi') {
            BmiTool()
          } else if (this.activeId === 'bmr') {
            BmrTool()
          } else if (this.activeId === 'exchange') {
            ExchangeTool()
          } else if (this.activeId === 'discount') {
            DiscountTool()
          } else if (this.activeId === 'tip') {
            TipTool()
          } else if (this.activeId === 'percent') {
            PercentTool()
          } else if (this.activeId === 'tax') {
            TaxTool()
          } else if (this.activeId === 'loan') {
            LoanTool()
          } else if (this.activeId === 'random') {
            RandomTool()
          } else if (this.activeId === 'base') {
            BaseTool()
          } else if (this.activeId === 'pomo') {
            PomoTool({ onToast: (msg: string): void => {
              this.onToast(msg);
            } })
          } else if (this.activeId === 'area') {
            AreaTool()
          } else if (this.activeId === 'dataSize') {
            DataSizeTool()
          } else if (this.activeId === 'age') {
            AgeTool()
          } else if (this.activeId === 'water') {
            WaterTool()
          } else if (this.activeId === 'compound') {
            CompoundTool()
          } else if (this.activeId === 'rent') {
            RentTool()
          }
          // 完成按钮紧跟内容区，避免与内容之间出现大片空白
          Button('完成')
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(BeatTheme.PRIMARY)
            .borderRadius(12)
            .margin({ top: 12 })
            .onClick(() => {
              this.showTool = false;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 20, right: 20, top: 8, bottom: this.safeBottom + 28 })
        .width('100%')
      }
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    // 高度由内容撑起（配合 FIT_CONTENT 档位）：Scroll 视口=内容高，天然顶部对齐，
    // 弹窗高度贴合内容，“完成”下方不再有空白块
    .width('100%')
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
    .bindSheet($$this.showTool, this.toolSheetBuilder, {
      // 自适应内容高度：弹窗贴合表单内容，短表单不再出现“完成”下方大块空白
      detents: [SheetSize.FIT_CONTENT],
      dragBar: true,
      showClose: false,
      backgroundColor: this.darkTheme ? BeatTheme.CARD : BeatTheme.CARD
    })
  }

  /** 页面主体：深色翻转时经 if/else 分支重建刷新配色 */
  @Builder
  pageBody() {
    Column({ space: 12 }) {
      if (this.editMode) {
        Row({ space: 10 }) {
          Text('长按拖动排序，点 × 删除')
            .fontSize(12)
            .fontColor(BeatTheme.TEXT2)
            .layoutWeight(1)
          Button('完成')
            .fontSize(13)
            .height(32)
            .padding({ left: 16, right: 16 })
            .fontColor(Color.White)
            .backgroundColor(BeatTheme.PRIMARY)
            .borderRadius(16)
            .onClick(() => {
              this.endDrag();
              this.editMode = false;
            })
        }
        .width('100%')
      } else {
        TextInput({ placeholder: '搜索工具，如：加班、时薪…', text: this.query })
          .height(42)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
          .placeholderColor(BeatTheme.TEXT2)
          .caretColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.CARD)
          .borderRadius(21)
          .padding({ left: 16, right: 16 })
          .onChange((v: string) => {
            this.query = v;
          })
      }

      Scroll() {
        if (this.visibleTools().length === 0) {
          Column({ space: 10 }) {
            Image(this.editMode
              ? $r('app.media.ic_emoji_trash')
              : $r('app.media.ic_emoji_search'))
              .width(34)
              .height(34)
            Text(this.editMode ? '工具已全部删除，可在 我的 → 工具箱管理 恢复' : '未找到匹配的工具')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding({ top: 60 })
          .alignItems(HorizontalAlign.Center)
        } else {
          // 交叉轴 Stretch：同一行卡片拉伸等高，底部对齐（字数少的卡片内部下方留白）
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignItems: ItemAlign.Stretch }) {
            ForEach(this.visibleTools(), (t: BeatToolItem) => {
              this.toolCard(t)
            }, (t: BeatToolItem) => t.id)
          }
          .padding({ left: 2, right: 2, top: 2, bottom: this.safeBottom + 88 })
          .onAreaChange((oldArea: Area, newArea: Area) => {
            this.gridW = Number(newArea.width) - 4; // 减去左右 padding 2+2
          })
        }
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 8 })
  }
}
