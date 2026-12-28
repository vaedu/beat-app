/**
 * 云端数据查询调试页（API-DAT-01~07 自测入口，仅调试签名包可见，入口在 AccountSheet）：
 * - 7 个只读接口各一个测试按钮，参数可调（分页/日期范围/标签/班次/关键字/排序/月份/已读），
 *   结果以摘要展示，不写入、不覆盖任何本地数据
 * - 分页：page/size 输入 + 上一页/下一页（复用最近一次分页查询）；size 由接口层夹取 ≤100
 * - 错误约定：10001 参数不合法（本地预检日期范围 ≤366 天、dateFrom ≤ dateTo，请求不发出）；
 *   30002 提示“云端没有这条记录”；20009 先走云同步同意弹窗（PRV-004）再重试；
 *   网络错误可直接重试（接口幂等）
 * - 墓碑：includeDeleted 开启后可见，结果行标注「（已删除）」，与正常数据区分
 */
import { BeatTheme } from '../utils/BeatTheme';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatStore } from '../data/BeatStore';
import { BeatApiError, BeatApiErrMsg } from '../api/BeatHttp';
import { BeatSyncApi } from '../api/BeatSyncApi';
import { BeatSync } from '../service/BeatSync';
import {
  BeatDataApi, BeatDataPage, BeatDataWorkRecordQuery, BeatDataPayrollQuery
} from '../api/BeatDataApi';
import {
  BeatSyncServerRecord, BeatSyncServerGoal, BeatSyncServerSchedule,
  BeatSyncServerPayroll, BeatSyncServerNotification, BeatSyncWorkSegment, BeatSyncConsent
} from '../api/BeatApiModels';

/** 单选 chip（班次/排序/筛选条件用） */
@Component
struct DbgChip {
  label: string = '';
  active: boolean = false;
  onPick: () => void = () => {};

  build() {
    Text(this.label)
      .fontSize(12)
      .fontColor(this.active ? '#FFFFFF' : BeatTheme.TEXT2)
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .backgroundColor(this.active ? BeatTheme.PRIMARY : BeatTheme.BG)
      .borderRadius(14)
      .onClick(() => {
        this.onPick();
      })
  }
}

@Component
export struct CloudDataDebugSheet {
  onToast: (msg: string) => void = (msg: string) => {};

  /** 底部导航条安全区高度（vp）：半模态内容底部避让 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State busy: boolean = false;
  @State resultText: string = '尚无查询结果。点击下方按钮执行查询。';
  @State resultIcon: string = '';
  /** 通用分页参数 */
  @State pageStr: string = '1';
  @State sizeStr: string = '20';
  @State includeDeleted: boolean = false;
  /** DAT-02 参数 */
  @State dateFrom: string = '';
  @State dateTo: string = '';
  @State tagInput: string = '';
  @State shift: string = '';
  @State keyword: string = '';
  @State sortField: string = 'workDate';
  @State sortDesc: boolean = true;
  /** DAT-03 */
  @State recordId: string = '';
  /** DAT-06 */
  @State monthFrom: string = '';
  @State monthTo: string = '';
  @State receivedSel: number = 0; // 0 不限 1 已到账 2 未到账
  /** DAT-07 */
  @State readSel: number = 0; // 0 不限 1 已读 2 未读
  /** 最近一次查询（0 无，1~7 对应 DAT-01~07），供 20009 同意后重试与翻页复用 */
  private lastQuery: number = 0;
  private lastHasNext: boolean = false;

  private store: BeatStore = BeatStore.getInstance();

  /** ==================== 工具 ==================== */

  /** 字符串转正整数（NaN/非法回退默认值） */
  private toInt(s: string, def: number): number {
    const n: number = Number(s);
    if (n !== n || n < 1) {
      return def;
    }
    return Math.floor(n);
  }

