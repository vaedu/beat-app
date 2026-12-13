/**
 * 受支持货币元数据（TOOL-017a，FR-005/FR-006）：
 * 清单口径 = Frankfurter API /v2/currencies 默认返回的活跃法币（161 种）
 * 排除 KPW（朝鲜圆）、XDR（特别提款权）得 159 种（HRK 已不在活跃列表）；
 * 不含任何贵金属（XAU/XAG/XPT/XPD）、加密货币与历史货币。
 * 展示名格式统一「中文名 (代码)」，如「美元 (USD)」；常用币种置顶，其余按代码字母序。
 */

/** 单个受支持货币条目 */
export class BeatFxCurrency {
  /** 3 位货币代码（大写） */
  code: string = '';
  /** 中文名，如「美元」 */
  zhName: string = '';

  constructor(code: string, zhName: string) {
    this.code = code;
    this.zhName = zhName;
  }
}

/** 货币清单与查找/排序（全静态，无状态） */
export class BeatFxCurrencies {
  /** 常用币种置顶顺序（约 12 种） */
  static readonly COMMON: string[] = [
    'CNY', 'USD', 'EUR', 'JPY', 'HKD', 'GBP', 'KRW', 'TWD', 'AUD', 'CAD', 'SGD', 'THB'
  ];

