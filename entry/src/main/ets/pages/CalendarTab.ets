/**
 * 日历排班页：月/周视图 + 班次设置 + 当日记录详情（编辑/标签/复制/删除）+ 关键字搜索
 * 节假日（红）/ 周末（橙）/ 调休补班（“班”标）/ 今日/选中/有记录样式
 */
import { BeatStore } from '../data/BeatStore';
import { BeatPayCalc } from '../service/BeatPayCalc';
import { BeatHoliday } from '../service/BeatHoliday';
import { BeatHolidayService } from '../service/BeatHolidayService';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatBreakpoint } from '../utils/BeatBreakpoint';
import { BeatCalCell, BeatWorkRecord, BeatLap, BeatSyncFailInfo } from '../model/BeatModels';
import { BeatSyncError } from '../utils/BeatSyncError';

class BeatShiftInfo {
  key: string = '';
  label: string = '';
  short: string = '';

  constructor(key: string, label: string, short: string) {
    this.key = key;
    this.label = label;
    this.short = short;
  }
}

class BeatSearchHit {
  ymd: string = '';
  rec: BeatWorkRecord = new BeatWorkRecord('', 0, 0, 0, 0, [], '', [], '');
}

@Component
export struct CalendarTab {
  onToast: (msg: string) => void = (msg: string) => {};

  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  /** 深色生效值：翻转时通过 if/else 分支销毁重建，重新读取 BeatTheme 调色板 */
  @StorageLink('beatDark') darkTheme: boolean = false;
  /** 窗口宽度断点：折叠屏展开态（md/lg）日历 + 当日详情双栏布局 */
  @StorageLink('beatBp') beatBp: number = 0;
  /** 底部导航条安全区高度（vp）：底部内容/弹层需向上避让，避免被导航条遮挡 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State mode: string = 'month'; // month | week
  @State calYear: number = 2026;
  @State calMonth: number = 0;
  @State anchorYmd: string = '';
  @State selectedYmd: string = '';
  @State labelStr: string = '';
  @State cellRows: BeatCalCell[][] = [];
  @State selRecords: BeatWorkRecord[] = [];
  /** 选中日期的班次（状态镜像：点击班次标签后高亮实时刷新） */
  @State selShift: string = '';
  @State searchQ: string = '';
  @State hits: BeatSearchHit[] = [];
  @State sheetShow: boolean = false;
  @State sheetMode: string = 'edit'; // edit | tag | copy

  // 编辑
  @State editYmd: string = '';
  @State editId: string = '';
  @State editStart: string = '09:00';
  @State editEnd: string = '18:00';
  @State editShift: string = '';
  @State editTags: string = '';
  @State editNote: string = '';
  // 标签
  @State tagTags: string = '';
  // 复制
  @State copySrcYmd: string = '';
  @State copyTargetYmd: string = '';
  @State copyStartHHMM: string = '09:00';

  private store: BeatStore = BeatStore.getInstance();
  private shifts: BeatShiftInfo[] = [
    new BeatShiftInfo('day', '早班', '早'),
    new BeatShiftInfo('mid', '中班', '中'),
    new BeatShiftInfo('night', '夜班', '夜'),
    new BeatShiftInfo('rest', '休息', '休')
  ];

  aboutToAppear(): void {
    const now: Date = new Date();
    this.calYear = now.getFullYear();
    this.calMonth = now.getMonth();
    this.selectedYmd = BeatFmt.todayYmd();
    this.anchorYmd = BeatFmt.fmtYmd(CalendarTab.mondayOf(now));
    this.buildCells();
    this.refreshDetail();
  }

  onVersionChange(): void {
    this.buildCells();
    this.refreshDetail();
    this.computeHits();
  }

  private static mondayOf(d: Date): Date {
    const x: Date = new Date(d.getFullYear(), d.getMonth(), d.getDate());
    const w: number = (x.getDay() + 6) % 7;
    x.setDate(x.getDate() - w);
    return x;
  }

  private shiftPeriod(dir: number): void {
    if (this.mode === 'month') {
      let m: number = this.calMonth + dir;
      let y: number = this.calYear;
      if (m < 0) {
        m = 11;
        y--;
      }
      if (m > 11) {
        m = 0;
        y++;
      }
      this.calMonth = m;
      this.calYear = y;
    } else {
      const a: Date = BeatFmt.parseYmd(this.anchorYmd);
      this.anchorYmd = BeatFmt.fmtYmd(new Date(a.getFullYear(), a.getMonth(), a.getDate() + dir * 7));
    }
    this.buildCells();
  }

