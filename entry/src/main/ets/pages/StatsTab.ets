/**
 * 统计页：今日/本周/本月/年度收入统计（支持标签筛选）+ 近 7 天收入柱状 + 本月简报
 * + 存钱目标（进度、达成通知）+ 薪资台账（按月登记应发/实发/到账状态）
 */
import { router } from '@kit.ArkUI';
import { BeatStore } from '../data/BeatStore';
import { BeatPayCalc } from '../service/BeatPayCalc';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme } from '../utils/BeatTheme';
import { BeatRangeStat, BeatBarPoint, BeatMonthBrief, BeatGoal, BeatPayroll, BeatWorkRecord,
  BeatStatSummary } from '../model/BeatModels';
import { BeatStatsApi } from '../api/BeatStatsApi';
import { BeatApiError, BeatApiErrMsg } from '../api/BeatHttp';
import { BeatSyncApi } from '../api/BeatSyncApi';
import { BeatSync } from '../service/BeatSync';
import { BeatReminder } from '../service/BeatReminder';
import { BeatStatsSummaryData, BeatSyncConsent } from '../api/BeatApiModels';

/** 对账表行：指标 / 本地 / 云端 / 差异 */
class BeatReconRow {
  label: string = '';
  localText: string = '';
  cloudText: string = '';
  diffText: string = '';
  same: boolean = true;

  constructor(label: string, localText: string, cloudText: string, diffText: string, same: boolean) {
    this.label = label;
    this.localText = localText;
    this.cloudText = cloudText;
    this.diffText = diffText;
    this.same = same;
  }
}

class BeatGoalView {
  goal: BeatGoal;
  pct: number = 0;
  left: number = 0;
  meta: string = '';

  constructor(goal: BeatGoal, pct: number, left: number, meta: string) {
    this.goal = goal;
    this.pct = pct;
    this.left = left;
    this.meta = meta;
  }
}

@Component
export struct StatsTab {
  onToast: (msg: string) => void = (msg: string) => {};

  @StorageLink('beatVersion') @Watch('onVersionChange') beatVersion: number = 0;
  /** 深色生效值：翻转时通过 if/else 分支销毁重建，重新读取 BeatTheme 调色板 */
  @StorageLink('beatDark') darkTheme: boolean = false;
  /** 窗口宽度断点：折叠屏展开态（md/lg）两栏布局 */
  @StorageLink('beatBp') beatBp: number = 0;
  /** 底部导航条安全区高度（vp）：底部内容/弹层需向上避让，避免被导航条遮挡 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State tagOptions: string[] = [];
  @State tagIdx: number = 0;
  @State todayH: string = '0.0h';
  @State todayE: string = '¥0.00';
  @State weekH: string = '0.0h';
  @State weekE: string = '¥0.00';
  @State monthH: string = '0.0h';
  @State monthE: string = '¥0.00';
  @State yearH: string = '0.0h';
  @State yearE: string = '¥0.00';
  @State monthDays: string = '0';
  @State monthAvgH: string = '0.0h';
  @State briefOt: string = '0.0h';
  @State briefWeekend: string = '0 天';
  @State briefHoliday: string = '0 天';
  @State bars: BeatBarPoint[] = [];
  @State maxBarEarn: number = 1;
  @State goalViews: BeatGoalView[] = [];
  @State earnedStr: string = '¥0.00';
  @State sheetShow: boolean = false;
  @State sheetMode: string = 'goal'; // goal | pay
  @State goalName: string = '';
  @State goalAmount: string = '';
  @State goalDate: string = '';
  @State goalReward: string = '';
  /** 目标编辑态：>0 为正在编辑的目标 id（0 = 新增），已达成开关仅编辑态显示 */
  @State editGoalId: number = 0;
  @State editGoalAchieved: boolean = false;
  @State editGoalAchievedAt: number = 0;
  @State payList: BeatPayroll[] = [];
  @State payMonthStr: string = '';
  @State payGross: string = '';
  @State payNet: string = '';
  @State payDateStr: string = '';
  @State payNote: string = '';
  @State payPaid: boolean = false;
  /** 云端对账（API-STA-01）：日期范围、结果与差异 */
  @State reconFrom: string = '';
  @State reconTo: string = '';
  @State reconBusy: boolean = false;
  @State reconRows: BeatReconRow[] = [];
  @State reconDiffCount: number = 0;
  @State reconError: string = '';

  private store: BeatStore = BeatStore.getInstance();

  aboutToAppear(): void {
    const now: Date = new Date();
    this.reconFrom = BeatFmt.fmtYmd(new Date(now.getFullYear(), now.getMonth(), 1));
    this.reconTo = BeatFmt.todayYmd();
    this.reload();
  }

  onVersionChange(): void {
    this.reload();
  }

  private static mondayOf(d: Date): Date {
    const x: Date = new Date(d.getFullYear(), d.getMonth(), d.getDate());
    const w: number = (x.getDay() + 6) % 7;
    x.setDate(x.getDate() - w);
    return x;
  }

  private activeExtra(): BeatRangeStat {
    const out: BeatRangeStat = new BeatRangeStat();
    const at = this.store.activeTimer;
    if (at !== null && !at.paused) {
      const today: string = BeatFmt.todayYmd();
      const sp = BeatPayCalc.splitEarn(this.store.settings, at.startYmd, this.store.recordsH(today), at.elapsed);
      out.ms = at.elapsed;
      out.earn = sp.totalEarn;
    }
    return out;
  }

