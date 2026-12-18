/**
 * 同步状态详情页（SYNC-014，独立路由页）：
 * - 云端对账摘要（API-SYNC-03：各类数据量、最近上传/下载、活动计时会话）
 * - 本地待同步队列统计与手动同步/重试失败项
 * - 冲突副本列表与处理入口：保留为正常记录 / 删除副本
 */
import { router } from '@kit.ArkUI';
import { BeatStore } from '../data/BeatStore';
import { BeatSync } from '../service/BeatSync';
import { BeatSyncApi } from '../api/BeatSyncApi';
import { BeatApiError, BeatApiErrMsg } from '../api/BeatHttp';
import { BeatSyncStatus, BeatSyncEntityCounts } from '../api/BeatApiModels';
import { BeatSyncQueueStats, BeatWorkRecord } from '../model/BeatModels';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';

class BeatConflictItem {
  ymd: string = '';
  rec: BeatWorkRecord;

  constructor(ymd: string, rec: BeatWorkRecord) {
    this.ymd = ymd;
    this.rec = rec;
  }
}

@Entry
@Component
struct SyncStatusPage {
  @State busy: boolean = false;
  @State cloudLoading: boolean = false;
  @State logged: boolean = false;
  @State queue: BeatSyncQueueStats = new BeatSyncQueueStats();
  @State conflicts: BeatConflictItem[] = [];
  @State hasCloud: boolean = false;
  @State cloudText: string = '';
  @State errorText: string = '';
  @StorageLink('beatSafeTop') safeTop: number = 0;
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  private store: BeatStore = BeatStore.getInstance();

