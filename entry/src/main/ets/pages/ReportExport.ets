/**
 * 数据报表导出页（EXP-006 / EXP-007 / EXP-008）：
 * - 预览本月汇总、近 7 天收入柱状图与明细
 * - 导出 Excel（HTML 表格 .xls）、PNG 柱状图、PDF 报表
 */
import { router } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { BeatStore } from '../data/BeatStore';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatRangeStat, BeatWorkRecord } from '../model/BeatModels';
import { BeatReportExport } from '../utils/BeatReportExport';

class BeatReportDay {
  label: string = '';
  ymd: string = '';
  durationMs: number = 0;
  earn: number = 0;
  count: number = 0;

  constructor(label: string, ymd: string, durationMs: number, earn: number, count: number) {
    this.label = label;
    this.ymd = ymd;
    this.durationMs = durationMs;
    this.earn = earn;
    this.count = count;
  }
}

@Entry
@Component
struct ReportExportPage {
  @State monthH: string = '0.0h';
  @State monthE: string = '¥0.00';
  @State monthDays: string = '0';
  @State monthAvg: string = '0.0h';
  @State days: BeatReportDay[] = [];
  @State maxEarn: number = 1;
  @State busy: boolean = false;
  @State generatedAt: string = '';
  @StorageLink('beatSafeTop') safeTop: number = 0;
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  private store: BeatStore = BeatStore.getInstance();

  aboutToAppear(): void {
    this.generatedAt = BeatFmt.fmtYmd(new Date()) + ' ' + BeatFmt.fmtClock(Date.now());
    this.reload();
  }

