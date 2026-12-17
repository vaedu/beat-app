/**
 * 后端接口模型（对齐《Beat计薪_后端接口设计文档》V1.0 第 6.1 节）：
 * - 统一响应包装 { code, message, data } 逐接口定义 Envelope，JSON.parse 一次转换
 * - 请求体类字段名与文档严格一致
 */

/** 设备信息（API-AUTH-01.device，与 API-DEV-01 请求体同构） */
export class BeatApiDevice {
  deviceId: string = '';
  deviceName: string = '';
  deviceModel: string = '';
  osVersion: string = '';
  appVersion: string = '';
  deviceType: string = 'PHONE';
}

/** API-AUTH-01 请求体 */
export class BeatLoginReq {
  loginType: string = 'INTERACTIVE'; // INTERACTIVE | SILENT
  authorizationCode: string = '';
  device: BeatApiDevice = new BeatApiDevice();
}

/** 用户信息（UserInfo） */
export class BeatApiUser {
  userId: string = '';
  nickname: string | null = null;
  avatarUrl: string | null = null;
  status: string = 'ACTIVE';
  createdAt: number = 0;
  deletionScheduledAt: number | null = null;
}

/** API-AUTH-01 响应 data */
export class BeatLoginData {
  accessToken: string = '';
  refreshToken: string = '';
  tokenType: string = 'Bearer';
  expiresIn: number = 0;
  refreshExpiresIn: number = 0;
  user: BeatApiUser | null = null;
  isNewUser: boolean = false;
  hasCloudData: boolean = false;
  syncConsented: boolean = false;
  serverTime: number = 0;
}

/** API-AUTH-01 响应包装 */
export class BeatLoginEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatLoginData | null = null;
}

/** API-AUTH-02 请求体 */
export class BeatRefreshReq {
  refreshToken: string = '';
  deviceId: string = '';
}

/** API-AUTH-02 响应 data */
export class BeatRefreshData {
  accessToken: string = '';
  refreshToken: string = '';
  tokenType: string = 'Bearer';
  expiresIn: number = 0;
  refreshExpiresIn: number = 0;
  serverTime: number = 0;
}

/** API-AUTH-02 响应包装 */
export class BeatRefreshEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatRefreshData | null = null;
}

/** 通用空 data 响应包装（API-AUTH-03 退出登录等） */
export class BeatVoidEnvelope {
  code: number = -1;
  message: string = '';
  data: object | null = null;
}

/** API-AUTH-05/06 响应包装（data 为用户信息） */
export class BeatUserEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatApiUser | null = null;
}

/** API-AUTH-06 请求体 */
export class BeatDeleteAccountReq {
  confirm: boolean = true;
  reason: string = '';
}

/** API-TMR-01 计时会话分段（TimerSegment） */
export class BeatApiTimerSegment {
  segmentNo: number = 0;
  startAt: number = 0;
  endAt: number | null = null;
}

/** API-TMR-01 响应 data（当前活动计时会话；无活动会话时为 null） */
export class BeatApiTimerSession {
  sessionId: string = '';
  status: string = 'RUNNING'; // RUNNING | PAUSED | STOPPED | CANCELED
  workDate: string = '';
  startedAt: number = 0;
  segments: BeatApiTimerSegment[] = [];
  accumulatedMs: number = 0;
  startDeviceId: string = '';
  startDeviceName: string = '';
  lastOperatorDeviceId: string = '';
  /** API-TMR-02~04/06 响应附带：计薪规则快照（设置与记录快照共用，TMR-01 可能缺省） */
  ruleSnapshot: BeatSyncPayRule | null = null;
  version: number = 0;
  serverTime: number = 0;
}

/** API-TMR-01 响应包装 */
export class BeatTimerSessionEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatApiTimerSession | null = null;
}

// ==================== 计时会话写接口（API-TMR-02 ~ 06，文档 6.5） ====================

/** API-TMR-02 请求体（开始计时 / 离线补报开始，幂等键 = Idempotency-Key 头） */
export class BeatStartSessionReq {
  /** 客户端生成并持久化的会话 ID（补报开始沿用本地同一 ID） */
  sessionId: string = '';
  deviceId: string = '';
  startedAt: number = 0;
  workDate: string = '';
  ruleSnapshot: BeatSyncPayRule = new BeatSyncPayRule();
}

