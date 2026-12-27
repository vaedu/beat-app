/**
 * 云同步载荷映射（接口文档 6.8 Schema）：
 * - 本地 BeatWorkRecord（金额元、浮点）→ WorkRecord 载荷（金额整数分、毫秒时间戳）
 * - 本地 BeatSettings → Settings 载荷（含 fieldUpdatedAt 字段级修改时间，服务端字段级合并依据）
 * 载荷在入队时构建并整体持久化（含分段 UUID），重试时原样重发，保证同一 requestId 内容不变。
 */
import { util } from '@kit.ArkTS';
import { BeatSettings, BeatWorkRecord, BeatLap, BeatGoal, BeatPayroll, BeatNotification } from '../model/BeatModels';
import { BeatFmt } from './BeatFormat';
import {
  BeatSyncPayRule, BeatSyncRateInput, BeatSyncPricingPart, BeatSyncWorkSegment,
  BeatSyncWorkRecordPayload, BeatSyncServerRecord, BeatSyncSettingsPayload,
  BeatSyncGoalPayload, BeatSyncSchedulePayload, BeatSyncPayrollPayload, BeatSyncNotificationPayload
} from '../api/BeatApiModels';

export class BeatSyncMapper {
  /**
   * 本地班次值 → 服务端枚举（大写 MORNING/MIDDLE/NIGHT/REST）：
   * 本地存固定键（day/mid/night/rest）、中文标签（早班/中班/夜班/休息）或已转换的枚举名；
   * 可空字段，无法映射（空或自由文本）时返回 null，序列化为 null，不发空字符串。
   */
  static mapShift(local: string): string | null {
    if (local === 'day' || local === '早班' || local === 'MORNING') {
      return 'MORNING';
    }
    if (local === 'mid' || local === '中班' || local === 'MIDDLE') {
      return 'MIDDLE';
    }
    if (local === 'night' || local === '夜班' || local === 'NIGHT') {
      return 'NIGHT';
    }
    if (local === 'rest' || local === '休息' || local === 'REST') {
      return 'REST';
    }
    return null;
  }

  /** 服务端班次枚举 → 本地固定键（day/mid/night/rest），未知枚举兜底 rest */
  static serverShiftToLocal(shift: string): string {
    if (shift === 'MORNING') {
      return 'day';
    }
    if (shift === 'MIDDLE') {
      return 'mid';
    }
    if (shift === 'NIGHT') {
      return 'night';
    }
    return 'rest';
  }

  /** 自定义费率字符串 → RateInput（1.5X→MULTIPLIER，37.5→UNIT_PRICE，空/0→NONE） */
  private static parseRate(raw: string): BeatSyncRateInput {
    const out: BeatSyncRateInput = new BeatSyncRateInput();
    const t: string = raw.trim();
    out.raw = t;
    if (t.length === 0) {
      return out;
    }
    let body: string = t;
    let multiplier: boolean = false;
    if (t.endsWith('X') || t.endsWith('x')) {
      body = t.substring(0, t.length - 1);
      multiplier = true;
    }
    const n: number = Number(body);
    if (isNaN(n) || n <= 0) {
      return out;
    }
    out.value = String(n);
    out.inputType = multiplier ? 'MULTIPLIER' : 'UNIT_PRICE';
    return out;
  }

  /** 当前计薪设置 → PayRule 快照（设置实体 payRule / 无分段记录的兜底分段） */
  static buildRule(s: BeatSettings): BeatSyncPayRule {
    const rule: BeatSyncPayRule = new BeatSyncPayRule();
    rule.payMode = s.rateMode === 'custom' ? 'CUSTOM' : 'STATUTORY';
    rule.baseRateCents = Math.round(s.baseRate * 100);
    const th: number = s.overtimeThreshold > 0 ? s.overtimeThreshold : 8;
    rule.overtimeThresholdMinutes = th * 60;
    if (rule.payMode === 'CUSTOM') {
      const cr: Record<string, BeatSyncRateInput> = {
        'overtime': BeatSyncMapper.parseRate(s.customOvertime),
        'restDay': BeatSyncMapper.parseRate(s.customRest),
        'holiday': BeatSyncMapper.parseRate(s.customHoliday)
      };
      rule.customRates = cr;
    }
    return rule;
  }