  private reload(): void {
    const now: Date = new Date();
    const monthStart: Date = new Date(now.getFullYear(), now.getMonth(), 1);
    const monthEnd: Date = new Date(now.getFullYear(), now.getMonth() + 1, 0);
    const stat: BeatRangeStat = this.store.rangeStats(BeatFmt.fmtYmd(monthStart),
      BeatFmt.fmtYmd(monthEnd), '');
    this.monthH = BeatFmt.hourOf(stat.ms).toFixed(1) + 'h';
    this.monthE = BeatFmt.money(stat.earn);
    this.monthDays = stat.days.toString();
    this.monthAvg = (stat.days > 0 ? BeatFmt.hourOf(stat.ms) / stat.days : 0).toFixed(1) + 'h';

    const list: BeatReportDay[] = [];
    let max: number = 0;
    for (let i: number = 6; i >= 0; i--) {
      const d: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - i);
      const ymd: string = BeatFmt.fmtYmd(d);
      let ms: number = 0;
      let earn: number = 0;
      let count: number = 0;
      this.store.recordsOf(ymd).forEach((r: BeatWorkRecord) => {
        if (r.conflictOf.length > 0) {
          return;
        }
        ms += r.duration;
        earn += r.totalEarn;
        count++;
      });
      list.push(new BeatReportDay(ymd.substring(5), ymd, ms, earn, count));
      if (earn > max) {
        max = earn;
      }
    }
    this.days = list;
    this.maxEarn = max > 0 ? max : 1;
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 });
  }

  private fileTag(): string {
    const d: Date = new Date();
    return '' + d.getFullYear() + BeatFmt.pad2(d.getMonth() + 1) + BeatFmt.pad2(d.getDate());
  }

  private async exportExcel(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ok: boolean = await BeatReportExport.saveText('xls',
        'beat-report-' + this.fileTag() + '.xls', this.buildExcelHtml());
      this.toast(ok ? 'Excel 已导出' : '已取消导出');
    } catch (e) {
      this.toast('导出 Excel 失败');
    } finally {
      this.busy = false;
    }
  }

  private async capture(): Promise<image.PixelMap> {
    return await this.getUIContext().getComponentSnapshot().get('beat_report_snapshot',
      { scale: 2, waitUntilRenderFinished: true });
  }

  private async exportPng(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const pm: image.PixelMap = await this.capture();
      const ok: boolean = await BeatReportExport.savePng(pm, 'beat-report-' + this.fileTag() + '.png');
      this.toast(ok ? 'PNG 已导出' : '已取消导出');
    } catch (e) {
      this.toast('导出 PNG 失败');
    } finally {
      this.busy = false;
    }
  }

  private async exportPdf(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const pm: image.PixelMap = await this.capture();
      const ok: boolean = await BeatReportExport.savePdf(pm, 'beat-report-' + this.fileTag() + '.pdf');
      this.toast(ok ? 'PDF 已导出' : '已取消导出');
    } catch (e) {
      this.toast('导出 PDF 失败');
    } finally {
      this.busy = false;
    }
  }

  /** Excel（HTML 表格 .xls）：本月汇总 + 近 7 天柱状图 + 明细 */
  private buildExcelHtml(): string {
    let html: string = '<html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8">' +
      '<style>body{font-family:sans-serif;color:#1F2329}table{border-collapse:collapse}' +
      'th,td{border:1px solid #D9DEE8;padding:6px 10px;font-size:12px}' +
      'th{background:#EEF2FF;color:#4F6EF7}h2{font-size:16px}</style></head><body>';
    html += '<h2>Beat计薪 工时收入报表</h2>';
    html += '<p>生成时间：' + this.generatedAt + '</p>';
    html += '<h3>本月汇总</h3><table><tr><th>总工时</th><th>总收入</th><th>出勤天数</th><th>日均工时</th></tr>';
    html += '<tr><td>' + this.monthH + '</td><td>' + this.monthE + '</td><td>' + this.monthDays +
      '</td><td>' + this.monthAvg + '</td></tr></table>';
    html += '<h3>近 7 天收入</h3><table><tr><th>日期</th><th>收入柱状图</th><th>收入</th><th>工时</th><th>记录数</th></tr>';
    this.days.forEach((d: BeatReportDay) => {
      const pct: number = Math.round(d.earn / this.maxEarn * 100);
      html += '<tr><td>' + d.label + '</td><td><div style="width:' + pct.toString() +
        '%;min-width:2px;height:14px;background:#4F6EF7"></div></td><td>' + BeatFmt.money(d.earn) +
        '</td><td>' + BeatFmt.hourOf(d.durationMs).toFixed(1) + 'h</td><td>' + d.count.toString() + '</td></tr>';
    });
    html += '</table>';
    html += '<h3>近 7 天明细</h3><table><tr><th>日期</th><th>开始</th><th>结束</th><th>工时</th><th>收入</th><th>备注</th></tr>';
    this.days.forEach((d: BeatReportDay) => {
      this.store.recordsOf(d.ymd).forEach((r: BeatWorkRecord) => {
        if (r.conflictOf.length > 0) {
          return;
        }
        html += '<tr><td>' + d.ymd + '</td><td>' + BeatFmt.fmtClock(r.start) + '</td><td>' +
          BeatFmt.fmtClock(r.end) + '</td><td>' + BeatFmt.hourOf(r.duration).toFixed(2) + 'h</td><td>' +
          BeatFmt.money(r.totalEarn) + '</td><td>' + BeatReportExport.escapeHtml(r.note) + '</td></tr>';
      });
    });
    html += '</table></body></html>';
    return html;
  }

  @Builder
  summaryCell(label: string, value: string) {
    Column({ space: 4 }) {
      Text(value)
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1F2329')
      Text(label)
        .fontSize(11)
        .fontColor('#6B7280')
    }
    .layoutWeight(1)
  }

  @Builder
  reportPreview() {
    Column({ space: 12 }) {
      Column({ space: 2 }) {
        Text('Beat计薪 工时收入报表')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1F2329')
        Text('生成时间 ' + this.generatedAt)
          .fontSize(10)
          .fontColor('#6B7280')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Row() {
        this.summaryCell('本月总工时', this.monthH)
        this.summaryCell('本月总收入', this.monthE)
        this.summaryCell('出勤天数', this.monthDays + ' 天')
        this.summaryCell('日均工时', this.monthAvg)
      }
      .width('100%')
      .padding({ top: 10, bottom: 10 })
      .backgroundColor('#F5F7FF')
      .borderRadius(10)

      Text('近 7 天收入')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#1F2329')
      ForEach(this.days, (d: BeatReportDay) => {
        Column({ space: 3 }) {
          Row() {
            Text(d.label)
              .fontSize(10)
              .fontColor('#6B7280')
            Blank()
            Text(BeatFmt.money(d.earn))
              .fontSize(10)
              .fontColor('#1F2329')
          }
          .width('100%')
          Row() {
            Row()
              .width((d.earn / this.maxEarn * 100).toFixed(1) + '%')
              .height(7)
              .backgroundColor('#4F6EF7')
              .borderRadius(4)
          }
          .width('100%')
          .height(7)
          .backgroundColor('#E8ECF5')
          .borderRadius(4)
        }
        .width('100%')
      }, (d: BeatReportDay) => d.ymd)

      Text('近 7 天明细')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#1F2329')
      Row() {
        Text('日期').layoutWeight(2).fontSize(10).fontColor('#6B7280')
        Text('工时').layoutWeight(1).fontSize(10).fontColor('#6B7280')
        Text('收入').layoutWeight(2).fontSize(10).fontColor('#6B7280')
        Text('记录').layoutWeight(1).fontSize(10).fontColor('#6B7280')
      }
      .width('100%')
      ForEach(this.days, (d: BeatReportDay) => {
        Row() {
          Text(d.ymd).layoutWeight(2).fontSize(10).fontColor('#1F2329')
          Text(BeatFmt.hourOf(d.durationMs).toFixed(1) + 'h').layoutWeight(1).fontSize(10).fontColor('#1F2329')
          Text(BeatFmt.money(d.earn)).layoutWeight(2).fontSize(10).fontColor('#1F2329')
          Text(d.count.toString()).layoutWeight(1).fontSize(10).fontColor('#1F2329')
        }
        .width('100%')
        .padding({ top: 3, bottom: 3 })
        .border({ width: { bottom: 1 }, color: '#EEF0F5' })
      }, (d: BeatReportDay) => 'row-' + d.ymd)
    }
    .id('beat_report_snapshot')
    .width('100%')
    .padding(16)
    .backgroundColor(Color.White)
    .borderRadius(14)
  }

  build() {
    Column() {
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
        Text('数据报表')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        if (this.busy) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(BeatTheme.PRIMARY)
        }
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: this.safeTop + 6 })

      Scroll() {
        Column({ space: 12 }) {
          this.reportPreview()
          Text('PNG / PDF 导出的是上方预览内容；Excel 为 HTML 表格封装，可用 Excel 或 WPS 打开。')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 12 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)

      Row({ space: 10 }) {
        Button('导出 Excel')
          .fontSize(13)
          .height(40)
          .layoutWeight(1)
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(20)
          .enabled(!this.busy)
          .onClick(() => {
            this.exportExcel();
          })
        Button('导出 PNG')
          .fontSize(13)
          .height(40)
          .layoutWeight(1)
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(20)
          .enabled(!this.busy)
          .onClick(() => {
            this.exportPng();
          })
        Button('导出 PDF')
          .fontSize(13)
          .height(40)
          .layoutWeight(1)
          .fontColor('#FFFFFF')
          .backgroundColor(BeatTheme.PRIMARY)
          .borderRadius(20)
          .enabled(!this.busy)
          .onClick(() => {
            this.exportPdf();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: this.safeBottom + 12 })
      .backgroundColor(BeatTheme.CARD)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BeatTheme.BG)
  }
}
