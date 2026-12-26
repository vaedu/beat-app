/**
 * 隐私清单页（依据《隐私政策》整理，逐项列明个人信息种类、收集方式、目的、
 * 法律依据与保存期限）：
 * - collect 模式：个人信息收集清单（账号登录 / 云同步 / 服务器日志）
 * - share 模式：第三方信息共享清单（华为云 / 华为账户SDK）
 * 从「我的 → 其他」的两个入口以半模态 Sheet 打开
 */
import { common } from '@kit.AbilityKit';
import { BeatTheme } from '../utils/BeatTheme';

/** 华为账户SDK（华为软件技术有限公司）专属隐私声明链接（《关于华为账号与隐私的声明》） */
const HW_ACCOUNT_SDK_PRIVACY_URL: string =
  'https://privacy.consumer.huawei.com/legal/id/privacy-statement.htm?code=CN&language=zh-cn';

export class PrivacyLineItem {
  label: string;
  content: string;
  /** 非空时 content 渲染为可点击链接并跳转该地址 */
  link: string;

  constructor(label: string, content: string, link: string = '') {
    this.label = label;
    this.content = content;
    this.link = link;
  }
}

export class PrivacyCardEntry {
  title: string;
  tag: string;
  lines: PrivacyLineItem[];
  remark: string;

  constructor(title: string, tag: string, lines: PrivacyLineItem[], remark: string) {
    this.title = title;
    this.tag = tag;
    this.lines = lines;
    this.remark = remark;
  }
}

@Component
export struct PrivacyListSheet {
  /** 'collect'：个人信息收集清单；'share'：第三方信息共享清单 */
  mode: string = 'collect';

  /** 底部导航条安全区高度（vp）：半模态内容底部避让 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State title: string = '个人信息收集清单';
  @State desc: string = '';
  @State cards: PrivacyCardEntry[] = [];

  aboutToAppear(): void {
    if (this.mode === 'share') {
      this.title = '第三方信息共享清单';
      this.desc = '以下为应用与第三方共享个人信息的情形。我们不会向第三方出售您的个人信息，共享仅限实现服务所必需的范围。';
      this.cards = [
        new PrivacyCardEntry('华为云计算技术有限公司', '云服务', [
          new PrivacyLineItem('服务类型', 'Flexus云服务器L实例'),
          new PrivacyLineItem('共享内容', '资产信息、用户标识符、账号信息、其他用户内容、应用基本信息、' +
            '应用运行状态、操作系统信息、IP地址、其他软硬件参数/系统设置'),
          new PrivacyLineItem('共享方式', '后台接口传输'),
          new PrivacyLineItem('共享目的', '租用华为云服务器用于存储云端数据及提供应用运行环境，' +
            '仅提供存储及运行环境，不另作他用'),
          new PrivacyLineItem('共享场景', '用户使用应用时相关数据存储于华为云服务器')
        ], ''),
        new PrivacyCardEntry('华为账户SDK', '第三方SDK', [
          new PrivacyLineItem('提供者', '华为软件技术有限公司'),
          new PrivacyLineItem('涉及信息', '用户标识符、账号信息（授权码、账号标识 UnionID/OpenID 和用户头像与昵称）'),
          new PrivacyLineItem('共享方式', '后台接口传输'),
          new PrivacyLineItem('使用目的', '用于华为账号登录'),
          new PrivacyLineItem('使用场景', '使用华为账号授权登录功能时'),
          new PrivacyLineItem('SDK隐私声明', HW_ACCOUNT_SDK_PRIVACY_URL, HW_ACCOUNT_SDK_PRIVACY_URL)
        ], '')
      ];
    } else {
      this.title = '个人信息收集清单';
      this.desc = '以下为应用收集的个人信息及其种类、方式、目的、法律依据与保存期限。' +
        '未登录的游客模式下不收集任何个人信息，数据仅保存在本机。';
      this.cards = [
        new PrivacyCardEntry('华为账号登录', '基于同意', [
          new PrivacyLineItem('个人信息类型', '账号信息'),
          new PrivacyLineItem('收集内容', '华为账号授权码（一次性，仅用于向华为服务器换取账号标识）；' +
            '华为账号标识（UnionID、OpenID），用于识别您的账号并关联云端数据；' +
            '昵称和头像（可选，仅在您授权基本资料且华为返回时保存）'),
          new PrivacyLineItem('收集方式', '用户授权，第三方（华为）返回：您在华为账户SDK授权页同意后，' +
            '由华为返回授权码、账号标识及头像昵称'),
          new PrivacyLineItem('使用目的', '实现华为账号登录，识别您的账号并关联您的云端数据'),
          new PrivacyLineItem('法律依据', '《中华人民共和国个人信息保护法》第十三条第一款第（一）项：' +
            '取得您的同意（您主动选择华为账号登录并授权）'),
          new PrivacyLineItem('保存期限', '实现处理目的所必需的最短时间；您注销账号后删除' +
            '（注销生效后最迟 15 个工作日内删除）'),
          new PrivacyLineItem('第三方SDK', '本功能由华为账户SDK（华为软件技术有限公司）提供'),
          new PrivacyLineItem('SDK隐私声明', HW_ACCOUNT_SDK_PRIVACY_URL, HW_ACCOUNT_SDK_PRIVACY_URL)
        ], '我们不收集您的手机号，不保存华为返回的访问令牌；' +
          '登录后签发的应用自有刷新令牌在服务器仅以加密摘要保存。'),
        new PrivacyCardEntry('云备份与多设备同步', '基于单独同意', [
          new PrivacyLineItem('个人信息类型', '资产信息、用户标识符、其他用户内容、应用设置信息、' +
            '应用运行状态、操作系统信息、IP地址、其他软硬件参数'),
          new PrivacyLineItem('收集内容', '工时记录（日期、起止时间、时长、收入金额、分段、班次、标签、备注）；' +
            '计薪设置（时薪、加班费率、加班阈值）；薪资台账（应发和实发工资、发薪日）；存钱目标金额；' +
            '排班、通知、功能开关等应用设置；计时会话状态（运行中或已暂停）；' +
            '设备标识（应用自行生成，非硬件序列号）、设备名称、型号、系统版本、应用版本；' +
            '服务器访问日志中的 IP 地址'),
          new PrivacyLineItem('收集方式', '系统收集：您开启云同步并单独同意后，应用自动收集并上传至云端服务器'),
          new PrivacyLineItem('使用目的', '备份、多设备同步，并保证同一账号同一时间只有一个计时'),
          new PrivacyLineItem('法律依据', '《中华人民共和国个人信息保护法》第十三条第一款第（一）项：' +
            '取得您的单独同意；其中工资、收入等敏感个人信息依据第二十九条另行取得您的单独同意'),
          new PrivacyLineItem('保存期限', '保存至您关闭云同步并清除云端数据或注销账号时删除；' +
            '注销生效后最迟 15 个工作日内删除')
        ], '其中工资、收入属于个人敏感信息。您可随时关闭云同步、清除云端数据或注销账号；' +
          '不开启云同步，我们不收集上述业务数据。'),
        new PrivacyCardEntry('服务器运行日志', '法定义务', [
          new PrivacyLineItem('个人信息类型', '应用运行日志、IP地址'),
          new PrivacyLineItem('收集内容', '请求时间、请求路径、请求结果、错误信息和 IP 地址'),
          new PrivacyLineItem('收集方式', '系统收集：服务器在您访问时自动记录'),
          new PrivacyLineItem('使用目的', '履行网络安全等法律法规规定的日志留存义务，保障服务安全与稳定、排查故障'),
          new PrivacyLineItem('法律依据', '《中华人民共和国网络安全法》第二十一条：留存相关的网络日志不少于六个月；' +
            '《中华人民共和国个人信息保护法》第十三条第一款第（三）项：履行法定职责或者法定义务所必需'),
          new PrivacyLineItem('保存期限', '不少于六个月；留存期满后删除或匿名化处理')
        ], '我们不在您的设备上采集崩溃、能耗等客户端诊断日志，不用于广告或营销，也不向第三方提供。'),
        new PrivacyCardEntry('意见反馈回复邮箱', '基于同意', [
          new PrivacyLineItem('个人信息类型', '电子邮件地址'),
          new PrivacyLineItem('收集内容', '您在意见反馈中主动填写的回复邮箱'),
          new PrivacyLineItem('收集方式', '用户主动填写：仅在您选择填写回复邮箱时收集，' +
            '未填写时不收集'),
          new PrivacyLineItem('使用目的', '在必要时回复您的反馈'),
          new PrivacyLineItem('法律依据', '《中华人民共和国个人信息保护法》第十三条第一款第（一）项：' +
            '取得您的同意（您主动填写回复邮箱）'),
          new PrivacyLineItem('保存期限', '实现处理目的所必需的最短时间，处理完毕后删除')
        ], '回复邮箱为选填项，不填写不影响反馈提交，我们也不会收集您的电子邮件地址。')
      ];
    }
  }

  /** 打开华为账户SDK隐私声明等外部链接 */
  private openPrivacyLink(url: string): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.openLink(url, { appLinkingOnly: false }).catch(() => {
    });
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text(this.title)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
          .margin({ top: 4 })
          .width('100%')
        Text(this.desc)
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
          .lineHeight(18)
          .width('100%')