  /** 逗号（中英文）分隔标签 → 去空数组 */
  private parseTags(raw: string): string[] {
    const out: string[] = [];
    if (raw.trim().length === 0) {
      return out;
    }
    const parts: string[] = raw.replace(/，/g, ',').split(',');
    parts.forEach((t: string) => {
      const v: string = t.trim();
      if (v.length > 0) {
        out.push(v);
      }
    });
    return out;
  }

  private shiftLabel(shift: string): string {
    if (shift === 'MORNING') {
      return '早班';
    }
    if (shift === 'MIDDLE') {
      return '中班';
    }
    if (shift === 'NIGHT') {
      return '夜班';
    }
    if (shift === 'REST') {
      return '休息';
    }
    return shift;
  }

  private sortFieldLabel(f: string): string {
    if (f === 'workDate') {
      return '日期';
    }
    if (f === 'startAt') {
      return '开始时间';
    }
    if (f === 'totalEarnCents') {
      return '金额';
    }
    if (f === 'updatedAt') {
      return '更新时间';
    }
    return f;
  }

  private setResult(text: string, icon: string = ''): void {
    this.resultIcon = icon;
    this.resultText = text;
  }

  /** ==================== 错误处理 ==================== */

  /** 按约定映射：10001 / 30002 / 20009 / 其他（幂等接口网络错误可直接重试） */
  private handleError(e: object): void {
    const err: BeatApiError = e as BeatApiError;
    if (err.code === 20009) {
      this.setResult('20009：未同意云同步，请先开启云同步', 'warn');
      this.handle20009();
      return;
    }
    if (err.code === 30002) {
      this.onToast('云端没有这条记录');
      this.setResult('30002：云端没有这条记录（不存在或不属于当前用户）', 'error');
      return;
    }
    if (err.code === 10001) {
      this.onToast('参数不合法：' + err.msg);
      this.setResult('10001：' + err.msg +
        '\n（检查日期：dateFrom ≤ dateTo、范围不超过 366 天、格式 YYYY-MM-DD）', 'error');
      return;
    }
    this.onToast(BeatApiErrMsg.of(err));
    this.setResult(BeatApiErrMsg.of(err) + '（code=' + err.code + '）', 'error');
  }

  /** 20009：先走云同步同意流程（独立同意弹窗，PRV-004），同意后重试最近一次查询 */
  private handle20009(): void {
    BeatSyncApi.getConsent().then((c: BeatSyncConsent) => {
      this.showConsentDialog(c.currentPolicyVersion);
    }).catch((e: object) => {
      this.onToast(BeatApiErrMsg.of(e as BeatApiError));
    });
  }

  private showConsentDialog(policyVersion: string): void {
    AlertDialog.show({
      title: '开启云同步',
      message: '云端数据查询需先同意云同步。开启后你的数据将加密上传云端，用于云备份与多设备同步。' +
        '是否同意《云同步政策》（版本 ' + policyVersion + '）？',
      primaryButton: {
        value: '暂不开启',
        action: () => {
        }
      },
      secondaryButton: {
        value: '同意并开启',
        fontColor: BeatTheme.PRIMARY,
        action: () => {
          this.doConsent(policyVersion);
        }
      }
    });
  }