/** API-TMR-03/04/06 请求体（暂停 / 继续 / 取消；occurredAt 为操作实际发生的客户端时间） */
export class BeatTimerOpReq {
  deviceId: string = '';
  occurredAt: number = 0;
  /** 可选：会话版本号，0 表示不携带；不一致服务端返回 409/50002 */
  expectedVersion: number = 0;
}

/** API-TMR-05 请求体（结束计时并生成工时记录；record.id 即 recordId，重复提交幂等） */
export class BeatStopSessionReq {
  deviceId: string = '';
  occurredAt: number = 0;
  expectedVersion: number = 0;
  record: BeatSyncWorkRecordPayload = new BeatSyncWorkRecordPayload();
}

/** API-TMR-05 响应 data（服务端事务内落库记录并产生同步变更，客户端无需再 Push 这条记录） */
export class BeatStopSessionData {
  session: BeatApiTimerSession | null = null;
  record: BeatSyncServerRecord | null = null;
  /** 记录对应的同步游标；不用于推进 Pull 游标（Pull 游标只在 Pull 写入成功后推进） */
  syncCursor: string = '';
}

/** API-TMR-05 响应包装 */
export class BeatStopSessionEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatStopSessionData | null = null;
}

// ==================== 云同步（API-SYNC-01/04/05，文档 6.4 / 6.8） ====================

/** API-SYNC-04/05 云同步同意状态（ConsentStatus） */
export class BeatSyncConsent {
  consented: boolean = false;
  consentedAt: number | null = null;
  consentedPolicyVersion: string = '';
  currentPolicyVersion: string = '';
  revokedAt: number | null = null;
}

/** API-SYNC-05 请求体 */
export class BeatSyncConsentReq {
  consented: boolean = true;
  policyVersion: string = '';
}

/** API-SYNC-04/05 响应包装 */
export class BeatSyncConsentEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatSyncConsent | null = null;
}

/** EntityCounts：云端各类数据数量（API-SYNC-03 对账 / API-SYNC-06 清除结果） */
export class BeatSyncEntityCounts {
  settings: number = 0;
  workRecords: number = 0;
  segments: number = 0;
  goals: number = 0;
  schedules: number = 0;
  payrolls: number = 0;
  notifications: number = 0;
}

/** API-SYNC-03 响应 data（SyncStatus：服务端游标、云端数据量、活动计时会话，用于状态展示与对账） */
export class BeatSyncStatus {
  serverCursor: string = '';
  lastPushAt: number | null = null;
  lastPullAt: number | null = null;
  entityCounts: BeatSyncEntityCounts | null = null;
  hasActiveTimer: boolean = false;
}

/** API-SYNC-03 响应包装 */
export class BeatSyncStatusEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatSyncStatus | null = null;
}

/** API-SYNC-06 请求体（confirm 必须为 true） */
export class BeatSyncClearReq {
  confirm: boolean = true;
}

/** API-SYNC-06 响应 data（ClearCloudDataResult：各类删除数量 + 清除后的同意状态，恒为 false） */
export class BeatSyncClearData {
  deleted: BeatSyncEntityCounts | null = null;
  clearedAt: number = 0;
  consented: boolean = false;
}

/** API-SYNC-06 响应包装 */
export class BeatSyncClearEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatSyncClearData | null = null;
}

/** RateInput：自定义费率输入（文档 6.8） */
export class BeatSyncRateInput {
  raw: string = '';
  inputType: string = 'NONE'; // NONE / MULTIPLIER / UNIT_PRICE
  value: string = '';
}

/** PayRule：计薪规则（记录 ruleSnapshot） */
export class BeatSyncPayRule {
  payMode: string = 'STATUTORY'; // STATUTORY / CUSTOM
  baseRateCents: number = 0;
  overtimeThresholdMinutes: number = 480;
  customRates: Record<string, BeatSyncRateInput> | null = null;
}