  private setMode(m: string): void {
    this.mode = m;
    this.buildCells();
  }

  private buildCells(): void {
    const cells: BeatCalCell[] = [];
    const todayYmd: string = BeatFmt.todayYmd();
    if (this.mode === 'month') {
      this.labelStr = this.calYear + '年' + (this.calMonth + 1) + '月';
      const first: Date = new Date(this.calYear, this.calMonth, 1);
      const start: Date = new Date(this.calYear, this.calMonth, 1 - first.getDay());
      for (let i = 0; i < 42; i++) {
        const d: Date = new Date(start.getFullYear(), start.getMonth(), start.getDate() + i);
        cells.push(this.makeCell(d, todayYmd, d.getMonth() === this.calMonth));
      }
    } else {
      const mon: Date = BeatFmt.parseYmd(this.anchorYmd);
      this.labelStr = '本周 ' + BeatFmt.pad2(mon.getMonth() + 1) + '/' + BeatFmt.pad2(mon.getDate()) + ' 起';
      for (let i = 0; i < 7; i++) {
        const d: Date = new Date(mon.getFullYear(), mon.getMonth(), mon.getDate() + i);
        cells.push(this.makeCell(d, todayYmd, true));
      }
    }
    const rows: BeatCalCell[][] = [];
    for (let i = 0; i < cells.length; i += 7) {
      const row: BeatCalCell[] = [];
      for (let j = i; j < i + 7 && j < cells.length; j++) {
        row.push(cells[j]);
      }
      rows.push(row);
    }
    this.cellRows = rows;
    // 节假日数据按需确保（API-CFG-01）：取首/末格子年份（月视图 42 格含跨年边界格子）
    // 去重后 fire-and-forget 加载，不阻塞渲染；合并有变化时经 bumpVersion → @Watch 重建格子自动刷新
    this.ensureHolidayYears(cells);
  }

  /** 日历可见年份节假日数据后台加载（含 12 月/1 月跨年边界；失败静默沿用内置数据） */
  private ensureHolidayYears(cells: BeatCalCell[]): void {
    if (cells.length === 0) {
      return;
    }
    const firstYear: number = Number(cells[0].ymd.substring(0, 4));
    const lastYear: number = Number(cells[cells.length - 1].ymd.substring(0, 4));
    const years: number[] = [];
    years.push(firstYear);
    if (lastYear !== firstYear) {
      years.push(lastYear);
    }
    BeatHolidayService.ensureYears(years).catch((): void => {
      // 恒不拒绝；此处防御性兜底，失败静默
    });
  }

  private makeCell(d: Date, todayYmd: string, inMonth: boolean): BeatCalCell {
    const ymd: string = BeatFmt.fmtYmd(d);
    const cell: BeatCalCell = new BeatCalCell();
    cell.ymd = ymd;
    cell.dayNum = d.getDate();
    cell.inMonth = inMonth || this.mode === 'week';
    cell.isHoliday = BeatHoliday.isHoliday(ymd);
    cell.isWeekend = BeatHoliday.isWeekend(ymd);
    cell.isMakeup = BeatHoliday.isMakeupWorkday(ymd);
    cell.isToday = ymd === todayYmd;
    cell.hasRecord = this.store.recordsOf(ymd).length > 0;
    cell.shift = this.store.getShift(ymd);
    return cell;
  }

  private selectDate(ymd: string): void {
    this.selectedYmd = ymd;
    this.refreshDetail();
  }

  private refreshDetail(): void {
    this.selRecords = this.store.recordsOf(this.selectedYmd);
    this.selShift = this.store.getShift(this.selectedYmd);
  }

  /** 日历行 key：包含各格班次，班次变化时行重建，格内班次角标实时刷新 */
  private rowKey(row: BeatCalCell[], ri: number): string {
    let k: string = ri.toString();
    row.forEach((c: BeatCalCell) => {
      k += '-' + c.ymd + c.shift;
    });
    return k;
  }

  private shiftShort(key: string): string {
    let out: string = '';
    this.shifts.forEach((s: BeatShiftInfo) => {
      if (s.key === key) {
        out = s.short;
      }
    });
    return out;
  }

  private shiftLabel(key: string): string {
    let out: string = '';
    this.shifts.forEach((s: BeatShiftInfo) => {
      if (s.key === key) {
        out = s.label;
      }
    });
    return out;
  }

  /** 记录的云同步失败提示行：原因 + 修正建议（无失败返回 ''，recordCard 红字标注用） */
  private syncFailLine(recordId: string): string {
    const fail: BeatSyncFailInfo | null = this.store.syncFailOf(recordId);
    if (fail === null) {
      return '';
    }
    return BeatSyncError.summary(fail.errorCode, fail.errorMessage) +
      '，' + BeatSyncError.advice(fail.errorCode);
  }