  /** 全部 159 种受支持货币（按代码字母序维护，便于逐项核对） */
  static readonly LIST: BeatFxCurrency[] = [
    new BeatFxCurrency('AED', '阿联酋迪拉姆'),
    new BeatFxCurrency('AFN', '阿富汗尼'),
    new BeatFxCurrency('ALL', '阿尔巴尼亚列克'),
    new BeatFxCurrency('AMD', '亚美尼亚德拉姆'),
    new BeatFxCurrency('ANG', '荷属安的列斯盾'),
    new BeatFxCurrency('AOA', '安哥拉宽扎'),
    new BeatFxCurrency('ARS', '阿根廷比索'),
    new BeatFxCurrency('AUD', '澳元'),
    new BeatFxCurrency('AWG', '阿鲁巴弗罗林'),
    new BeatFxCurrency('AZN', '阿塞拜疆马纳特'),
    new BeatFxCurrency('BAM', '波黑可兑换马克'),
    new BeatFxCurrency('BBD', '巴巴多斯元'),
    new BeatFxCurrency('BDT', '孟加拉塔卡'),
    new BeatFxCurrency('BHD', '巴林第纳尔'),
    new BeatFxCurrency('BIF', '布隆迪法郎'),
    new BeatFxCurrency('BMD', '百慕大元'),
    new BeatFxCurrency('BND', '文莱元'),
    new BeatFxCurrency('BOB', '玻利维亚诺'),
    new BeatFxCurrency('BRL', '巴西雷亚尔'),
    new BeatFxCurrency('BSD', '巴哈马元'),
    new BeatFxCurrency('BTN', '不丹努扎姆'),
    new BeatFxCurrency('BWP', '博茨瓦纳普拉'),
    new BeatFxCurrency('BYN', '白俄罗斯卢布'),
    new BeatFxCurrency('BZD', '伯利兹元'),
    new BeatFxCurrency('CAD', '加元'),
    new BeatFxCurrency('CDF', '刚果法郎'),
    new BeatFxCurrency('CHF', '瑞士法郎'),
    new BeatFxCurrency('CLP', '智利比索'),
    new BeatFxCurrency('CMD', 'COMESA元'),
    new BeatFxCurrency('CNH', '离岸人民币'),
    new BeatFxCurrency('CNY', '人民币'),
    new BeatFxCurrency('COP', '哥伦比亚比索'),
    new BeatFxCurrency('CRC', '哥斯达黎加科朗'),
    new BeatFxCurrency('CUP', '古巴比索'),
    new BeatFxCurrency('CVE', '佛得角埃斯库多'),
    new BeatFxCurrency('CZK', '捷克克朗'),
    new BeatFxCurrency('DJF', '吉布提法郎'),
    new BeatFxCurrency('DKK', '丹麦克朗'),
    new BeatFxCurrency('DOP', '多米尼加比索'),
    new BeatFxCurrency('DZD', '阿尔及利亚第纳尔'),
    new BeatFxCurrency('EGP', '埃及镑'),
    new BeatFxCurrency('ERN', '厄立特里亚纳克法'),
    new BeatFxCurrency('ETB', '埃塞俄比亚比尔'),
    new BeatFxCurrency('EUR', '欧元'),
    new BeatFxCurrency('FJD', '斐济元'),
    new BeatFxCurrency('FKP', '福克兰镑'),
    new BeatFxCurrency('GBP', '英镑'),
    new BeatFxCurrency('GEL', '格鲁吉亚拉里'),
    new BeatFxCurrency('GGP', '根西镑'),
    new BeatFxCurrency('GHS', '加纳塞地'),
    new BeatFxCurrency('GIP', '直布罗陀镑'),
    new BeatFxCurrency('GMD', '冈比亚达拉西'),
    new BeatFxCurrency('GNF', '几内亚法郎'),
    new BeatFxCurrency('GTQ', '危地马拉格查尔'),
    new BeatFxCurrency('GYD', '圭亚那元'),
    new BeatFxCurrency('HKD', '港元'),
    new BeatFxCurrency('HNL', '洪都拉斯伦皮拉'),
    new BeatFxCurrency('HTG', '海地古德'),
    new BeatFxCurrency('HUF', '匈牙利福林'),
    new BeatFxCurrency('IDR', '印度尼西亚卢比'),
    new BeatFxCurrency('ILS', '以色列新谢克尔'),
    new BeatFxCurrency('IMP', '马恩岛镑'),
    new BeatFxCurrency('INR', '印度卢比'),
    new BeatFxCurrency('IQD', '伊拉克第纳尔'),
    new BeatFxCurrency('IRR', '伊朗里亚尔'),
    new BeatFxCurrency('ISK', '冰岛克朗'),
    new BeatFxCurrency('JEP', '泽西岛镑'),
    new BeatFxCurrency('JMD', '牙买加元'),
    new BeatFxCurrency('JOD', '约旦第纳尔'),
    new BeatFxCurrency('JPY', '日元'),
    new BeatFxCurrency('KES', '肯尼亚先令'),
    new BeatFxCurrency('KGS', '吉尔吉斯斯坦索姆'),
    new BeatFxCurrency('KHR', '柬埔寨瑞尔'),
    new BeatFxCurrency('KMF', '科摩罗法郎'),
    new BeatFxCurrency('KRW', '韩元'),
    new BeatFxCurrency('KWD', '科威特第纳尔'),
    new BeatFxCurrency('KYD', '开曼元'),
    new BeatFxCurrency('KZT', '哈萨克斯坦坚戈'),
    new BeatFxCurrency('LAK', '老挝基普'),
    new BeatFxCurrency('LBP', '黎巴嫩镑'),
    new BeatFxCurrency('LKR', '斯里兰卡卢比'),
    new BeatFxCurrency('LRD', '利比里亚元'),
    new BeatFxCurrency('LSL', '莱索托洛蒂'),
    new BeatFxCurrency('LYD', '利比亚第纳尔'),
    new BeatFxCurrency('MAD', '摩洛哥迪拉姆'),
    new BeatFxCurrency('MDL', '摩尔多瓦列伊'),
    new BeatFxCurrency('MGA', '马达加斯加阿里亚里'),
    new BeatFxCurrency('MKD', '北马其顿第纳尔'),
    new BeatFxCurrency('MMK', '缅甸元'),
    new BeatFxCurrency('MNT', '蒙古图格里克'),
    new BeatFxCurrency('MOP', '澳门元'),
    new BeatFxCurrency('MRU', '毛里塔尼亚乌吉亚'),
    new BeatFxCurrency('MUR', '毛里求斯卢比'),
    new BeatFxCurrency('MVR', '马尔代夫拉菲亚'),
    new BeatFxCurrency('MWK', '马拉维克瓦查'),
    new BeatFxCurrency('MXN', '墨西哥比索'),
    new BeatFxCurrency('MYR', '马来西亚林吉特'),
    new BeatFxCurrency('MZN', '莫桑比克梅蒂卡尔'),
    new BeatFxCurrency('NAD', '纳米比亚元'),
    new BeatFxCurrency('NGN', '尼日利亚奈拉'),
    new BeatFxCurrency('NIO', '尼加拉瓜科多巴'),
    new BeatFxCurrency('NOK', '挪威克朗'),
    new BeatFxCurrency('NPR', '尼泊尔卢比'),
    new BeatFxCurrency('NZD', '新西兰元'),
    new BeatFxCurrency('OMR', '阿曼里亚尔'),
    new BeatFxCurrency('PAB', '巴拿马巴波亚'),
    new BeatFxCurrency('PEN', '秘鲁索尔'),
    new BeatFxCurrency('PGK', '巴布亚新几内亚基那'),
    new BeatFxCurrency('PHP', '菲律宾比索'),
    new BeatFxCurrency('PKR', '巴基斯坦卢比'),
    new BeatFxCurrency('PLN', '波兰兹罗提'),
    new BeatFxCurrency('PYG', '巴拉圭瓜拉尼'),
    new BeatFxCurrency('QAR', '卡塔尔里亚尔'),
    new BeatFxCurrency('RON', '罗马尼亚列伊'),
    new BeatFxCurrency('RSD', '塞尔维亚第纳尔'),
    new BeatFxCurrency('RUB', '俄罗斯卢布'),
    new BeatFxCurrency('RWF', '卢旺达法郎'),
    new BeatFxCurrency('SAR', '沙特里亚尔'),
    new BeatFxCurrency('SBD', '所罗门群岛元'),
    new BeatFxCurrency('SCR', '塞舌尔卢比'),
    new BeatFxCurrency('SDG', '苏丹镑'),
    new BeatFxCurrency('SEK', '瑞典克朗'),
    new BeatFxCurrency('SGD', '新加坡元'),
    new BeatFxCurrency('SHP', '圣赫勒拿镑'),
    new BeatFxCurrency('SLE', '新塞拉利昂利昂'),
    new BeatFxCurrency('SOS', '索马里先令'),
    new BeatFxCurrency('SRD', '苏里南元'),
    new BeatFxCurrency('SSP', '南苏丹镑'),
    new BeatFxCurrency('STN', '圣多美和普林西比多布拉'),
    new BeatFxCurrency('SVC', '萨尔瓦多科朗'),
    new BeatFxCurrency('SYP', '叙利亚镑'),
    new BeatFxCurrency('SZL', '斯威士兰里兰吉尼'),
    new BeatFxCurrency('THB', '泰铢'),
    new BeatFxCurrency('TJS', '塔吉克斯坦索莫尼'),
    new BeatFxCurrency('TMT', '土库曼斯坦马纳特'),
    new BeatFxCurrency('TND', '突尼斯第纳尔'),
    new BeatFxCurrency('TOP', '汤加潘加'),
    new BeatFxCurrency('TRY', '土耳其里拉'),
    new BeatFxCurrency('TTD', '特立尼达和多巴哥元'),
    new BeatFxCurrency('TWD', '新台币'),
    new BeatFxCurrency('TZS', '坦桑尼亚先令'),
    new BeatFxCurrency('UAH', '乌克兰格里夫纳'),
    new BeatFxCurrency('UGX', '乌干达先令'),
    new BeatFxCurrency('USD', '美元'),
    new BeatFxCurrency('UYU', '乌拉圭比索'),
    new BeatFxCurrency('UZS', '乌兹别克斯坦苏姆'),
    new BeatFxCurrency('VES', '委内瑞拉玻利瓦尔'),
    new BeatFxCurrency('VND', '越南盾'),
    new BeatFxCurrency('VUV', '瓦努阿图瓦图'),
    new BeatFxCurrency('WST', '萨摩亚塔拉'),
    new BeatFxCurrency('XAF', '中非法郎'),
    new BeatFxCurrency('XCD', '东加勒比元'),
    new BeatFxCurrency('XCG', '加勒比盾'),
    new BeatFxCurrency('XOF', '西非法郎'),
    new BeatFxCurrency('XPF', '太平洋法郎'),
    new BeatFxCurrency('YER', '也门里亚尔'),
    new BeatFxCurrency('ZAR', '南非兰特'),
    new BeatFxCurrency('ZMW', '赞比亚克瓦查'),
    new BeatFxCurrency('ZWG', '津巴布韦黄金货币')
  ];