/** PricingPart：分段内计价片段 */
export class BeatSyncPricingPart {
  rateType: string = 'NORMAL'; // NORMAL / OVERTIME / REST_DAY / HOLIDAY
  durationMs: number = 0;
  rateCentsPerHour: number = 0;
  amountCents: number = 0;
}

/** WorkSegment：工时分段 */
export class BeatSyncWorkSegment {
  id: string = '';
  segmentNo: number = 0;
  startAt: number = 0;
  endAt: number = 0;
  durationMs: number = 0;
  earnCents: number = 0;
  parts: BeatSyncPricingPart[] = [];
}

/** WorkRecord：Push 载荷（金额整数分、时间毫秒时间戳） */
export class BeatSyncWorkRecordPayload {
  id: string = '';
  workDate: string = '';
  startAt: number = 0;
  endAt: number = 0;
  durationMs: number = 0;
  totalEarnCents: number = 0;
  /** 可空枚举：MORNING / MIDDLE / NIGHT / REST；无值时为 null（不发空字符串） */
  shift: string | null = null;
  tags: string[] = [];
  note: string = '';
  crossDay: boolean = false;
  source: string = 'TIMER'; // TIMER / COPY / YESTERDAY / MANUAL / IMPORT / MIGRATION
  ruleSnapshot: BeatSyncPayRule = new BeatSyncPayRule();
  segments: BeatSyncWorkSegment[] = [];
}

/** Settings 开关组（文档 6.8 Settings.switches；animationEnabled 为设备本地设置不上送） */
export class BeatSyncSettingsSwitches {
  calendarEnabled: boolean = true;
  monthlySummaryEnabled: boolean = true;
  rewardPopupEnabled: boolean = true;
  crossDayDetect: boolean = true;
  welcomeEnabled: boolean = false;
}

/** Settings 主题色组（theme.themeColor/timeColor/amountColor） */
export class BeatSyncSettingsTheme {
  themeColor: string = '';
  timeColor: string = '';
  amountColor: string = '';
}

/**
 * Settings Push 载荷（文档 6.8 Settings；version/updatedAt 为服务端字段不上送）：
 * fieldUpdatedAt 为字段级最后修改时间（键为字段路径如 payRule.baseRateCents），
 * 服务端据此做字段级合并（FIELD_MERGED）
 */
export class BeatSyncSettingsPayload {
  payRule: BeatSyncPayRule = new BeatSyncPayRule();
  switches: BeatSyncSettingsSwitches = new BeatSyncSettingsSwitches();
  timerReminderMinutes: number = 0;
  motivationSource: string = 'LOCAL'; // LOCAL / ONLINE / CUSTOM / MIXED
  customMotivations: string[] = [];
  theme: BeatSyncSettingsTheme = new BeatSyncSettingsTheme();
  onboarded: boolean = false;
  toolsOrder: number[] = [];
  toolsHidden: number[] = [];
  fieldUpdatedAt: Record<string, number> = {};
}

/**
 * Goal Push 载荷（文档 6.8 Goal；version/updatedAt/deleted 为服务端字段不上送）：
 * targetDate '' 不限日期；rewardText 可空；achievedAt 0 表示未达成
 */
export class BeatSyncGoalPayload {
  id: string = '';
  name: string = '';
  targetAmountCents: number = 0;
  targetDate: string | null = null;
  rewardText: string | null = null;
  achievedAt: number | null = null;
}

/** 服务端 Goal（Pull 载荷 / CONFLICT serverPayload，含 version/updatedAt/deleted） */
export class BeatSyncServerGoal {
  id: string = '';
  name: string = '';
  targetAmountCents: number = 0;
  targetDate: string | null = null;
  rewardText: string | null = null;
  achievedAt: number | null = null;
  version: number = 0;
  updatedAt: number = 0;
  deleted: boolean = false;
}

/** Schedule Push 载荷（id 即日期 YYYY-MM-DD；shift 必填枚举） */
export class BeatSyncSchedulePayload {
  id: string = '';
  date: string = '';
  shift: string = 'MORNING'; // MORNING / MIDDLE / NIGHT / REST
}