  private reload(): void {
    this.clearRecon();
    const tag: string = this.tagIdx > 0 && this.tagIdx <= this.tagOptions.length ? this.tagOptions[this.tagIdx - 1] : '';
    // 标签集合
    const tags: Set<string> = new Set<string>();
    this.store.records.forEach((list: BeatWorkRecord[]) => {
      list.forEach((r: BeatWorkRecord) => {
        r.tags.forEach((t: string) => {
          tags.add(t);
        });
      });
    });
    const tagOpts: string[] = [];
    tags.forEach((t: string) => {
      tagOpts.push(t);
    });
    tagOpts.sort();
    this.tagOptions = tagOpts;

    const now: Date = new Date();
    const todayYmd: string = BeatFmt.fmtYmd(now);
    const mon: Date = StatsTab.mondayOf(now);
    const sun: Date = new Date(mon.getFullYear(), mon.getMonth(), mon.getDate() + 6);
    const monthStart: Date = new Date(now.getFullYear(), now.getMonth(), 1);
    const monthEnd: Date = new Date(now.getFullYear(), now.getMonth() + 1, 0);
    const yearStart: Date = new Date(now.getFullYear(), 0, 1);
    const yearEnd: Date = new Date(now.getFullYear(), 11, 31);

    const extra: BeatRangeStat = this.activeExtra();
    const t: BeatRangeStat = this.store.rangeStats(todayYmd, todayYmd, tag);
    const w: BeatRangeStat = this.store.rangeStats(BeatFmt.fmtYmd(mon), BeatFmt.fmtYmd(sun), tag);
    const m: BeatRangeStat = this.store.rangeStats(BeatFmt.fmtYmd(monthStart), BeatFmt.fmtYmd(monthEnd), tag);
    const y: BeatRangeStat = this.store.rangeStats(BeatFmt.fmtYmd(yearStart), BeatFmt.fmtYmd(yearEnd), tag);
    // 合并运行中计时（归属今天）
    t.ms += extra.ms;
    t.earn += extra.earn;
    w.ms += extra.ms;
    w.earn += extra.earn;
    m.ms += extra.ms;
    m.earn += extra.earn;
    y.ms += extra.ms;
    y.earn += extra.earn;

    this.todayH = BeatFmt.hourOf(t.ms).toFixed(1) + 'h';
    this.todayE = BeatFmt.money(t.earn);
    this.weekH = BeatFmt.hourOf(w.ms).toFixed(1) + 'h';
    this.weekE = BeatFmt.money(w.earn);
    this.monthH = BeatFmt.hourOf(m.ms).toFixed(1) + 'h';
    this.monthE = BeatFmt.money(m.earn);
    this.yearH = BeatFmt.hourOf(y.ms).toFixed(1) + 'h';
    this.yearE = BeatFmt.money(y.earn);
    this.monthDays = m.days.toString();
    this.monthAvgH = (m.days > 0 ? BeatFmt.hourOf(m.ms) / m.days : 0).toFixed(1) + 'h';

    const brief: BeatMonthBrief = this.store.monthBrief();
    this.briefOt = BeatFmt.hourOf(brief.otMs).toFixed(1) + 'h';
    this.briefWeekend = brief.weekendDays + ' 天';
    this.briefHoliday = brief.holidayDays + ' 天';

    this.bars = this.store.weekBars(tag);
    let maxE: number = 0;
    this.bars.forEach((b: BeatBarPoint) => {
      if (b.earn > maxE) {
        maxE = b.earn;
      }
    });
    this.maxBarEarn = maxE > 0 ? maxE : 1;

    // 目标
    const earned: number = this.store.totalEarnAll() + extra.earn;
    this.earnedStr = BeatFmt.money(earned);
    const views: BeatGoalView[] = [];
    this.store.goals.forEach((g: BeatGoal) => {
      const pct: number = g.amount > 0 ? Math.min(100, earned / g.amount * 100) : 0;
      const left: number = Math.max(0, g.amount - earned);
      let meta: string = '持续攒钱中';
      if (g.date.length > 0) {
        const target: Date = BeatFmt.parseYmd(g.date);
        const today: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate());
        const dl: number = Math.round((target.getTime() - today.getTime()) / 86400000);
        if (dl < 0) {
          meta = '已超期 ' + (-dl) + ' 天';
        } else if (dl === 0) {
          meta = '今天到期';
        } else {
          meta = '剩余 ' + dl + ' 天';
        }
      }
      views.push(new BeatGoalView(g, pct, left, meta));
      if (pct >= 100 && !g.notified) {
        this.markGoalDone(g);
      }
    });
    this.goalViews = views;
    this.payList = this.store.payroll;
  }

  /** 当前标签筛选值（空串表示全部标签） */
  private currentTag(): string {
    return this.tagIdx > 0 && this.tagIdx <= this.tagOptions.length ? this.tagOptions[this.tagIdx - 1] : '';
  }

  /** 选择对账日期（只改范围，点“开始对账”才请求） */
  private pickReconDate(isFrom: boolean): void {
    const cur: string = isFrom ? this.reconFrom : this.reconTo;
    const sel: Date = cur.length > 0 ? BeatFmt.parseYmd(cur) : new Date();
    DatePickerDialog.show({
      selected: sel,
      onDateAccept: (value: Date) => {
        if (isFrom) {
          this.reconFrom = BeatFmt.fmtYmd(value);
        } else {
          this.reconTo = BeatFmt.fmtYmd(value);
        }
        this.clearRecon();
      }
    });
  }

  private clearRecon(): void {
    this.reconRows = [];
    this.reconDiffCount = 0;
    this.reconError = '';
  }

  /** 云端对账：相同日期范围与标签下，比较本地统计与云端统计（只读，不写回本地） */
  private async runRecon(): Promise<void> {
    if (this.reconBusy) {
      return;
    }
    if (!this.store.isLogged()) {
      this.onToast('请先登录华为账号');
      return;
    }
    if (!this.store.syncConsented) {
      this.reconError = '云同步未开启，请先同意云同步';
      this.handleConsentRequired();
      return;
    }
    const rangeErr: string | null = BeatStatsApi.checkRange(this.reconFrom, this.reconTo);
    if (rangeErr !== null) {
      this.reconError = '日期范围不合法：' + rangeErr;
      this.onToast('请调整日期范围');
      return;
    }
    const tag: string = this.currentTag();
    this.reconBusy = true;
    this.clearRecon();
    try {
      const cloud: BeatStatsSummaryData = await BeatStatsApi.getSummary(this.reconFrom, this.reconTo, tag);
      const local: BeatStatSummary = this.store.statSummary(this.reconFrom, this.reconTo, tag);
      this.buildReconRows(local, cloud);
      this.reconBusy = false;
    } catch (e) {
      this.reconBusy = false;
      this.handleReconError(e as object);
    }
  }

  private buildReconRows(local: BeatStatSummary, cloud: BeatStatsSummaryData): void {
    const rows: BeatReconRow[] = [];
    let diffCount: number = 0;
    const durDiff: number = local.totalDurationMs - cloud.totalDurationMs;
    const earnDiff: number = local.totalEarnCents - cloud.totalEarnCents;
    const dayDiff: number = local.workDays - cloud.workDays;
    const countDiff: number = local.recordCount - cloud.recordCount;
    const otDiff: number = local.overtimeMs - cloud.overtimeMs;

    rows.push(new BeatReconRow('总工时',
      BeatFmt.hourOf(local.totalDurationMs).toFixed(1) + 'h',
      BeatFmt.hourOf(cloud.totalDurationMs).toFixed(1) + 'h',
      StatsTab.signedHours(durDiff), durDiff === 0));
    rows.push(new BeatReconRow('总收入',
      BeatFmt.money(local.totalEarnCents / 100),
      BeatFmt.money(cloud.totalEarnCents / 100),
      StatsTab.signedMoney(earnDiff), earnDiff === 0));
    rows.push(new BeatReconRow('出勤天数',
      local.workDays.toString(), cloud.workDays.toString(),
      StatsTab.signedCount(dayDiff), dayDiff === 0));
    rows.push(new BeatReconRow('记录数',
      local.recordCount.toString(), cloud.recordCount.toString(),
      StatsTab.signedCount(countDiff), countDiff === 0));
    rows.push(new BeatReconRow('加班时长',
      BeatFmt.hourOf(local.overtimeMs).toFixed(1) + 'h',
      BeatFmt.hourOf(cloud.overtimeMs).toFixed(1) + 'h',
      StatsTab.signedHours(otDiff), otDiff === 0));

    rows.forEach((r: BeatReconRow) => {
      if (!r.same) {
        diffCount++;
      }
    });
    this.reconRows = rows;
    this.reconDiffCount = diffCount;
  }

  private static signedHours(ms: number): string {
    if (ms === 0) {
      return '一致';
    }
    return (ms > 0 ? '+' : '-') + BeatFmt.hourOf(Math.abs(ms)).toFixed(1) + 'h';
  }

  private static signedMoney(cents: number): string {
    if (cents === 0) {
      return '一致';
    }
    return (cents > 0 ? '+' : '-') + BeatFmt.money(Math.abs(cents) / 100);
  }

  private static signedCount(n: number): string {
    if (n === 0) {
      return '一致';
    }
    return (n > 0 ? '+' : '') + n.toString();
  }

  private handleReconError(e: object): void {
    const err: BeatApiError = e as BeatApiError;
    if (err.code === 20009 || err.httpStatus === 403) {
      this.reconError = '云同步未开启，请先同意云同步';
      this.handleConsentRequired();
      return;
    }
    if (err.code === 401) {
      this.reconError = '登录已失效，请重新登录';
      this.onToast('登录已失效，请重新登录');
      return;
    }
    if (err.code === 10001) {
      this.reconError = '日期范围不合法：' + err.msg;
      this.onToast('请调整日期范围');
      return;
    }
    this.reconError = '云端统计暂不可用，本地统计已保留';
    this.onToast('云端统计暂不可用');
  }

  /** 403/20009：沿用 App 现有云同步同意流程（独立同意弹窗，同意后重试对账） */
  private handleConsentRequired(): void {
    BeatSyncApi.getConsent().then((c: BeatSyncConsent) => {
      this.showReconConsentDialog(c.currentPolicyVersion);
    }).catch((e: object) => {
      this.onToast(BeatApiErrMsg.of(e as BeatApiError));
    });
  }

  private showReconConsentDialog(policyVersion: string): void {
    AlertDialog.show({
      title: '开启云同步',
      message: '云端对账需先同意云同步。开启后你的数据将加密上传云端，用于云备份与多设备同步。' +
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
          this.doReconConsent(policyVersion);
        }
      }
    });
  }

  private async doReconConsent(policyVersion: string): Promise<void> {
    try {
      await BeatSyncApi.putConsent(true, policyVersion);
      await this.store.setSyncConsented(true, policyVersion);
      await BeatSync.backfillOnce();
      BeatSync.scheduleNow();
      this.onToast('云同步已开启，正在重试对账');
      await this.runRecon();
    } catch (e) {
      this.handleReconError(e as object);
    }
  }

  /** 目标达成：置达成标记并生成目标达成通知（参与云同步；同一目标只通知一次） */
  private async markGoalDone(g: BeatGoal): Promise<void> {
    await this.store.setGoalAchieved(g.id);
    g.notified = true;
    const body: string = '「' + g.name + '」已攒到 ' + BeatFmt.money(g.amount) + '，去兑现奖励吧！';
    await this.store.pushGoalNotification(g, '目标达成', body);
    // NTF-005：目标达成等事件同步发系统通知栏通知（通知未授权时静默失败）
    BeatReminder.publishGoalNotification('目标达成', body).catch((): void => {
    });
    this.onToast('目标达成：' + g.name);
  }

  /** 目标表单：新增 / 按编辑态分流（editGoalId>0 为编辑） */
  private async saveGoal(): Promise<void> {
    const name: string = this.goalName.trim();
    const amount: number = Number(this.goalAmount);
    if (name.length === 0) {
      this.onToast('请输入目标名称');
      return;
    }
    if (isNaN(amount) || amount <= 0) {
      this.onToast('请输入有效目标金额');
      return;
    }
    if (this.editGoalId > 0) {
      await this.store.updateGoal(this.editGoalId, name, amount, this.goalDate,
        this.goalReward.trim(), this.editGoalAchievedAt);
      this.resetGoalForm();
      this.onToast('目标已修改');
      return;
    }
    await this.store.addGoal(name, amount, this.goalDate, this.goalReward.trim());
    this.resetGoalForm();
    this.onToast('目标已添加');
  }

  /** 目标表单重置：退出编辑态并清空输入 */
  private resetGoalForm(): void {
    this.editGoalId = 0;
    this.editGoalAchieved = false;
    this.editGoalAchievedAt = 0;
    this.goalName = '';
    this.goalAmount = '';
    this.goalDate = '';
    this.goalReward = '';
  }

  /** 进入目标编辑态：预填表单并打开目标面板 */
  private startEditGoal(g: BeatGoal): void {
    this.editGoalId = g.id;
    this.editGoalAchieved = g.achievedAt > 0;
    this.editGoalAchievedAt = g.achievedAt;
    this.goalName = g.name;
    this.goalAmount = String(g.amount);
    this.goalDate = g.date;
    this.goalReward = g.reward;
    this.sheetMode = 'goal';
    this.sheetShow = true;
  }

  private pickGoalDate(): void {
    DatePickerDialog.show({
      selected: new Date(),
      onDateAccept: (value: Date) => {
        this.goalDate = BeatFmt.fmtYmd(value);
      }
    });
  }

  /** 月份选择：系统时间选择器仅展示年、月两列 */
  private pickPayMonth(): void {
    let selected: Date = new Date();
    if (/^\d{4}-\d{2}$/.test(this.payMonthStr)) {
      selected = new Date(Number(this.payMonthStr.substring(0, 4)), Number(this.payMonthStr.substring(5, 7)) - 1, 1);
    }
    DatePickerDialog.show({
      start: new Date(2000, 0, 1),
      end: new Date(2100, 11, 31),
      selected: selected,
      mode: DatePickerMode.YEAR_AND_MONTH,
      onDateAccept: (value: Date) => {
        this.payMonthStr = value.getFullYear() + '-' + BeatFmt.pad2(value.getMonth() + 1);
      }
    });
  }

  /** 发薪日选择：系统日期选择器 */
  private pickPayDate(): void {
    let selected: Date = new Date();
    if (/^\d{4}-\d{2}-\d{2}$/.test(this.payDateStr)) {
      selected = BeatFmt.parseYmd(this.payDateStr);
    }
    DatePickerDialog.show({
      selected: selected,
      onDateAccept: (value: Date) => {
        this.payDateStr = BeatFmt.fmtYmd(value);
      }
    });
  }

  private async addPayroll(): Promise<void> {
    const monthReg: RegExp = /^\d{4}-\d{2}$/;
    if (!monthReg.test(this.payMonthStr)) {
      this.onToast('月份格式为 YYYY-MM');
      return;
    }
    const gross: number = Number(this.payGross);
    if (isNaN(gross) || gross < 0) {
      this.onToast('请填写有效应发金额');
      return;
    }
    const netRaw: number = Number(this.payNet);
    const net: number = isNaN(netRaw) ? gross : netRaw;
    // 源头去重：同月已有台账按编辑处理（服务端按 payMonth 去重，避免本地双行）
    let exist: BeatPayroll | null = null;
    for (let i = 0; i < this.store.payroll.length; i++) {
      if (this.store.payroll[i].month === this.payMonthStr) {
        exist = this.store.payroll[i];
        break;
      }
    }
    if (exist !== null) {
      await this.store.updatePayroll(exist.id, this.payMonthStr, gross, net,
        this.payDateStr.trim(), this.payPaid, this.payNote.trim());
      this.payMonthStr = '';
      this.payGross = '';
      this.payNet = '';
      this.payDateStr = '';
      this.payNote = '';
      this.payPaid = false;
      this.onToast('同月台账已存在，已按编辑更新');
      return;
    }
    await this.store.addPayroll(this.payMonthStr, gross, net, this.payDateStr.trim(), this.payPaid, this.payNote.trim());
    this.payMonthStr = '';
    this.payGross = '';
    this.payNet = '';
    this.payDateStr = '';
    this.payNote = '';
    this.payPaid = false;
    this.onToast('台账已添加');
  }

  private confirmClearGoals(): void {
    AlertDialog.show({
      title: '清空目标',
      message: '将删除全部存钱目标，此操作不可恢复。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: BeatTheme.RED,
        action: () => {
          this.store.clearGoals();
          this.onToast('目标已清空');
        }
      }
    });
  }

  @Builder
  statCell(title: string, hours: string, earn: string) {
    Column({ space: 4 }) {
      Text(title)
        .fontSize(12)
        .fontColor(BeatTheme.TEXT2)
      Text(hours)
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
      Text(earn)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.PRIMARY)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  goalSheetBuilder() {
    Column({ space: 14 }) {
      Text(this.editGoalId > 0 ? '编辑目标' : '存钱目标')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)

      if (this.editGoalId > 0) {
        Row({ space: 8 }) {
          Text('正在编辑「' + this.goalName + '」')
            .fontSize(12)
            .fontColor(BeatTheme.WARN)
            .layoutWeight(1)
          Button('取消编辑')
            .fontSize(12)
            .height(26)
            .padding({ left: 10, right: 10 })
            .fontColor(BeatTheme.TEXT2)
            .backgroundColor(BeatTheme.BORDER)
            .borderRadius(13)
            .onClick(() => {
              this.resetGoalForm();
            })
        }
        .width('100%')
      }

      Column({ space: 6 }) {
        Text('目标名称')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
        TextInput({ text: this.goalName, placeholder: '如：新手机' })
          .height(42)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
          .placeholderColor(BeatTheme.TEXT2)
          .caretColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.BG)
          .onChange((v: string) => {
            this.goalName = v;
          })
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      Row({ space: 12 }) {
        Column({ space: 6 }) {
          Text('目标金额（元）')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          TextInput({ text: this.goalAmount })
            .height(42)
            .fontSize(14)
            .type(InputType.NUMBER_DECIMAL)
            .fontColor(BeatTheme.TEXT)
            .placeholderColor(BeatTheme.TEXT2)
            .caretColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.BG)
            .onChange((v: string) => {
              this.goalAmount = v;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 6 }) {
          Text('目标日期')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Button(this.goalDate.length > 0 ? this.goalDate : '选择日期')
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
            .backgroundColor(BeatTheme.BG)
            .borderRadius(10)
            .height(42)
            .width('100%')
            .onClick(() => {
              this.pickGoalDate();
            })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Column({ space: 6 }) {
        Text('达成奖励')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
        TextInput({ text: this.goalReward, placeholder: '如：奖励一顿大餐' })
          .height(42)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
          .placeholderColor(BeatTheme.TEXT2)
          .caretColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.BG)
          .onChange((v: string) => {
            this.goalReward = v;
          })
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      if (this.editGoalId > 0) {
        Row({ space: 8 }) {
          Toggle({ type: ToggleType.Switch, isOn: this.editGoalAchieved })
            .selectedColor(BeatTheme.SUCCESS)
            .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: BeatTheme.SWITCH_POINT })
            .onChange((isOn: boolean) => {
              this.editGoalAchieved = isOn;
              this.editGoalAchievedAt = isOn
                ? (this.editGoalAchievedAt > 0 ? this.editGoalAchievedAt : Date.now()) : 0;
            })
          Text('已达成（手动标记 / 取消达成）')
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
        }
        .width('100%')
      }

      Button(this.editGoalId > 0 ? '保存修改' : '添加目标')
        .width('100%')
        .height(44)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .backgroundColor(BeatTheme.PRIMARY)
        .borderRadius(12)
        .onClick(() => {
          this.saveGoal();
        })

      if (this.store.goals.length > 0) {
        Divider().color(BeatTheme.BORDER)
        ForEach(this.store.goals, (g: BeatGoal) => {
          Row() {
            Column({ space: 2 }) {
              Text(g.name)
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
              Text(BeatFmt.money(g.amount) + (g.reward.length > 0 ? ' · 奖励：' + g.reward : '') +
                (g.achievedAt > 0 ? ' · 已达成' : ''))
                .fontSize(12)
                .fontColor(BeatTheme.TEXT2)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Button('编辑')
              .fontSize(12)
              .height(28)
              .padding({ left: 12, right: 12 })
              .margin({ right: 8 })
              .fontColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.PRIMARY_SOFT)
              .borderRadius(14)
              .onClick(() => {
                this.startEditGoal(g);
              })
            Button('删除')
              .fontSize(12)
              .height(28)
              .padding({ left: 12, right: 12 })
              .fontColor(BeatTheme.RED)
              .backgroundColor('rgba(239,68,68,0.10)')
              .borderRadius(14)
              .onClick(() => {
                this.store.removeGoal(g.id);
                if (this.editGoalId === g.id) {
                  this.resetGoalForm();
                }
              })
          }
          .width('100%')
          .padding({ top: 6, bottom: 6 })
        }, (g: BeatGoal) => g.id.toString() + '-' + g.achievedAt.toString())
        Button('清空全部目标')
          .fontSize(13)
          .height(34)
          .fontColor(BeatTheme.RED)
          .backgroundColor(Color.Transparent)
          .margin({ top: 4 })
          .onClick(() => {
            this.confirmClearGoals();
          })
      }
    }
    .width('100%')
      .padding({ left: 20, right: 20, top: 12, bottom: this.safeBottom + 36 })
  }

  @Builder
  paySheetBuilder() {
    Column({ space: 14 }) {
      Text('薪资台账')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(BeatTheme.TEXT)
          .margin({ top: 4, bottom: 2 })
        if (this.payList.length === 0) {
          Text('暂无薪资台账记录，按月登记应发 / 实发与到账状态。')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
        } else {
          ForEach(this.payList, (p: BeatPayroll) => {
            Row() {
              Column({ space: 2 }) {
                Text(p.month + (p.paid ? ' · 已到账' : ' · 未到账'))
                  .fontSize(14)
                  .fontColor(BeatTheme.TEXT)
                Text('应发 ' + BeatFmt.money(p.gross) + ' · 实发 ' + BeatFmt.money(p.net) +
                  (p.payDate.length > 0 ? ' · 发薪 ' + p.payDate : '') +
                  (p.note.length > 0 ? ' · ' + p.note : ''))
                  .fontSize(12)
                  .fontColor(BeatTheme.TEXT2)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Button('删除')
                .fontSize(12)
                .height(28)
                .padding({ left: 12, right: 12 })
                .fontColor(BeatTheme.RED)
                .backgroundColor('rgba(239,68,68,0.10)')
                .borderRadius(14)
                .onClick(() => {
                  this.store.removePayroll(p.id);
                })
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
          }, (p: BeatPayroll) => p.id.toString())
          Divider().color(BeatTheme.BORDER)
        }

        Text('新增台账')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)

        Row({ space: 12 }) {
          Column({ space: 6 }) {
            Text('月份')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            Row() {
              Text(this.payMonthStr.length > 0 ? this.payMonthStr : '选择年月')
                .fontSize(14)
                .fontColor(this.payMonthStr.length > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .width('100%')
            .height(42)
            .padding({ left: 12, right: 12 })
            .backgroundColor(BeatTheme.BG)
            .borderRadius(20)
            .onClick(() => {
              this.pickPayMonth();
            })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Column({ space: 6 }) {
            Text('应发（元）')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            TextInput({ text: this.payGross })
              .height(42)
              .fontSize(14)
              .type(InputType.NUMBER_DECIMAL)
              .fontColor(BeatTheme.TEXT)
              .placeholderColor(BeatTheme.TEXT2)
              .caretColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.BG)
              .onChange((v: string) => {
                this.payGross = v;
              })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')

        Row({ space: 12 }) {
          Column({ space: 6 }) {
            Text('实发（元）')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            TextInput({ text: this.payNet, placeholder: '默认同应发' })
              .height(42)
              .fontSize(14)
              .type(InputType.NUMBER_DECIMAL)
              .fontColor(BeatTheme.TEXT)
              .placeholderColor(BeatTheme.TEXT2)
              .caretColor(BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.BG)
              .onChange((v: string) => {
                this.payNet = v;
              })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Column({ space: 6 }) {
            Text('发薪日（可选）')
              .fontSize(13)
              .fontColor(BeatTheme.TEXT2)
            Row() {
              Text(this.payDateStr.length > 0 ? this.payDateStr : '选择日期')
                .fontSize(14)
                .fontColor(this.payDateStr.length > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .width('100%')
            .height(42)
            .padding({ left: 12, right: 12 })
            .backgroundColor(BeatTheme.BG)
            .borderRadius(20)
            .onClick(() => {
              this.pickPayDate();
            })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')

        Column({ space: 6 }) {
          Text('备注（可选）')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          TextInput({ text: this.payNote, placeholder: '如：含加班补贴' })
            .height(42)
            .fontSize(14)
            .backgroundColor(BeatTheme.BG)
            .onChange((v: string) => {
              this.payNote = v;
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Row({ space: 8 }) {
          Toggle({ type: ToggleType.Switch, isOn: this.payPaid })
            .selectedColor(BeatTheme.PRIMARY)
            .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: BeatTheme.SWITCH_POINT })
            .onChange((isOn: boolean) => {
              this.payPaid = isOn;
            })
          Text('已到账')
            .fontSize(14)
            .fontColor(BeatTheme.TEXT)
        }

        Button('添加台账')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(BeatTheme.PRIMARY)
          .borderRadius(12)
          .onClick(() => {
            this.addPayroll();
          })
      }
      .width('100%')
    .padding({ left: 20, right: 20, top: 12, bottom: this.safeBottom + 36 })
  }

  /** 半模态内容：按 sheetMode 切换存钱目标 / 薪资台账（单节点单 bindSheet，避免多绑定冲突） */
  @Builder
  sheetBuilder() {
    if (this.sheetMode === 'pay') {
      this.paySheetBuilder()
    } else {
      this.goalSheetBuilder()
    }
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
    .bindSheet($$this.sheetShow, this.sheetBuilder(), {
      detents: [SheetSize.FIT_CONTENT],
      dragBar: true,
      showClose: true,
      backgroundColor: this.darkTheme ? BeatTheme.CARD : BeatTheme.CARD
    })
  }
  /** 是否宽屏（md/lg）：统计页两栏布局 */
  private isWide(): boolean {
    return this.beatBp >= 1;
  }

  /** 统计卡：今日 / 本周 / 本月 / 年度 */
  @Builder
  statsCard() {
    Column({ space: 10 }) {
      Row() {
        this.statCell('今日', this.todayH, this.todayE)
        this.statCell('本周', this.weekH, this.weekE)
      }
      .width('100%')
      Row() {
        this.statCell('本月', this.monthH, this.monthE)
        this.statCell('年度', this.yearH, this.yearE)
      }
      .width('100%')
      Text('本月出勤 ' + this.monthDays + ' 天 · 日均 ' + this.monthAvgH)
        .fontSize(12)
        .fontColor(BeatTheme.TEXT2)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
  }

  /** 近 7 天收入趋势 */
  @Builder
  trendCard() {
    Column({ space: 10 }) {
      Text('近 7 天收入趋势')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT)
      ForEach(this.bars, (b: BeatBarPoint) => {
        Column({ space: 4 }) {
          Row() {
            Text(b.label)
              .fontSize(11)
              .fontColor(BeatTheme.TEXT2)
            Blank()
            Text(BeatFmt.money(b.earn))
              .fontSize(11)
              .fontColor(b.earn > 0 ? BeatTheme.TEXT : BeatTheme.TEXT2)
          }
          .width('100%')
          Row() {
            Row()
              .width((b.earn / this.maxBarEarn * 100).toFixed(1) + '%')
              .height(8)
              .backgroundColor(BeatTheme.PRIMARY)
              .borderRadius(4)
          }
          .width('100%')
          .height(8)
          .backgroundColor(BeatTheme.BORDER)
          .borderRadius(4)
        }
        .width('100%')
      }, (b: BeatBarPoint) => b.label + '-' + b.earn.toString())
    }
    .width('100%')
    .padding(14)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 本月简报 */
  @Builder
  briefCard() {
    Column({ space: 8 }) {
      Text('本月简报')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(BeatTheme.TEXT)
      Row() {
        Text('加班工时')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
        Blank()
        Text(this.briefOt)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
      }
      .width('100%')
      Row() {
        Text('周末出勤')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
        Blank()
        Text(this.briefWeekend)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
      }
      .width('100%')
      Row() {
        Text('节假日出勤')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
        Blank()
        Text(this.briefHoliday)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 云端对账（API-STA-01 / STA-007） */
  @Builder
  reconCard() {
    Column({ space: 10 }) {
      Row() {
        Text('云端对账')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Button(this.reconBusy ? '对账中…' : '开始对账')
          .fontSize(12)
          .height(30)
          .padding({ left: 14, right: 14 })
          .fontColor(BeatTheme.PRIMARY)
          .backgroundColor(BeatTheme.PRIMARY_SOFT)
          .borderRadius(15)
          .enabled(!this.reconBusy)
          .onClick(() => {
            this.runRecon();
          })
      }
      .width('100%')
      Row({ space: 8 }) {
        Button(this.reconFrom.length > 0 ? this.reconFrom : '起始日期')
          .fontSize(12)
          .height(32)
          .layoutWeight(1)
          .fontColor(BeatTheme.TEXT)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(10)
          .onClick(() => {
            this.pickReconDate(true);
          })
        Text('至')
          .fontSize(12)
          .fontColor(BeatTheme.TEXT2)
        Button(this.reconTo.length > 0 ? this.reconTo : '结束日期')
          .fontSize(12)
          .height(32)
          .layoutWeight(1)
          .fontColor(BeatTheme.TEXT)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(10)
          .onClick(() => {
            this.pickReconDate(false);
          })
      }
      .width('100%')
      Text('标签：' + (this.currentTag().length > 0 ? this.currentTag() : '全部标签') +
        ' · 仅核对差异，不修改本地数据')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .width('100%')
      if (this.reconError.length > 0) {
        Text(this.reconError)
          .fontSize(11)
          .fontColor(BeatTheme.RED)
          .width('100%')
      }
      if (this.reconRows.length > 0) {
        Row() {
          Text('指标')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('25%')
          Text('本地')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('25%')
          Text('云端')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('25%')
          Text('差异')
            .fontSize(11)
            .fontColor(BeatTheme.TEXT2)
            .width('25%')
        }
        .width('100%')
        ForEach(this.reconRows, (row: BeatReconRow) => {
          Row() {
            Text(row.label)
              .fontSize(12)
              .fontColor(BeatTheme.TEXT)
              .width('25%')
            Text(row.localText)
              .fontSize(11)
              .fontColor(BeatTheme.TEXT)
              .width('25%')
            Text(row.cloudText)
              .fontSize(11)
              .fontColor(BeatTheme.TEXT)
              .width('25%')
            Text(row.diffText)
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(row.same ? BeatTheme.SUCCESS : BeatTheme.WARN)
              .width('25%')
          }
          .width('100%')
          .padding({ top: 4, bottom: 4 })
        }, (row: BeatReconRow) => row.label + row.localText + row.cloudText + row.diffText)
        Text(this.reconDiffCount === 0 ? '本地与云端统计一致' : '存在 ' + this.reconDiffCount + ' 项差异')
          .fontSize(11)
          .fontColor(this.reconDiffCount === 0 ? BeatTheme.SUCCESS : BeatTheme.WARN)
          .width('100%')
      } else if (!this.reconBusy && this.reconError.length === 0) {
        Text('选择日期范围后点击“开始对账”，比较本地与云端统计结果。')
          .fontSize(11)
          .fontColor(BeatTheme.TEXT2)
          .width('100%')
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 存钱目标 */
  @Builder
  goalsCard() {
    Column({ space: 12 }) {
      Row() {
        Text('存钱目标')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(BeatTheme.TEXT)
        Blank()
        Text('已攒 ' + this.earnedStr)
          .fontSize(12)
          .fontColor(BeatTheme.PRIMARY)
      }
      .width('100%')

      if (this.goalViews.length === 0) {
        Text('还没有目标，添加一个，看看离目标还有多远。')
          .fontSize(13)
          .fontColor(BeatTheme.TEXT2)
      } else {
        ForEach(this.goalViews, (v: BeatGoalView) => {
          Column({ space: 6 }) {
            Row() {
              Text(v.goal.name)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(BeatTheme.TEXT)
              Blank()
              Text(v.pct >= 100 ? '已达成' : v.pct.toFixed(1) + '%')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(v.pct >= 100 ? BeatTheme.SUCCESS : BeatTheme.PRIMARY)
            }
            .width('100%')
            Progress({ value: v.pct, total: 100, type: ProgressType.Linear })
              .height(8)
              .color(v.pct >= 100 ? BeatTheme.SUCCESS : BeatTheme.PRIMARY)
              .backgroundColor(BeatTheme.BORDER)
              .borderRadius(4)
              .width('100%')
            Row() {
              Text(v.meta)
                .fontSize(11)
                .fontColor(BeatTheme.TEXT2)
              Blank()
              Text('还差 ' + BeatFmt.money(v.left))
                .fontSize(11)
                .fontColor(BeatTheme.TEXT2)
            }
            .width('100%')
            if (v.goal.reward.length > 0) {
              Text('奖励：' + v.goal.reward)
                .fontSize(11)
                .fontColor(BeatTheme.WARN)
            }
          }
          .width('100%')
          .padding(10)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(12)
          .alignItems(HorizontalAlign.Start)
        }, (v: BeatGoalView) => v.goal.id.toString() + '-' + v.pct.toFixed(0))
      }

      Button('管理 / 添加目标')
        .width('100%')
        .height(40)
        .fontSize(13)
        .fontColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.PRIMARY_SOFT)
        .borderRadius(20)
        .onClick(() => {
          this.sheetMode = 'goal';
          this.sheetShow = true;
        })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
    .alignItems(HorizontalAlign.Start)
  }

  /** 页面主体：深色翻转时经 if/else 分支重建刷新配色；md/lg 两栏、sm 单列 */
  @Builder
  pageBody() {
    Scroll() {
      Column({ space: 12 }) {
        // 标签筛选
        Row({ space: 10 }) {
          Text('标签筛选')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
          Select(this.selectOptions())
            .selected(this.tagIdx)
            .value(this.tagIdx > 0 && this.tagIdx <= this.tagOptions.length ? this.tagOptions[this.tagIdx - 1] : '全部标签')
            .fontColor(BeatTheme.TEXT)
            .font({ size: 14 })
            .height(36)
            .backgroundColor(BeatTheme.CARD)
            .borderRadius(18)
            .onSelect((index: number) => {
              this.tagIdx = index;
              this.reload();
            })
          Blank()
          Button('报表')
            .fontSize(13)
            .height(32)
            .padding({ left: 14, right: 14 })
            .fontColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.PRIMARY_SOFT)
            .borderRadius(16)
            .margin({ right: 8 })
            .onClick(() => {
              router.pushUrl({ url: 'pages/ReportExport' }).catch(() => {
                this.onToast('打开报表失败');
              });
            })
          Button('薪资台账')
            .fontSize(13)
            .height(32)
            .padding({ left: 14, right: 14 })
            .fontColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.PRIMARY_SOFT)
            .borderRadius(16)
            .onClick(() => {
              this.sheetMode = 'pay';
              this.sheetShow = true;
            })
        }
        .width('100%')

        if (this.isWide()) {
          Row({ space: 12 }) {
            Column({ space: 12 }) {
              this.statsCard()
              this.briefCard()
            }
            .layoutWeight(1)

            Column({ space: 12 }) {
              this.trendCard()
              this.reconCard()
            }
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)

          this.goalsCard()
        } else {
          this.statsCard()
          this.trendCard()
          this.briefCard()
          this.reconCard()
          this.goalsCard()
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

  private selectOptions(): SelectOption[] {
    const opts: SelectOption[] = [{ value: '全部标签' }];
    this.tagOptions.forEach((t: string) => {
      opts.push({ value: t });
    });
    return opts;
  }
}