  private async doConsent(policyVersion: string): Promise<void> {
    this.busy = true;
    try {
      await BeatSyncApi.putConsent(true, policyVersion);
      await this.store.setSyncConsented(true, policyVersion);
      await BeatSync.backfillOnce();
      BeatSync.scheduleNow();
      this.onToast('云同步已开启，正在重试查询');
      await this.rerunLast();
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  /** ==================== 查询（DAT-01~07） ==================== */

  private async rerunLast(): Promise<void> {
    if (this.lastQuery === 1) {
      await this.q1Settings();
    } else if (this.lastQuery === 2) {
      await this.q2Records();
    } else if (this.lastQuery === 3) {
      await this.q3Record();
    } else if (this.lastQuery === 4) {
      await this.q4Goals();
    } else if (this.lastQuery === 5) {
      await this.q5Schedules();
    } else if (this.lastQuery === 6) {
      await this.q6Payrolls();
    } else if (this.lastQuery === 7) {
      await this.q7Notifications();
    }
  }

  /** DAT-01 云端设置（data=null 按“云端无设置”处理，不报错） */
  private async q1Settings(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.lastQuery = 1;
    try {
      const s = await BeatDataApi.getSettings();
      if (s === null) {
        this.onToast('云端无设置');
        this.setResult('云端无设置（data=null，按“云端无设置”处理）', 'ok');
        return;
      }
      let txt: string = '云端设置：version=' + s.version + '，updatedAt=' + s.updatedAt;
      txt += '\npayRule：payMode=' + s.payRule.payMode + '，baseRateCents=' +
        s.payRule.baseRateCents + '，overtimeThresholdMinutes=' + s.payRule.overtimeThresholdMinutes;
      txt += '\ncustomRates：' + (s.payRule.customRates === null
        ? 'null' : JSON.stringify(s.payRule.customRates));
      txt += '\nswitches：日历=' + s.switches.calendarEnabled + '，月汇总=' +
        s.switches.monthlySummaryEnabled + '，奖励弹窗=' + s.switches.rewardPopupEnabled;
      txt += '\ntimerReminderMinutes=' + s.timerReminderMinutes +
        '，motivationSource=' + s.motivationSource +
        '，自定义激励词 ' + s.customMotivations.length + ' 条';
      txt += '\nonboarded=' + s.onboarded + '，toolsOrder ' + s.toolsOrder.length +
        ' 项，toolsHidden ' + s.toolsHidden.length + ' 项，fieldUpdatedAt ' +
        Object.keys(s.fieldUpdatedAt).length + ' 键';
      this.setResult(txt, 'ok');
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  /** DAT-02 分页工时记录 */
  private async q2Records(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.lastQuery = 2;
    try {
      const q: BeatDataWorkRecordQuery = new BeatDataWorkRecordQuery();
      q.page = this.toInt(this.pageStr, 1);
      q.size = this.toInt(this.sizeStr, 20);
      q.dateFrom = this.dateFrom.trim();
      q.dateTo = this.dateTo.trim();
      q.tags = this.parseTags(this.tagInput);
      q.shift = this.shift;
      q.keyword = this.keyword.trim();
      q.includeDeleted = this.includeDeleted;
      q.sortField = this.sortField;
      q.sortDir = this.sortDesc ? 'desc' : 'asc';
      const p: BeatDataPage<BeatSyncServerRecord> = await BeatDataApi.getWorkRecords(q);
      this.lastHasNext = p.hasNext;
      let txt: string = '工时记录：共 ' + p.total + ' 条，本页 ' + p.items.length +
        ' 条（page=' + p.page + '，size=' + p.size + '，hasNext=' + p.hasNext + '）';
      const max: number = p.items.length < 5 ? p.items.length : 5;
      for (let i: number = 0; i < max; i++) {
        txt += '\n' + this.fmtRecordLine(p.items[i], i);
      }
      if (p.items.length > 5) {
        txt += '\n… 其余 ' + (p.items.length - 5) + ' 条略';
      }
      this.setResult(txt, 'ok');
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  private fmtRecordLine(r: BeatSyncServerRecord, idx: number): string {
    const tomb: string = r.deleted ? '（已删除）' : '';
    const shiftTxt: string = r.shift === null || r.shift.length === 0 ? '' : '/' + this.shiftLabel(r.shift);
    return (idx + 1) + '. ' + tomb + r.workDate + ' ' + BeatFmt.fmtHours(r.durationMs) + ' ' +
      BeatFmt.money(r.totalEarnCents / 100) + ' [' + r.source + shiftTxt +
      '] 分段 ' + r.segments.length + ' 段';
  }

  /** DAT-03 单条工时记录（30002 → 云端没有这条记录） */
  private async q3Record(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.lastQuery = 3;
    try {
      const r: BeatSyncServerRecord = await BeatDataApi.getWorkRecord(this.recordId.trim());
      let txt: string = '工时记录 ' + r.id + (r.deleted ? '（已删除）' : '') + '：' +
        r.workDate + ' ' + BeatFmt.fmtHours(r.durationMs) + ' ' + BeatFmt.money(r.totalEarnCents / 100);
      txt += '\nversion=' + r.version + '，updatedAt=' + r.updatedAt +
        '，source=' + r.source + '，tags=' + JSON.stringify(r.tags);
      txt += '\nruleSnapshot：payMode=' + r.ruleSnapshot.payMode + '，baseRateCents=' +
        r.ruleSnapshot.baseRateCents + '，overtimeThresholdMinutes=' + r.ruleSnapshot.overtimeThresholdMinutes;
      txt += '\n分段 ' + r.segments.length + ' 段：';
      const max: number = r.segments.length < 5 ? r.segments.length : 5;
      for (let i: number = 0; i < max; i++) {
        const seg: BeatSyncWorkSegment = r.segments[i];
        txt += '\n  段' + seg.segmentNo + '：' + BeatFmt.fmtDuration(seg.durationMs) + ' ' +
          BeatFmt.money(seg.earnCents / 100);
      }
      this.setResult(txt, 'ok');
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  /** DAT-04 分页存钱目标 */
  private async q4Goals(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.lastQuery = 4;
    try {
      const p: BeatDataPage<BeatSyncServerGoal> = await BeatDataApi.getGoals(
        this.toInt(this.pageStr, 1), this.toInt(this.sizeStr, 20), this.includeDeleted);
      this.lastHasNext = p.hasNext;
      let txt: string = '存钱目标：共 ' + p.total + ' 条，本页 ' + p.items.length +
        ' 条（page=' + p.page + '，size=' + p.size + '，hasNext=' + p.hasNext + '）';
      const max: number = p.items.length < 5 ? p.items.length : 5;
      for (let i: number = 0; i < max; i++) {
        const g: BeatSyncServerGoal = p.items[i];
        txt += '\n' + (i + 1) + '. ' + (g.deleted ? '（已删除）' : '') + g.name + ' 目标 ' +
          BeatFmt.money(g.targetAmountCents / 100) +
          (g.achievedAt === null ? '，未达成' : '，已达成') +
          (g.targetDate === null ? '' : '，截止 ' + g.targetDate);
      }
      this.setResult(txt, 'ok');
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  /** DAT-05 日期范围排班（两者必填、≤366 天；本地预检不通过请求不发出） */
  private async q5Schedules(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.lastQuery = 5;
    try {
      const list: BeatSyncServerSchedule[] = await BeatDataApi.getSchedules(
        this.dateFrom.trim(), this.dateTo.trim());
      let txt: string = '排班：' + this.dateFrom.trim() + ' ~ ' + this.dateTo.trim() +
        ' 共 ' + list.length + ' 天';
      const max: number = list.length < 8 ? list.length : 8;
      for (let i: number = 0; i < max; i++) {
        const s: BeatSyncServerSchedule = list[i];
        txt += '\n' + (s.deleted ? '（已删除）' : '') + s.date + '：' + this.shiftLabel(s.shift);
      }
      if (list.length > 8) {
        txt += '\n… 其余 ' + (list.length - 8) + ' 天略';
      }
      this.setResult(txt, 'ok');
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  /** DAT-06 分页薪资台账（默认 payMonth,desc） */
  private async q6Payrolls(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.lastQuery = 6;
    try {
      const q: BeatDataPayrollQuery = new BeatDataPayrollQuery();
      q.page = this.toInt(this.pageStr, 1);
      q.size = this.toInt(this.sizeStr, 20);
      q.monthFrom = this.monthFrom.trim();
      q.monthTo = this.monthTo.trim();
      q.received = this.receivedSel === 0 ? null : this.receivedSel === 1;
      const p: BeatDataPage<BeatSyncServerPayroll> = await BeatDataApi.getPayrolls(q);
      this.lastHasNext = p.hasNext;
      let txt: string = '薪资台账：共 ' + p.total + ' 条，本页 ' + p.items.length +
        ' 条（page=' + p.page + '，size=' + p.size + '，hasNext=' + p.hasNext + '，排序 payMonth,' +
        (this.sortDesc ? 'desc' : 'asc') + '）';
      const max: number = p.items.length < 5 ? p.items.length : 5;
      for (let i: number = 0; i < max; i++) {
        const it: BeatSyncServerPayroll = p.items[i];
        txt += '\n' + (i + 1) + '. ' + (it.deleted ? '（已删除）' : '') + it.payMonth + '：' +
          BeatFmt.money(it.grossCents / 100) + ' / 实发 ' + BeatFmt.money(it.netCents / 100) +
          (it.received ? '，已到账' : '，未到账');
      }
      this.setResult(txt, 'ok');
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  /** DAT-07 分页通知（已读状态修改仍走同步 Push） */
  private async q7Notifications(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.lastQuery = 7;
    try {
      const p: BeatDataPage<BeatSyncServerNotification> = await BeatDataApi.getNotifications(
        this.toInt(this.pageStr, 1), this.toInt(this.sizeStr, 20),
        this.readSel === 0 ? null : this.readSel === 1);
      this.lastHasNext = p.hasNext;
      let txt: string = '通知：共 ' + p.total + ' 条，本页 ' + p.items.length +
        ' 条（page=' + p.page + '，size=' + p.size + '，hasNext=' + p.hasNext + '）';
      const max: number = p.items.length < 5 ? p.items.length : 5;
      for (let i: number = 0; i < max; i++) {
        const it: BeatSyncServerNotification = p.items[i];
        txt += '\n' + (i + 1) + '. ' + (it.deleted ? '（已删除）' : '') + '[' + it.type + '] ' +
          it.title + (it.read ? '（已读）' : '（未读）');
      }
      this.setResult(txt, 'ok');
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = false;
    }
  }

  /** 上一页/下一页（复用最近一次分页查询；hasNext=false 时不向下翻） */
  private async pageStep(delta: number): Promise<void> {
    if (this.busy) {
      return;
    }
    const paged: boolean = this.lastQuery === 2 || this.lastQuery === 4 ||
      this.lastQuery === 6 || this.lastQuery === 7;
    if (this.lastQuery === 0 || !paged) {
      this.onToast('请先执行一次分页查询（工时/目标/台账/通知）');
      return;
    }
    const cur: number = this.toInt(this.pageStr, 1);
    const next: number = cur + delta;
    if (next < 1) {
      this.onToast('已是第一页');
      return;
    }
    if (delta > 0 && !this.lastHasNext) {
      this.onToast('没有下一页了（hasNext=false）');
      return;
    }
    this.pageStr = String(next);
    await this.rerunLast();
  }

  /** ==================== UI ==================== */

  @Builder
  numInput(label: string, value: string, onChange: (v: string) => void) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
      TextInput({ text: value })
        .height(36)
        .fontSize(13)
        .fontColor(BeatTheme.TEXT)
        .placeholderColor(BeatTheme.TEXT2)
        .backgroundColor(BeatTheme.BG)
        .borderRadius(10)
        .padding({ left: 10, right: 10 })
        .type(InputType.Number)
        .onChange((v: string) => {
          onChange(v);
        })
    }
    .layoutWeight(1)
  }

  @Builder
  inputRow(label: string, value: string, placeholder: string, onChange: (v: string) => void) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .width(64)
      TextInput({ text: value, placeholder: placeholder })
        .layoutWeight(1)
        .height(36)
        .fontSize(13)
        .fontColor(BeatTheme.TEXT)
        .placeholderColor(BeatTheme.TEXT2)
        .placeholderFont({ size: 11 })
        .backgroundColor(BeatTheme.BG)
        .borderRadius(10)
        .padding({ left: 10, right: 10 })
        .onChange((v: string) => {
          onChange(v);
        })
    }
    .width('100%')
  }

  @Builder
  chipLabel(text: string) {
    Text(text)
      .fontSize(11)
      .fontColor(BeatTheme.TEXT2)
      .width('100%')
  }

  @Builder
  queryBtn(label: string, onTap: () => void) {
    Button(label)
      .layoutWeight(1)
      .height(36)
      .fontSize(13)
      .fontColor('#FFFFFF')
      .backgroundColor(BeatTheme.PRIMARY)
      .borderRadius(18)
      .enabled(!this.busy)
      .onClick(() => {
        onTap();
      })
  }

  @Builder
  paramsCard() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        this.numInput('page（页码）', this.pageStr, (v: string) => {
          this.pageStr = v;
        })
        this.numInput('size（每页 ≤100）', this.sizeStr, (v: string) => {
          this.sizeStr = v;
        })
      }
      .width('100%')

      Row({ space: 8 }) {
        Text('含墓碑 includeDeleted')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.includeDeleted })
          .selectedColor(BeatTheme.PRIMARY)
          .switchPointColor(BeatTheme.SWITCH_POINT)
          .onChange((on: boolean) => {
            this.includeDeleted = on;
          })
      }
      .width('100%')

      Divider().color(BeatTheme.BORDER)

      this.inputRow('日期范围', this.dateFrom, 'dateFrom YYYY-MM-DD', (v: string) => {
        this.dateFrom = v;
      })
      this.inputRow('（含）', this.dateTo, 'dateTo YYYY-MM-DD', (v: string) => {
        this.dateTo = v;
      })
      this.inputRow('标签 tag', this.tagInput, '精确匹配，逗号分隔多个（OR）', (v: string) => {
        this.tagInput = v;
      })
      this.inputRow('关键字 q', this.keyword, '备注/标签/日期', (v: string) => {
        this.keyword = v;
      })
      this.inputRow('recordId', this.recordId, '单条工时记录 ID（DAT-03）', (v: string) => {
        this.recordId = v;
      })
      this.inputRow('月份范围', this.monthFrom, 'monthFrom YYYY-MM', (v: string) => {
        this.monthFrom = v;
      })
      this.inputRow('（台账）', this.monthTo, 'monthTo YYYY-MM', (v: string) => {
        this.monthTo = v;
      })

      Column({ space: 6 }) {
        this.chipLabel('班次 shift（工时记录）')
        Row({ space: 8 }) {
          DbgChip({ label: '不限', active: this.shift.length === 0, onPick: () => {
            this.shift = '';
          } })
          DbgChip({ label: '早班', active: this.shift === 'MORNING', onPick: () => {
            this.shift = 'MORNING';
          } })
          DbgChip({ label: '中班', active: this.shift === 'MIDDLE', onPick: () => {
            this.shift = 'MIDDLE';
          } })
          DbgChip({ label: '夜班', active: this.shift === 'NIGHT', onPick: () => {
            this.shift = 'NIGHT';
          } })
          DbgChip({ label: '休息', active: this.shift === 'REST', onPick: () => {
            this.shift = 'REST';
          } })
        }
      }
      .width('100%')

      Column({ space: 6 }) {
        this.chipLabel('工时排序字段（默认 workDate）')
        Row({ space: 8 }) {
          DbgChip({ label: '日期', active: this.sortField === 'workDate', onPick: () => {
            this.sortField = 'workDate';
          } })
          DbgChip({ label: '开始时间', active: this.sortField === 'startAt', onPick: () => {
            this.sortField = 'startAt';
          } })
          DbgChip({ label: '金额', active: this.sortField === 'totalEarnCents', onPick: () => {
            this.sortField = 'totalEarnCents';
          } })
          DbgChip({ label: '更新时间', active: this.sortField === 'updatedAt', onPick: () => {
            this.sortField = 'updatedAt';
          } })
          DbgChip({ label: this.sortDesc ? '降序' : '升序', active: true, onPick: () => {
            this.sortDesc = !this.sortDesc;
          } })
        }
      }
      .width('100%')

      Column({ space: 6 }) {
        this.chipLabel('台账到账筛选（默认 payMonth,desc）')
        Row({ space: 8 }) {
          DbgChip({ label: '不限', active: this.receivedSel === 0, onPick: () => {
            this.receivedSel = 0;
          } })
          DbgChip({ label: '已到账', active: this.receivedSel === 1, onPick: () => {
            this.receivedSel = 1;
          } })
          DbgChip({ label: '未到账', active: this.receivedSel === 2, onPick: () => {
            this.receivedSel = 2;
          } })
        }
      }
      .width('100%')

      Column({ space: 6 }) {
        this.chipLabel('通知已读筛选')
        Row({ space: 8 }) {
          DbgChip({ label: '不限', active: this.readSel === 0, onPick: () => {
            this.readSel = 0;
          } })
          DbgChip({ label: '已读', active: this.readSel === 1, onPick: () => {
            this.readSel = 1;
          } })
          DbgChip({ label: '未读', active: this.readSel === 2, onPick: () => {
            this.readSel = 2;
          } })
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(12)
    .backgroundColor(BeatTheme.BG)
    .borderRadius(14)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  buttonsCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        this.queryBtn('① 设置 DAT-01', () => {
          this.q1Settings();
        })
        this.queryBtn('② 工时 DAT-02', () => {
          this.q2Records();
        })
      }
      .width('100%')
      Row({ space: 8 }) {
        this.queryBtn('③ 单条 DAT-03', () => {
          this.q3Record();
        })
        this.queryBtn('④ 目标 DAT-04', () => {
          this.q4Goals();
        })
      }
      .width('100%')
      Row({ space: 8 }) {
        this.queryBtn('⑤ 排班 DAT-05', () => {
          this.q5Schedules();
        })
        this.queryBtn('⑥ 台账 DAT-06', () => {
          this.q6Payrolls();
        })
      }
      .width('100%')
      Row({ space: 8 }) {
        this.queryBtn('⑦ 通知 DAT-07', () => {
          this.q7Notifications();
        })
      }
      .width('100%')
      Row({ space: 8 }) {
        Button('上一页')
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .fontColor(BeatTheme.TEXT)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(17)
          .enabled(!this.busy)
          .onClick(() => {
            this.pageStep(-1);
          })
        Button('下一页')
          .layoutWeight(1)
          .height(34)
          .fontSize(13)
          .fontColor(BeatTheme.TEXT)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(17)
          .enabled(!this.busy)
          .onClick(() => {
            this.pageStep(1);
          })
      }
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  resultCard() {
    Column({ space: 8 }) {
      Row() {
        Text('查询结果')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
        Blank()
        if (this.busy) {
          Text('查询中…')
            .fontSize(11)
            .fontColor(BeatTheme.PRIMARY)
        }
      }
      .width('100%')
      Scroll() {
        Row({ space: 6 }) {
          if (this.resultIcon === 'ok') {
            Image($r('app.media.ic_emoji_success'))
              .width(14)
              .height(14)
              .margin({ top: 2 })
          } else if (this.resultIcon === 'error') {
            Image($r('app.media.ic_emoji_error'))
              .width(14)
              .height(14)
              .margin({ top: 2 })
          } else if (this.resultIcon === 'warn') {
            Image($r('app.media.ic_emoji_warn'))
              .width(14)
              .height(14)
              .margin({ top: 2 })
          }
          Text(this.resultText)
            .fontSize(12)
            .fontColor(BeatTheme.TEXT)
            .lineHeight(19)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      }
      .constraintSize({ maxHeight: 300 })
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .align(Alignment.Top)
    }
    .width('100%')
    .padding(12)
    .backgroundColor(BeatTheme.BG)
    .borderRadius(14)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text('只读查询云端数据（DAT-01~07），不修改本地数据；写入仍走云同步 Push。网络失败可直接重试。')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .width('100%')
        this.paramsCard()
        this.buttonsCard()
        this.resultCard()
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: this.safeBottom + 30 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(BeatTheme.CARD)
  }
}