  /**
   * 历史记录的规则快照：本地记录未持久化创建时的计薪规则（老数据），
   * 以分段实际费率重建——基础时薪取各分段最低费率，保证服务端
   * 「金额下限 = 全部按最低费率」（需求 5.6）不高于实际计价；
   * 最高费率超过基础 3 倍（历史自定义规则等）时改用 CUSTOM + 单价显式编码上界，
   * 服务端区间恰为 [最低费率, 最高费率]。设置未变时与 buildRule 结果一致。
   */
  private static buildRuleFromLaps(s: BeatSettings, laps: BeatLap[]): BeatSyncPayRule {
    let minRate: number = 0;
    let maxRate: number = 0;
    laps.forEach((l: BeatLap) => {
      const rc: number = Math.round(l.rate * 100);
      if (minRate === 0 || rc < minRate) {
        minRate = rc;
      }
      if (rc > maxRate) {
        maxRate = rc;
      }
    });
    const rule: BeatSyncPayRule = new BeatSyncPayRule();
    rule.payMode = 'STATUTORY';
    rule.baseRateCents = minRate;
    const th: number = s.overtimeThreshold > 0 ? s.overtimeThreshold : 8;
    rule.overtimeThresholdMinutes = th * 60;
    if (maxRate > minRate * 3) {
      rule.payMode = 'CUSTOM';
      const top: BeatSyncRateInput = new BeatSyncRateInput();
      top.inputType = 'UNIT_PRICE';
      const topYuan: string = String(maxRate / 100);
      top.value = topYuan;
      top.raw = topYuan;
      rule.customRates = {
        'overtime': top,
        'restDay': top,
        'holiday': top
      };
    }
    return rule;
  }

  private static buildSegment(id: string, segmentNo: number, startAt: number, ms: number,
    earnCents: number, rateCents: number): BeatSyncWorkSegment {
    const seg: BeatSyncWorkSegment = new BeatSyncWorkSegment();
    seg.id = id;
    seg.segmentNo = segmentNo;
    seg.startAt = startAt;
    seg.endAt = startAt + ms;
    seg.durationMs = ms;
    seg.earnCents = earnCents;
    const part: BeatSyncPricingPart = new BeatSyncPricingPart();
    part.rateType = 'NORMAL';
    part.durationMs = ms;
    part.rateCentsPerHour = rateCents;
    part.amountCents = earnCents;
    seg.parts = [part];
    return seg;
  }

  /** 本地工时记录 → WorkRecord Push 载荷 */
  static buildWorkRecordPayload(s: BeatSettings, ymd: string, rec: BeatWorkRecord,
    source: string): BeatSyncWorkRecordPayload {
    const p: BeatSyncWorkRecordPayload = new BeatSyncWorkRecordPayload();
    p.id = rec.id;
    p.workDate = ymd;
    p.startAt = rec.start;
    p.endAt = rec.end;
    p.shift = BeatSyncMapper.mapShift(rec.shift);
    const tags: string[] = [];
    rec.tags.forEach((t: string) => {
      tags.push(t);
    });
    p.tags = tags;
    p.note = rec.note;
    p.crossDay = ymd !== BeatFmt.fmtYmd(new Date(rec.end));
    p.source = source;
    // 计薪规则快照：优先用分段实际费率重建（用户改过时薪后，老记录仍按旧费率计价，
    // 若按当前设置生成快照，服务端「全按最低费率」下限会虚高导致 50005 误拒）
    p.ruleSnapshot = rec.laps.length > 0
      ? BeatSyncMapper.buildRuleFromLaps(s, rec.laps)
      : BeatSyncMapper.buildRule(s);
    // 分段：durationMs = 各分段 (endAt - startAt) 之和（分段为连续排列的运行段，
    // 不含暂停时间），不使用记录 endAt - startAt 计算
    p.segments = [];
    let totalCents: number = 0;
    let totalMs: number = 0;
    if (rec.laps.length === 0) {
      totalCents = Math.round(rec.totalEarn * 100);
      totalMs = rec.duration;
      p.segments.push(BeatSyncMapper.buildSegment(util.generateRandomUUID(), 1,
        rec.start, rec.duration, totalCents, Math.round(s.baseRate * 100)));
    } else {
      let segStart: number = rec.start;
      let no: number = 1;
      rec.laps.forEach((l: BeatLap) => {
        const earn: number = Math.round(l.earn * 100);
        totalCents += earn;
        totalMs += l.ms;
        p.segments.push(BeatSyncMapper.buildSegment(util.generateRandomUUID(), no,
          segStart, l.ms, earn, Math.round(l.rate * 100)));
        segStart += l.ms;
        no++;
      });
    }
    p.durationMs = totalMs;
    p.totalEarnCents = totalCents;
    return p;
  }