/** 服务端 Schedule（Pull 载荷 / CONFLICT serverPayload） */
export class BeatSyncServerSchedule {
  id: string = '';
  date: string = '';
  shift: string = 'MORNING';
  version: number = 0;
  updatedAt: number = 0;
  deleted: boolean = false;
}

/** Payroll Push 载荷（payMonth 必填 YYYY-MM；payDate/note 可空） */
export class BeatSyncPayrollPayload {
  id: string = '';
  payMonth: string = '';
  payDate: string | null = null;
  grossCents: number = 0;
  netCents: number = 0;
  received: boolean = false;
  note: string | null = null;
}

/** 服务端 Payroll（Pull 载荷 / CONFLICT serverPayload） */
export class BeatSyncServerPayroll {
  id: string = '';
  payMonth: string = '';
  payDate: string | null = null;
  grossCents: number = 0;
  netCents: number = 0;
  received: boolean = false;
  note: string | null = null;
  version: number = 0;
  updatedAt: number = 0;
  deleted: boolean = false;
}

/**
 * Notification Push 载荷（type 仅 GOAL_ACHIEVED；title 必填；content/goalId 可空）：
 * 仅目标达成通知上云，其余本地通知不上送
 */
export class BeatSyncNotificationPayload {
  id: string = '';
  type: string = 'GOAL_ACHIEVED';
  title: string = '';
  content: string | null = null;
  goalId: string | null = null;
  read: boolean = false;
  createdAt: number = 0;
}

/** 服务端 Notification（Pull 载荷 / CONFLICT serverPayload） */
export class BeatSyncServerNotification {
  id: string = '';
  type: string = 'GOAL_ACHIEVED';
  title: string = '';
  content: string | null = null;
  goalId: string | null = null;
  read: boolean = false;
  createdAt: number = 0;
  version: number = 0;
  updatedAt: number = 0;
  deleted: boolean = false;
}

/** SyncChange：一条待推送变更 */
export class BeatSyncPushChange {
  changeId: string = '';
  entityType: string = 'WORK_RECORD';
  entityId: string = '';
  op: string = 'UPSERT'; // UPSERT / DELETE
  baseVersion: number = 0;
  clientUpdatedAt: number = 0;
  /** UPSERT 载荷：WORK_RECORD → WorkRecord；SETTINGS → Settings；GOAL/SCHEDULE/PAYROLL/NOTIFICATION → 对应载荷；DELETE 为 null */
  payload: BeatSyncWorkRecordPayload | BeatSyncSettingsPayload | BeatSyncGoalPayload |
    BeatSyncSchedulePayload | BeatSyncPayrollPayload | BeatSyncNotificationPayload | null = null;
}

/** API-SYNC-01 请求体（SyncPushRequest） */
export class BeatSyncPushReq {
  requestId: string = '';
  deviceId: string = '';
  changes: BeatSyncPushChange[] = [];
}

/**
 * 服务端工时记录（serverPayload / conflictCopy，文档 6.8 WorkRecord + version/updatedAt/deleted/conflictOf）：
 * CONFLICT 时 serverPayload 为服务端权威内容，conflictCopy 为按本地修改生成的冲突副本
 */
export class BeatSyncServerRecord {
  id: string = '';
  workDate: string = '';
  startAt: number = 0;
  endAt: number = 0;
  durationMs: number = 0;
  totalEarnCents: number = 0;
  shift: string | null = null;
  tags: string[] = [];
  note: string = '';
  crossDay: boolean = false;
  source: string = 'TIMER';
  ruleSnapshot: BeatSyncPayRule = new BeatSyncPayRule();
  segments: BeatSyncWorkSegment[] = [];
  version: number = 0;
  updatedAt: number = 0;
  deleted: boolean = false;
  /** 冲突副本指向原记录 ID；非副本为 null */
  conflictOf: string | null = null;
}