  private async saveShift(shift: string): Promise<void> {
    await this.store.setShift(this.selectedYmd, shift);
    // 立即同步选中日班次与日历格（不等 @Watch 版本号回调，保证高亮实时刷新）
    this.selShift = this.store.getShift(this.selectedYmd);
    this.buildCells();
    this.onToast(shift.length > 0 ? '已设为' + this.shiftLabel(shift) : '已清除班次');
  }

  private computeHits(): void {
    const q: string = this.searchQ.trim().toLowerCase();
    const out: BeatSearchHit[] = [];
    if (q.length > 0) {
      const ymds: string[] = [];
      this.store.records.forEach((list: BeatWorkRecord[], ymd: string) => {
        ymds.push(ymd);
      });
      ymds.sort();
      ymds.forEach((ymd: string) => {
        this.store.recordsOf(ymd).forEach((r: BeatWorkRecord) => {
          let match: boolean = ymd.toLowerCase().indexOf(q) >= 0;
          if (!match) {
            const shiftLabel: string = this.shiftLabel(r.shift);
            const hay: string = (r.note + ' ' + shiftLabel + ' ' + r.tags.join(' ')).toLowerCase();
            match = hay.indexOf(q) >= 0;
          }
          if (match) {
            const hit: BeatSearchHit = new BeatSearchHit();
            hit.ymd = ymd;
            hit.rec = r;
            out.push(hit);
          }
        });
      });
    }
    this.hits = out;
  }

  private openEdit(ymd: string, rec: BeatWorkRecord): void {
    this.editYmd = ymd;
    this.editId = rec.id;
    this.editStart = BeatFmt.fmtClock(rec.start);
    this.editEnd = BeatFmt.fmtClock(rec.end);
    this.editShift = rec.shift;
    this.editTags = rec.tags.join(', ');
    this.editNote = rec.note;
    this.sheetMode = 'edit';
    this.sheetShow = true;
  }

  private openTag(ymd: string, rec: BeatWorkRecord): void {
    this.editYmd = ymd;
    this.editId = rec.id;
    this.tagTags = rec.tags.join(', ');
    this.sheetMode = 'tag';
    this.sheetShow = true;
  }

  /** REC-006：手动补录工时（不经计时，来源 MANUAL） */
  private openAdd(): void {
    this.editYmd = this.selectedYmd;
    this.editId = '';
    this.editStart = '09:00';
    this.editEnd = '18:00';
    this.editShift = this.selShift;
    this.editTags = '';
    this.editNote = '';
    this.sheetMode = 'add';
    this.sheetShow = true;
  }

  private async saveAdd(): Promise<void> {
    const base: Date = BeatFmt.parseYmd(this.editYmd);
    const startTs: number = this.parseHHMM(this.editStart, base);
    const endTs: number = this.parseHHMM(this.editEnd, base);
    const dur: number = endTs - startTs;
    if (dur <= 0) {
      this.onToast('结束时间需晚于开始时间');
      return;
    }
    if (endTs > Date.now()) {
      this.onToast('结束时间不能晚于当前时间');
      return;
    }
    const sp = BeatPayCalc.splitEarn(this.store.settings, this.editYmd,
      this.store.recordsH(this.editYmd), dur);
    const laps: BeatLap[] = [new BeatLap(dur, sp.normalRate, sp.totalEarn)];
    const rec: BeatWorkRecord = new BeatWorkRecord(this.store.nextId(), startTs, endTs, dur,
      sp.totalEarn, laps, this.editShift, this.splitTags(this.editTags), this.editNote.trim());
    await this.store.addRecord(this.editYmd, rec, 'MANUAL');
    this.sheetShow = false;
    this.onToast('记录已添加');
  }

  private openCopy(srcYmd: string): void {
    this.copySrcYmd = srcYmd;
    this.copyTargetYmd = BeatFmt.fmtYmd(new Date(Date.now() + 86400000));
    this.copyStartHHMM = '09:00';
    this.sheetMode = 'copy';
    this.sheetShow = true;
  }

  private findRecord(): BeatWorkRecord | null {
    const list: BeatWorkRecord[] = this.store.recordsOf(this.editYmd);
    let found: BeatWorkRecord | null = null;
    list.forEach((r: BeatWorkRecord) => {
      if (r.id === this.editId) {
        found = r;
      }
    });
    return found;
  }