  /** 服务端班次枚举 → 本地键（day/mid/night/rest），null/未知返回 '' */
  static reverseShift(v: string | null): string {
    if (v === 'MORNING') {
      return 'day';
    }
    if (v === 'MIDDLE') {
      return 'mid';
    }
    if (v === 'NIGHT') {
      return 'night';
    }
    if (v === 'REST') {
      return 'rest';
    }
    return '';
  }

  /**
   * 服务端权威记录 → 本地记录（CONFLICT 时覆盖本地 / 恢复被删记录 / 插入冲突副本）：
   * 金额分→元；分段→laps（ms=durationMs、rate=首计价片段时薪、earn=earnCents）；
   * conflictOf 保留（冲突副本标记）
   */
  static serverRecordToLocal(sr: BeatSyncServerRecord): BeatWorkRecord {
    const laps: BeatLap[] = [];
    const segs: BeatSyncWorkSegment[] = sr.segments !== null && sr.segments !== undefined
      ? sr.segments : [];
    segs.forEach((seg: BeatSyncWorkSegment) => {
      let rate: number = 0;
      const parts = seg.parts !== null && seg.parts !== undefined ? seg.parts : [];
      if (parts.length > 0) {
        rate = parts[0].rateCentsPerHour / 100;
      }
      laps.push(new BeatLap(seg.durationMs, rate, seg.earnCents / 100));
    });
    const tags: string[] = [];
    const rawTags: string[] = sr.tags !== null && sr.tags !== undefined ? sr.tags : [];
    rawTags.forEach((t: string) => {
      tags.push(t);
    });
    const note: string = sr.note !== null && sr.note !== undefined ? sr.note : '';
    const rec: BeatWorkRecord = new BeatWorkRecord(sr.id, sr.startAt, sr.endAt, sr.durationMs,
      sr.totalEarnCents / 100, laps, BeatSyncMapper.reverseShift(sr.shift), tags, note);
    rec.conflictOf = sr.conflictOf === null || sr.conflictOf === undefined ? '' : sr.conflictOf;
    return rec;
  }

  // ==================== 设置（SETTINGS，文档 6.8 Settings） ====================

  /** 本地激励词来源 → 服务端枚举（local→LOCAL / network→ONLINE / custom→CUSTOM / mixed→MIXED） */
  static mapMotivationSource(local: string): string {
    if (local === 'network') {
      return 'ONLINE';
    }
    if (local === 'custom') {
      return 'CUSTOM';
    }
    if (local === 'mixed') {
      return 'MIXED';
    }
    return 'LOCAL';
  }

  /** 服务端激励词来源枚举 → 本地值，未知返回 ''（调用方保留本地当前值） */
  static reverseMotivationSource(v: string): string {
    if (v === 'ONLINE') {
      return 'network';
    }
    if (v === 'CUSTOM') {
      return 'custom';
    }
    if (v === 'MIXED') {
      return 'mixed';
    }
    if (v === 'LOCAL') {
      return 'local';
    }
    return '';
  }

  /** 自定义激励词文本 → 数组（按换行/逗号/分号拆分，去空白项） */
  static splitCustomMotiv(raw: string): string[] {
    const out: string[] = [];
    const parts: string[] = raw.split(/[\n\r,，;；]/);
    for (let i = 0; i < parts.length; i++) {
      const t: string = parts[i].trim();
      if (t.length > 0) {
        out.push(t);
      }
    }
    return out;
  }

