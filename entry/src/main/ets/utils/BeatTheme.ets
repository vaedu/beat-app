/**
 * 主题色（对齐 HTML 原型 CSS 变量）
 * 深色适配：生效深色 = 应用内强制开 或 系统深色；
 * 由 Index / EntryAbility / SettingsSheet 在启动、开关切换、系统变化时调用 applyDark 切换调色板，
 * 各页面通过 beatVersion 版本号刷新重新读取 getter 取色
 */
export class BeatTheme {
  private static dark: boolean = false;

  /** 切换深/浅色调色板并同步 AppStorage（由深色开关与系统深浅色监听驱动） */
  static applyDark(dark: boolean): void {
    BeatTheme.dark = dark;
    AppStorage.setOrCreate('beatDark', dark);
  }

  static isDark(): boolean {
    return BeatTheme.dark;
  }

  /** 实心主题色：主按钮等填充背景（配白字，深浅色通用，对比度 5.4:1） */
  static readonly PRIMARY_SOLID: string = '#3A5EE3';

  /** 实心警示红：徽标/结束按钮等填充背景（配白字，深浅色通用，对比度 5.0:1） */
  static readonly RED_SOLID: string = '#D32F2F';

  /** 文字/图标用主题色：深色下提亮，保证与卡片/页面背景对比度 ≥ 4.5:1 */
  static get PRIMARY(): string {
    return BeatTheme.dark ? '#8FA2FF' : '#3A5EE3';
  }

  static get SUCCESS(): string {
    return BeatTheme.dark ? '#34D399' : '#047857';
  }

  static get RED(): string {
    return BeatTheme.dark ? '#F87171' : '#C62828';
  }

  static get WARN(): string {
    return BeatTheme.dark ? '#F59E0B' : '#B45309';
  }

  static get HOLIDAY(): string {
    return BeatTheme.RED;
  }

  static get WEEKEND(): string {
    return BeatTheme.WARN;
  }

  static get PRIMARY_SOFT(): string {
    return BeatTheme.dark ? 'rgba(58,94,227,0.24)' : 'rgba(58,94,227,0.12)';
  }

  static get BG(): string {
    return BeatTheme.dark ? '#121318' : '#F5F7FB';
  }

  static get CARD(): string {
    return BeatTheme.dark ? '#1E2127' : '#FFFFFF';
  }

  static get TEXT(): string {
    return BeatTheme.dark ? '#E8EAF0' : '#1F2329';
  }

  static get TEXT2(): string {
    return BeatTheme.dark ? '#9AA3B0' : '#5F6875';
  }

  static get BORDER(): string {
    return BeatTheme.dark ? '#343841' : '#EEF0F4';
  }

  /** Toggle 开关：关闭态轨道色（浅色下默认轨道近白，圆点不可见，需显式指定） */
  static get SWITCH_TRACK_OFF(): string {
    return BeatTheme.dark ? '#39414D' : '#DCE0E8';
  }

  /** Toggle 开关：圆点色（白点在灰轨道与主题色轨道上均可见） */
  static readonly SWITCH_POINT: string = '#FFFFFF';

  /** 底部玻璃导航：背景 / 高光描边 / 阴影（液态玻璃质感：低不透明底 + 亮边高光） */
  static get GLASS_BG(): string {
    return BeatTheme.dark ? 'rgba(30,33,41,0.45)' : 'rgba(255,255,255,0.3)';
  }

  static get GLASS_BORDER(): string {
    return BeatTheme.dark ? 'rgba(140,150,170,0.45)' : 'rgba(255,255,255,0.75)';
  }

  static get GLASS_SHADOW(): string {
    return BeatTheme.dark ? 'rgba(0,0,0,0.5)' : 'rgba(31,35,41,0.15)';
  }

  /** 状态栏 / 导航条内容色（沉浸式透明底 + 深浅色自适应图标） */
  static get SYS_BAR_CONTENT(): string {
    return BeatTheme.dark ? '#FFFFFF' : '#1F2329';
  }
}

export const PRIVACY_URL: string =
  'https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2092433036678273792';
export const AGREEMENT_URL: string = 'https://vaedu.top/agreement.html';