/** SyncPushItemResult：单条变更处理结果 */
export class BeatSyncPushItemResult {
  changeId: string = '';
  entityType: string = '';
  entityId: string = '';
  status: string = 'ACCEPTED'; // ACCEPTED / DUPLICATE / CONFLICT / REJECTED
  newVersion: number = -1;
  resolution: string = '';
  errorCode: number = 0;
  errorMessage: string = '';
  /** CONFLICT/DUPLICATE 时的服务端权威内容：工时记录/设置/目标/排班/台账/通知（serverPayload/conflictCopy）或设置（FIELD_MERGED 合并结果） */
  serverPayload: BeatSyncServerRecord | BeatSyncSettingsPayload | BeatSyncServerGoal |
    BeatSyncServerSchedule | BeatSyncServerPayroll | BeatSyncServerNotification | null = null;
  /** CONFLICT_COPY_CREATED 时按本地修改生成的冲突副本 */
  conflictCopy: BeatSyncServerRecord | null = null;
}

/** API-SYNC-01 响应 data（SyncPushResult） */
export class BeatSyncPushData {
  requestId: string = '';
  results: BeatSyncPushItemResult[] = [];
  /** 仅表示 Push 处理位置：不能用来推进 Pull 游标（含其他设备本机未拉取的变更，推进会永久跳过），Pull 游标只能由 Pull 结果推进 */
  serverCursor: string = '';
  serverTime: number = 0;
}

/** API-SYNC-01 响应包装 */
export class BeatSyncPushEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatSyncPushData | null = null;
}

/** SyncServerChange：一条云端增量变更（文档 6.8；DELETE 无 payload） */
export class BeatSyncServerChange {
  seq: string = '';
  entityType: string = 'WORK_RECORD'; // WORK_RECORD / SETTINGS / GOAL / SCHEDULE / PAYROLL / NOTIFICATION
  entityId: string = '';
  op: string = 'UPSERT'; // UPSERT / DELETE
  version: number = 0;
  updatedAt: number = 0;
  originDeviceId: string = '';
  /** UPSERT 载荷：WORK_RECORD → WorkRecord（含 version/updatedAt/deleted）；SETTINGS → Settings；GOAL/SCHEDULE/PAYROLL/NOTIFICATION → 对应服务端模型；DELETE 为 null */
  payload: BeatSyncServerRecord | BeatSyncSettingsPayload | BeatSyncServerGoal |
    BeatSyncServerSchedule | BeatSyncServerPayroll | BeatSyncServerNotification | null = null;
}

/** API-SYNC-02 响应 data（SyncPullResult） */
export class BeatSyncPullData {
  changes: BeatSyncServerChange[] = [];
  /** 本页最后一条的游标；客户端写入本地成功后再保存 */
  nextCursor: string = '';
  hasMore: boolean = false;
  /** 游标过旧/无效，需清空游标全量重拉 */
  fullSyncRequired: boolean = false;
  serverTime: number = 0;
}

/** API-SYNC-02 响应包装 */
export class BeatSyncPullEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatSyncPullData | null = null;
}

// ==================== 游客数据迁移（API-MIG-01~04，文档 6.3） ====================

/** API-MIG-01 请求体（MigrationCreateRequest）：migrationId 客户端生成，重复创建返回同一任务 */
export class BeatMigrationCreateReq {
  migrationId: string = '';
  deviceId: string = '';
  appVersion: string = '';
  schemaVersion: number = 1;
  expectedCounts: BeatSyncEntityCounts = new BeatSyncEntityCounts();
}

/** MigrationTask：迁移任务（API-MIG-01/03 响应 data，字段一致） */
export class BeatMigrationTask {
  migrationId: string = '';
  status: string = 'CREATED'; // CREATED / UPLOADING / COMPLETED / FAILED
  expectedCounts: BeatSyncEntityCounts | null = null;
  receivedCounts: BeatSyncEntityCounts | null = null;
  acceptedCount: number = 0;
  dedupedCount: number = 0;
  conflictCopyCount: number = 0;
  lastBatchNo: number = 0;
  failureReason: string | null = null;
  createdAt: number = 0;
  updatedAt: number = 0;
  expiresAt: number = 0;
}

/** API-MIG-01/03 响应包装 */
export class BeatMigrationTaskEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatMigrationTask | null = null;
}

