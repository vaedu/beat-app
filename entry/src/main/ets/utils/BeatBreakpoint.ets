/**
 * 窗口宽度断点（折叠屏响应式布局）
 * 由 EntryAbility 监听 windowSizeChange 写入 AppStorage：
 *   - beatWinW：当前窗口宽度（vp）
 *   - beatBp：当前断点（0=sm <600vp，1=md 600–840vp，2=lg >=840vp）
 * 页面通过 @StorageLink('beatBp') 订阅刷新，再用本工具读取各布局上限。
 */
export enum BeatBp {
  SM = 0,
  MD = 1,
  LG = 2
}

export class BeatBreakpoint {
  /** sm 与 md 的分界（vp） */
  static readonly SM_MAX: number = 600;
  /** md 与 lg 的分界（vp） */
  static readonly MD_MAX: number = 840;
  /** md 内容最大宽度（vp） */
  static readonly CONTENT_MD: number = 720;
  /** lg 内容最大宽度（vp） */
  static readonly CONTENT_LG: number = 840;
  /** 底部导航最大宽度（vp） */
  static readonly NAV_MAX: number = 600;
  /** 弹层卡片最大宽度（vp） */
  static readonly DIALOG_MAX: number = 480;
  /** Sheet 内容列最大宽度（vp） */
  static readonly SHEET_MAX: number = 640;
  /** sm 档「不限宽」占位值，用于 constraintSize */
  static readonly NO_LIMIT: number = 100000;

  /** 按窗口宽度（vp）映射断点 */
  static bpOf(widthVp: number): BeatBp {
    if (widthVp >= BeatBreakpoint.MD_MAX) {
      return BeatBp.LG;
    }
    if (widthVp >= BeatBreakpoint.SM_MAX) {
      return BeatBp.MD;
    }
    return BeatBp.SM;
  }

  /** 按窗口宽度（vp）映射断点数值（写入 AppStorage 用） */
  static bpValueOf(widthVp: number): number {
    if (widthVp >= BeatBreakpoint.MD_MAX) {
      return 2;
    }
    if (widthVp >= BeatBreakpoint.SM_MAX) {
      return 1;
    }
    return 0;
  }

  /** 断点数值转枚举 */
  static fromValue(value: number): BeatBp {
    if (value === 2) {
      return BeatBp.LG;
    }
    if (value === 1) {
      return BeatBp.MD;
    }
    return BeatBp.SM;
  }

  /** 当前断点（AppStorage 缺失时回退 sm） */
  static current(): BeatBp {
    const value: number | undefined = AppStorage.get<number>('beatBp');
    return BeatBreakpoint.fromValue(value === undefined ? 0 : value);
  }

  /** 当前窗口宽度（vp，AppStorage 缺失时返回 0） */
  static windowWidth(): number {
    const value: number | undefined = AppStorage.get<number>('beatWinW');
    return value === undefined ? 0 : value;
  }

  /** 是否宽屏（md / lg） */
  static isWide(): boolean {
    return BeatBreakpoint.current() !== BeatBp.SM;
  }

  /** 内容区最大宽度（sm 不限宽） */
  static contentMax(): number {
    const bp: BeatBp = BeatBreakpoint.current();
    if (bp === BeatBp.LG) {
      return BeatBreakpoint.CONTENT_LG;
    }
    if (bp === BeatBp.MD) {
      return BeatBreakpoint.CONTENT_MD;
    }
    return BeatBreakpoint.NO_LIMIT;
  }

  /** 内容区最大宽度（按传入的断点数值计算，供页面用 @StorageLink 值驱动刷新） */
  static contentMaxOf(bpValue: number): number {
    const bp: BeatBp = BeatBreakpoint.fromValue(bpValue);
    if (bp === BeatBp.LG) {
      return BeatBreakpoint.CONTENT_LG;
    }
    if (bp === BeatBp.MD) {
      return BeatBreakpoint.CONTENT_MD;
    }
    return BeatBreakpoint.NO_LIMIT;
  }

  /** 底部导航最大宽度 */
  static navMax(): number {
    return BeatBreakpoint.NAV_MAX;
  }

  /** 弹层卡片最大宽度 */
  static dialogMax(): number {
    return BeatBreakpoint.DIALOG_MAX;
  }

  /** Sheet 内容列最大宽度 */
  static sheetMax(): number {
    return BeatBreakpoint.SHEET_MAX;
  }

  /** 工具网格列数：sm 3、md 4、lg 5 */
  static toolCols(): number {
    const bp: BeatBp = BeatBreakpoint.current();
    if (bp === BeatBp.LG) {
      return 5;
    }
    if (bp === BeatBp.MD) {
      return 4;
    }
    return 3;
  }

  /** 工具网格列数（按传入的断点数值计算，供页面用 @StorageLink 值驱动刷新） */
  static toolColsOf(bpValue: number): number {
    const bp: BeatBp = BeatBreakpoint.fromValue(bpValue);
    if (bp === BeatBp.LG) {
      return 5;
    }
    if (bp === BeatBp.MD) {
      return 4;
    }
    return 3;
  }
}
