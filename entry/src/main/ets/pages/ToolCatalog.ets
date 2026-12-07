/**
 * 工具箱目录（TOOL-024~029）：工具 id 化，供工具箱页与工具箱管理页共用。
 * 排序/隐藏状态存 BeatSettings.toolsOrder / toolsHidden（TOOL-003 参与备份）。
 */

export class BeatToolItem {
  id: string = '';
  name: string = '';
  desc: string = '';
  icon: string = '';

  constructor(id: string, name: string, desc: string, icon: string) {
    this.id = id;
    this.name = name;
    this.desc = desc;
    this.icon = icon;
  }
}

export class BeatToolCatalog {
  /** 全部工具（默认顺序） */
  static list(): BeatToolItem[] {
    return [
      new BeatToolItem('ot', '加班工资', '正常+加班分段收入估算', '⏰'),
      new BeatToolItem('hourly', '月薪反推时薪', '月薪/天数/工时算时薪', '💰'),
      new BeatToolItem('workdays', '工作日统计', '区间工作日与周末天数', '📅'),
      new BeatToolItem('worth', '工作性价比', '时薪·开销·城市性价比测算', '⚖️'),
      new BeatToolItem('netpay', '到手工资', '五险一金+个税到手估算', '🧾')
    ];
  }

  /** 默认顺序的 id 列表 */
  static defaultIds(): string[] {
    const ids: string[] = [];
    BeatToolCatalog.list().forEach((t: BeatToolItem) => {
      ids.push(t.id);
    });
    return ids;
  }

  static byId(id: string): BeatToolItem | null {
    let out: BeatToolItem | null = null;
    BeatToolCatalog.list().forEach((t: BeatToolItem) => {
      if (t.id === id) {
        out = t;
      }
    });
    return out;
  }
}
