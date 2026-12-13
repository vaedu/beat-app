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
  /** 全部工具（默认顺序）：一期 5 项 + 二期 25 项 + 汇率换算 TOOL-017a */
  static list(): BeatToolItem[] {
    return [
      new BeatToolItem('ot', '加班工资', '正常+加班分段收入估算', '⏰'),
      new BeatToolItem('hourly', '月薪反推时薪', '月薪/天数/工时算时薪', '💰'),
      new BeatToolItem('workdays', '工作日统计', '区间工作日与周末天数', '📅'),
      new BeatToolItem('worth', '工作性价比', '时薪·开销·城市性价比测算', '⚖️'),
      new BeatToolItem('netpay', '到手工资', '五险一金+个税到手估算', '🧾'),
      new BeatToolItem('calculator', '计算器', '四则运算速算', '🧮'),
      new BeatToolItem('length', '长度换算', 'mm/cm/m/km/英寸/英尺/英里', '📏'),
      new BeatToolItem('weight', '重量换算', 'mg/g/kg/盎司/磅', '🏋️'),
      new BeatToolItem('temperature', '温度换算', '摄氏度/华氏度/开尔文', '🌡️'),
      new BeatToolItem('volume', '体积换算', 'mL/L/液盎司/加仑', '🧪'),
      new BeatToolItem('speed', '速度换算', 'm/s、km/h、mph', '💨'),
      new BeatToolItem('timeUnit', '时间换算', '秒/分/时/天', '⏱️'),
      new BeatToolItem('dateDiff', '日期差', '计算两天间隔天数', '📆'),
      new BeatToolItem('countdown', '倒计时', '距目标日期剩余天数', '⏳'),
      new BeatToolItem('bmi', 'BMI 计算', '身高体重体质指数', '📊'),
      new BeatToolItem('bmr', '基础代谢', 'BMR 每日热量估算', '🔥'),
      new BeatToolItem('exchange', '汇率换算', '159 种货币汇率速算', '💱'),
      new BeatToolItem('discount', '折扣计算', '原价折扣折后价', '🏷️'),
      new BeatToolItem('tip', '小费计算', '账单比例小费总计', '💵'),
      new BeatToolItem('percent', '百分比', '占比与数值换算', '💹'),
      new BeatToolItem('tax', '个税估算', '简化月度个税计算', '📄'),
      new BeatToolItem('loan', '贷款月供', '等额本息月供估算', '🏦'),
      new BeatToolItem('random', '随机数', '区间随机整数生成', '🎲'),
      new BeatToolItem('base', '进制转换', '二/八/十/十六进制', '🔢'),
      new BeatToolItem('pomo', '番茄钟', '专注计时完成反馈', '🍅'),
      new BeatToolItem('area', '面积换算', 'cm²/m²/公顷/亩/平方英尺', '📐'),
      new BeatToolItem('dataSize', '数据量换算', 'B/KB/MB/GB/TB', '💾'),
      new BeatToolItem('age', '年龄计算', '生日换算周岁与天数', '🎂'),
      new BeatToolItem('water', '饮水建议', '按体重算每日饮水量', '💧'),
      new BeatToolItem('compound', '储蓄复利', '本金·利率·年限本息估算', '📈'),
      new BeatToolItem('rent', '房租分摊', '房租水电按人数人均', '🏠')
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
