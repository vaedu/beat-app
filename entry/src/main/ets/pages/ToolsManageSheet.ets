/**
 * 工具箱管理（TOOL-002/003）：长按删除的工具可在此单个恢复，
 * 或一键恢复全部（重置为默认排序）
 */
import { BeatStore } from '../data/BeatStore';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatToolItem, BeatToolCatalog } from './ToolCatalog';

class BeatToolRow {
  item: BeatToolItem = new BeatToolItem('', '', '', $r('app.media.ic_emoji_money'));
  hidden: boolean = false;

  constructor(item: BeatToolItem, hidden: boolean) {
    this.item = item;
    this.hidden = hidden;
  }
}

@Component
export struct ToolsManageSheet {
  onToast: (msg: string) => void = (msg: string) => {};

  /** 底部导航条安全区高度（vp）：半模态内容底部避让 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State rows: BeatToolRow[] = [];

  private store: BeatStore = BeatStore.getInstance();

  aboutToAppear(): void {
    this.rebuild();
  }

  /** 按设置中的排序（含隐藏槽位）重建管理列表 */
  private rebuild(): void {
    const s = this.store.settings;
    const order: string[] = s.toolsOrder.length > 0 ? s.toolsOrder : BeatToolCatalog.defaultIds();
    const rows: BeatToolRow[] = [];
    order.forEach((id: string) => {
      const item: BeatToolItem | null = BeatToolCatalog.byId(id);
      if (item !== null) {
        rows.push(new BeatToolRow(item, s.toolsHidden.indexOf(id) >= 0));
      }
    });
    // 不在排序数组中的默认工具补在末尾
    BeatToolCatalog.defaultIds().forEach((id: string) => {
      if (order.indexOf(id) < 0) {
        const item: BeatToolItem | null = BeatToolCatalog.byId(id);
        if (item !== null) {
          rows.push(new BeatToolRow(item, s.toolsHidden.indexOf(id) >= 0));
        }
      }
    });
    this.rows = rows;
  }

  /** 恢复单个已删除工具（保留其原排序槽位） */
  private restore(id: string): void {
    const s = this.store.settings;
    const nh: string[] = [];
    s.toolsHidden.forEach((x: string) => {
      if (x !== id) {
        nh.push(x);
      }
    });
    s.toolsHidden = nh;
    this.store.saveSettings();
    this.rebuild();
    const item: BeatToolItem | null = BeatToolCatalog.byId(id);
    this.onToast(item !== null ? '已恢复「' + item.name + '」' : '已恢复');
  }

  /** 一键恢复全部：清空排序与隐藏，回到默认布局 */
  private restoreAll(): void {
    const s = this.store.settings;
    s.toolsOrder = [];
    s.toolsHidden = [];
    this.store.saveSettings();
    this.rebuild();
    this.onToast('已恢复默认工具箱');
  }

  private hasHidden(): boolean {
    let has: boolean = false;
    this.rows.forEach((r: BeatToolRow) => {
      if (r.hidden) {
        has = true;
      }
    });
    return has;
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text('工具箱管理')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
          .margin({ top: 4 })
          .width('100%')
        Text('长按工具箱卡片可删除或拖动排序；已删除的工具可在此恢复。')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
          .width('100%')

        ForEach(this.rows, (r: BeatToolRow) => {
          Row({ space: 12 }) {
            Row() {
              Image(r.item.icon)
                .width(20)
                .height(20)
            }
            .width(40)
            .height(40)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(r.hidden ? BeatTheme.BG : BeatTheme.PRIMARY_SOFT)
            .borderRadius(20)
            Column({ space: 2 }) {
              Text(r.item.name)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(r.hidden ? BeatTheme.TEXT2 : BeatTheme.TEXT)
              Text(r.item.desc)
                .fontSize(11)
                .fontColor(BeatTheme.TEXT2)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            if (r.hidden) {
              Button('恢复')
                .fontSize(13)
                .height(30)
                .padding({ left: 14, right: 14 })
                .fontColor(Color.White)
                .backgroundColor(BeatTheme.PRIMARY)
                .borderRadius(15)
                .onClick(() => {
                  this.restore(r.item.id);
                })
            } else {
              Text('使用中')
                .fontSize(12)
                .fontColor(BeatTheme.TEXT2)
            }
          }
          .width('100%')
          .padding({ top: 8, bottom: 8 })
        }, (r: BeatToolRow) => r.item.id + (r.hidden ? '-h' : '-v'))

        Button('恢复全部（默认排序）')
          .width('100%')
          .height(42)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(21)
          .margin({ top: 4, bottom: 12 })
          .enabled(this.hasHidden())
          .onClick(() => {
            this.restoreAll();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: this.safeBottom + 12 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(BeatTheme.CARD)
  }
}
