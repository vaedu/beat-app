/**
 * 我的页（底部导航第 5 个 Tab）：
 * - 顶部账号卡片：头像 / 昵称 / 登录状态，登录、退出、注销与数据迁移（AccountSheet），
 *   作为设置区头部插槽并入整页滚动，随页面一起滑动
 * - 设置区：计薪 / 提醒 / 激励 / 通用 / 数据管理 / 关于（SettingsSheet）
 */
import { BeatStore } from '../data/BeatStore';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatAccountGuard } from '../service/BeatAccountGuard';
import { AccountSheet } from './AccountSheet';
import { SettingsSheet } from './SettingsSheet';

@Component
export struct MineTab {
  onToast: (msg: string) => void = (msg: string) => {};

  @State accountShow: boolean = false;
  @State logged: boolean = false;
  @State avatarEmoji: string = 'user';
  @State avatarUrl: string = '';
  @State nickname: string = '';
  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  /** 深色生效值：账号 Sheet 背景随主题切换（内容组件打开时全新创建，自动取新配色） */
  @StorageLink('beatDark') darkTheme: boolean = false;

  private store: BeatStore = BeatStore.getInstance();

  aboutToAppear(): void {
    this.onVersionChange();
  }

  /** 打开账号管理半模态：先暂停后台请求与 Token 续期，避免旧 Token 被其他任务继续使用 */
  private openAccount(): void {
    if (!this.accountShow) {
      BeatAccountGuard.pause();
    }
    this.accountShow = true;
  }

  onVersionChange(): void {
    this.logged = this.store.isLogged();
    const acc = this.store.account;
    if (acc !== null) {
      this.avatarEmoji = acc.avatar;
      this.avatarUrl = acc.avatarUrl;
      this.nickname = acc.nickname;
    } else {
      this.avatarEmoji = 'user';
      this.avatarUrl = '';
      this.nickname = '';
    }
  }

  /** 账号卡片（渐变胶囊），作为头部插槽随整页滚动 */
  @Builder
  accountCardBuilder() {
    Row({ space: 14 }) {
      if (this.logged && this.avatarUrl.length > 0) {
        Image(this.avatarUrl)
          .width(56)
          .height(56)
          .borderRadius(28)
          .autoResize(true)
          .alt($r('app.media.startIcon'))
      } else {
        Row() {
          Image(this.avatarEmoji === 'user'
            ? $r('app.media.ic_emoji_avatar_user')
            : $r('app.media.ic_emoji_avatar_smile'))
            .width(32)
            .height(32)
        }
        .width(56)
        .height(56)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(255,255,255,0.28)')
        .borderRadius(28)
      }
      Column({ space: 4 }) {
        Text(this.logged ? this.nickname : '游客用户')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.logged ? '已登录 · 华为账号' : '游客模式 · 数据仅保存在本机')
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.85)')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Button(this.logged ? '管理账号' : '登录')
        .fontSize(13)
        .height(32)
        .padding({ left: 14, right: 14 })
        .fontColor(BeatTheme.PRIMARY)
        .backgroundColor('#FFFFFF')
        .borderRadius(16)
        .onClick(() => {
          this.openAccount();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 12, top: 16, bottom: 16 })
    .borderRadius(20)
    .linearGradient({
      angle: 135,
      colors: [['#4F6EF7', 0], ['#7C5CF5', 1]]
    })
  }

  @Builder
  accountBuilder() {
    AccountSheet({
      onToast: (msg: string) => {
        this.onToast(msg);
      },
      onStateChanged: () => {
        this.onVersionChange();
      },
      onClose: () => {
        this.accountShow = false;
        BeatAccountGuard.resume();
      }
    })
  }

  build() {
    Column() {
      SettingsSheet({
        onToast: (msg: string) => {
          this.onToast(msg);
        },
        onOpenAccount: () => {
          this.openAccount();
        },
        bottomPad: 88,
        headerBuilder: (): void => {
          this.accountCardBuilder();
        }
      })
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.accountShow, this.accountBuilder(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      showClose: true,
      backgroundColor: this.darkTheme ? BeatTheme.CARD : BeatTheme.CARD
    })
  }
}
