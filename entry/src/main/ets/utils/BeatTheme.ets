/**
 * 主题色（集中色板 token，按 WCAG 2.x 相对亮度公式实测校准）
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

  /** 实心主题色：主按钮等填充背景（配白字，深浅色通用，对比度 6.55:1） */
  static readonly PRIMARY_SOLID: string = '#2F4BE0';

  /** 实心警示红：徽标/结束按钮等填充背景（配白字，深浅色通用，对比度 4.98:1） */
  static readonly RED_SOLID: string = '#D32F2F';

  /** 文字/图标用主题色：深色下提亮，保证与卡片/页面背景对比度 ≥ 4.5:1 */
  static get PRIMARY(): string {
    return BeatTheme.dark ? '#7B8FFF' : '#2F4BE0';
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

  /** 周末标识橙：比 WARN 更亮更橙，白卡上 5.18:1，缓解日历「暗沉」 */
  static get WEEKEND(): string {
    return BeatTheme.dark ? '#F59E0B' : '#C2410C';
  }

  /** 主题色浅底（选中态/胶囊底）；深色下压低透明度，保证其上主题色/红字 ≥ 4.5:1 */
  static get PRIMARY_SOFT(): string {
    return BeatTheme.dark ? 'rgba(123,143,255,0.14)' : 'rgba(47,75,224,0.12)';
  }

  static get BG(): string {
    return BeatTheme.dark ? '#121212' : '#EDEFF4';
  }

  static get CARD(): string {
    return BeatTheme.dark ? '#1E1E1E' : '#FFFFFF';
  }

  static get TEXT(): string {
    return BeatTheme.dark ? '#F5F5F5' : '#1A1A1A';
  }

  /** 正文（浅 8.86:1 / 7.70:1，深 9.96:1 / 11.20:1） */
  static get TEXT2(): string {
    return BeatTheme.dark ? '#C8C8C8' : '#4A4A4A';
  }

  /** 辅助说明/时间戳/表头/非本月日期（浅 5.33:1 / 4.63:1，深 6.22:1 / 6.99:1） */
  static get TEXT3(): string {
    return BeatTheme.dark ? '#9E9E9E' : '#6B6B6B';
  }

  /** 分隔线/装饰描边（装饰性，不受 3:1 约束） */
  static get BORDER(): string {
    return BeatTheme.dark ? '#343841' : '#E3E5EA';
  }

  /** 控件色：进度环轨道/开关关闭轨道/按钮描边等非文本组件（≥3:1，须置于卡片上，勿压页面背景） */
  static get CONTROL(): string {
    return BeatTheme.dark ? '#707070' : '#8C8C8C';
  }

  /** Toggle 开关：关闭态轨道色（沿用控件色，避免近白轨道 1.3:1 不合格） */
  static get SWITCH_TRACK_OFF(): string {
    return BeatTheme.CONTROL;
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
    return BeatTheme.dark ? '#FFFFFF' : '#1A1A1A';
  }
}

export const PRIVACY_URL: string =
  'https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2092433036678273792';
export const AGREEMENT_URL: string = 'https://vaedu.top/agreement.html';