  /** RateInput → 本地费率字符串（优先 raw；无 raw 按 inputType+value 还原；NONE/空 → ''） */
  static rateToRaw(ri: BeatSyncRateInput | undefined): string {
    if (ri === undefined || ri === null) {
      return '';
    }
    if (ri.raw !== undefined && ri.raw.length > 0) {
      return ri.raw;
    }
    if (ri.inputType === 'MULTIPLIER' && ri.value.length > 0) {
      return ri.value + 'X';
    }
    if (ri.inputType === 'UNIT_PRICE' && ri.value.length > 0) {
      return ri.value;
    }
    return '';
  }

  /** 本地设置 → Settings Push 载荷（fieldUpdatedAt 为字段级最后修改时间，随载荷上送） */
  static buildSettingsPayload(s: BeatSettings, onboarded: boolean,
    fieldUpdatedAt: Record<string, number>): BeatSyncSettingsPayload {
    const p: BeatSyncSettingsPayload = new BeatSyncSettingsPayload();
    p.payRule = BeatSyncMapper.buildRule(s);
    p.switches.calendarEnabled = s.calendarOn;
    p.switches.monthlySummaryEnabled = s.monthSummary;
    p.switches.rewardPopupEnabled = s.motivation;
    p.switches.crossDayDetect = s.crossDay;
    p.switches.welcomeEnabled = s.welcomeOn;
    p.timerReminderMinutes = Math.round(s.alertMin);
    p.motivationSource = BeatSyncMapper.mapMotivationSource(s.motivSource);
    p.customMotivations = BeatSyncMapper.splitCustomMotiv(s.customMotiv);
    p.theme.themeColor = s.themeColor;
    p.theme.timeColor = s.timeColor;
    p.theme.amountColor = s.moneyColor;
    p.onboarded = onboarded;
    const order: number[] = [];
    s.toolsOrder.forEach((t: string) => {
      const n: number = Number(t);
      if (!isNaN(n)) {
        order.push(n);
      }
    });
    p.toolsOrder = order;
    const hidden: number[] = [];
    s.toolsHidden.forEach((t: string) => {
      const n: number = Number(t);
      if (!isNaN(n)) {
        hidden.push(n);
      }
    });
    p.toolsHidden = hidden;
    p.fieldUpdatedAt = fieldUpdatedAt;
    return p;
  }

  /**
   * 设置字段路径 → 当前值签名（用于与上次快照 diff 得出本次变更字段）：
   * 路径名与服务端 Schema 字段一致（如 payRule.baseRateCents）。
   */
  static settingsPathValues(s: BeatSettings, onboarded: boolean): Record<string, string> {
    const vals: Record<string, string> = {
      'payRule.payMode': s.rateMode,
      'payRule.baseRateCents': String(Math.round(s.baseRate * 100)),
      'payRule.overtimeThresholdMinutes':
        String((s.overtimeThreshold > 0 ? s.overtimeThreshold : 8) * 60),
      'payRule.customRates': [s.customOvertime, s.customRest, s.customHoliday].join('|'),
      'switches.calendarEnabled': String(s.calendarOn),
      'switches.monthlySummaryEnabled': String(s.monthSummary),
      'switches.rewardPopupEnabled': String(s.motivation),
      'switches.crossDayDetect': String(s.crossDay),
      'switches.welcomeEnabled': String(s.welcomeOn),
      'timerReminderMinutes': String(Math.round(s.alertMin)),
      'motivationSource': s.motivSource,
      'customMotivations': BeatSyncMapper.splitCustomMotiv(s.customMotiv).join('\n'),
      'theme.themeColor': s.themeColor,
      'theme.timeColor': s.timeColor,
      'theme.amountColor': s.moneyColor,
      'onboarded': String(onboarded),
      'toolsOrder': s.toolsOrder.join(','),
      'toolsHidden': s.toolsHidden.join(',')
    };
    return vals;
  }