  private parseHHMM(hhmm: string, base: Date): number {
    const parts: string[] = hhmm.split(':');
    const h: number = parts.length > 0 ? Number(parts[0]) : 0;
    const m: number = parts.length > 1 ? Number(parts[1]) : 0;
    return new Date(base.getFullYear(), base.getMonth(), base.getDate(), h, m, 0, 0).getTime();
  }

  private async saveEdit(): Promise<void> {
    const rec: BeatWorkRecord | null = this.findRecord();
    if (rec === null) {
      this.sheetShow = false;
      return;
    }
    const base: Date = BeatFmt.parseYmd(this.editYmd);
    const startTs: number = this.parseHHMM(this.editStart, base);
    const endTs: number = this.parseHHMM(this.editEnd, base);
    const dur: number = endTs - startTs;
    if (dur <= 0) {
      this.onToast('结束时间需晚于开始时间');
      return;
    }
    // 服务端校验结束时间不得晚于服务端时间（+5 分钟容差，50004）：入口拦截未来时间
    if (endTs > Date.now()) {
      this.onToast('结束时间不能晚于当前时间');
      return;
    }
    const existingH: number = this.store.recordsH(this.editYmd) - BeatFmt.hourOf(rec.duration);
    const sp = BeatPayCalc.splitEarn(this.store.settings, this.editYmd, existingH, dur);
    const timesChanged: boolean = startTs !== rec.start || endTs !== rec.end;
    rec.start = startTs;
    rec.end = endTs;
    rec.duration = dur;
    rec.totalEarn = sp.totalEarn;
    if (timesChanged) {
      // 起止时间被修改：原分段结构失效，重新生成为单一分段并重算 durationMs 与金额
      // （updateRecord 会将完整新内容入同步队列）
      const laps: BeatLap[] = [new BeatLap(dur, sp.normalRate, sp.totalEarn)];
      rec.laps = laps;
    }
    rec.shift = this.editShift;
    rec.tags = this.splitTags(this.editTags);
    rec.note = this.editNote.trim();
    await this.store.updateRecord(this.editYmd, rec);
    this.sheetShow = false;
    this.onToast('记录已更新');
  }

  private async saveTags(): Promise<void> {
    const rec: BeatWorkRecord | null = this.findRecord();
    if (rec !== null) {
      rec.tags = this.splitTags(this.tagTags);
      await this.store.updateRecord(this.editYmd, rec);
      this.onToast('标签已保存');
    }
    this.sheetShow = false;
  }

  private splitTags(raw: string): string[] {
    const out: string[] = [];
    const parts: string[] = raw.split(/[,，、]/);
    parts.forEach((s: string) => {
      const t: string = s.trim();
      if (t.length > 0) {
        out.push(t);
      }
    });
    return out;
  }

  private async doCopy(): Promise<void> {
    if (this.copyTargetYmd.length === 0) {
      this.onToast('请选择目标日期');
      return;
    }
    const src: BeatWorkRecord[] = this.store.recordsOf(this.copySrcYmd);
    if (src.length === 0) {
      this.onToast('源日期无记录');
      return;
    }
    const base: Date = BeatFmt.parseYmd(this.copyTargetYmd);
    const startTs: number = this.parseHHMM(this.copyStartHHMM, base);
    await this.store.copyDayTo(this.copySrcYmd, this.copyTargetYmd, startTs);
    this.sheetShow = false;
    this.onToast('已复制到 ' + this.copyTargetYmd);
  }

