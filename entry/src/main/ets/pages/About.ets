/**
 * 关于页（独立路由页，由「我的-其他-关于」router.pushUrl 进入）：
 * 顶部应用图标（圆角）+ 应用名 + 完整三位版本号（运行时读取 versionName）
 * + 汇率数据来源标注（Frankfurter · ExchangeRate-API，次要色纯文字），
 * 底部隐私政策 / 用户协议并排显示（点击跳转对应链接）、ICP备案号（内容待填）
 */
import { router } from '@kit.ArkUI';
import { bundleManager, common } from '@kit.AbilityKit';
import { BeatTheme, PRIVACY_URL, AGREEMENT_URL } from '../utils/BeatTheme';

/** 工信部 ICP 备案查询页（按规定备案号需可跳转至该页面） */
const ICP_QUERY_URL: string = 'https://beian.miit.gov.cn/';

@Entry
@Component
struct AboutPage {
  /** ICP 备案号（内容待填，取得后更新此处即可） */
  private icpNumber: string = '粤ICP备2025503821号-3A';
  /** 完整三位版本号（AppScope/app.json5 的 versionName，如 1.4.1） */
  @State versionName: string = '1.4.1';
  @StorageLink('beatSafeTop') safeTop: number = 0;
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  aboutToAppear(): void {
    this.loadVersion();
  }

  /** 运行时读取完整三位版本号，读取失败保留默认值 */
  private async loadVersion(): Promise<void> {
    try {
      const info: bundleManager.BundleInfo = await bundleManager.getBundleInfoForSelf(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info.versionName.length > 0) {
        this.versionName = info.versionName;
      }
    } catch (e) {
      // 读取失败保留默认版本号
    }
  }

  private openUrl(url: string): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.openLink(url, { appLinkingOnly: false }).catch(() => {
      this.getUIContext().getPromptAction().showToast({ message: '打开链接失败', duration: 2000 });
    });
  }

  build() {
    Column() {
      // 标题栏（沉浸式：避开状态栏安全区）
      Row() {
        Text('<')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
          .width(40)
          .height(40)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            router.back();
          })
        Text('关于')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Row()
          .width(40)
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: this.safeTop + 6 })

      // 顶部：应用图标 + 应用名 + 版本号
      Column({ space: 4 }) {
        Image($r('app.media.startIcon'))
          .width(84)
          .height(84)
          .borderRadius(20)
          .margin({ bottom: 10 })
        Text('Beat计薪')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Text('v' + this.versionName)
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
        // 汇率数据来源标注（US5）：次要色纯文字，不链接不弹窗，随深浅色主题自适应
        Text('汇率数据来源：Frankfurter · ExchangeRate-API')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)

      // 底部：隐私政策 / 用户协议并排（点击跳转对应链接）、ICP备案号
      Column({ space: 8 }) {
        Row() {
          Text('隐私政策')
            .fontSize(13)
            .fontColor(BeatTheme.PRIMARY)
            .padding({ left: 16, right: 16 })
            .onClick(() => {
              this.openUrl(PRIVACY_URL);
            })
          Text('|')
            .fontSize(13)
            .fontColor(BeatTheme.BORDER)
          Text('用户协议')
            .fontSize(13)
            .fontColor(BeatTheme.PRIMARY)
            .padding({ left: 16, right: 16 })
            .onClick(() => {
              this.openUrl(AGREEMENT_URL);
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        Text('ICP备案号：' + this.icpNumber + ' >')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick(() => {
            this.openUrl(ICP_QUERY_URL);
          })
      }
      .width('100%')
      .padding({ bottom: this.safeBottom + 16 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BeatTheme.BG)
  }
}