  /**
   * 服务端设置（FIELD_MERGED 合并后的完整设置）→ 本地设置：
   * 覆盖可同步字段（缺省字段保留本地值）；深色模式/跟随系统/振动为设备本地设置不同步，保留本地值。
   */
  static settingsPayloadToLocal(sp: BeatSyncSettingsPayload, cur: BeatSettings): BeatSettings {
    const s: BeatSettings = new BeatSettings();
    // 设备本地设置（不同步）
    s.darkMode = cur.darkMode;
    s.followSystemDark = cur.followSystemDark;
    s.vibrate = cur.vibrate;
    s.silentNotify = cur.silentNotify;
    // 计薪规则
    if (sp.payRule !== undefined && sp.payRule !== null) {
      s.rateMode = sp.payRule.payMode === 'CUSTOM' ? 'custom' : 'legal';
      s.baseRate = sp.payRule.baseRateCents / 100;
      s.overtimeThreshold = sp.payRule.overtimeThresholdMinutes > 0
        ? sp.payRule.overtimeThresholdMinutes / 60 : 8;
      s.customOvertime = cur.customOvertime;
      s.customRest = cur.customRest;
      s.customHoliday = cur.customHoliday;
      if (sp.payRule.customRates !== undefined && sp.payRule.customRates !== null) {
        s.customOvertime = BeatSyncMapper.rateToRaw(sp.payRule.customRates['overtime']);
        s.customRest = BeatSyncMapper.rateToRaw(sp.payRule.customRates['restDay']);
        s.customHoliday = BeatSyncMapper.rateToRaw(sp.payRule.customRates['holiday']);
      }
    } else {
      s.rateMode = cur.rateMode;
      s.baseRate = cur.baseRate;
      s.overtimeThreshold = cur.overtimeThreshold;
      s.customOvertime = cur.customOvertime;
      s.customRest = cur.customRest;
      s.customHoliday = cur.customHoliday;
    }
    // 开关
    s.calendarOn = cur.calendarOn;
    s.monthSummary = cur.monthSummary;
    s.motivation = cur.motivation;
    s.crossDay = cur.crossDay;
    s.welcomeOn = cur.welcomeOn;
    if (sp.switches !== undefined && sp.switches !== null) {
      s.calendarOn = sp.switches.calendarEnabled === true;
      s.monthSummary = sp.switches.monthlySummaryEnabled === true;
      s.motivation = sp.switches.rewardPopupEnabled === true;
      s.crossDay = sp.switches.crossDayDetect === true;
      s.welcomeOn = sp.switches.welcomeEnabled === true;
    }
    // 整点提醒
    s.alertMin = sp.timerReminderMinutes !== undefined ? Math.round(sp.timerReminderMinutes) : cur.alertMin;
    // 激励词
    const ms: string = BeatSyncMapper.reverseMotivationSource(sp.motivationSource);
    s.motivSource = ms.length > 0 ? ms : cur.motivSource;
    s.customMotiv = cur.customMotiv;
    if (sp.customMotivations !== undefined && sp.customMotivations !== null) {
      const lines: string[] = [];
      sp.customMotivations.forEach((m: string) => {
        const t: string = m === undefined || m === null ? '' : m.trim();
        if (t.length > 0) {
          lines.push(t);
        }
      });
      s.customMotiv = lines.join('\n');
    }
    // 主题色
    s.themeColor = cur.themeColor;
    s.timeColor = cur.timeColor;
    s.moneyColor = cur.moneyColor;
    if (sp.theme !== undefined && sp.theme !== null) {
      s.themeColor = sp.theme.themeColor === undefined || sp.theme.themeColor === null
        ? '' : sp.theme.themeColor;
      s.timeColor = sp.theme.timeColor === undefined || sp.theme.timeColor === null
        ? '' : sp.theme.timeColor;
      s.moneyColor = sp.theme.amountColor === undefined || sp.theme.amountColor === null
        ? '' : sp.theme.amountColor;
    }
    // 工具箱
    s.toolsOrder = cur.toolsOrder;
    s.toolsHidden = cur.toolsHidden;
    if (sp.toolsOrder !== undefined && sp.toolsOrder !== null) {
      const order: string[] = [];
      sp.toolsOrder.forEach((n: number) => {
        order.push(String(n));
      });
      s.toolsOrder = order;
    }
    if (sp.toolsHidden !== undefined && sp.toolsHidden !== null) {
      const hidden: string[] = [];
      sp.toolsHidden.forEach((n: number) => {
        hidden.push(String(n));
      });
      s.toolsHidden = hidden;
    }
    return s;
  }