  /** 代码 → 条目查找（未收录返回 null） */
  static byCode(code: string): BeatFxCurrency | null {
    const list: BeatFxCurrency[] = BeatFxCurrencies.LIST;
    for (let i = 0; i < list.length; i++) {
      if (list[i].code === code) {
        return list[i];
      }
    }
    return null;
  }

  /** 代码 → 中文名（未收录返回代码本身） */
  static zhNameOf(code: string): string {
    const c: BeatFxCurrency | null = BeatFxCurrencies.byCode(code);
    return c === null ? code : c.zhName;
  }

  /** 展示名：中文名 (代码)，如「美元 (USD)」（未收录返回代码本身） */
  static displayName(code: string): string {
    const c: BeatFxCurrency | null = BeatFxCurrencies.byCode(code);
    return c === null ? code : c.zhName + ' (' + c.code + ')';
  }

  /** 展示排序列表：常用币种置顶（COMMON 顺序），其余按代码字母序 */
  static displayList(): BeatFxCurrency[] {
    const out: BeatFxCurrency[] = [];
    const used: Set<string> = new Set<string>();
    for (let i = 0; i < BeatFxCurrencies.COMMON.length; i++) {
      const c: BeatFxCurrency | null = BeatFxCurrencies.byCode(BeatFxCurrencies.COMMON[i]);
      if (c !== null) {
        out.push(c);
        used.add(c.code);
      }
    }
    const rest: BeatFxCurrency[] = [];
    BeatFxCurrencies.LIST.forEach((c: BeatFxCurrency) => {
      if (!used.has(c.code)) {
        rest.push(c);
      }
    });
    rest.sort((a: BeatFxCurrency, b: BeatFxCurrency): number => {
      return a.code < b.code ? -1 : 1;
    });
    rest.forEach((c: BeatFxCurrency) => {
      out.push(c);
    });
    return out;
  }
}
