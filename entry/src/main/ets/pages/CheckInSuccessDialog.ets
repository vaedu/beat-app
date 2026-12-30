/**
 * 签到成功窗口（自动签到与会员页手动签到共用）：
 * 全屏半透明遮罩 + 居中圆角卡片 + 顶部叠层圆形日历勾选图标 +
 * 标题“签到成功!” + 积分行“积分 +x 分” + 两行灰色说明 + 整宽“确定”按钮。
 * 仅“确定”按钮触发 onConfirm 关闭，遮罩点击仅消费、不关闭。
 */
import { BeatTheme } from '../utils/BeatTheme';

@Component
export struct CheckInSuccessDialog {
  @Prop points: number = 0;
  @Prop balance: number = 0;
  @Prop cycleDay: number = 0;
  onConfirm: () => void = () => {};

  build() {
    Stack() {
      Stack() {
        Column({ space: 8 }) {
          Text('签到成功!')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(BeatTheme.TEXT)
            .textAlign(TextAlign.Center)
          Text('积分 +' + this.points.toString() + ' 分')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(BeatTheme.PRIMARY)
            .textAlign(TextAlign.Center)
            .margin({ top: 2, bottom: 6 })
          Text('当前积分余额为 ' + this.balance.toString())
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .textAlign(TextAlign.Center)
          Text('当前周期连续签到次数为 ' + this.cycleDay.toString())
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .textAlign(TextAlign.Center)
          Button('确定')
            .width('100%')
            .height(46)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor(BeatTheme.isDark() ? BeatTheme.PRIMARY : '#1F2329')
            .borderRadius(14)
            .margin({ top: 18 })
            .onClick(() => {
              this.onConfirm();
            })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 48, bottom: 20 })
        .backgroundColor(BeatTheme.CARD)
        .borderRadius(24)
        .alignItems(HorizontalAlign.Center)
        .shadow({
          radius: 24,
          color: 'rgba(0,0,0,0.18)',
          offsetX: 0,
          offsetY: 8
        })
        .margin({ top: 36 })

        Column() {
          Image($r('app.media.ic_mem_calendar_check_primary'))
            .width(36)
            .height(36)
        }
        .width(72)
        .height(72)
        .borderRadius(36)
        .backgroundColor(BeatTheme.CARD)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .shadow({
          radius: 16,
          color: 'rgba(0,0,0,0.14)',
          offsetX: 0,
          offsetY: 4
        })
      }
      .width('86%')
      .constraintSize({ maxWidth: 340 })
      .alignContent(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
    .backgroundColor('rgba(0,0,0,0.45)')
    .onClick(() => {
    })
  }
}