  // ==================== 扩展实体（GOAL/SCHEDULE/PAYROLL/NOTIFICATION，文档 6.8） ====================

  /** 金额校验上限（文档：0 ≤ 金额 ≤ 10_000_000_00 元，即 1_000_000_000 分） */
  private static readonly MAX_CENTS: number = 1000000000;

  /** 金额（元，浮点）→ 整数分，钳制到 [0, 1_000_000_000]，负数/非法值归 0 */
  static clampCents(yuan: number): number {
    if (isNaN(yuan) || yuan <= 0) {
      return 0;
    }
    const cents: number = Math.round(yuan * 100);
    return cents > BeatSyncMapper.MAX_CENTS ? BeatSyncMapper.MAX_CENTS : cents;
  }

  /** 可空文本：去空白后为空返回 null（不发空字符串），超长截断 */
  private static nullableText(raw: string, maxLen: number): string | null {
    const t: string = raw === undefined || raw === null ? '' : raw.trim();
    if (t.length === 0) {
      return null;
    }
    return t.length > maxLen ? t.substring(0, maxLen) : t;
  }

  /** 本地存钱目标 → Goal Push 载荷（targetAmountCents 整数分；date''/reward 空 → null） */
  static buildGoalPayload(goal: BeatGoal): BeatSyncGoalPayload {
    const p: BeatSyncGoalPayload = new BeatSyncGoalPayload();
    p.id = goal.syncId;
    p.name = goal.name.trim().substring(0, 100);
    p.targetAmountCents = BeatSyncMapper.clampCents(goal.amount);
    p.targetDate = BeatSyncMapper.nullableText(goal.date, 10);
    p.rewardText = BeatSyncMapper.nullableText(goal.reward, 200);
    p.achievedAt = goal.achievedAt > 0 ? goal.achievedAt : null;
    return p;
  }

  /** 本地排班 → Schedule Push 载荷（id 即日期 YYYY-MM-DD；shift 必填枚举，无法映射时兜底 REST） */
  static buildSchedulePayload(dateYmd: string, localShift: string): BeatSyncSchedulePayload {
    const p: BeatSyncSchedulePayload = new BeatSyncSchedulePayload();
    p.id = dateYmd;
    p.date = dateYmd;
    const mapped: string | null = BeatSyncMapper.mapShift(localShift);
    p.shift = mapped === null ? 'REST' : mapped;
    return p;
  }

  /** 本地薪资台账 → Payroll Push 载荷（gross/net 整数分；payDate/note 空 → null） */
  static buildPayrollPayload(pay: BeatPayroll): BeatSyncPayrollPayload {
    const p: BeatSyncPayrollPayload = new BeatSyncPayrollPayload();
    p.id = pay.syncId;
    p.payMonth = pay.month;
    p.payDate = BeatSyncMapper.nullableText(pay.payDate, 10);
    p.grossCents = BeatSyncMapper.clampCents(pay.gross);
    p.netCents = BeatSyncMapper.clampCents(pay.net);
    p.received = pay.paid;
    p.note = BeatSyncMapper.nullableText(pay.note, 500);
    return p;
  }

  /** 本地通知 → Notification Push 载荷（type 仅 GOAL_ACHIEVED；title 必填截断 100；content 截断 500） */
  static buildNotificationPayload(n: BeatNotification): BeatSyncNotificationPayload {
    const p: BeatSyncNotificationPayload = new BeatSyncNotificationPayload();
    p.id = n.syncId;
    p.type = 'GOAL_ACHIEVED';
    const title: string = n.title.trim().substring(0, 100);
    p.title = title.length > 0 ? title : '目标达成';
    p.content = BeatSyncMapper.nullableText(n.body, 500);
    p.goalId = BeatSyncMapper.nullableText(n.goalId, 64);
    p.read = n.read;
    p.createdAt = n.time;
    return p;
  }
}