        ForEach(this.cards, (card: PrivacyCardEntry) => {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text(card.title)
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(BeatTheme.TEXT)
                .layoutWeight(1)
              Text(card.tag)
                .fontSize(10)
                .fontColor(BeatTheme.PRIMARY)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor(BeatTheme.PRIMARY_SOFT)
                .borderRadius(9)
            }
            .width('100%')

            ForEach(card.lines, (line: PrivacyLineItem) => {
              Column({ space: 2 }) {
                Text(line.label)
                  .fontSize(11)
                  .fontColor(BeatTheme.TEXT2)
                if (line.link.length > 0) {
                  Text(line.content)
                    .fontSize(12)
                    .fontColor(BeatTheme.PRIMARY)
                    .decoration({ type: TextDecorationType.Underline, color: BeatTheme.PRIMARY })
                    .lineHeight(18)
                    .onClick(() => {
                      this.openPrivacyLink(line.link);
                    })
                } else {
                  Text(line.content)
                    .fontSize(12)
                    .fontColor(BeatTheme.TEXT)
                    .lineHeight(18)
                }
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
            }, (line: PrivacyLineItem) => line.label)

            if (card.remark.length > 0) {
              Text(card.remark)
                .fontSize(11)
                .fontColor(BeatTheme.TEXT2)
                .lineHeight(16)
                .padding({ top: 4, bottom: 4, left: 8, right: 8 })
                .backgroundColor(BeatTheme.PRIMARY_SOFT)
                .borderRadius(8)
                .width('100%')
            }
          }
          .width('100%')
          .padding(12)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(14)
          .alignItems(HorizontalAlign.Start)
        }, (card: PrivacyCardEntry) => card.title)

        Text('本清单依据《隐私政策》整理并与其保持一致。如有疑问可通过「意见反馈」' +
          '或联系邮箱 3211516354@qq.com 联系我们。')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .lineHeight(16)
          .margin({ bottom: 12 })
          .width('100%')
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
