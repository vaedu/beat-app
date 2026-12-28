/**
 * Beat计薪 数据模型定义（对齐《Beat计薪_后端接口设计文档》V1.0）
 * 金额单位：元（本地游客模式，浮点保留 2 位；同步时由适配层换算为整数分）
 * 时间单位：毫秒时间戳
 */
import { BeatSyncEntityCounts } from '../api/BeatApiModels';

export class BeatSettings {
  rateMode: string = 'legal'; // 'legal' | 'custom'
  baseRate: number = 25;
  customOvertime: string = '1.5X';
  customRest: string = '2X';
  customHoliday: string = '3X';
  overtimeThreshold: number = 8;
  motivation: boolean = true;
  crossDay: boolean = true;
  alertMin: number = 0;
  motivSource: string = 'local'; // local | network | custom | mixed
  customMotiv: string = '';
  themeColor: string = '#4F6EF7';
  timeColor: string = '';
  moneyColor: string = '';
  calendarOn: boolean = true;
  monthSummary: boolean = true;
  welcomeOn: boolean = false;
  /** 应用内深色模式开关（仅在 followSystemDark 关闭时生效：true 强制深色） */
  darkMode: boolean = false;
  /** 跟随系统深色模式（默认开：随系统深浅色自动切换；关闭时以 darkMode 开关为准） */
  followSystemDark: boolean = true;
  vibrate: boolean = false;
  /** 振动幅度档位（vibrate 开启时生效）：light 轻 | mid 中 | strong 强 */
  vibLevel: string = 'mid';
  /** 静默通知（设备本地不同步）：开启后新通知不亮红点、不进未读计数，仅出现在通知列表 */
  silentNotify: boolean = false;
  /** 工具箱自定义排序（含隐藏工具 id，空数组 = 默认顺序，TOOL-003 参与备份） */
  toolsOrder: string[] = [];
  /** 工具箱已删除（隐藏）的工具 id（TOOL-002 长按删除，工具箱管理可恢复） */
  toolsHidden: string[] = [];
}

export class BeatLap {
  ms: number = 0;
  rate: number = 0;
  earn: number = 0;

  constructor(ms: number, rate: number, earn: number) {
    this.ms = ms;
    this.rate = rate;
    this.earn = earn;
  }
}

export class BeatWorkRecord {
  id: string;
  start: number;
  end: number;
  duration: number;
  totalEarn: number;
  laps: BeatLap[];
  shift: string;
  tags: string[];
  note: string;
  /** 冲突副本标记：指向原记录 ID（云同步 CONFLICT_COPY_CREATED 生成），非副本为 '' */
  conflictOf: string = '';

  constructor(id: string, start: number, end: number, duration: number, totalEarn: number,
    laps: BeatLap[], shift: string, tags: string[], note: string) {
    this.id = id;
    this.start = start;
    this.end = end;
    this.duration = duration;
    this.totalEarn = totalEarn;
    this.laps = laps;
    this.shift = shift;
    this.tags = tags;
    this.note = note;
  }
}

export class BeatGoal {
  id: number;
  name: string;
  amount: number;
  date: string; // '' 表示不限日期
  reward: string;
  notified: boolean;
  /** 云同步：客户端生成的实体 UUID（即服务端 id，'' 表示尚未生成） */
  syncId: string = '';
  /** 云同步：本地最后修改时间（毫秒，0 表示未记录） */
  updatedAt: number = 0;
  /** 目标达成时间（毫秒，0 表示未达成；同步服务端 achievedAt） */
  achievedAt: number = 0;

  constructor(id: number, name: string, amount: number, date: string, reward: string, notified: boolean) {
    this.id = id;
    this.name = name;
    this.amount = amount;
    this.date = date;
    this.reward = reward;
    this.notified = notified;
  }
}

export class BeatPayroll {
  id: number;
  month: string; // YYYY-MM
  gross: number;
  net: number;
  payDate: string;
  paid: boolean;
  note: string;
  /** 云同步：客户端生成的实体 UUID（即服务端 id，'' 表示尚未生成） */
  syncId: string = '';
  /** 云同步：本地最后修改时间（毫秒，0 表示未记录） */
  updatedAt: number = 0;

  constructor(id: number, month: string, gross: number, net: number, payDate: string, paid: boolean, note: string) {
    this.id = id;
    this.month = month;
    this.gross = gross;
    this.net = net;
    this.payDate = payDate;
    this.paid = paid;
    this.note = note;
  }
}

export class BeatNotification {
  id: number;
  time: number;
  title: string;
  body: string;
  read: boolean;
  /** 通知类型：'' 本地通知（不上云）；'GOAL_ACHIEVED' 目标达成（可同步） */
  type: string = '';
  /** 关联目标 ID（目标达成通知指向 goal.syncId，服务端 goalId） */
  goalId: string = '';
  /** 云同步：客户端生成的实体 UUID（即服务端 id，'' 表示尚未生成） */
  syncId: string = '';
  /** 云同步：本地最后修改时间（毫秒，0 表示未记录） */
  updatedAt: number = 0;