/** MigrationItem：一条待迁移游客数据（API-MIG-02 items 元素，载荷结构与同步实体一致） */
export class BeatMigrationItem {
  entityType: string = 'WORK_RECORD'; // SETTINGS / WORK_RECORD / GOAL / SCHEDULE / PAYROLL / NOTIFICATION
  entityId: string = '';
  clientUpdatedAt: number = 0;
  /** 实体载荷：WORK_RECORD → WorkRecord；SETTINGS → Settings；GOAL/SCHEDULE/PAYROLL/NOTIFICATION → 对应载荷 */
  payload: BeatSyncWorkRecordPayload | BeatSyncSettingsPayload | BeatSyncGoalPayload |
    BeatSyncSchedulePayload | BeatSyncPayrollPayload | BeatSyncNotificationPayload | null = null;
}

/** API-MIG-02 请求体（MigrationBatchRequest：batchNo 从 1 递增、items 建议 ≤200） */
export class BeatMigrationBatchReq {
  batchNo: number = 1;
  items: BeatMigrationItem[] = [];
}

/** 被拒条目及原因（MigrationBatchResult.rejected 元素） */
export class BeatMigrationRejectedItem {
  entityId: string = '';
  reason: string = '';
}

/** API-MIG-02 响应 data（MigrationBatchResult） */
export class BeatMigrationBatchData {
  batchNo: number = 0;
  accepted: number = 0;
  deduplicated: number = 0;
  conflictCopies: number = 0;
  rejected: BeatMigrationRejectedItem[] = [];
  task: BeatMigrationTask | null = null;
}

/** API-MIG-02 响应包装 */
export class BeatMigrationBatchEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatMigrationBatchData | null = null;
}

/** commit totals：游客记录总时长/总金额（API-MIG-04 关键字段校验值） */
export class BeatMigrationTotals {
  totalDurationMs: number = 0;
  totalEarnCents: number = 0;
}

/** API-MIG-04 请求体（MigrationCommitRequest） */
export class BeatMigrationCommitReq {
  expectedCounts: BeatSyncEntityCounts = new BeatSyncEntityCounts();
  totals: BeatMigrationTotals = new BeatMigrationTotals();
}

/** API-MIG-04 响应 data（MigrationCommitResult：COMPLETED 返回 syncCursor；FAILED 说明 mismatches） */
export class BeatMigrationCommitData {
  status: string = 'FAILED'; // COMPLETED / FAILED
  task: BeatMigrationTask | null = null;
  serverCounts: BeatSyncEntityCounts | null = null;
  mismatches: string[] = [];
  syncCursor: string = '';
}

/** API-MIG-04 响应包装 */
export class BeatMigrationCommitEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatMigrationCommitData | null = null;
}

/** 迁移导出（BeatStore.buildMigrationExport）：确定性排序的全部迁移条目 + commit 校验用总量 */
export class BeatMigrationExport {
  items: BeatMigrationItem[] = [];
  totals: BeatMigrationTotals = new BeatMigrationTotals();
}

/** API-FBK-01 响应 data：反馈附件上传结果 */
export class BeatFeedbackAttachmentData {
  feedbackId: string = '';
  url: string = '';
}

/** API-FBK-01 响应包装 */
export class BeatFeedbackAttachmentEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatFeedbackAttachmentData | null = null;
}

/** API-FBK-02 请求体（SubmitFeedbackRequest） */
export class BeatFeedbackSubmitReq {
  feedbackId: string = '';
  type: string = 'PROBLEM'; // PROBLEM / SUGGESTION / EXPERIENCE
  content: string = '';
}

/** API-FBK-02 响应 data */
export class BeatFeedbackSubmitData {
  feedbackId: string = '';
  submittedAt: number = 0;
}

/** API-FBK-02 响应包装 */
export class BeatFeedbackSubmitEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatFeedbackSubmitData | null = null;
}

/** API-STA-01 响应 data：云端对账统计摘要 */
export class BeatStatsSummaryData {
  totalDurationMs: number = 0;
  totalEarnCents: number = 0;
  workDays: number = 0;
  recordCount: number = 0;
  overtimeMs: number = 0;
}

/** API-STA-01 响应包装 */
export class BeatStatsSummaryEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatStatsSummaryData | null = null;
}
