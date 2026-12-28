/**
 * 工具箱目录（TOOL-024~029）：工具 id 化，供工具箱页与工具箱管理页共用。
 * 排序/隐藏状态存 BeatSettings.toolsOrder / toolsHidden（TOOL-003 参与备份）。
 */

export class BeatToolItem {
  id: string = '';
  name: string = '';
  desc: string = '';
  icon: Resource = $r('app.media.ic_emoji_money');

  constructor(id: string, name: string, desc: string, icon: Resource) {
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
      new BeatToolItem('ot', '加班工资', '正常+加班分段收入估算', $r('app.media.ic_emoji_overtime')),
      new BeatToolItem('hourly', '月薪反推时薪', '月薪/天数/工时算时薪', $r('app.media.ic_emoji_money')),
      new BeatToolItem('workdays', '工作日统计', '区间工作日与周末天数', $r('app.media.ic_emoji_calendar')),
      new BeatToolItem('worth', '工作性价比', '时薪·开销·城市性价比测算', $r('app.media.ic_emoji_balance')),
      new BeatToolItem('netpay', '到手工资', '五险一金+个税到手估算', $r('app.media.ic_emoji_receipt')),
      new BeatToolItem('calculator', '计算器', '四则运算速算', $r('app.media.ic_emoji_calculator')),
      new BeatToolItem('length', '长度换算', 'mm/cm/m/km/英寸/英尺/英里', $r('app.media.ic_emoji_ruler')),
      new BeatToolItem('weight', '重量换算', 'mg/g/kg/盎司/磅', $r('app.media.ic_emoji_weight')),
      new BeatToolItem('temperature', '温度换算', '摄氏度/华氏度/开尔文', $r('app.media.ic_emoji_thermometer')),
      new BeatToolItem('volume', '体积换算', 'mL/L/液盎司/加仑', $r('app.media.ic_emoji_flask')),
      new BeatToolItem('speed', '速度换算', 'm/s、km/h、mph', $r('app.media.ic_emoji_wind')),
      new BeatToolItem('timeUnit', '时间换算', '秒/分/时/天', $r('app.media.ic_emoji_timer')),
      new BeatToolItem('dateDiff', '日期差', '计算两天间隔天数', $r('app.media.ic_emoji_calendar_day')),
      new BeatToolItem('countdown', '倒计时', '距目标日期剩余天数', $r('app.media.ic_emoji_hourglass')),
      new BeatToolItem('bmi', 'BMI 计算', '身高体重体质指数', $r('app.media.ic_emoji_chart')),
      new BeatToolItem('bmr', '基础代谢', 'BMR 每日热量估算', $r('app.media.ic_emoji_fire')),
      new BeatToolItem('exchange', '汇率换算', '159 种货币汇率速算', $r('app.media.ic_emoji_exchange')),
      new BeatToolItem('discount', '折扣计算', '原价折扣折后价', $r('app.media.ic_emoji_tag')),
      new BeatToolItem('tip', '小费计算', '账单比例小费总计', $r('app.media.ic_emoji_cash')),
      new BeatToolItem('percent', '百分比', '占比与数值换算', $r('app.media.ic_emoji_percent')),
      new BeatToolItem('tax', '个税估算', '简化月度个税计算', $r('app.media.ic_emoji_document')),
      new BeatToolItem('loan', '贷款月供', '等额本息月供估算', $r('app.media.ic_emoji_bank')),
      new BeatToolItem('random', '随机数', '区间随机整数生成', $r('app.media.ic_emoji_dice')),
      new BeatToolItem('base', '进制转换', '二/八/十/十六进制', $r('app.media.ic_emoji_numbers')),
      new BeatToolItem('pomo', '番茄钟', '专注计时完成反馈', $r('app.media.ic_emoji_tomato')),
      new BeatToolItem('area', '面积换算', 'cm²/m²/公顷/亩/平方英尺', $r('app.media.ic_emoji_triangle_ruler')),
      new BeatToolItem('dataSize', '数据量换算', 'B/KB/MB/GB/TB', $r('app.media.ic_emoji_save')),
      new BeatToolItem('age', '年龄计算', '生日换算周岁与天数', $r('app.media.ic_emoji_birthday')),
      new BeatToolItem('water', '饮水建议', '按体重算每日饮水量', $r('app.media.ic_emoji_water')),
      new BeatToolItem('compound', '储蓄复利', '本金·利率·年限本息估算', $r('app.media.ic_emoji_chart_up')),
      new BeatToolItem('rent', '房租分摊', '房租水电按人数人均', $r('app.media.ic_emoji_home'))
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