  constructor(id: number, time: number, title: string, body: string, read: boolean) {
    this.id = id;
    this.time = time;
    this.title = title;
    this.body = body;
    this.read = read;
  }
}

/** 单条工时记录的云同步失败信息（sync_queue 中 rejected/failed/conflict 行镜像，UI 展示用） */
export class BeatSyncFailInfo {
  status: string = ''; // rejected / failed / conflict
  op: string = ''; // UPSERT / DELETE
  errorCode: number = 0;
  errorMessage: string = '';
}

/** 计时状态机：RUNNING / PAUSED / STOPPED（对齐接口文档状态机，本地仅用前两者） */
export class BeatTimerState {
  running: boolean = false;
  paused: boolean = false;
  startTs: number = 0;
  elapsed: number = 0;
  lapStartTs: number = 0;
  laps: BeatLap[] = [];
  startYmd: string = '';
  crossWarned: boolean = false;
  alertFired: boolean = false;
  /** 服务端计时会话 ID（API-TMR-02 登记后回填；'' 表示本地会话未上服务端） */
  sessionId: string = '';
}

export class BeatSplitEarn {
  normalH: number = 0;
  otH: number = 0;
  normalRate: number = 0;
  otRate: number = 0;
  totalEarn: number = 0;
}

export class BeatRangeStat {
  ms: number = 0;
  earn: number = 0;
  days: number = 0;
}

/** 区间统计摘要（本地计算 / 云端对账展示用） */
export class BeatStatSummary {
  totalDurationMs: number = 0;
  totalEarnCents: number = 0;
  workDays: number = 0;
  recordCount: number = 0;
  overtimeMs: number = 0;
}

export class BeatBarPoint {
  label: string = '';
  earn: number = 0;
}

export class BeatMonthBrief {
  otMs: number = 0;
  weekendDays: number = 0;
  holidayDays: number = 0;
  avgH: number = 0;
}

export class BeatCalCell {
  ymd: string = '';
  dayNum: number = 1;
  inMonth: boolean = true;
  isHoliday: boolean = false;
  isWeekend: boolean = false;
  isMakeup: boolean = false;
  isToday: boolean = false;
  hasRecord: boolean = false;
  shift: string = '';
}

/** 备份 JSON 结构（导入导出用） */
export class BeatBackup {
  app: string = 'beat-salary';
  version: number = 1;
  exportedAt: number = 0;
  settings: BeatSettings = new BeatSettings();
  records: Record<string, BeatWorkRecord[]> = {};
  schedule: Record<string, string> = {};
  goals: BeatGoal[] = [];
  payroll: BeatPayroll[] = [];
  notifications: BeatNotification[] = [];
}

/** 本地账号（华为账号登录后由后端返回的账号信息本地缓存，userId 为后端用户 ID） */
export class BeatAccount {
  userId: string = '';
  nickname: string = '';
  avatar: string = 'smile';
  avatarUrl: string = '';
  createdAt: number = 0;
}

/** 待同步队列中的一条变更（sync_queue 表行，changeId 持久化后不再变化） */
export class BeatSyncQueueItem {
  changeId: string = '';
  entityId: string = '';
  entityType: string = 'WORK_RECORD';
  op: string = 'UPSERT';
  baseVersion: number = 0;
  payload: string = '';
  clientUpdatedAt: number = 0;
  status: string = 'pending'; // pending / synced / rejected / conflict / failed
  requestId: string = '';
  retryCount: number = 0;
  nextRetryAt: number = 0;
  errorCode: number = 0;
  errorMessage: string = '';
  createdAt: number = 0;
}

/** 同步队列状态统计 */
export class BeatSyncQueueStats {
  pending: number = 0;
  synced: number = 0;
  rejected: number = 0;
  conflict: number = 0;
  failed: number = 0;
}

/** 手动"重试失败项"结果：重新入队（重生成/转 DELETE）与丢弃（记录已删且从未同步）条数 */
export class BeatSyncRetryOutcome {
  requeued: number = 0;
  dropped: number = 0;
}

/** 一页 Pull 变更的应用结果：落地条数与跳过条数（本地未上传修改/已应用/未接入实体） */
export class BeatSyncPullApply {
  applied: number = 0;
  skipped: number = 0;
  failed: number = 0;
}

/**
 * 本地迁移任务状态（MIG，kv 'migration_state' 持久化）：
 * migrationId / idempotencyKey / expectedCounts 三件套在创建任务前持久化，
 * 离线重试沿用同一值（服务端幂等去重）；status 为 '' 表示任务尚未创建成功。
 */
export class BeatMigrationState {
  migrationId: string = '';
  idempotencyKey: string = '';
  expectedCounts: BeatSyncEntityCounts = new BeatSyncEntityCounts();
  status: string = '';
  lastBatchNo: number = 0;
  expiresAt: number = 0;
  savedAt: number = 0;
  /** 服务端失败原因（FAILED 时展示，随任务状态一起覆盖本地） */
  failureReason: string = '';
}