  private confirmDelete(ymd: string, id: string): void {
    AlertDialog.show({
      title: '删除该记录',
      message: '删除后不可恢复，确认删除这条工时记录？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: BeatTheme.RED,
        action: () => {
          this.doDelete(ymd, id);
        }
      }
    });
  }

  private async doDelete(ymd: string, id: string): Promise<void> {
    await this.store.deleteRecord(ymd, id);
    this.onToast('记录已删除');
  }

  private pickTime(isStart: boolean): void {
    const parts: string[] = (isStart ? this.editStart : this.editEnd).split(':');
    // 顶部标题展示的是 selected 的日期：用记录所属日期，避免显示无意义的假日期
    const base: Date = this.editYmd.length === 10 ? BeatFmt.parseYmd(this.editYmd) : new Date();
    const sel: Date = new Date(base.getFullYear(), base.getMonth(), base.getDate(),
      parts.length > 0 ? Number(parts[0]) : 9, parts.length > 1 ? Number(parts[1]) : 0);
    TimePickerDialog.show({
      selected: sel,
      useMilitaryTime: true,
      onAccept: (value: TimePickerResult) => {
        const hhmm: string = BeatFmt.pad2(value.hour) + ':' + BeatFmt.pad2(value.minute);
        if (isStart) {
          this.editStart = hhmm;
        } else {
          this.editEnd = hhmm;
        }
      }
    });
  }

  private pickCopyTime(): void {
    const parts: string[] = this.copyStartHHMM.split(':');
    // 顶部标题展示的是 selected 的日期：优先用复制目标日期，未选则当天
    const base: Date = this.copyTargetYmd.length === 10 ? BeatFmt.parseYmd(this.copyTargetYmd) : new Date();
    TimePickerDialog.show({
      selected: new Date(base.getFullYear(), base.getMonth(), base.getDate(),
        parts.length > 0 ? Number(parts[0]) : 9, parts.length > 1 ? Number(parts[1]) : 0),
      useMilitaryTime: true,
      onAccept: (value: TimePickerResult) => {
        this.copyStartHHMM = BeatFmt.pad2(value.hour) + ':' + BeatFmt.pad2(value.minute);
      }
    });
  }

  private pickCopyDate(): void {
    DatePickerDialog.show({
      selected: this.copyTargetYmd.length === 10 ? BeatFmt.parseYmd(this.copyTargetYmd) : new Date(),
      onDateAccept: (value: Date) => {
        this.copyTargetYmd = BeatFmt.fmtYmd(value);
      }
    });
  }

  private dayNumColor(cell: BeatCalCell): string {
    if (cell.isHoliday) {
      return BeatTheme.HOLIDAY;
    }
    if (cell.isWeekend) {
      return BeatTheme.WEEKEND;
    }
    if (cell.isToday) {
      return BeatTheme.PRIMARY;
    }
    return cell.inMonth ? BeatTheme.TEXT : '#C0C6D0';
  }

  @Builder
  sheetBuilder() {
    Column({ space: 14 }) {
      if (this.sheetMode === 'edit' || this.sheetMode === 'add') {
        Text((this.sheetMode === 'add' ? '新增记录 ' : '编辑记录 ') + this.editYmd)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Row({ space: 12 }) {
          Column({ space: 6 }) {
            Text('开始时间')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            Button(this.editStart)
              .fontSize(15)
              .fontColor(BeatTheme.TEXT)
              .backgroundColor(BeatTheme.BG)
              .borderRadius(10)
              .height(42)
              .width('100%')
              .onClick(() => {
                this.pickTime(true);
              })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Column({ space: 6 }) {
            Text('结束时间')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            Button(this.editEnd)
              .fontSize(15)
              .fontColor(BeatTheme.TEXT)
              .backgroundColor(BeatTheme.BG)
              .borderRadius(10)
              .height(42)
              .width('100%')
              .onClick(() => {
                this.pickTime(false);
              })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')

        Column({ space: 6 }) {
          Text('班次')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          TextInput({ text: this.editShift, placeholder: '如：早班' })
            .height(42)
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
            .placeholderColor(BeatTheme.TEXT2)
            .caretColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.BG)
            .onChange((v: string) => {
              this.editShift = v;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Column({ space: 6 }) {
          Text('标签（逗号分隔）')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          TextInput({ text: this.editTags, placeholder: '如：加班, 外勤' })
            .height(42)
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
            .placeholderColor(BeatTheme.TEXT2)
            .caretColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.BG)
            .onChange((v: string) => {
              this.editTags = v;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Column({ space: 6 }) {
          Text('备注')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          TextArea({ text: this.editNote, placeholder: '选填' })
            .height(72)
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
            .placeholderColor(BeatTheme.TEXT2)
            .caretColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.BG)
            .onChange((v: string) => {
              this.editNote = v;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Button(this.sheetMode === 'add' ? '添加记录' : '保存修改')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(BeatTheme.PRIMARY)
          .borderRadius(12)
          .onClick(() => {
            if (this.sheetMode === 'add') {
              this.saveAdd();
            } else {
              this.saveEdit();
            }
          })
      } else if (this.sheetMode === 'tag') {
        Text('记录标签')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        TextInput({ text: this.tagTags, placeholder: '多个标签用逗号分隔' })
          .height(44)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
          .placeholderColor(BeatTheme.TEXT2)
          .caretColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.BG)
          .onChange((v: string) => {
            this.tagTags = v;
          })
        Button('保存标签')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(BeatTheme.PRIMARY)
          .borderRadius(12)
          .onClick(() => {
            this.saveTags();
          })
      } else {
        Text('复制到其他日期')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Text('将 ' + this.copySrcYmd + ' 的全部记录复制到目标日期（间隔 1 小时顺延）')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
        Column({ space: 6 }) {
          Text('目标日期')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Button(this.copyTargetYmd.length === 10 ? this.copyTargetYmd : '选择日期')
            .fontSize(15)
            .fontColor(BeatTheme.TEXT)
            .backgroundColor(BeatTheme.BG)
            .borderRadius(10)
            .height(42)
            .width('100%')
            .onClick(() => {
              this.pickCopyDate();
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Column({ space: 6 }) {
          Text('开始时间')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Button(this.copyStartHHMM)
            .fontSize(15)
            .fontColor(BeatTheme.TEXT)
            .backgroundColor(BeatTheme.BG)
            .borderRadius(10)
            .height(42)
            .width('100%')
            .onClick(() => {
              this.pickCopyTime();
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Button('执行复制')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(BeatTheme.PRIMARY)
          .borderRadius(12)
          .onClick(() => {
            this.doCopy();
          })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 12, bottom: this.safeBottom + 36 })
  }

  @Builder
  recordActions(ymd: string, rec: BeatWorkRecord, withCopy: boolean) {
    Row({ space: 8 }) {
      Button('编辑')
        .fontSize(12)
        .height(28)
        .padding({ left: 12, right: 12 })
        .fontColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(14)
        .onClick(() => {
          this.openEdit(ymd, rec);
        })
      Button('标签')
        .fontSize(12)
        .height(28)
        .padding({ left: 12, right: 12 })
        .fontColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(14)
        .onClick(() => {
          this.openTag(ymd, rec);
        })
      if (withCopy) {
        Button('复制到其他日期')
          .fontSize(12)
          .height(28)
          .padding({ left: 12, right: 12 })
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(14)
          .onClick(() => {
            this.openCopy(ymd);
          })
      }
      Button('删除')
        .fontSize(12)
        .height(28)
        .padding({ left: 12, right: 12 })
        .fontColor(BeatTheme.RED)
        .backgroundColor('rgba(239,68,68,0.10)')
        .borderRadius(14)
        .onClick(() => {
          this.confirmDelete(ymd, rec.id);
        })
    }
  }

  @Builder
  recordCard(ymd: string, rec: BeatWorkRecord, withCopy: boolean) {
    Column({ space: 6 }) {
      Row() {
        Text(BeatFmt.fmtClock(rec.start) + ' - ' + BeatFmt.fmtClock(rec.end))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
          .fontFamily('monospace')
        Blank()
        Text(BeatFmt.money(rec.totalEarn))
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.PRIMARY)
      }
      .width('100%')

      Text('时长 ' + BeatFmt.fmtDuration(rec.duration) + ' · ' + rec.laps.length + ' 段' +
        (this.shiftLabel(rec.shift).length > 0 ? ' · ' + this.shiftLabel(rec.shift) : '') +
        (rec.conflictOf.length > 0 ? ' · 冲突副本' : ''))
        .fontSize(12)
        .fontColor(rec.conflictOf.length > 0 ? BeatTheme.RED : BeatTheme.TEXT2)

      if (this.syncFailLine(rec.id).length > 0) {
        Row({ space: 4 }) {
          Image($r('app.media.ic_emoji_warn'))
            .width(12)
            .height(12)
          Text('云同步失败：' + this.syncFailLine(rec.id))
            .fontSize(12)
            .fontColor(BeatTheme.RED)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (rec.tags.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(rec.tags, (t: string) => {
            Text(t)
              .fontSize(11)
              .fontColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.PRIMARY_SOFT)
              .borderRadius(8)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .margin({ right: 6, bottom: 4 })
          }, (t: string) => ymd + '-' + rec.id + '-' + t)
        }
      }

      if (rec.note.length > 0) {
        Text('备注：' + rec.note)
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
      }

      this.recordActions(ymd, rec, withCopy)
    }
    .width('100%')
    .padding(12)
    .backgroundColor(BeatTheme.BG)
    .borderRadius(14)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      if (this.darkTheme) {
        this.pageBody()
      } else {
        this.pageBody()
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.sheetShow, this.sheetBuilder, {
      detents: [SheetSize.FIT_CONTENT],
      dragBar: true,
      showClose: true,
      backgroundColor: this.darkTheme ? BeatTheme.CARD : BeatTheme.CARD
    })
  }
  /** 是否宽屏（md/lg）：日历页双栏布局 */
  private isWide(): boolean {
    return this.beatBp >= 1;
  }

  /** 搜索框（宽屏通栏 / 单列顶部） */
  @Builder
  searchField() {
    TextInput({ placeholder: '搜索备注 / 标签 / 班次 / 日期…', text: this.searchQ })
      .height(40)
      .fontSize(13)
      .fontColor(BeatTheme.TEXT)
      .placeholderColor(BeatTheme.TEXT2)
      .caretColor(BeatTheme.PRIMARY)
      .backgroundColor(BeatTheme.CARD)
      .borderRadius(20)
      .padding({ left: 14, right: 14 })
      .onChange((v: string) => {
        this.searchQ = v;
        this.computeHits();
      })
  }

  /** 日历卡片：月份切换、月/周切换、星期表头与日期格 */
  @Builder
  calendarCard() {
    Column({ space: 10 }) {
      Row() {
        Text('<')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.shiftPeriod(-1);
          })
        Blank()
        Text(this.labelStr)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Text('>')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.shiftPeriod(1);
          })
      }
      .width('100%')

      Row() {
        Row({ space: 6 }) {
          Text('月')
            .fontSize(13)
            .fontColor(this.mode === 'month' ? Color.White : BeatTheme.TEXT2)
            .padding({ left: 14, right: 14, top: 5, bottom: 5 })
            .backgroundColor(this.mode === 'month' ? BeatTheme.PRIMARY : BeatTheme.BG)
            .borderRadius(14)
            .onClick(() => {
              this.setMode('month');
            })
          Text('周')
            .fontSize(13)
            .fontColor(this.mode === 'week' ? Color.White : BeatTheme.TEXT2)
            .padding({ left: 14, right: 14, top: 5, bottom: 5 })
            .backgroundColor(this.mode === 'week' ? BeatTheme.PRIMARY : BeatTheme.BG)
            .borderRadius(14)
            .onClick(() => {
              this.setMode('week');
            })
        }
        Blank()
        Text('红=法定节假日 橙=周末')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
      }
      .width('100%')

      // 星期表头
      Row() {
        ForEach(['日', '一', '二', '三', '四', '五', '六'], (w: string) => {
          Text(w)
            .fontSize(12)
            .fontColor(BeatTheme.TEXT2)
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
        }, (w: string) => w)
      }
      .width('100%')

      ForEach(this.cellRows, (row: BeatCalCell[], ri: number) => {
        Row() {
          ForEach(row, (cell: BeatCalCell) => {
            Column({ space: 1 }) {
              Row({ space: 2 }) {
                Text(cell.dayNum.toString())
                  .fontSize(15)
                  .fontWeight(cell.isToday ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.dayNumColor(cell))
                if (cell.shift.length > 0) {
                  Text(this.shiftShort(cell.shift))
                    .fontSize(9)
                    .fontColor(BeatTheme.PRIMARY)
                    .backgroundColor(BeatTheme.PRIMARY_SOFT)
                    .borderRadius(6)
                    .padding({ left: 3, right: 3, top: 1, bottom: 1 })
                }
              }
              if (cell.isMakeup) {
                Text('班')
                  .fontSize(8)
                  .fontColor(BeatTheme.WARN)
              } else if (cell.hasRecord) {
                Text('·')
                  .fontSize(12)
                  .fontColor(BeatTheme.PRIMARY)
              } else {
                Text(' ')
                  .fontSize(8)
              }
            }
            .layoutWeight(1)
            .height(46)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(cell.ymd === this.selectedYmd ? BeatTheme.PRIMARY_SOFT : Color.Transparent)
            .borderRadius(10)
            .border({
              width: cell.ymd === this.selectedYmd ? 1 : 0,
              color: BeatTheme.PRIMARY
            })
            .onClick(() => {
              this.selectDate(cell.ymd);
            })
          }, (cell: BeatCalCell) => cell.ymd + '-' + cell.shift + (cell.hasRecord ? '-r' : '')
            + (cell.isMakeup ? '-b' : '') + (cell.isToday ? '-t' : ''))
        }
        .width('100%')
      }, (row: BeatCalCell[], ri: number) => this.rowKey(row, ri))
    }
    .width('100%')
    .padding(14)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 搜索结果卡片（有关键字时才展示） */
  @Builder
  searchCard() {
    if (this.searchQ.trim().length > 0) {
      Column({ space: 8 }) {
        Text('搜索结果（' + this.hits.length + ' 段）')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
        if (this.hits.length === 0) {
          Text('没有匹配的工时记录')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
        } else {
          ForEach(this.hits, (hit: BeatSearchHit) => {
            Column({ space: 6 }) {
              Text(hit.ymd + ' ' + BeatFmt.fmtClock(hit.rec.start) + ' - ' + BeatFmt.fmtClock(hit.rec.end))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(BeatTheme.TEXT)
                .fontFamily('monospace')
              this.recordCard(hit.ymd, hit.rec, false)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }, (hit: BeatSearchHit) => hit.ymd + '-' + hit.rec.id)
        }
      }
      .width('100%')
      .padding(14)
      .backgroundColor(BeatTheme.CARD)
      .borderRadius(20)
      .alignItems(HorizontalAlign.Start)
    }
  }

  /** 当日详情卡片：选中日期、节假日/补班、班次标签与工时记录 */
  @Builder
  detailCard() {
    Column({ space: 10 }) {
      Row() {
        Text(this.selectedYmd)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Button('新增记录')
          .fontSize(12)
          .height(28)
          .padding({ left: 12, right: 12 })
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(14)
          .onClick(() => {
            this.openAdd();
          })
      }
      .width('100%')
      if (BeatHoliday.isHoliday(this.selectedYmd)) {
        Text('法定节假日 · ' + BeatHoliday.holidayName(this.selectedYmd))
          .fontSize(12)
          .fontColor(BeatTheme.HOLIDAY)
      } else if (BeatHoliday.isMakeupWorkday(this.selectedYmd)) {
        Text('调休补班日')
          .fontSize(12)
          .fontColor(BeatTheme.WARN)
      }

      // 班次
      Flex({ wrap: FlexWrap.Wrap }) {
        Text('班次')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
          .margin({ right: 8 })
        ForEach(this.shifts, (s: BeatShiftInfo) => {
          Text(s.label)
            .fontSize(12)
            .fontColor(this.selShift === s.key ? Color.White : BeatTheme.TEXT)
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .backgroundColor(this.selShift === s.key ? BeatTheme.PRIMARY : BeatTheme.BG)
            .borderRadius(13)
            .margin({ right: 6, bottom: 6 })
            .onClick(() => {
              this.saveShift(s.key);
            })
        }, (s: BeatShiftInfo) => s.key)
        Text('清除')
          .fontSize(12)
          .fontColor(this.selShift.length === 0 ? Color.White : BeatTheme.TEXT2)
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .backgroundColor(this.selShift.length === 0 ? BeatTheme.PRIMARY : BeatTheme.BG)
          .borderRadius(13)
          .margin({ right: 6, bottom: 6 })
          .onClick(() => {
            this.saveShift('');
          })
      }
      .width('100%')

      if (this.selRecords.length === 0) {
        Column({ space: 8 }) {
          Row() {
            Image($r('app.media.ic_emoji_calendar_schedule'))
              .width(24)
              .height(24)
          }
          .width(46)
          .height(46)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(23)
          Text('这一天还没有工时记录')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT)
            .textAlign(TextAlign.Center)
          Text('点击右上角「新增记录」手动补录，或在计时页开始计时，结束后自动生成记录')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 18, bottom: 18 })
        .backgroundColor(BeatTheme.BG)
        .borderRadius(14)
      } else {
        ForEach(this.selRecords, (rec: BeatWorkRecord) => {
          this.recordCard(this.selectedYmd, rec, true)
        }, (rec: BeatWorkRecord) => rec.id + '-' + rec.duration.toString())
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 记录引导小贴士：当日无工时时补充说明，避免宽屏右侧留白 */
  @Builder
  tipsCard() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Image($r('app.media.ic_emoji_tip'))
          .width(14)
          .height(14)
        Text('记录小贴士')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
      }
      Text('· 计时页结束计时后，会自动生成当天的工时记录')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .lineHeight(18)
      Text('· 点击「新增记录」可手动补录起止时间与备注')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .lineHeight(18)
      Text('· 给日期设置班次后，日历会用颜色标记排班')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .lineHeight(18)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 页面主体：深色翻转时经 if/else 分支重建刷新配色；md/lg 日历 + 详情双栏、sm 单列 */
  @Builder
  pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        this.searchField()

        if (this.isWide()) {
          Row({ space: 12 }) {
            // 左栏：日历限宽（避免七天格子被拉得过宽）
            Column() {
              this.calendarCard()
            }
            .layoutWeight(1)
            .constraintSize({ maxWidth: BeatBreakpoint.SHEET_MAX })

            // 右栏：搜索命中 + 当日记录
            Column({ space: 12 }) {
              this.searchCard()
              this.detailCard()
              if (this.selRecords.length === 0) {
                this.tipsCard()
              }
            }
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        } else {
          this.calendarCard()
          this.searchCard()
          this.detailCard()
          if (this.selRecords.length === 0) {
            this.tipsCard()
          }
        }
      }
      .padding({ left: 16, right: 16, top: 8, bottom: this.safeBottom + 88 })
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(BeatTheme.BG)
  }
}