  aboutToAppear(): void {
    this.logged = this.store.isLogged();
    this.refreshLocal();
    this.refreshCloud();
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 });
  }

  private async refreshLocal(): Promise<void> {
    this.queue = await this.store.syncQueueCounts();
    this.collectConflicts();
  }

  /** 收集所有冲突副本（conflictOf 非空），按日期倒序 */
  private collectConflicts(): void {
    const list: BeatConflictItem[] = [];
    const ymds: string[] = [];
    this.store.records.forEach((recs: BeatWorkRecord[], ymd: string) => {
      let has: boolean = false;
      recs.forEach((rec: BeatWorkRecord) => {
        if (rec.conflictOf.length > 0) {
          has = true;
        }
      });
      if (has) {
        ymds.push(ymd);
      }
    });
    ymds.sort();
    for (let i = ymds.length - 1; i >= 0; i--) {
      this.store.recordsOf(ymds[i]).forEach((rec: BeatWorkRecord) => {
        if (rec.conflictOf.length > 0) {
          list.push(new BeatConflictItem(ymds[i], rec));
        }
      });
    }
    this.conflicts = list;
  }

  private async refreshCloud(): Promise<void> {
    if (!this.logged || !this.store.syncConsented) {
      this.hasCloud = false;
      this.cloudText = this.logged ? '云同步未开启' : '登录后可查看云端对账';
      return;
    }
    this.cloudLoading = true;
    try {
      const s: BeatSyncStatus = await BeatSyncApi.getStatus();
      this.hasCloud = true;
      this.cloudText = this.buildCloudText(s);
      this.errorText = '';
    } catch (e) {
      this.hasCloud = false;
      const err: BeatApiError = e as BeatApiError;
      this.errorText = BeatApiErrMsg.of(err);
    } finally {
      this.cloudLoading = false;
    }
  }

  private buildCloudText(s: BeatSyncStatus): string {
    let msg: string = '';
    const cnt: BeatSyncEntityCounts | null = s.entityCounts;
    if (cnt !== null) {
      msg = '工时 ' + cnt.workRecords + ' 条（分段 ' + cnt.segments + '）、目标 ' + cnt.goals +
        '、排班 ' + cnt.schedules + '、台账 ' + cnt.payrolls + '、通知 ' + cnt.notifications;
    } else {
      msg = '云端数据：暂无统计';
    }
    msg += '\n最近上传：' + this.fmtTime(s.lastPushAt);
    msg += '\n最近下载：' + this.fmtTime(s.lastPullAt);
    msg += '\n活动计时会话：' + (s.hasActiveTimer ? '有（可能在其他设备计时中）' : '无');
    return msg;
  }

  private fmtTime(ts: number | null): string {
    if (ts === null || ts <= 0) {
      return '暂无';
    }
    return BeatFmt.fmtYmd(new Date(ts)) + ' ' + BeatFmt.fmtClock(ts);
  }

  private async doSyncNow(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const msg: string = await BeatSync.syncNow();
      this.toast(msg);
      await this.refreshLocal();
      this.refreshCloud();
    } finally {
      this.busy = false;
    }
  }

  private async doRetryFailed(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const msg: string = await BeatSync.retryFailedManual();
      this.toast(msg);
      await this.refreshLocal();
    } finally {
      this.busy = false;
    }
  }

  private keepConflict(item: BeatConflictItem): void {
    AlertDialog.show({
      title: '保留为正常记录',
      message: '将清除该记录的冲突副本标记，作为普通工时记录保留。请确认原记录是否仍需要，避免重复计入收入。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '保留',
        action: () => {
          this.doKeepConflict(item);
        }
      }
    });
  }

  private async doKeepConflict(item: BeatConflictItem): Promise<void> {
    item.rec.conflictOf = '';
    await this.store.updateRecord(item.ymd, item.rec);
    this.toast('已保留为正常记录');
    await this.refreshLocal();
  }

  private deleteConflict(item: BeatConflictItem): void {
    AlertDialog.show({
      title: '删除冲突副本',
      message: '删除后不可恢复；云端若仍有该副本，下次同步可能重新拉回。确认删除？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: BeatTheme.RED,
        action: () => {
          this.doDeleteConflict(item);
        }
      }
    });
  }

  private async doDeleteConflict(item: BeatConflictItem): Promise<void> {
    await this.store.deleteRecord(item.ymd, item.rec.id);
    this.toast('冲突副本已删除');
    await this.refreshLocal();
  }

  private failedTotal(): number {
    return this.queue.rejected + this.queue.failed + this.queue.conflict;
  }

  @Builder
  conflictCard(item: BeatConflictItem) {
    Column({ space: 8 }) {
      Row() {
        Text(item.ymd + ' ' + BeatFmt.fmtClock(item.rec.start) + ' - ' + BeatFmt.fmtClock(item.rec.end))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Text(BeatFmt.money(item.rec.totalEarn))
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.PRIMARY)
      }
      .width('100%')
      Text('时长 ' + BeatFmt.fmtDuration(item.rec.duration) +
        (item.rec.note.length > 0 ? ' · ' + item.rec.note : ''))
        .fontSize(12)
        .fontColor(BeatTheme.TEXT2)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text('原记录 ID：' + item.rec.conflictOf)
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: 8 }) {
        Button('保留')
          .fontSize(12)
          .height(28)
          .padding({ left: 12, right: 12 })
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(14)
          .onClick(() => {
            this.keepConflict(item);
          })
        Button('删除')
          .fontSize(12)
          .height(28)
          .padding({ left: 12, right: 12 })
          .fontColor(BeatTheme.RED)
          .backgroundColor('rgba(239,68,68,0.10)')
          .borderRadius(14)
          .onClick(() => {
            this.deleteConflict(item);
          })
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(14)
    .alignItems(HorizontalAlign.Start)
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
        Text('同步状态')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        if (this.busy || this.cloudLoading) {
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
          // 云端对账
          Column({ space: 8 }) {
            Text('云端对账')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(BeatTheme.TEXT)
            Text(this.cloudText)
              .fontSize(12)
              .fontColor(BeatTheme.TEXT2)
              .lineHeight(20)
            if (this.errorText.length > 0) {
              Text('查询失败：' + this.errorText)
                .fontSize(12)
                .fontColor(BeatTheme.RED)
            }
            if (this.logged && this.store.syncConsented) {
              Button(this.cloudLoading ? '刷新中…' : '刷新云端状态')
                .fontSize(13)
                .height(34)
                .fontColor(BeatTheme.PRIMARY)
                .backgroundColor(BeatTheme.PRIMARY_SOFT)
                .borderRadius(17)
                .enabled(!this.cloudLoading)
                .onClick(() => {
                  this.refreshCloud();
                })
            }
          }
          .width('100%')
          .padding(14)
          .backgroundColor(BeatTheme.CARD)
          .borderRadius(20)
          .alignItems(HorizontalAlign.Start)

          // 本地队列
          Column({ space: 4 }) {
            Text('本地同步队列')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(BeatTheme.TEXT)
            Row() {
              Text('待同步')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
              Blank()
              Text(this.queue.pending.toString() + ' 条')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT)
            }
            .width('100%')
            .height(32)
            Row() {
              Text('失败 / 冲突')
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
              Blank()
              Text(this.failedTotal().toString() + ' 条')
                .fontSize(13)
                .fontColor(this.failedTotal() > 0 ? BeatTheme.RED : BeatTheme.TEXT)
            }
            .width('100%')
            .height(32)
            Divider().color(BeatTheme.BORDER)
            Row() {
              Text('立即同步')
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
              Blank()
              Text(this.busy ? '同步中…' : '手动推送')
                .fontSize(12)
                .fontColor(BeatTheme.TEXT2)
            }
            .width('100%')
            .height(46)
            .onClick(() => {
              this.doSyncNow();
            })
            if (this.failedTotal() > 0) {
              Row() {
                Text('重试失败项')
                  .fontSize(14)
                  .fontColor(BeatTheme.RED)
                Blank()
                Text(this.busy ? '重试中…' : this.failedTotal().toString() + ' 条')
                  .fontSize(12)
                  .fontColor(BeatTheme.TEXT2)
              }
              .width('100%')
              .height(46)
              .onClick(() => {
                this.doRetryFailed();
              })
            }
          }
          .width('100%')
          .padding(14)
          .backgroundColor(BeatTheme.CARD)
          .borderRadius(20)
          .alignItems(HorizontalAlign.Start)

          // 冲突副本
          Column({ space: 8 }) {
            Row() {
              Text('冲突副本')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(BeatTheme.TEXT)
              Blank()
              Text(this.conflicts.length.toString() + ' 条')
                .fontSize(12)
                .fontColor(BeatTheme.TEXT2)
            }
            .width('100%')
            if (this.conflicts.length === 0) {
              Text('暂无冲突副本。发生同步冲突时，服务端会生成冲突副本，可在此保留或删除。')
                .fontSize(12)
                .fontColor(BeatTheme.TEXT2)
                .lineHeight(20)
            } else {
              ForEach(this.conflicts, (item: BeatConflictItem) => {
                this.conflictCard(item)
              }, (item: BeatConflictItem) => item.ymd + '-' + item.rec.id)
            }
          }
          .width('100%')
          .padding(14)
          .backgroundColor(BeatTheme.CARD)
          .borderRadius(20)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: this.safeBottom + 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BeatTheme.BG)
  }
}
