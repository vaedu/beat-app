/**
 * 数据仓库：RDB（beat_salary.db）持久化 + 内存状态
 * 表：work_record / schedule / goal / payroll / notification / kv（设置、标志、计时状态）
 * 跨组件刷新机制：AppStorage('beatVersion') 版本号 + 页面 @StorageLink @Watch
 */
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatHoliday } from '../service/BeatHoliday';
import { BeatSyncMapper } from '../utils/BeatSyncMapper';
import {
  BeatSyncWorkRecordPayload, BeatSyncServerRecord, BeatSyncPushItemResult, BeatSyncSettingsPayload,
  BeatSyncServerChange, BeatSyncServerGoal, BeatSyncServerSchedule, BeatSyncServerPayroll,
  BeatSyncServerNotification, BeatSyncSchedulePayload, BeatSyncEntityCounts,
  BeatMigrationItem, BeatMigrationExport
} from '../api/BeatApiModels';
import {
  BeatSettings, BeatWorkRecord, BeatLap, BeatGoal, BeatPayroll, BeatNotification,
  BeatTimerState, BeatRangeStat, BeatBarPoint, BeatMonthBrief, BeatBackup, BeatAccount,
  BeatSyncQueueItem, BeatSyncQueueStats, BeatSyncRetryOutcome, BeatSyncPullApply, BeatSyncFailInfo,
  BeatMigrationState, BeatStatSummary
} from '../model/BeatModels';

/** 排班表行（补录查询用） */
class BeatScheduleRow {
  ymd: string = '';
  shift: string = '';
  updatedAt: number = 0;
}

const BEAT_DB_DDL: string[] = [
  'CREATE TABLE IF NOT EXISTS work_record (' +
  'id TEXT PRIMARY KEY, ymd TEXT NOT NULL, start INTEGER NOT NULL, end INTEGER NOT NULL,' +
  'duration INTEGER NOT NULL, total_earn REAL NOT NULL, laps TEXT NOT NULL,' +
  "shift TEXT NOT NULL DEFAULT '', tags TEXT NOT NULL DEFAULT '[]'," +
  "note TEXT NOT NULL DEFAULT '', conflict_of TEXT NOT NULL DEFAULT ''," +
  'updated_at INTEGER NOT NULL)',
  'CREATE TABLE IF NOT EXISTS schedule (ymd TEXT PRIMARY KEY, shift TEXT NOT NULL,' +
  'updated_at INTEGER NOT NULL DEFAULT 0)',
  'CREATE TABLE IF NOT EXISTS goal (' +
  'id INTEGER PRIMARY KEY, name TEXT NOT NULL, amount REAL NOT NULL,' +
  "date TEXT NOT NULL DEFAULT '', reward TEXT NOT NULL DEFAULT '', notified INTEGER NOT NULL DEFAULT 0," +
  "sync_id TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0," +
  'achieved_at INTEGER NOT NULL DEFAULT 0)',
  'CREATE TABLE IF NOT EXISTS payroll (' +
  'id INTEGER PRIMARY KEY, month TEXT NOT NULL, gross REAL NOT NULL, net REAL NOT NULL,' +
  "pay_date TEXT NOT NULL DEFAULT '', paid INTEGER NOT NULL DEFAULT 0, note TEXT NOT NULL DEFAULT ''," +
  "sync_id TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0)",
  'CREATE TABLE IF NOT EXISTS notification (' +
  'id INTEGER PRIMARY KEY, time INTEGER NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,' +
  "read INTEGER NOT NULL DEFAULT 0, type TEXT NOT NULL DEFAULT '', goal_id TEXT NOT NULL DEFAULT ''," +
  "sync_id TEXT NOT NULL DEFAULT '', updated_at INTEGER NOT NULL DEFAULT 0)",
  'CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
  'CREATE TABLE IF NOT EXISTS sync_queue (' +
  'change_id TEXT PRIMARY KEY, owner_id TEXT NOT NULL DEFAULT \'\', entity_id TEXT NOT NULL, entity_type TEXT NOT NULL,' +
  "op TEXT NOT NULL, base_version INTEGER NOT NULL DEFAULT 0, payload TEXT NOT NULL," +
  'client_updated_at INTEGER NOT NULL, status TEXT NOT NULL,' +
  "request_id TEXT NOT NULL DEFAULT '', retry_count INTEGER NOT NULL DEFAULT 0," +
  'next_retry_at INTEGER NOT NULL DEFAULT 0, new_version INTEGER NOT NULL DEFAULT -1,' +
  'error_code INTEGER NOT NULL DEFAULT 0, error_message TEXT NOT NULL DEFAULT \'\',' +
  'created_at INTEGER NOT NULL)',
  'CREATE TABLE IF NOT EXISTS sync_entity (' +
  'entity_id TEXT NOT NULL, owner_id TEXT NOT NULL DEFAULT \'\', version INTEGER NOT NULL,' +
  'synced_at INTEGER NOT NULL, PRIMARY KEY(owner_id, entity_id))',
  'CREATE INDEX IF NOT EXISTS idx_record_ymd ON work_record(ymd)',
  'CREATE INDEX IF NOT EXISTS idx_sync_queue_status ON sync_queue(status, next_retry_at)'
];

/** 旧库升级（列已存在时忽略异常） */
const BEAT_DB_MIGRATIONS: string[] = [
  "ALTER TABLE work_record ADD COLUMN conflict_of TEXT NOT NULL DEFAULT ''",
  'ALTER TABLE schedule ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
  "ALTER TABLE goal ADD COLUMN sync_id TEXT NOT NULL DEFAULT ''",
  'ALTER TABLE goal ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE goal ADD COLUMN achieved_at INTEGER NOT NULL DEFAULT 0',
  "ALTER TABLE payroll ADD COLUMN sync_id TEXT NOT NULL DEFAULT ''",
  'ALTER TABLE payroll ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
  "ALTER TABLE notification ADD COLUMN type TEXT NOT NULL DEFAULT ''",
  "ALTER TABLE notification ADD COLUMN goal_id TEXT NOT NULL DEFAULT ''",
  "ALTER TABLE notification ADD COLUMN sync_id TEXT NOT NULL DEFAULT ''",
  'ALTER TABLE notification ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0'
];
/** 临时性被拒最大自动重推次数（超过停在 rejected，仅手动"重试失败项"可重试） */
const MAX_REJECTED_RETRY: number = 5;
const TAG: string = 'BeatStore';
const DOMAIN: number = 0x0001;

export class BeatStore {
  private static inst: BeatStore | null = null;
  private static initPromise: Promise<void> | null = null;

  static getInstance(): BeatStore {
    if (BeatStore.inst === null) {
      BeatStore.inst = new BeatStore();
    }
    return BeatStore.inst;
  }

  private rdb: relationalStore.RdbStore | null = null;
  private seq: number = 0;

  settings: BeatSettings = new BeatSettings();
  records: Map<string, BeatWorkRecord[]> = new Map<string, BeatWorkRecord[]>();
  schedule: Map<string, string> = new Map<string, string>();
  goals: BeatGoal[] = [];
  payroll: BeatPayroll[] = [];
  notifications: BeatNotification[] = [];
  welcomed: boolean = false;
  onboarded: boolean = false;
  guidePromptSkip: boolean = false;
  /** 运行中的计时器引用（供统计页合并当日实时数据） */
  activeTimer: BeatTimerState | null = null;
  /** 本地账号（null = 游客） */
  account: BeatAccount | null = null;
  /** 本机当前业务数据归属账号 ID（'' = 游客/未绑定；非空且与当前账号不一致时暂停同步） */
  private dataOwnerId: string = '';
  /** 隐私政策已同意（PRV-001） */
  privacyAgreed: boolean = false;
  /** 游客数据丢失提示：设置页一次（GST-006） */
  gstTipSettings: boolean = false;
  /** 游客数据丢失提示：首次归档记录后一次（GST-006） */
  gstTipRecord: boolean = false;
  /** 云同步同意（PRV-009/010）：账号级，由登录响应 / consent 接口刷新并持久化 */
  syncConsented: boolean = false;
  /** 已同意的隐私政策版本（云端同步同意时展示的版本） */
  syncPolicyVersion: string = '';
  /** 记录同步失败镜像：记录 id → 失败信息（sync_queue rejected/failed/conflict 行，UI 标注用） */
  syncFails: Map<string, BeatSyncFailInfo> = new Map<string, BeatSyncFailInfo>();
  /** 新记录入队回调（BeatSync 注册，避免数据层反向依赖服务层） */
  onSyncEnqueued: (() => void) | null = null;
  /** 版本号批量合并：账号提交期间只触发一次页面刷新 */
  private versionBatchDepth: number = 0;
  private versionBatchDirty: boolean = false;

  private db(): relationalStore.RdbStore {
    if (this.rdb === null) {
      throw new Error('BeatStore not initialized');
    }
    return this.rdb;
  }

  /** 本地事务：业务数据写入与 sync_queue 入队同事务提交/回滚，杜绝"本地数据已变化但没入队" */
  private async withTx(fn: () => Promise<void>): Promise<void> {
    this.db().beginTransaction();
    try {
      await fn();
      this.db().commit();
    } catch (e) {
      this.db().rollBack();
      throw e as Error;
    }
  }

  static async init(ctx: common.Context): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    if (BeatStore.initPromise !== null) {
      return BeatStore.initPromise;
    }
    BeatStore.initPromise = store.doInit(ctx);
    return BeatStore.initPromise;
  }

  private async doInit(ctx: common.Context): Promise<void> {
    const conf: relationalStore.StoreConfig = {
      name: 'beat_salary.db',
      securityLevel: relationalStore.SecurityLevel.S1
    };
    this.rdb = await relationalStore.getRdbStore(ctx, conf);
    for (let i = 0; i < BEAT_DB_DDL.length; i++) {
      await this.db().executeSql(BEAT_DB_DDL[i]);
    }
    for (let i = 0; i < BEAT_DB_MIGRATIONS.length; i++) {
      try {
        await this.db().executeSql(BEAT_DB_MIGRATIONS[i]);
      } catch (e) {
        // 列已存在，跳过
      }
    }
    await this.migrateSyncSchema();
    await this.loadSettings();
    await this.loadAllData();
    await this.loadFlags();
    await this.loadAccountAndFlags();
    await this.refreshSyncFailMap();
  }

  /** 旧库升级：sync_queue 增加 owner_id；sync_entity 重建为 (owner_id, entity_id) 复合主键 */
  private async migrateSyncSchema(): Promise<void> {
    let rs: relationalStore.ResultSet = await this.db().querySql("PRAGMA table_info('sync_queue')");
    let queueHasOwner: boolean = false;
    while (rs.goToNextRow()) {
      if (rs.getString(rs.getColumnIndex('name')) === 'owner_id') {
        queueHasOwner = true;
      }
    }
    rs.close();
    if (!queueHasOwner) {
      try {
        await this.db().executeSql("ALTER TABLE sync_queue ADD COLUMN owner_id TEXT NOT NULL DEFAULT ''");
      } catch (e) {
        // 列已存在，跳过
      }
    }
    try {
      await this.db().executeSql(
        'CREATE INDEX IF NOT EXISTS idx_sync_queue_owner ON sync_queue(owner_id, status, next_retry_at)');
    } catch (e) {
      // 索引已存在，跳过
    }
    let entHasOwner: boolean = false;
    rs = await this.db().querySql("PRAGMA table_info('sync_entity')");
    while (rs.goToNextRow()) {
      if (rs.getString(rs.getColumnIndex('name')) === 'owner_id') {
        entHasOwner = true;
      }
    }
    rs.close();
    if (!entHasOwner) {
      await this.db().executeSql('ALTER TABLE sync_entity RENAME TO sync_entity_old');
      await this.db().executeSql('CREATE TABLE sync_entity (entity_id TEXT NOT NULL,' +
        " owner_id TEXT NOT NULL DEFAULT '', version INTEGER NOT NULL, synced_at INTEGER NOT NULL," +
        ' PRIMARY KEY(owner_id, entity_id))');
      await this.db().executeSql("INSERT OR IGNORE INTO sync_entity (entity_id, owner_id, version, synced_at)" +
        " SELECT entity_id, '', version, synced_at FROM sync_entity_old");
      await this.db().executeSql('DROP TABLE sync_entity_old');
    }
  }

  /** 当前账号 ID（游客返回空字符串） */
  getCurrentAccountId(): string {
    return this.account !== null ? this.account.userId : '';
  }

  /** 本机业务数据归属账号 ID（监控/调试与归属冲突判断用） */
  getLocalDataOwnerId(): string {
    return this.dataOwnerId;
  }

  /** 本地数据归属账号与当前登录账号不一致（非游客归属且账号不同） */
  hasOwnerMismatch(): boolean {
    const accId: string = this.getCurrentAccountId();
    return accId.length > 0 && this.dataOwnerId.length > 0 && accId !== this.dataOwnerId;
  }

  getSyncQueueOwnerId(): string {
    return this.queueOwnerId();
  }

  /** 当前同步队列读取/写入使用的 owner（登录账号优先，游客回退本地数据归属） */
  private queueOwnerId(): string {
    const accId: string = this.getCurrentAccountId();
    return accId.length > 0 ? accId : this.dataOwnerId;
  }

  private syncKeyForOwner(ownerId: string, base: string): string {
    return base + '@' + (ownerId.length > 0 ? ownerId : 'guest');
  }

  private syncKey(base: string): string {
    return this.syncKeyForOwner(this.queueOwnerId(), base);
  }

  private queuePred(): relationalStore.RdbPredicates {
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
    pred.equalTo('owner_id', this.queueOwnerId());
    return pred;
  }

  private entityPred(): relationalStore.RdbPredicates {
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
    pred.equalTo('owner_id', this.queueOwnerId());
    return pred;
  }

  private async insertQueueRow(row: relationalStore.ValuesBucket): Promise<void> {
    row['owner_id'] = this.queueOwnerId();
    await this.insertQueueRow(row);
  }

  private async insertSyncEntity(ent: relationalStore.ValuesBucket): Promise<void> {
    ent['owner_id'] = this.queueOwnerId();
    await this.insertSyncEntity(ent);
  }

  /** 同步写入是否允许：已登录（需明确账号 ID）且同意云同步且本地数据归属与当前账号一致 */
  canSyncNow(): boolean {
    return this.account !== null && this.account.userId.length > 0 &&
      this.syncConsented && !this.hasOwnerMismatch();
  }

  /** 本机是否存在任意业务数据（记录/排班/目标/台账/通知；不含默认设置） */
  private hasAnyLocalBusinessData(): boolean {
    let n: number = 0;
    this.records.forEach((list: BeatWorkRecord[]) => {
      n += list.length;
    });
    return n > 0 || this.goals.length > 0 || this.payroll.length > 0 ||
      this.schedule.size > 0 || this.notifications.length > 0;
  }

  /**
   * 本机业务数据为空时的同步自愈：如果本地没有任何业务数据且队列里没有待删除墓碑，
   * 清空旧队列/版本表并把 Pull 游标归零，保证后续同步从云端全量拉回数据。
   * 返回是否执行了重置。
   */
  async repairEmptyLocalSyncStateIfNeeded(): Promise<boolean> {
    if (!this.canSyncNow() || this.hasAnyLocalBusinessData()) {
      return false;
    }
    const predDel: relationalStore.RdbPredicates = this.queuePred();
    predDel.equalTo('op', 'DELETE');
    const rsDel: relationalStore.ResultSet = await this.db().query(predDel);
    const hasDeleteTombstone: boolean = rsDel.rowCount > 0;
    rsDel.close();
    if (hasDeleteTombstone) {
      return false;
    }
    await this.db().delete(this.queuePred());
    await this.db().delete(this.entityPred());
    await this.kvSet(this.syncKey('sync_cursor'), '0');
    await this.kvSet(this.syncKey('sync_backfill_done'), '1');
    await this.kvSet(this.syncKey('sync_backfill_done_v2'), '1');
    this.syncFails = new Map<string, BeatSyncFailInfo>();
    hilog.info(DOMAIN, TAG,
      '同步自愈：本机无业务数据，重置队列/版本/游标以全量拉取云端 accountId=%{public}s dataOwnerId=%{public}s reason=EMPTY_LOCAL_FULL_REPULL',
      this.getCurrentAccountId(), this.getLocalDataOwnerId());
    this.bumpVersion();
    return true;
  }

  /** 是否存在未归属（owner_id=''）的旧版本同步队列/版本数据（可能存在历史账号数据，不能静默绑定新账号） */
  async hasUnownedLegacySyncData(): Promise<boolean> {
    const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
    predQ.equalTo('owner_id', '');
    const rsQ: relationalStore.ResultSet = await this.db().query(predQ);
    const hasQ: boolean = rsQ.rowCount > 0;
    rsQ.close();
    if (hasQ) {
      return true;
    }
    const predE: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
    predE.equalTo('owner_id', '');
    const rsE: relationalStore.ResultSet = await this.db().query(predE);
    const hasE: boolean = rsE.rowCount > 0;
    rsE.close();
    return hasE;
  }

  /**
   * 旧版本/游客数据首次归属：本地数据尚无归属账号时，把数据归属与遗留 owner='' 队列/同步键
   * 迁移到当前账号；已有归属账号时不触碰，避免跨账号覆盖。
   */
  async adoptUnownedLegacyData(ownerId: string): Promise<void> {
    if (ownerId.length === 0 || this.dataOwnerId.length > 0) {
      return;
    }
    this.dataOwnerId = ownerId;
    await this.kvSet('local_data_owner_id', ownerId);
    const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
    predQ.equalTo('owner_id', '');
    const rowQ: relationalStore.ValuesBucket = { 'owner_id': ownerId };
    await this.db().update(rowQ, predQ);
    const predE: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
    predE.equalTo('owner_id', '');
    const rowE: relationalStore.ValuesBucket = { 'owner_id': ownerId };
    await this.db().update(rowE, predE);
    const oldKeys: string[] = ['sync_consented', 'sync_policy_version', 'sync_cursor',
      'sync_backfill_done', 'sync_backfill_done_v2'];
    for (let i = 0; i < oldKeys.length; i++) {
      const oldVal: string | null = await this.kvGet(oldKeys[i]);
      if (oldVal !== null) {
        const newKey: string = this.syncKeyForOwner(ownerId, oldKeys[i]);
        if (await this.kvGet(newKey) === null) {
          await this.kvSet(newKey, oldVal);
        }
      }
    }
    this.syncConsented = await this.kvGet(this.syncKeyForOwner(ownerId, 'sync_consented')) === '1';
    const pv: string | null = await this.kvGet(this.syncKeyForOwner(ownerId, 'sync_policy_version'));
    this.syncPolicyVersion = pv === null ? '' : pv;
  }

  private async kvDelete(key: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('kv');
    pred.equalTo('k', key);
    await this.db().delete(pred);
  }

  beginVersionBatch(): void {
    this.versionBatchDepth++;
  }

  endVersionBatch(): void {
    if (this.versionBatchDepth > 0) {
      this.versionBatchDepth--;
    }
    if (this.versionBatchDepth === 0 && this.versionBatchDirty) {
      this.versionBatchDirty = false;
      this.flushVersionBump();
    }
  }

  private flushVersionBump(): void {
    let v: number | undefined = AppStorage.get<number>('beatVersion');
    if (v === undefined) {
      v = 0;
    }
    AppStorage.setOrCreate('beatVersion', v + 1);
  }

  bumpVersion(): void {
    if (this.versionBatchDepth > 0) {
      this.versionBatchDirty = true;
      return;
    }
    this.flushVersionBump();
  }

  /** 新工时记录 ID：UUID（接口文档 1.6 资源级幂等，record.id 由客户端生成） */
  nextId(): string {
    this.seq++;
    return util.generateRandomUUID();
  }

  nextNum(): number {
    this.seq++;
    return Date.now() + this.seq;
  }

  // ==================== kv ====================

  private async kvGet(key: string): Promise<string | null> {
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('kv');
    pred.equalTo('k', key);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    let v: string | null = null;
    if (rs.goToNextRow()) {
      v = rs.getString(rs.getColumnIndex('v'));
    }
    rs.close();
    return v;
  }

  private async kvSet(key: string, val: string): Promise<void> {
    const row: relationalStore.ValuesBucket = { 'k': key, 'v': val };
    await this.db().insert('kv', row, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  /** 公共 kv 文本读取（汇率表等本地缓存用；键不存在返回 null） */
  async kvTextGet(key: string): Promise<string | null> {
    return this.kvGet(key);
  }

  /** 公共 kv 文本写入（UPSERT 持久化） */
  async kvTextSet(key: string, val: string): Promise<void> {
    await this.kvSet(key, val);
  }

  // ==================== 设置 ====================

  private async loadSettings(): Promise<void> {
    const raw: string | null = await this.kvGet('settings');
    if (raw !== null && raw.length > 0) {
      const parsed: BeatSettings = JSON.parse(raw) as BeatSettings;
      if (parsed !== null && parsed !== undefined) {
        BeatStore.normalizeSettings(parsed);
        this.settings = parsed;
      }
    }
  }

  /** 旧版本设置 JSON 缺失新字段时补默认值 */
  static normalizeSettings(s: BeatSettings): void {
    if (s.toolsOrder === undefined || s.toolsOrder === null) {
      s.toolsOrder = [];
    }
    if (s.toolsHidden === undefined || s.toolsHidden === null) {
      s.toolsHidden = [];
    }
    if (s.silentNotify === undefined || s.silentNotify === null) {
      s.silentNotify = false;
    }
    if (s.vibLevel === undefined || s.vibLevel === null || s.vibLevel.length === 0) {
      s.vibLevel = 'mid';
    }
  }

  async saveSettings(): Promise<void> {
    // 云同步：设置写入与 SETTINGS UPSERT 入队同一本地事务（登录且已同意时；未登录只落本地）
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      await this.kvSet('settings', JSON.stringify(this.settings));
      if (syncOn) {
        await this.syncEnqueueSettings();
      }
    });
    this.bumpVersion();
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
  }

  // ==================== 标志 ====================

  private async loadFlags(): Promise<void> {
    const w: string | null = await this.kvGet('flag_welcomed');
    this.welcomed = w === '1';
    const o: string | null = await this.kvGet('flag_onboarded');
    this.onboarded = o === '1';
    const g: string | null = await this.kvGet('flag_guide_prompt_skip');
    this.guidePromptSkip = g === '1';
  }

  async setWelcomed(v: boolean): Promise<void> {
    this.welcomed = v;
    await this.kvSet('flag_welcomed', v ? '1' : '0');
  }

  async setOnboarded(v: boolean): Promise<void> {
    this.onboarded = v;
    // 云同步：onboarded 属于 Settings 同步字段，写入与入队同一本地事务（登录且已同意时）
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      await this.kvSet('flag_onboarded', v ? '1' : '0');
      if (syncOn) {
        await this.syncEnqueueSettings();
      }
    });
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
  }

  async setGuidePromptSkip(v: boolean): Promise<void> {
    this.guidePromptSkip = v;
    await this.kvSet('flag_guide_prompt_skip', v ? '1' : '0');
  }

  // ==================== 工时记录 ====================

  private async loadAllData(): Promise<void> {
    // records
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('work_record');
    pred.orderByAsc('ymd').orderByAsc('start');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    this.records = new Map<string, BeatWorkRecord[]>();
    while (rs.goToNextRow()) {
      const ymd: string = rs.getString(rs.getColumnIndex('ymd'));
      const rec: BeatWorkRecord = this.rowToRecord(rs);
      let list: BeatWorkRecord[] | undefined = this.records.get(ymd);
      if (list === undefined) {
        list = [];
        this.records.set(ymd, list);
      }
      list.push(rec);
    }
    rs.close();
    // schedule
    const predS: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('schedule');
    const rsS: relationalStore.ResultSet = await this.db().query(predS);
    this.schedule = new Map<string, string>();
    while (rsS.goToNextRow()) {
      this.schedule.set(rsS.getString(rsS.getColumnIndex('ymd')), rsS.getString(rsS.getColumnIndex('shift')));
    }
    rsS.close();
    // goals
    this.goals = [];
    const predG: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
    predG.orderByAsc('id');
    const rsG: relationalStore.ResultSet = await this.db().query(predG);
    while (rsG.goToNextRow()) {
      this.goals.push(this.rowToGoal(rsG));
    }
    rsG.close();
    // payroll
    this.payroll = [];
    const predP: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('payroll');
    predP.orderByDesc('month');
    const rsP: relationalStore.ResultSet = await this.db().query(predP);
    while (rsP.goToNextRow()) {
      this.payroll.push(this.rowToPayroll(rsP));
    }
    rsP.close();
    // notifications（新→旧）
    this.notifications = [];
    const predN: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
    predN.orderByDesc('time');
    const rsN: relationalStore.ResultSet = await this.db().query(predN);
    while (rsN.goToNextRow()) {
      this.notifications.push(this.rowToNotification(rsN));
    }
    rsN.close();
    // 内存通知上限 50（DB 全留）
    if (this.notifications.length > 50) {
      this.notifications.length = 50;
    }
    // 启动时重建"记录同步失败"镜像（rejected/failed/conflict → 记录卡片标注）
    await this.refreshSyncFailMap();
  }

  /** goal 表行 → BeatGoal（含同步元数据列） */
  private rowToGoal(rs: relationalStore.ResultSet): BeatGoal {
    const g: BeatGoal = new BeatGoal(
      rs.getLong(rs.getColumnIndex('id')),
      rs.getString(rs.getColumnIndex('name')),
      rs.getDouble(rs.getColumnIndex('amount')),
      rs.getString(rs.getColumnIndex('date')),
      rs.getString(rs.getColumnIndex('reward')),
      rs.getLong(rs.getColumnIndex('notified')) === 1);
    g.syncId = rs.getString(rs.getColumnIndex('sync_id'));
    g.updatedAt = rs.getLong(rs.getColumnIndex('updated_at'));
    g.achievedAt = rs.getLong(rs.getColumnIndex('achieved_at'));
    return g;
  }

  /** payroll 表行 → BeatPayroll（含同步元数据列） */
  private rowToPayroll(rs: relationalStore.ResultSet): BeatPayroll {
    const p: BeatPayroll = new BeatPayroll(
      rs.getLong(rs.getColumnIndex('id')),
      rs.getString(rs.getColumnIndex('month')),
      rs.getDouble(rs.getColumnIndex('gross')),
      rs.getDouble(rs.getColumnIndex('net')),
      rs.getString(rs.getColumnIndex('pay_date')),
      rs.getLong(rs.getColumnIndex('paid')) === 1,
      rs.getString(rs.getColumnIndex('note')));
    p.syncId = rs.getString(rs.getColumnIndex('sync_id'));
    p.updatedAt = rs.getLong(rs.getColumnIndex('updated_at'));
    return p;
  }

  /** notification 表行 → BeatNotification（含同步元数据列） */
  private rowToNotification(rs: relationalStore.ResultSet): BeatNotification {
    const n: BeatNotification = new BeatNotification(
      rs.getLong(rs.getColumnIndex('id')),
      rs.getLong(rs.getColumnIndex('time')),
      rs.getString(rs.getColumnIndex('title')),
      rs.getString(rs.getColumnIndex('body')),
      rs.getLong(rs.getColumnIndex('read')) === 1);
    n.type = rs.getString(rs.getColumnIndex('type'));
    n.goalId = rs.getString(rs.getColumnIndex('goal_id'));
    n.syncId = rs.getString(rs.getColumnIndex('sync_id'));
    n.updatedAt = rs.getLong(rs.getColumnIndex('updated_at'));
    return n;
  }

  private rowToRecord(rs: relationalStore.ResultSet): BeatWorkRecord {
    const lapsRaw: BeatLap[] = JSON.parse(rs.getString(rs.getColumnIndex('laps'))) as BeatLap[];
    const laps: BeatLap[] = [];
    if (lapsRaw !== null && lapsRaw !== undefined) {
      lapsRaw.forEach((l: BeatLap) => {
        laps.push(new BeatLap(l.ms, l.rate, l.earn));
      });
    }
    const tags: string[] = JSON.parse(rs.getString(rs.getColumnIndex('tags'))) as string[];
    const start: number = rs.getLong(rs.getColumnIndex('start'));
    const rec: BeatWorkRecord = new BeatWorkRecord(
      rs.getString(rs.getColumnIndex('id')),
      start,
      rs.getLong(rs.getColumnIndex('end')),
      rs.getLong(rs.getColumnIndex('duration')),
      rs.getDouble(rs.getColumnIndex('total_earn')),
      laps,
      rs.getString(rs.getColumnIndex('shift')),
      tags === null || tags === undefined ? [] : tags,
      rs.getString(rs.getColumnIndex('note'))
    );
    rec.conflictOf = rs.getString(rs.getColumnIndex('conflict_of'));
    return rec;
  }

  private recordToRow(rec: BeatWorkRecord, ymd: string): relationalStore.ValuesBucket {
    const row: relationalStore.ValuesBucket = {
      'id': rec.id,
      'ymd': ymd,
      'start': rec.start,
      'end': rec.end,
      'duration': rec.duration,
      'total_earn': rec.totalEarn,
      'laps': JSON.stringify(rec.laps),
      'shift': rec.shift,
      'tags': JSON.stringify(rec.tags),
      'note': rec.note,
      'conflict_of': rec.conflictOf,
      'updated_at': Date.now()
    };
    return row;
  }

  /**
   * 新建工时记录。push 为 true 且登录已同意云同步时，进入待推送同步队列
   * （changeId 生成后持久化，重试不变；载荷入队时构建并持久化）；
   * push = false 用于 TMR-05 结束计时路径（服务端事务落库该记录，本地不得再 Push）。
   * source：TIMER / COPY / YESTERDAY / MANUAL（对应文档 WorkRecord.source）。
   */
  async addRecord(ymd: string, rec: BeatWorkRecord, source: string = 'MANUAL',
    push: boolean = true): Promise<void> {
    // 云同步：记录写入与入队同一本地事务，不允许"本地数据已变化但没入队"
    const syncOn: boolean = push && this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      await this.db().insert('work_record', this.recordToRow(rec, ymd));
      if (syncOn) {
        await this.syncEnqueueRecord(ymd, rec, source);
      }
    });
    let list: BeatWorkRecord[] | undefined = this.records.get(ymd);
    if (list === undefined) {
      list = [];
      this.records.set(ymd, list);
    }
    list.push(rec);
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /**
   * 新建工时记录并用指定载荷入队 Push（记录写入与入队同一本地事务）：
   * 他端结束多计时间保存为独立记录用——记录按会话分段与快照重新计价，
   * 载荷由调用方构造（ruleSnapshot 用会话开始时刻快照），不走默认载荷构建。
   */
  async addRecordWithPayload(ymd: string, rec: BeatWorkRecord, payloadJson: string): Promise<void> {
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      await this.db().insert('work_record', this.recordToRow(rec, ymd));
      if (syncOn) {
        const now: number = Date.now();
        const row: relationalStore.ValuesBucket = {
          'change_id': util.generateRandomUUID(),
          'entity_id': rec.id,
          'entity_type': 'WORK_RECORD',
          'op': 'UPSERT',
          'base_version': 0,
          'payload': payloadJson,
          'client_updated_at': now,
          'status': 'pending',
          'request_id': '',
          'retry_count': 0,
          'next_retry_at': 0,
          'created_at': now
        };
        await this.insertQueueRow(row);
      }
    });
    let list: BeatWorkRecord[] | undefined = this.records.get(ymd);
    if (list === undefined) {
      list = [];
      this.records.set(ymd, list);
    }
    list.push(rec);
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  // ==================== 云同步待推送队列（sync_queue） ====================

  /** 新建记录入队：changeId（UUID）+ 完整 WorkRecord 载荷一次性持久化 */
  private async syncEnqueueRecord(ymd: string, rec: BeatWorkRecord, source: string): Promise<void> {
    const payload: BeatSyncWorkRecordPayload =
      BeatSyncMapper.buildWorkRecordPayload(this.settings, ymd, rec, source);
    const now: number = Date.now();
    const row: relationalStore.ValuesBucket = {
      'change_id': util.generateRandomUUID(),
      'entity_id': rec.id,
      'entity_type': 'WORK_RECORD',
      'op': 'UPSERT',
      'base_version': 0,
      'payload': JSON.stringify(payload),
      'client_updated_at': now,
      'status': 'pending',
      'request_id': '',
      'retry_count': 0,
      'next_retry_at': 0,
      'created_at': now
    };
    await this.insertQueueRow(row);
  }

  // ==================== Extended entity sync (GOAL/SCHEDULE/PAYROLL/NOTIFICATION) ====================

  /**
   * Generic UPSERT enqueue (GOAL/SCHEDULE/PAYROLL/NOTIFICATION, shared by CRUD and backfill):
   * - Replaceable rows (same entityType+entityId, request_id empty, status ∈ {pending, rejected, failed}):
   *   pending row has payload overwritten preserving original changeId/baseVersion; rejected/failed rows reuse
   *   the original changeId for re-enqueue (baseVersion = current serverVersion), remaining rows cleared;
   * - No replaceable rows: insert a new row (new changeId, baseVersion = current serverVersion, 0 if never synced).
   */
  private async syncEnqueueEntityUpsert(entityType: string, entityId: string, payloadJson: string,
    clientUpdatedAt: number): Promise<void> {
    const now: number = Date.now();
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_type', entityType).equalTo('entity_id', entityId)
      .equalTo('request_id', '').in('status', ['pending', 'rejected', 'failed'])
      .orderByAsc('created_at');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const items: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    if (items.length > 0) {
      let primary: BeatSyncQueueItem = items[0];
      for (let i = 0; i < items.length; i++) {
        if (items[i].status === 'pending') {
          primary = items[i];
          break;
        }
      }
      let row: relationalStore.ValuesBucket;
      if (primary.status === 'pending') {
        row = {
          'op': 'UPSERT',
          'payload': payloadJson,
          'client_updated_at': clientUpdatedAt,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
      } else {
        row = {
          'op': 'UPSERT',
          'base_version': await this.syncEntityVersion(entityId),
          'payload': payloadJson,
          'client_updated_at': clientUpdatedAt,
          'status': 'pending',
          'request_id': '',
          'retry_count': 0,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
      }
      const pred2: relationalStore.RdbPredicates = this.queuePred();
      pred2.equalTo('change_id', primary.changeId);
      await this.db().update(row, pred2);
      for (let i = 0; i < items.length; i++) {
        if (items[i].changeId !== primary.changeId) {
          const pred3: relationalStore.RdbPredicates = this.queuePred();
          pred3.equalTo('change_id', items[i].changeId);
          await this.db().delete(pred3);
        }
      }
      return;
    }
    const row: relationalStore.ValuesBucket = {
      'change_id': util.generateRandomUUID(),
      'entity_id': entityId,
      'entity_type': entityType,
      'op': 'UPSERT',
      'base_version': await this.syncEntityVersion(entityId),
      'payload': payloadJson,
      'client_updated_at': clientUpdatedAt,
      'status': 'pending',
      'request_id': '',
      'retry_count': 0,
      'next_retry_at': 0,
      'created_at': now
    };
    await this.insertQueueRow(row);
  }

  /**
   * Generic DELETE enqueue (called before local deletion; entityType defaults to WORK_RECORD for existing call sites):
   * - Never synced (serverVersion = 0): discard all enqueued changes for that entity, don't send DELETE;
   * - Already synced: baseVersion = serverVersion, payload omitted (op = DELETE, queue row serves as tombstone);
   * - Merge rule: replaceable rows (request_id empty and status ∈ {pending, rejected, failed}) are replaced in place
   *   with DELETE, extra rows cleared; in-flight rows cannot be overwritten (breaks request-level idempotency), in that case insert a new row.
   */
  private async syncEnqueueEntityDelete(entityType: string, entityId: string): Promise<void> {
    const now: number = Date.now();
    const version: number = await this.syncEntityVersion(entityId);
    if (version === 0) {
      const pred: relationalStore.RdbPredicates = this.queuePred();
      pred.equalTo('entity_type', entityType).equalTo('entity_id', entityId);
      await this.db().delete(pred);
      return;
    }
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_type', entityType).equalTo('entity_id', entityId)
      .equalTo('request_id', '').in('status', ['pending', 'rejected', 'failed'])
      .orderByAsc('created_at');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const items: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    if (items.length > 0) {
      const primary: BeatSyncQueueItem = items[0];
      const pred2: relationalStore.RdbPredicates = this.queuePred();
      pred2.equalTo('change_id', primary.changeId);
      const row: relationalStore.ValuesBucket = {
        'op': 'DELETE',
        'base_version': version,
        'payload': '',
        'client_updated_at': now,
        'status': 'pending',
        'retry_count': 0,
        'next_retry_at': 0,
        'error_code': 0,
        'error_message': ''
      };
      await this.db().update(row, pred2);
      for (let i = 0; i < items.length; i++) {
        if (items[i].changeId !== primary.changeId) {
          const pred3: relationalStore.RdbPredicates = this.queuePred();
          pred3.equalTo('change_id', items[i].changeId);
          await this.db().delete(pred3);
        }
      }
      return;
    }
    const row: relationalStore.ValuesBucket = {
      'change_id': util.generateRandomUUID(),
      'entity_id': entityId,
      'entity_type': entityType,
      'op': 'DELETE',
      'base_version': version,
      'payload': '',
      'client_updated_at': now,
      'status': 'pending',
      'request_id': '',
      'retry_count': 0,
      'next_retry_at': 0,
      'created_at': now
    };
    await this.insertQueueRow(row);
  }

  // ==================== 初次上传（补录） ====================

  /** 初次上传（补录）是否已在本开启周期内执行（按账号 owner 隔离持久化） */
  async syncBackfillDone(): Promise<boolean> {
    return await this.kvGet(this.syncKey('sync_backfill_done')) === '1';
  }

  async markSyncBackfillDone(): Promise<void> {
    await this.kvSet(this.syncKey('sync_backfill_done'), '1');
  }

  /** 扩展补录（v2）是否已在本开启周期内执行（按账号 owner 隔离持久化） */
  async syncBackfillDoneV2(): Promise<boolean> {
    return await this.kvGet(this.syncKey('sync_backfill_done_v2')) === '1';
  }

  async markSyncBackfillDoneV2(): Promise<void> {
    await this.kvSet(this.syncKey('sync_backfill_done_v2'), '1');
  }

  /**
   * 初次上传（补录）：用户同意并成功开启云同步后执行一次——
   * 遍历本地所有未删除的工时记录与用户设置，逐条生成变更入队：
   * - 新入队：op=UPSERT、baseVersion=0（从未同步过的实体；曾拉取过的实体取其 serverVersion）、
   *   changeId 新生成并随 sync_queue 行持久化；
   * - 已在队列里的实体（相同 entityType + entityId，任意状态）不重复入队；
   * - 之前被拒（REJECTED）的行：修正后沿用原 changeId 原地重新入队重试；
   * - 工时记录 durationMs 先校正为各分段（end - start）之和并持久化修正，再入队；
   * - shift 等枚举字段无值时映射为 null，不传空字符串（BeatSyncMapper.mapShift）。
   * 返回本次入队条数（新入队 + 重新入队）。
   */
  async syncInitialUpload(): Promise<number> {
    if (!this.canSyncNow()) {
      return 0;
    }
    // 1) 队列内已有实体（entityType+entityId，任意状态）与 REJECTED 行
    const queuedRecords: Set<string> = new Set<string>();
    const rejectedByEntity: Map<string, BeatSyncQueueItem> = new Map<string, BeatSyncQueueItem>();
    let settingsQueued: boolean = false;
    let settingsRejected: BeatSyncQueueItem | null = null;
    const pred: relationalStore.RdbPredicates = this.queuePred();
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const all: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    for (let i = 0; i < all.length; i++) {
      const it: BeatSyncQueueItem = all[i];
      if (it.entityType === 'SETTINGS') {
        settingsQueued = true;
        if (it.status === 'rejected' && settingsRejected === null) {
          settingsRejected = it;
        }
      } else {
        queuedRecords.add(it.entityId);
        if (it.status === 'rejected' && !rejectedByEntity.has(it.entityId)) {
          rejectedByEntity.set(it.entityId, it);
        }
      }
    }
    let enqueued: number = 0;
    // 2) 工时记录：未入队的补录入队；REJECTED 的修正后沿用原 changeId 重新入队
    const ymds: string[] = [];
    this.records.forEach((list: BeatWorkRecord[], ymd: string) => {
      if (list.length > 0) {
        ymds.push(ymd);
      }
    });
    ymds.sort();
    for (let i = 0; i < ymds.length; i++) {
      const ymd: string = ymds[i];
      const list: BeatWorkRecord[] = this.recordsOf(ymd);
      for (let j = 0; j < list.length; j++) {
        const rec: BeatWorkRecord = list[j];
        const rejected: BeatSyncQueueItem | undefined = rejectedByEntity.get(rec.id);
        if (rejected === undefined && queuedRecords.has(rec.id)) {
          // 已在队列（pending/synced/failed/conflict 等），不重复入队
          continue;
        }
        const ts: number = Date.now();
        await this.withTx(async (): Promise<void> => {
          if (this.normalizeRecordDuration(rec)) {
            const predD: relationalStore.RdbPredicates =
              new relationalStore.RdbPredicates('work_record');
            predD.equalTo('id', rec.id);
            const rowD: relationalStore.ValuesBucket = { 'duration': rec.duration };
            await this.db().update(rowD, predD);
          }
          if (rejected === undefined) {
            // 新 changeId 入队（baseVersion：从未同步为 0，曾拉取过取 serverVersion）
            const payload: BeatSyncWorkRecordPayload =
              BeatSyncMapper.buildWorkRecordPayload(this.settings, ymd, rec, 'MANUAL');
            const rowI: relationalStore.ValuesBucket = {
              'change_id': util.generateRandomUUID(),
              'entity_id': rec.id,
              'entity_type': 'WORK_RECORD',
              'op': 'UPSERT',
              'base_version': await this.syncEntityVersion(rec.id),
              'payload': JSON.stringify(payload),
              'client_updated_at': ts,
              'status': 'pending',
              'request_id': '',
              'retry_count': 0,
              'next_retry_at': 0,
              'created_at': ts
            };
            await this.insertQueueRow(rowI);
          } else {
            // 之前被拒（REJECTED）：修正后沿用原 changeId 原地重新入队重试
            const payload: BeatSyncWorkRecordPayload = BeatSyncMapper.buildWorkRecordPayload(
              this.settings, ymd, rec, this.payloadSourceOf(rejected.payload));
            const predQ: relationalStore.RdbPredicates =
              this.queuePred();
            predQ.equalTo('change_id', rejected.changeId);
            const rowU: relationalStore.ValuesBucket = {
              'op': 'UPSERT',
              'payload': JSON.stringify(payload),
              'client_updated_at': ts,
              'status': 'pending',
              'request_id': '',
              'retry_count': 0,
              'next_retry_at': 0,
              'error_code': 0,
              'error_message': ''
            };
            await this.db().update(rowU, predQ);
          }
        });
        enqueued++;
      }
    }
    // 3) 用户设置：未入队的补录入队；REJECTED 的沿用原 changeId 重新入队
    if (settingsRejected !== null) {
      const rejectedRow: BeatSyncQueueItem = settingsRejected;
      const ts: number = Date.now();
      await this.withTx(async (): Promise<void> => {
        const payloadJson: string = await this.buildSettingsPayloadJson();
        const predQ: relationalStore.RdbPredicates = this.queuePred();
        predQ.equalTo('change_id', rejectedRow.changeId);
        const rowU: relationalStore.ValuesBucket = {
          'payload': payloadJson,
          'client_updated_at': ts,
          'status': 'pending',
          'request_id': '',
          'retry_count': 0,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
        await this.db().update(rowU, predQ);
      });
      enqueued++;
    } else if (!settingsQueued) {
      await this.withTx(async (): Promise<void> => {
        await this.syncEnqueueSettings();
      });
      enqueued++;
    }
    if (enqueued > 0) {
      hilog.info(DOMAIN, TAG, '初次上传（补录）：本次入队 %{public}d 条', enqueued);
      this.bumpVersion();
    }
    return enqueued;
  }

  /**
   * 初次上传扩展（补录 v2）：本地未删除的 GOAL/SCHEDULE/PAYROLL/NOTIFICATION 逐条生成变更入队：
   * - 已在队列里的实体（相同 entityType + entityId，任意状态）不重复入队；
   * - 之前被拒（REJECTED）的行沿用原 changeId 修正后重新入队；
   * - baseVersion 取当前 serverVersion（从未同步为 0）；
   * - clientUpdatedAt 取各行本地最后修改时间（为 0 兜底当前时间）；
   * - 遗留空 syncId（历史数据）在入队时补生成并持久化；
   * - 仅 type='GOAL_ACHIEVED' 的通知可同步（服务端 type 枚举限制），其余本地通知不上云；
   * - 排班仅同步可映射班次键（day/mid/night/rest）。
   * 返回本次入队条数。
   */
  async syncInitialUploadExtended(): Promise<number> {
    if (!this.canSyncNow()) {
      return 0;
    }
    const types: string[] = ['GOAL', 'SCHEDULE', 'PAYROLL', 'NOTIFICATION'];
    const queued: Set<string> = new Set<string>();
    const rejectedBy: Map<string, BeatSyncQueueItem> = new Map<string, BeatSyncQueueItem>();
    const pred: relationalStore.RdbPredicates = this.queuePred();
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const all: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    for (let i = 0; i < all.length; i++) {
      const it: BeatSyncQueueItem = all[i];
      if (types.indexOf(it.entityType) < 0) {
        continue;
      }
      const key: string = it.entityType + ':' + it.entityId;
      queued.add(key);
      if (it.status === 'rejected' && !rejectedBy.has(key)) {
        rejectedBy.set(key, it);
      }
    }
    let enqueued: number = 0;
    // 1) 存钱目标
    for (let i = 0; i < this.goals.length; i++) {
      const g: BeatGoal = this.goals[i];
      const needId: boolean = this.ensureGoalSyncId(g);
      const key: string = 'GOAL:' + g.syncId;
      if (!rejectedBy.has(key) && queued.has(key)) {
        continue;
      }
      const ts: number = g.updatedAt > 0 ? g.updatedAt : Date.now();
      if (needId || g.updatedAt === 0) {
        await this.withTx(async (): Promise<void> => {
          const predG: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
          predG.equalTo('id', g.id);
          const rowG: relationalStore.ValuesBucket = { 'sync_id': g.syncId, 'updated_at': ts };
          await this.db().update(rowG, predG);
        });
        g.updatedAt = ts;
      }
      await this.syncBackfillEnqueueOne('GOAL', g.syncId,
        JSON.stringify(BeatSyncMapper.buildGoalPayload(g)), g.updatedAt, rejectedBy.get(key));
      enqueued++;
    }
    // 2) 薪资台账
    for (let i = 0; i < this.payroll.length; i++) {
      const p: BeatPayroll = this.payroll[i];
      const needId: boolean = this.ensurePayrollSyncId(p);
      const key: string = 'PAYROLL:' + p.syncId;
      if (!rejectedBy.has(key) && queued.has(key)) {
        continue;
      }
      const ts: number = p.updatedAt > 0 ? p.updatedAt : Date.now();
      if (needId || p.updatedAt === 0) {
        await this.withTx(async (): Promise<void> => {
          const predP: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('payroll');
          predP.equalTo('id', p.id);
          const rowP: relationalStore.ValuesBucket = { 'sync_id': p.syncId, 'updated_at': ts };
          await this.db().update(rowP, predP);
        });
        p.updatedAt = ts;
      }
      await this.syncBackfillEnqueueOne('PAYROLL', p.syncId,
        JSON.stringify(BeatSyncMapper.buildPayrollPayload(p)), p.updatedAt, rejectedBy.get(key));
      enqueued++;
    }
    // 3) 排班（仅可映射班次键）
    const predS: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('schedule');
    const rsS: relationalStore.ResultSet = await this.db().query(predS);
    const sRows: BeatScheduleRow[] = [];
    while (rsS.goToNextRow()) {
      const sr: BeatScheduleRow = new BeatScheduleRow();
      sr.ymd = rsS.getString(rsS.getColumnIndex('ymd'));
      sr.shift = rsS.getString(rsS.getColumnIndex('shift'));
      sr.updatedAt = rsS.getLong(rsS.getColumnIndex('updated_at'));
      sRows.push(sr);
    }
    rsS.close();
    for (let i = 0; i < sRows.length; i++) {
      const sr: BeatScheduleRow = sRows[i];
      if (BeatSyncMapper.mapShift(sr.shift) === null) {
        continue;
      }
      const key: string = 'SCHEDULE:' + sr.ymd;
      if (!rejectedBy.has(key) && queued.has(key)) {
        continue;
      }
      const clientUpdatedAt: number = sr.updatedAt > 0 ? sr.updatedAt : Date.now();
      await this.syncBackfillEnqueueOne('SCHEDULE', sr.ymd,
        JSON.stringify(BeatSyncMapper.buildSchedulePayload(sr.ymd, sr.shift)),
        clientUpdatedAt, rejectedBy.get(key));
      enqueued++;
    }
    // 4) 通知（仅目标达成通知可同步；DB 全量查，内存 50 上限可能已淘汰旧通知）
    const predN: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
    predN.equalTo('type', 'GOAL_ACHIEVED');
    const rsN: relationalStore.ResultSet = await this.db().query(predN);
    const nRows: BeatNotification[] = [];
    while (rsN.goToNextRow()) {
      nRows.push(this.rowToNotification(rsN));
    }
    rsN.close();
    for (let i = 0; i < nRows.length; i++) {
      const n: BeatNotification = nRows[i];
      if (n.syncId.length === 0) {
        continue;
      }
      const key: string = 'NOTIFICATION:' + n.syncId;
      if (!rejectedBy.has(key) && queued.has(key)) {
        continue;
      }
      const clientUpdatedAt: number = n.updatedAt > 0 ? n.updatedAt : Date.now();
      await this.syncBackfillEnqueueOne('NOTIFICATION', n.syncId,
        JSON.stringify(BeatSyncMapper.buildNotificationPayload(n)),
        clientUpdatedAt, rejectedBy.get(key));
      enqueued++;
    }
    if (enqueued > 0) {
      hilog.info(DOMAIN, TAG, '初次上传扩展（补录 v2）：本次入队 %{public}d 条', enqueued);
      this.bumpVersion();
    }
    return enqueued;
  }

  /**
   * 补录 v2 单实体入队：新实体新 changeId 插入（baseVersion = 当前 serverVersion）；
   * 被拒行沿用原 changeId 修正后重新入队。与 syncEnqueueEntityUpsert 的区别：
   * 无可替换行合并逻辑（补录幂等由 queued/rejected 扫描保证），baseVersion 不区分新建/编辑。
   */
  private async syncBackfillEnqueueOne(entityType: string, entityId: string, payloadJson: string,
    clientUpdatedAt: number, rejected: BeatSyncQueueItem | undefined): Promise<void> {
    const ts: number = Date.now();
    await this.withTx(async (): Promise<void> => {
      if (rejected === undefined) {
        const row: relationalStore.ValuesBucket = {
          'change_id': util.generateRandomUUID(),
          'entity_id': entityId,
          'entity_type': entityType,
          'op': 'UPSERT',
          'base_version': await this.syncEntityVersion(entityId),
          'payload': payloadJson,
          'client_updated_at': clientUpdatedAt,
          'status': 'pending',
          'request_id': '',
          'retry_count': 0,
          'next_retry_at': 0,
          'created_at': ts
        };
        await this.insertQueueRow(row);
      } else {
        const predQ: relationalStore.RdbPredicates = this.queuePred();
        predQ.equalTo('change_id', rejected.changeId);
        const rowU: relationalStore.ValuesBucket = {
          'op': 'UPSERT',
          'base_version': await this.syncEntityVersion(entityId),
          'payload': payloadJson,
          'client_updated_at': clientUpdatedAt,
          'status': 'pending',
          'request_id': '',
          'retry_count': 0,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
        await this.db().update(rowU, predQ);
      }
    });
  }

  /**
   * 校正记录 duration = 各分段（end - start）之和：有分段取分段时长之和，无分段取 end - start；
   * 不一致时修正内存值（持久化由调用方在同一事务内完成），返回是否修正。
   */
  private normalizeRecordDuration(rec: BeatWorkRecord): boolean {
    let expected: number = 0;
    if (rec.laps.length > 0) {
      rec.laps.forEach((l: BeatLap) => {
        expected += l.ms;
      });
    } else {
      expected = rec.end - rec.start;
    }
    if (expected > 0 && rec.duration !== expected) {
      hilog.warn(DOMAIN, TAG,
        '补录校正 durationMs：ent=%{public}s %{public}d → %{public}d（各分段 end-start 之和）',
        rec.id, rec.duration, expected);
      rec.duration = expected;
      return true;
    }
    return false;
  }

  private rowsToQueueItems(rs: relationalStore.ResultSet): BeatSyncQueueItem[] {
    const items: BeatSyncQueueItem[] = [];
    while (rs.goToNextRow()) {
      const it: BeatSyncQueueItem = new BeatSyncQueueItem();
      it.changeId = rs.getString(rs.getColumnIndex('change_id'));
      it.entityId = rs.getString(rs.getColumnIndex('entity_id'));
      it.entityType = rs.getString(rs.getColumnIndex('entity_type'));
      it.op = rs.getString(rs.getColumnIndex('op'));
      it.baseVersion = rs.getLong(rs.getColumnIndex('base_version'));
      it.payload = rs.getString(rs.getColumnIndex('payload'));
      it.clientUpdatedAt = rs.getLong(rs.getColumnIndex('client_updated_at'));
      it.status = rs.getString(rs.getColumnIndex('status'));
      it.requestId = rs.getString(rs.getColumnIndex('request_id'));
      it.retryCount = rs.getLong(rs.getColumnIndex('retry_count'));
      it.nextRetryAt = rs.getLong(rs.getColumnIndex('next_retry_at'));
      it.errorCode = rs.getLong(rs.getColumnIndex('error_code'));
      it.errorMessage = rs.getString(rs.getColumnIndex('error_message'));
      it.createdAt = rs.getLong(rs.getColumnIndex('created_at'));
      items.push(it);
    }
    return items;
  }

  /** 全量队列（调试日志用，按入队顺序） */
  async syncAllQueueItems(): Promise<BeatSyncQueueItem[]> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.orderByAsc('created_at');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const items: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    return items;
  }

  /**
   * 取一批待推送变更（≤limit）：
   * 1) 优先返回在途批次（request_id 非空且到期）——重试沿用同一 requestId，内容不变；
   * 2) 否则取新变更（request_id 为空且已到重试时间）组新批次。不混批，保证幂等内容稳定。
   * 按入队顺序（created_at）返回；同记录多条变更不跨批乱序。
   */
  async syncDueBatch(limit: number, now: number): Promise<BeatSyncQueueItem[]> {
    let pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('status', 'pending').notEqualTo('request_id', '')
      .lessThanOrEqualTo('next_retry_at', now)
      .orderByAsc('created_at').limitAs(limit);
    let rs: relationalStore.ResultSet = await this.db().query(pred);
    const inflight: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    if (inflight.length > 0) {
      return inflight;
    }
    pred = this.queuePred();
    pred.equalTo('status', 'pending').equalTo('request_id', '')
      .lessThanOrEqualTo('next_retry_at', now)
      .orderByAsc('created_at').limitAs(limit);
    rs = await this.db().query(pred);
    const fresh: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    return fresh;
  }

  /**
   * 手动"立即同步"前调用：把 pending 行的退避时间清零（立即到期）。
   * 此前推送失败过的行进入退避窗口（next_retry_at 在未来），syncDueBatch 不会选出，
   * 手动推送表现为"点了没反应、也无请求"；清零后手动同步立即可推。
   * request_id 保留（沿用幂等键重试安全），retry_count 保留（沿用最大重试次数语义）。
   */
  async syncForceDuePending(): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('status', 'pending');
    const row: relationalStore.ValuesBucket = { 'next_retry_at': 0 };
    await this.db().update(row, pred);
  }

  /** 为新批次分配 requestId（持久化，重试沿用） */
  async syncAssignRequestId(items: BeatSyncQueueItem[], requestId: string): Promise<void> {
    const ids: string[] = [];
    items.forEach((it: BeatSyncQueueItem) => {
      ids.push(it.changeId);
    });
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.in('change_id', ids);
    const row: relationalStore.ValuesBucket = { 'request_id': requestId };
    await this.db().update(row, pred);
  }

  /** ACCEPTED / DUPLICATE：标记已同步，保存 newVersion（sync_entity 供后续版本/冲突处理使用） */
  async syncMarkSynced(changeId: string, entityId: string, newVersion: number): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'synced',
      'new_version': newVersion
    };
    await this.db().update(row, pred);
    const ent: relationalStore.ValuesBucket = {
      'entity_id': entityId,
      'version': newVersion,
      'synced_at': Date.now()
    };
    await this.insertSyncEntity(ent);
  }

  /** REJECTED：不标记已同步，记录 errorCode/errorMessage；本地数据保留，不自动丢弃（行脱离在途） */
  async syncMarkRejected(changeId: string, errorCode: number, errorMessage: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'rejected',
      'request_id': '',
      'error_code': errorCode,
      'error_message': errorMessage
    };
    await this.db().update(row, pred);
  }

  /** CONFLICT（无法自动解决时）：记录版本与 resolution，保留行等待手动"重试失败项" */
  async syncMarkConflict(changeId: string, newVersion: number, resolution: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'conflict',
      'request_id': '',
      'new_version': newVersion,
      'error_message': resolution
    };
    await this.db().update(row, pred);
  }

  /** 网络失败/超时/5xx：保留队列与 requestId，退避后重试（changeId 不变） */
  async syncMarkRetry(changeId: string, retryCount: number, nextRetryAt: number): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', changeId);
    const row: relationalStore.ValuesBucket = {
      'retry_count': retryCount,
      'next_retry_at': nextRetryAt
    };
    await this.db().update(row, pred);
  }

  /** 清除批次 requestId（20009 / 10004 等场景，重组新批次以新 requestId 重试，changeId 不变） */
  async syncClearRequestIds(items: BeatSyncQueueItem[]): Promise<void> {
    const ids: string[] = [];
    items.forEach((it: BeatSyncQueueItem) => {
      ids.push(it.changeId);
    });
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.in('change_id', ids);
    const row: relationalStore.ValuesBucket = { 'request_id': '' };
    await this.db().update(row, pred);
  }

  /** 同步队列状态统计（UI 展示） */
  async syncQueueCounts(): Promise<BeatSyncQueueStats> {
    const stats: BeatSyncQueueStats = new BeatSyncQueueStats();
    const statuses: string[] = ['pending', 'synced', 'rejected', 'conflict', 'failed'];
    for (let i = 0; i < statuses.length; i++) {
      const pred: relationalStore.RdbPredicates = this.queuePred();
      pred.equalTo('status', statuses[i]);
      const rs: relationalStore.ResultSet = await this.db().query(pred);
      const n: number = rs.rowCount;
      rs.close();
      if (statuses[i] === 'pending') {
        stats.pending = n;
      } else if (statuses[i] === 'synced') {
        stats.synced = n;
      } else if (statuses[i] === 'rejected') {
        stats.rejected = n;
      } else if (statuses[i] === 'conflict') {
        stats.conflict = n;
      } else {
        stats.failed = n;
      }
    }
    return stats;
  }

  /**
   * 重建"记录同步失败"内存镜像（sync_queue 中 rejected/failed/conflict 的 WORK_RECORD 行）：
   * 记录 id → 失败信息。内容与上次一致时不触发版本刷新（避免无效 UI 重建）。
   * 调用点：启动加载、Push 结果落地后、网络重试耗尽后、手动重试重新入队后。
   */
  async refreshSyncFailMap(): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.in('status', ['rejected', 'failed', 'conflict']).equalTo('entity_type', 'WORK_RECORD');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const next: Map<string, BeatSyncFailInfo> = new Map<string, BeatSyncFailInfo>();
    while (rs.goToNextRow()) {
      const info: BeatSyncFailInfo = new BeatSyncFailInfo();
      info.status = rs.getString(rs.getColumnIndex('status'));
      info.op = rs.getString(rs.getColumnIndex('op'));
      info.errorCode = rs.getLong(rs.getColumnIndex('error_code'));
      info.errorMessage = rs.getString(rs.getColumnIndex('error_message'));
      next.set(rs.getString(rs.getColumnIndex('entity_id')), info);
    }
    rs.close();
    if (BeatStore.failMapEquals(this.syncFails, next)) {
      return;
    }
    this.syncFails = next;
    this.bumpVersion();
  }

  /** 记录的同步失败信息（无失败/已恢复返回 null） */
  syncFailOf(recordId: string): BeatSyncFailInfo | null {
    const v: BeatSyncFailInfo | undefined = this.syncFails.get(recordId);
    return v === undefined ? null : v;
  }

  /** 两个失败镜像是否一致（键 + 各字段） */
  private static failMapEquals(a: Map<string, BeatSyncFailInfo>,
    b: Map<string, BeatSyncFailInfo>): boolean {
    if (a.size !== b.size) {
      return false;
    }
    const keys: string[] = Array.from(a.keys());
    for (let i = 0; i < keys.length; i++) {
      const x: BeatSyncFailInfo | undefined = a.get(keys[i]);
      const y: BeatSyncFailInfo | undefined = b.get(keys[i]);
      if (x === undefined || y === undefined) {
        return false;
      }
      if (x.status !== y.status || x.op !== y.op || x.errorCode !== y.errorCode ||
        x.errorMessage !== y.errorMessage) {
        return false;
      }
    }
    return true;
  }

  /** 按 ID 查记录所在日期（records 映射的 key），未找到返回空串 */
  private findYmdByRecordId(id: string): string {
    let ymd: string = '';
    this.records.forEach((list: BeatWorkRecord[], k: string) => {
      if (ymd.length > 0) {
        return;
      }
      for (let j: number = 0; j < list.length; j++) {
        if (list[j].id === id) {
          ymd = k;
          return;
        }
      }
    });
    return ymd;
  }

  /** 从队列载荷 JSON 提取 source（沿用记录原始来源），解析失败回退 MANUAL */
  private payloadSourceOf(payloadJson: string): string {
    try {
      const old: BeatSyncWorkRecordPayload = JSON.parse(payloadJson) as BeatSyncWorkRecordPayload;
      if (old !== null && old.source !== undefined && old.source.length > 0) {
        return old.source;
      }
    } catch (e) {
      // 载荷解析失败（DELETE 行载荷为空），回退 MANUAL
    }
    return 'MANUAL';
  }

  /**
   * 临时性被拒（非 10001/50004/50005）：原内容换新 changeId 按退避重推；
   * 超过最大重推次数则停在 rejected（失败），不再自动重试（可手动"重试失败项"）。
   * 返回是否已重新入队。
   */
  async syncRetryRejectedItem(changeId: string, retryCount: number, errorCode: number,
    errorMessage: string, nextRetryAt: number): Promise<boolean> {
    if (retryCount + 1 > MAX_REJECTED_RETRY) {
      await this.syncMarkRejected(changeId, errorCode, errorMessage);
      return false;
    }
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', changeId);
    const row: relationalStore.ValuesBucket = {
      'change_id': util.generateRandomUUID(),
      'status': 'pending',
      'request_id': '',
      'retry_count': retryCount + 1,
      'next_retry_at': nextRetryAt,
      'error_code': errorCode,
      'error_message': errorMessage
    };
    await this.db().update(row, pred);
    return true;
  }

  /**
   * 手动"重试失败项"：rejected / failed / conflict 行按本地最新内容重新生成并重新入队：
   * - UPSERT：本地记录存在时重新生成 payload（服务端校验失败后用户可能已修正数据）；
   *   本地记录已删除时——曾同步（serverVersion>0）转 DELETE 补发删除，从未同步则丢弃该行
   * - DELETE：保留墓碑行，baseVersion = 当前 serverVersion
   * 全部沿用原 changeId 原地重新入队，request_id 清空（下批分配新 requestId / 新 Idempotency-Key）。
   */
  async syncRetryFailedManual(): Promise<BeatSyncRetryOutcome> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.in('status', ['rejected', 'failed', 'conflict']);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const items: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    hilog.warn(DOMAIN, TAG, '手动重试失败项：查询到 %{public}d 行（rejected/failed/conflict）', items.length);
    const out: BeatSyncRetryOutcome = new BeatSyncRetryOutcome();
    for (let i: number = 0; i < items.length; i++) {
      const it: BeatSyncQueueItem = items[i];
      hilog.warn(DOMAIN, TAG,
        '手动重试[%{public}d]：chg=%{public}s op=%{public}s ent=%{public}s status=%{public}s base=%{public}d retry=%{public}d err=%{public}d:%{public}s payloadLen=%{public}d',
        i, it.changeId, it.op, it.entityId, it.status, it.baseVersion, it.retryCount,
        it.errorCode, it.errorMessage, it.payload.length);
      let payloadJson: string = it.payload;
      let op: string = it.op;
      if (it.op === 'UPSERT' && it.entityType === 'SETTINGS') {
        // 设置：按本地最新设置重新生成载荷（fieldUpdatedAt 沿用已持久化值，不新增变更标记）
        payloadJson = await this.buildSettingsPayloadJson();
      } else if (it.op === 'UPSERT' && it.entityType !== 'WORK_RECORD') {
        // 扩展实体（GOAL/SCHEDULE/PAYROLL/NOTIFICATION）：按本地最新数据重建载荷
        const rebuilt: string | null = await this.rebuildEntityPayloadJson(it.entityType, it.entityId);
        if (rebuilt === null) {
          // 本地实体已删除：曾同步过（version>0）转 DELETE 补发删除，从未同步则丢弃该行
          const version: number = await this.syncEntityVersion(it.entityId);
          if (version > 0) {
            op = 'DELETE';
            payloadJson = '';
            hilog.warn(DOMAIN, TAG,
              '手动重试：本地实体已删但曾同步（v%{public}d），chg=%{public}s 转 DELETE 补发删除',
              version, it.changeId);
          } else {
            const predDrop: relationalStore.RdbPredicates = this.queuePred();
            predDrop.equalTo('change_id', it.changeId);
            await this.db().delete(predDrop);
            hilog.warn(DOMAIN, TAG,
              '手动重试：本地实体已删且从未同步，丢弃行 chg=%{public}s（type=%{public}s ent=%{public}s）',
              it.changeId, it.entityType, it.entityId);
            out.dropped++;
            continue;
          }
        } else {
          payloadJson = rebuilt;
        }
      } else if (it.op === 'UPSERT') {
        const ymd: string = this.findYmdByRecordId(it.entityId);
        let rec: BeatWorkRecord | null = null;
        if (ymd.length > 0) {
          const list: BeatWorkRecord[] = this.recordsOf(ymd);
          for (let j: number = 0; j < list.length; j++) {
            if (list[j].id === it.entityId) {
              rec = list[j];
              break;
            }
          }
        }
        if (rec === null) {
          // 本地记录已被删除：曾同步过（version>0）则转 DELETE 补发删除，从未同步则丢弃该行
          const version: number = await this.syncEntityVersion(it.entityId);
          if (version > 0) {
            op = 'DELETE';
            payloadJson = '';
            hilog.warn(DOMAIN, TAG,
              '手动重试：本地记录已删但曾同步（v%{public}d），chg=%{public}s 转 DELETE 补发删除',
              version, it.changeId);
          } else {
            const predDrop: relationalStore.RdbPredicates = this.queuePred();
            predDrop.equalTo('change_id', it.changeId);
            await this.db().delete(predDrop);
            hilog.warn(DOMAIN, TAG,
              '手动重试：本地记录已删且从未同步，丢弃行 chg=%{public}s（ent=%{public}s）',
              it.changeId, it.entityId);
            out.dropped++;
            continue;
          }
        } else {
          const payload: BeatSyncWorkRecordPayload = BeatSyncMapper.buildWorkRecordPayload(
            this.settings, ymd, rec, this.payloadSourceOf(it.payload));
          payloadJson = JSON.stringify(payload);
        }
      }
      const pred2: relationalStore.RdbPredicates = this.queuePred();
      pred2.equalTo('change_id', it.changeId);
      const row: relationalStore.ValuesBucket = {
        'op': op,
        'base_version': await this.syncEntityVersion(it.entityId),
        'payload': payloadJson,
        'client_updated_at': Date.now(),
        'status': 'pending',
        'request_id': '',
        'retry_count': 0,
        'next_retry_at': 0,
        'error_code': 0,
        'error_message': ''
      };
      await this.db().update(row, pred2);
      hilog.warn(DOMAIN, TAG, '手动重试：已重新入队 chg=%{public}s（op=%{public}s，沿用原 changeId），payloadLen=%{public}d',
        it.changeId, op, payloadJson.length);
      out.requeued++;
    }
    hilog.warn(DOMAIN, TAG,
      '手动重试失败项完成：重新入队 %{public}d，丢弃 %{public}d / 共 %{public}d 行',
      out.requeued, out.dropped, items.length);
    // 重新入队后失败镜像已变化（行转为 pending），刷新供记录卡片摘掉失败标注
    await this.refreshSyncFailMap();
    return out;
  }

  /** 网络重试耗尽：标记 failed（停止自动重试，保留数据，可手动"重试失败项"） */
  async syncMarkFailed(changeId: string, errorCode: number, errorMessage: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'failed',
      'request_id': '',
      'error_code': errorCode,
      'error_message': errorMessage
    };
    await this.db().update(row, pred);
  }

  /** DELETE 成功：出队（墓碑终结，本地记录已删除），并清除该记录的本地版本信息 */
  async syncMarkDeleted(changeId: string, entityId: string, newVersion: number): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'synced',
      'new_version': newVersion
    };
    await this.db().update(row, pred);
    const predE: relationalStore.RdbPredicates = this.entityPred();
    predE.equalTo('entity_id', entityId);
    await this.db().delete(predE);
  }

  /** 移除本地同 ID 记录（库表 + 内存映射，日期键可能是旧的） */
  private async removeLocalRecordById(id: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('work_record');
    pred.equalTo('id', id);
    await this.db().delete(pred);
    const ymd: string = this.findYmdByRecordId(id);
    if (ymd.length > 0) {
      const list: BeatWorkRecord[] | undefined = this.records.get(ymd);
      if (list !== undefined) {
        const next: BeatWorkRecord[] = [];
        list.forEach((r: BeatWorkRecord) => {
          if (r.id !== id) {
            next.push(r);
          }
        });
        if (next.length === 0) {
          this.records.delete(ymd);
        } else {
          this.records.set(ymd, next);
        }
      }
    }
  }

  /**
   * 服务端权威记录落地（CONFLICT 覆盖本地 / 删除恢复 / 插入冲突副本）：
   * 直接写库不入同步队列（内容与服务器一致），并保存 serverVersion（sync_entity）。
   */
  async applyServerRecord(sr: BeatSyncServerRecord): Promise<void> {
    const rec: BeatWorkRecord = BeatSyncMapper.serverRecordToLocal(sr);
    await this.removeLocalRecordById(sr.id);
    await this.db().insert('work_record', this.recordToRow(rec, sr.workDate),
      relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    let list: BeatWorkRecord[] | undefined = this.records.get(sr.workDate);
    if (list === undefined) {
      list = [];
      this.records.set(sr.workDate, list);
    }
    list.push(rec);
    const ent: relationalStore.ValuesBucket = {
      'entity_id': sr.id,
      'version': sr.version,
      'synced_at': Date.now()
    };
    await this.insertSyncEntity(ent);
    this.bumpVersion();
  }

  /**
   * CONFLICT 结果落地（按 entityType 分派）：
   * - WORK_RECORD：CONFLICT_COPY_CREATED 覆盖本地并插入冲突副本；SERVER_KEPT 恢复本地（撤销删除）
   * - SETTINGS：FIELD_MERGED 用 serverPayload（服务端按字段合并后的完整设置）覆盖本地，
   *   serverVersion 更新为 newVersion
   * - GOAL/SCHEDULE/PAYROLL/NOTIFICATION：SERVER_KEPT 用 serverPayload 覆盖本地
   *   （PAYROLL/NOTIFICATION 服务端按 payMonth/goalId 去重时以服务端 id 为准）
   * - 其余（无法自动解决）：行保留 conflict 状态，等待手动"重试失败项"
   * 返回是否已自动解决。
   */
  async syncApplyConflict(it: BeatSyncQueueItem, r: BeatSyncPushItemResult): Promise<boolean> {
    if (it.entityType === 'SETTINGS') {
      return await this.applySettingsConflict(it, r);
    }
    if (it.entityType === 'GOAL' || it.entityType === 'SCHEDULE' ||
      it.entityType === 'PAYROLL' || it.entityType === 'NOTIFICATION') {
      return await this.applyEntityServerKept(it, r);
    }
    const sr: BeatSyncServerRecord | null = r.serverPayload as BeatSyncServerRecord | null;
    if (sr === null ||
      (r.resolution !== 'CONFLICT_COPY_CREATED' && r.resolution !== 'SERVER_KEPT' &&
        r.resolution !== 'FIELD_MERGED')) {
      await this.syncMarkConflict(it.changeId, r.newVersion, r.resolution);
      return false;
    }
    await this.applyServerRecord(sr);
    if (r.resolution === 'CONFLICT_COPY_CREATED' && r.conflictCopy !== null) {
      await this.applyServerRecord(r.conflictCopy);
    }
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', it.changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'synced',
      'new_version': sr.version,
      'error_message': r.resolution
    };
    await this.db().update(row, pred);
    return true;
  }

  /** 查记录的服务端版本（sync_entity 表，即记录的 serverVersion），从未同步过返回 0 */
  async syncEntityVersion(entityId: string): Promise<number> {
    const pred: relationalStore.RdbPredicates = this.entityPred();
    pred.equalTo('entity_id', entityId);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    let v: number = 0;
    if (rs.goToNextRow()) {
      v = rs.getLong(rs.getColumnIndex('version'));
    }
    rs.close();
    return v;
  }

  // ==================== Pull（API-SYNC-02，文档 3.5） ====================

  /** 本地 Pull 游标（按账号 owner 隔离，首次为 "0" 从头拉取） */
  async syncGetCursor(): Promise<string> {
    const v: string | null = await this.kvGet(this.syncKey('sync_cursor'));
    return v === null || v.length === 0 ? '0' : v;
  }

  async syncSaveCursor(cursor: string): Promise<void> {
    await this.kvSet(this.syncKey('sync_cursor'), cursor);
  }

  /** 重置游标为 "0"（fullSyncRequired / 40002 游标无效时全量重拉） */
  async syncClearCursor(): Promise<void> {
    await this.kvSet(this.syncKey('sync_cursor'), '0');
  }

  /**
   * 云端数据被清除后（API-SYNC-06）重置本地同步状态：
   * - 清空同步队列（sync_queue 全删，含 synced/rejected 行）与实体服务端版本表（sync_entity）；
   * - Pull 游标归 "0"；补录标志已由 setSyncConsented(false) 重置；
   * - 本机业务数据不受影响。重新开启云同步后初次上传（补录）会把本地数据
   *   重新入队（baseVersion=0、新 changeId）全量上传到已清空的云端。
   */
  async syncResetLocalState(): Promise<void> {
    await this.db().delete(this.queuePred());
    await this.db().delete(this.entityPred());
    await this.kvSet(this.syncKey('sync_cursor'), '0');
  }

  /**
   * 清除指定归属账号的本机业务数据与同步状态（切换账号时用户明确选择"清除并使用新账号"后调用）：
   * 删除本地业务表、该 owner 的队列/实体版本/游标/同意/补录键；不触碰其他账号的队列与元数据。
   */
  async clearLocalAccountDataForOwner(ownerId: string): Promise<void> {
    await this.db().delete(new relationalStore.RdbPredicates('work_record'));
    await this.db().delete(new relationalStore.RdbPredicates('schedule'));
    await this.db().delete(new relationalStore.RdbPredicates('goal'));
    await this.db().delete(new relationalStore.RdbPredicates('payroll'));
    await this.db().delete(new relationalStore.RdbPredicates('notification'));
    const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
    predQ.equalTo('owner_id', ownerId);
    await this.db().delete(predQ);
    const predE: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
    predE.equalTo('owner_id', ownerId);
    await this.db().delete(predE);
    await this.kvDelete(this.syncKeyForOwner(ownerId, 'sync_cursor'));
    await this.kvDelete(this.syncKeyForOwner(ownerId, 'sync_consented'));
    await this.kvDelete(this.syncKeyForOwner(ownerId, 'sync_policy_version'));
    await this.kvDelete(this.syncKeyForOwner(ownerId, 'sync_backfill_done'));
    await this.kvDelete(this.syncKeyForOwner(ownerId, 'sync_backfill_done_v2'));
    this.records = new Map<string, BeatWorkRecord[]>();
    this.schedule = new Map<string, string>();
    this.goals = [];
    this.payroll = [];
    this.notifications = [];
    this.syncFails = new Map<string, BeatSyncFailInfo>();
    this.settings = new BeatSettings();
    BeatStore.normalizeSettings(this.settings);
    await this.kvSet('settings', JSON.stringify(this.settings));
    await this.kvDelete('settings_sync_snapshot');
    await this.kvDelete('settings_sync_fields');
    await this.kvDelete('migration_state');
    await this.kvDelete('timer_reg');
    await this.kvDelete('timer_op_queue');
    await this.kvDelete('timer_remote_end');
    await this.kvDelete('timer_state');
    this.bumpVersion();
  }

  /** 将本机业务数据归属绑定到指定账号（用户选择清除/迁移完成后调用） */
  async bindLocalDataOwner(ownerId: string): Promise<void> {
    this.dataOwnerId = ownerId;
    await this.kvSet('local_data_owner_id', ownerId);
  }

  /**
   * 清空本机数据并绑定新账号后重置该账号同步游标/队列/版本（保留云同步同意）：
   * 游标归零确保下一次 Pull 全量拉取该账号云端数据，避免旧游标导致"云端有数据但拉不下来"。
   */
  async resetSyncStateForOwnerFreshPull(ownerId: string): Promise<void> {
    const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
    predQ.equalTo('owner_id', ownerId);
    await this.db().delete(predQ);
    const predE: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
    predE.equalTo('owner_id', ownerId);
    await this.db().delete(predE);
    await this.kvSet(this.syncKeyForOwner(ownerId, 'sync_cursor'), '0');
    await this.kvSet(this.syncKeyForOwner(ownerId, 'sync_backfill_done'), '1');
    await this.kvSet(this.syncKeyForOwner(ownerId, 'sync_backfill_done_v2'), '1');
    this.syncFails = new Map<string, BeatSyncFailInfo>();
    this.bumpVersion();
  }

  /**
   * 数据迁移完成后转移归属：本地数据保留并归属当前账号；清除原账号的同步队列/版本与元数据，
   * 当前账号游标归零并标记补录完成，后续通过 Pull 拉取合并结果，避免把原队列直接 Push 到新账号。
   */
  async finishMigrationOwnershipTransfer(fromOwnerId: string, toAccountId: string): Promise<void> {
    const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
    predQ.equalTo('owner_id', fromOwnerId);
    await this.db().delete(predQ);
    const predE: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
    predE.equalTo('owner_id', fromOwnerId);
    await this.db().delete(predE);
    await this.kvDelete(this.syncKeyForOwner(fromOwnerId, 'sync_cursor'));
    await this.kvDelete(this.syncKeyForOwner(fromOwnerId, 'sync_backfill_done'));
    await this.kvDelete(this.syncKeyForOwner(fromOwnerId, 'sync_backfill_done_v2'));
    await this.kvDelete('timer_reg');
    await this.kvDelete('timer_op_queue');
    await this.kvDelete('timer_remote_end');
    await this.kvDelete('timer_state');
    await this.bindLocalDataOwner(toAccountId);
    await this.kvSet(this.syncKeyForOwner(toAccountId, 'sync_cursor'), '0');
    await this.kvSet(this.syncKeyForOwner(toAccountId, 'sync_backfill_done'), '1');
    await this.kvSet(this.syncKeyForOwner(toAccountId, 'sync_backfill_done_v2'), '1');
    this.syncFails = new Map<string, BeatSyncFailInfo>();
    this.bumpVersion();
  }

  /** 本地对该实体是否存在未上传的修改（pending/rejected/failed/conflict 均视为未上传） */
  async syncHasUnsyncedChange(entityId: string): Promise<boolean> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', entityId)
      .in('status', ['pending', 'rejected', 'failed', 'conflict']);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const has: boolean = rs.goToNextRow();
    rs.close();
    return has;
  }

  /** 本地是否真实存在该云端实体（用于避免陈旧 sync_entity 版本号/队列阻断云端变更落地） */
  private async syncLocalEntityExists(entityType: string, entityId: string): Promise<boolean> {
    if (entityType === 'WORK_RECORD') {
      return this.findYmdByRecordId(entityId).length > 0;
    }
    if (entityType === 'SETTINGS') {
      return true;
    }
    if (entityType === 'GOAL') {
      return this.findGoalBySyncId(entityId) !== null;
    }
    if (entityType === 'SCHEDULE') {
      return this.schedule.has(entityId);
    }
    if (entityType === 'PAYROLL') {
      return this.findPayrollBySyncId(entityId) !== null;
    }
    if (entityType === 'NOTIFICATION') {
      if (this.findNotificationBySyncId(entityId) !== null) {
        return true;
      }
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
      pred.equalTo('sync_id', entityId);
      const rs: relationalStore.ResultSet = await this.db().query(pred);
      const exists: boolean = rs.goToNextRow();
      rs.close();
      return exists;
    }
    return false;
  }

  /** 本地该实体是否仍有待推送的 pending 变更（保护本地尚未上云的编辑） */
  private async syncHasPendingChange(entityId: string): Promise<boolean> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', entityId).equalTo('status', 'pending');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const has: boolean = rs.goToNextRow();
    rs.close();
    return has;
  }

  /** 清理某实体的陈旧队列行（Pull 发现本地实体已不存在时，避免旧队列继续阻断云端变更落地） */
  private async syncDropQueueForEntity(entityId: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', entityId);
    await this.db().delete(pred);
    await this.refreshSyncFailMap();
  }

  /** 清理某实体的终态失败队列行（rejected/failed/conflict）：云端权威变更落地时避免失败行长期阻断 Pull */
  private async syncDropTerminalQueueForEntity(entityId: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', entityId).in('status', ['rejected', 'failed', 'conflict']);
    await this.db().delete(pred);
    await this.refreshSyncFailMap();
  }

  /**
   * 应用一页 Pull 变更（文档 3.5：UPSERT 覆盖/新增，DELETE 删除本地记录）：
   * - 本地对同一实体存在未上传修改 → 跳过覆盖（等待下轮 Push 结果处理，避免丢本地编辑）；
   * - 本地 serverVersion ≥ change.version（含本设备自己产生且已应用的变更）→ 跳过；
   * - WORK_RECORD UPSERT → applyServerRecord 落地；DELETE → 删本地记录与版本信息；
   * - SETTINGS UPSERT → applyServerSettings 覆盖本地；DELETE 不适用，忽略；
   * - GOAL/SCHEDULE/PAYROLL/NOTIFICATION → applyPulledEntity 落地（UPSERT 载荷带墓碑/DELETE 删本地）。
   * 单条落地异常时中断整页并抛出：调用方不得保存 nextCursor，下轮重拉本页
   * （应用幂等，重放安全）。返回应用/跳过统计。
   */
  async syncApplyPullChanges(changes: BeatSyncServerChange[]): Promise<BeatSyncPullApply> {
    const out: BeatSyncPullApply = new BeatSyncPullApply();
    for (let i: number = 0; i < changes.length; i++) {
      const ch: BeatSyncServerChange = changes[i];
      try {
        const localExists: boolean = await this.syncLocalEntityExists(ch.entityType, ch.entityId);
        if (localExists && await this.syncHasUnsyncedChange(ch.entityId)) {
          if (await this.syncHasPendingChange(ch.entityId)) {
            out.skipped++;
            hilog.info(DOMAIN, TAG,
              'pull 跳过（本地有待推送修改）：ent=%{public}s op=%{public}s v=%{public}d',
              ch.entityId, ch.op, ch.version);
            continue;
          }
          // 仅剩 rejected/failed/conflict 终态失败行：清理后让云端权威内容落地，避免永久阻断同步
          await this.syncDropTerminalQueueForEntity(ch.entityId);
          hilog.info(DOMAIN, TAG,
            'pull 清理终态失败队列后应用云端变更：ent=%{public}s op=%{public}s v=%{public}d',
            ch.entityId, ch.op, ch.version);
        }
        if (!localExists && await this.syncHasUnsyncedChange(ch.entityId)) {
          // 本地实体已不存在：旧队列行已失效，清理后继续应用云端变更
          await this.syncDropQueueForEntity(ch.entityId);
          hilog.info(DOMAIN, TAG,
            'pull 清理陈旧队列（本地实体不存在）：ent=%{public}s op=%{public}s',
            ch.entityId, ch.op);
        }
        if (ch.op === 'UPSERT' && localExists &&
          await this.syncEntityVersion(ch.entityId) >= ch.version) {
          // 仅当本地实体仍存在且已应用同版本或更新版本时才跳过，避免陈旧版本号阻断全量拉取
          out.skipped++;
          continue;
        }
        if (ch.entityType === 'WORK_RECORD') {
          if (ch.op === 'DELETE') {
            await this.removeLocalRecordById(ch.entityId);
            const predE: relationalStore.RdbPredicates =
              this.entityPred();
            predE.equalTo('entity_id', ch.entityId);
            await this.db().delete(predE);
            this.bumpVersion();
            out.applied++;
          } else {
            const sr: BeatSyncServerRecord | null = ch.payload as BeatSyncServerRecord | null;
            if (sr === null || sr === undefined) {
              out.skipped++;
              hilog.warn(DOMAIN, TAG, 'pull 跳过（UPSERT 无载荷）：ent=%{public}s', ch.entityId);
              continue;
            }
            if (sr.deleted) {
              // 防御：UPSERT 载荷带墓碑按删除处理
              await this.removeLocalRecordById(ch.entityId);
              const predE: relationalStore.RdbPredicates =
                this.entityPred();
              predE.equalTo('entity_id', ch.entityId);
              await this.db().delete(predE);
              this.bumpVersion();
              out.applied++;
              continue;
            }
            await this.applyServerRecord(sr);
            out.applied++;
          }
        } else if (ch.entityType === 'SETTINGS') {
          if (ch.op === 'DELETE') {
            out.skipped++;
            hilog.warn(DOMAIN, TAG, 'pull 忽略 SETTINGS 删除墓碑（设置不可删除）');
            continue;
          }
          const sp: BeatSyncSettingsPayload | null = ch.payload as BeatSyncSettingsPayload | null;
          if (sp === null || sp === undefined) {
            out.skipped++;
            hilog.warn(DOMAIN, TAG, 'pull 跳过（SETTINGS UPSERT 无载荷）');
            continue;
          }
          await this.applyServerSettings(sp, ch.version);
          out.applied++;
        } else if (ch.entityType === 'GOAL' || ch.entityType === 'SCHEDULE' ||
          ch.entityType === 'PAYROLL' || ch.entityType === 'NOTIFICATION') {
          await this.applyPulledEntity(ch);
          out.applied++;
        } else {
          out.skipped++;
          hilog.info(DOMAIN, TAG, 'pull 跳过未接入实体：type=%{public}s ent=%{public}s',
            ch.entityType, ch.entityId);
        }
      } catch (e) {
        out.failed++;
        const err: Error = e as Error;
        hilog.error(DOMAIN, TAG,
          'pull 单条应用失败（跳过该条继续其余变更）：type=%{public}s ent=%{public}s op=%{public}s err=%{public}s',
          ch.entityType, ch.entityId, ch.op, err.message !== undefined ? err.message : JSON.stringify(e));
      }
    }
    return out;
  }

  // ==================== 扩展实体落地（GOAL/SCHEDULE/PAYROLL/NOTIFICATION） ====================

  /**
   * 扩展实体 CONFLICT 落地：仅 SERVER_KEPT 自动解决——服务端权威内容覆盖本地并刷新内存；
   * PAYROLL/NOTIFICATION 服务端按 payMonth/goalId 去重时 serverPayload.id ≠ entityId：
   * 以服务端为准落地后，物理删除本地旧 id 实体（不再入 DELETE）、清理指向旧 id 的
   * 未发送变更与版本记录（在途行不受影响）；其余 resolution 无法自动解决，
   * 保留 conflict 待手动"重试失败项"。返回是否已自动解决。
   */
  private async applyEntityServerKept(it: BeatSyncQueueItem, r: BeatSyncPushItemResult): Promise<boolean> {
    if (r.resolution !== 'SERVER_KEPT' || r.serverPayload === null) {
      await this.syncMarkConflict(it.changeId, r.newVersion, r.resolution);
      return false;
    }
    let serverId: string = '';
    if (it.entityType === 'GOAL') {
      const sg: BeatSyncServerGoal = r.serverPayload as BeatSyncServerGoal;
      await this.applyServerGoal(sg);
      serverId = sg.id;
    } else if (it.entityType === 'SCHEDULE') {
      const ss: BeatSyncServerSchedule = r.serverPayload as BeatSyncServerSchedule;
      await this.applyServerSchedule(ss);
      serverId = ss.id;
    } else if (it.entityType === 'PAYROLL') {
      const sp: BeatSyncServerPayroll = r.serverPayload as BeatSyncServerPayroll;
      await this.applyServerPayroll(sp);
      serverId = sp.id;
    } else {
      const sn: BeatSyncServerNotification = r.serverPayload as BeatSyncServerNotification;
      await this.applyServerNotification(sn);
      serverId = sn.id;
    }
    if (serverId.length > 0 && serverId !== it.entityId) {
      // 服务端去重改 id：本地旧 id 实体已被服务端内容覆盖，清理旧 id 残留（行本身随后标 synced）
      await this.removeLocalEntity(it.entityType, it.entityId);
      await this.clearUnsentChanges(it.entityId);
      await this.dropSyncEntity(it.entityId);
    }
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', it.changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'synced',
      'new_version': r.newVersion,
      'error_message': r.resolution
    };
    await this.db().update(row, pred);
    this.bumpVersion();
    return true;
  }

  /**
   * Pull 变更落地（GOAL/SCHEDULE/PAYROLL/NOTIFICATION）：
   * DELETE / UPSERT 载荷带墓碑 → 删本地实体与版本记录；其余按实体类型覆盖本地。
   * 未推送跳过与版本守卫由调用方（syncApplyPullChanges）完成。
   */
  private async applyPulledEntity(ch: BeatSyncServerChange): Promise<void> {
    if (ch.op === 'DELETE') {
      await this.removeLocalEntity(ch.entityType, ch.entityId);
      await this.dropSyncEntity(ch.entityId);
      this.bumpVersion();
      return;
    }
    if (ch.payload === null || ch.payload === undefined) {
      hilog.warn(DOMAIN, TAG, 'pull 跳过（UPSERT 无载荷）：type=%{public}s ent=%{public}s',
        ch.entityType, ch.entityId);
      return;
    }
    if (ch.entityType === 'GOAL') {
      const sg: BeatSyncServerGoal = ch.payload as BeatSyncServerGoal;
      if (sg.deleted) {
        await this.removeLocalEntity('GOAL', sg.id);
        await this.dropSyncEntity(sg.id);
      } else {
        await this.applyServerGoal(sg);
      }
    } else if (ch.entityType === 'SCHEDULE') {
      const ss: BeatSyncServerSchedule = ch.payload as BeatSyncServerSchedule;
      if (ss.deleted) {
        await this.removeLocalEntity('SCHEDULE', ss.id);
        await this.dropSyncEntity(ss.id);
      } else {
        await this.applyServerSchedule(ss);
      }
    } else if (ch.entityType === 'PAYROLL') {
      const sp: BeatSyncServerPayroll = ch.payload as BeatSyncServerPayroll;
      if (sp.deleted) {
        await this.removeLocalEntity('PAYROLL', sp.id);
        await this.dropSyncEntity(sp.id);
      } else {
        await this.applyServerPayroll(sp);
      }
    } else {
      const sn: BeatSyncServerNotification = ch.payload as BeatSyncServerNotification;
      if (sn.deleted) {
        await this.removeLocalEntity('NOTIFICATION', sn.id);
        await this.dropSyncEntity(sn.id);
      } else {
        await this.applyServerNotification(sn);
      }
    }
    this.bumpVersion();
  }

  /** 服务端 Goal 权威落地（Pull / CONFLICT SERVER_KEPT）：按 syncId 匹配覆盖/新增本地，记 serverVersion */
  private async applyServerGoal(sg: BeatSyncServerGoal): Promise<void> {
    const amount: number = (sg.targetAmountCents !== null && sg.targetAmountCents !== undefined
      ? sg.targetAmountCents : 0) / 100;
    const dateText: string = sg.targetDate === null || sg.targetDate === undefined ? '' : sg.targetDate;
    const rewardText: string = sg.rewardText === null || sg.rewardText === undefined ? '' : sg.rewardText;
    const achievedAt: number = sg.achievedAt === null || sg.achievedAt === undefined ? 0 : sg.achievedAt;
    const goalName: string = sg.name !== null && sg.name !== undefined ? sg.name : '';
    const goalUpdatedAt: number = sg.updatedAt !== null && sg.updatedAt !== undefined
      ? sg.updatedAt : Date.now();
    let g: BeatGoal | null = this.findGoalBySyncId(sg.id);
    if (g === null) {
      g = new BeatGoal(this.nextNum(), goalName, amount, dateText, rewardText, achievedAt > 0);
      g.achievedAt = achievedAt;
      g.syncId = sg.id;
      g.updatedAt = goalUpdatedAt;
      this.goals.push(g);
      await this.db().insert('goal', this.goalToRow(g));
    } else {
      g.name = goalName;
      g.amount = amount;
      g.date = dateText;
      g.reward = rewardText;
      g.achievedAt = achievedAt;
      g.notified = achievedAt > 0;
      g.updatedAt = goalUpdatedAt;
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
      pred.equalTo('id', g.id);
      await this.db().update(this.goalToRow(g), pred);
    }
    await this.syncRememberEntityVersion(sg.id, sg.version);
  }

  /** 服务端 Schedule 权威落地：写 schedule 表与内存映射（id 即日期），记 serverVersion */
  private async applyServerSchedule(ss: BeatSyncServerSchedule): Promise<void> {
    const localShift: string = BeatSyncMapper.serverShiftToLocal(ss.shift);
    const scheduleUpdatedAt: number = ss.updatedAt !== null && ss.updatedAt !== undefined
      ? ss.updatedAt : Date.now();
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('schedule');
    pred.equalTo('ymd', ss.id);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const exists: boolean = rs.goToNextRow();
    rs.close();
    if (exists) {
      const row: relationalStore.ValuesBucket = { 'shift': localShift, 'updated_at': scheduleUpdatedAt };
      await this.db().update(row, pred);
    } else {
      const row: relationalStore.ValuesBucket = {
        'ymd': ss.id, 'shift': localShift, 'updated_at': scheduleUpdatedAt
      };
      await this.db().insert('schedule', row, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    }
    this.schedule.set(ss.id, localShift);
    await this.syncRememberEntityVersion(ss.id, ss.version);
  }

  /** 服务端 Payroll 权威落地：按 syncId 匹配（缺则同月覆盖，服务端按 payMonth 去重），记 serverVersion */
  private async applyServerPayroll(sp: BeatSyncServerPayroll): Promise<void> {
    const gross: number = (sp.grossCents !== null && sp.grossCents !== undefined
      ? sp.grossCents : 0) / 100;
    const net: number = (sp.netCents !== null && sp.netCents !== undefined
      ? sp.netCents : 0) / 100;
    const payDate: string = sp.payDate === null || sp.payDate === undefined ? '' : sp.payDate;
    const note: string = sp.note === null || sp.note === undefined ? '' : sp.note;
    let p: BeatPayroll;
    const bySyncId: BeatPayroll | null = this.findPayrollBySyncId(sp.id);
    if (bySyncId !== null) {
      p = bySyncId;
    } else {
      const byMonth: BeatPayroll | null = this.findPayrollByMonth(sp.payMonth);
      if (byMonth !== null) {
        p = byMonth;
      } else {
        p = new BeatPayroll(this.nextNum(), sp.payMonth, gross, net, payDate, sp.received, note);
        this.payroll.push(p);
      }
    }
    p.month = sp.payMonth;
    p.gross = gross;
    p.net = net;
    p.payDate = payDate;
    p.paid = sp.received;
    p.note = note;
    p.syncId = sp.id;
    p.updatedAt = sp.updatedAt !== null && sp.updatedAt !== undefined ? sp.updatedAt : Date.now();
    // 库表落地：行已存在按 id 更新，否则插入
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('payroll');
    pred.equalTo('id', p.id);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const exists: boolean = rs.goToNextRow();
    rs.close();
    if (exists) {
      await this.db().update(this.payrollToRow(p), pred);
    } else {
      await this.db().insert('payroll', this.payrollToRow(p));
    }
    await this.syncRememberEntityVersion(sp.id, sp.version);
  }

  /** 服务端 Notification 权先落地：内存查不到再查 DB（内存 50 上限可能已淘汰），记 serverVersion */
  private async applyServerNotification(sn: BeatSyncServerNotification): Promise<void> {
    const bodyText: string = sn.content === null || sn.content === undefined ? '' : sn.content;
    const goalIdText: string = sn.goalId === null || sn.goalId === undefined ? '' : sn.goalId;
    const notifUpdatedAt: number = sn.updatedAt !== null && sn.updatedAt !== undefined
      ? sn.updatedAt : Date.now();
    const notifCreatedAt: number = sn.createdAt !== null && sn.createdAt !== undefined
      ? sn.createdAt : 0;
    const time: number = notifCreatedAt > 0 ? notifCreatedAt : notifUpdatedAt;
    const titleText: string = sn.title !== null && sn.title !== undefined ? sn.title : '目标达成';
    const typeText: string = sn.type !== null && sn.type !== undefined ? sn.type : 'GOAL_ACHIEVED';
    const readFlag: boolean = sn.read === true;
    const local: BeatNotification | null = this.findNotificationBySyncId(sn.id);
    let dbId: number = -1;
    if (local === null) {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
      pred.equalTo('sync_id', sn.id);
      const rs: relationalStore.ResultSet = await this.db().query(pred);
      if (rs.goToNextRow()) {
        dbId = rs.getLong(rs.getColumnIndex('id'));
      }
      rs.close();
    }
    if (local === null && dbId < 0) {
      const fresh: BeatNotification = new BeatNotification(this.nextNum(), time, titleText, bodyText, readFlag);
      fresh.type = typeText;
      fresh.goalId = goalIdText;
      fresh.syncId = sn.id;
      fresh.updatedAt = notifUpdatedAt;
      this.notifications.unshift(fresh);
      // 内存上限 50（DB 全留），按时间降序
      this.notifications.sort((a: BeatNotification, b: BeatNotification): number => b.time - a.time);
      if (this.notifications.length > 50) {
        this.notifications.length = 50;
      }
      await this.db().insert('notification', this.notificationToRow(fresh));
    } else {
      const id: number = local !== null ? local.id : dbId;
      const row: relationalStore.ValuesBucket = {
        'time': time, 'title': titleText, 'body': bodyText, 'read': readFlag ? 1 : 0,
        'type': typeText, 'goal_id': goalIdText, 'sync_id': sn.id, 'updated_at': notifUpdatedAt
      };
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
      pred.equalTo('id', id);
      await this.db().update(row, pred);
      if (local !== null) {
        local.time = time;
        local.title = titleText;
        local.body = bodyText;
        local.read = readFlag;
        local.type = typeText;
        local.goalId = goalIdText;
        local.updatedAt = notifUpdatedAt;
      }
    }
    await this.syncRememberEntityVersion(sn.id, sn.version);
  }

  /**
   * 移除本地实体（库表 + 内存，SCHEDULE 按日期键、其余按 sync_id / 记录 id）：
   * 用于服务端改 id 去重、Pull 删除墓碑落地；不做同步入队（由调用方决定）。
   */
  private async removeLocalEntity(entityType: string, entityId: string): Promise<void> {
    if (entityType === 'WORK_RECORD') {
      await this.removeLocalRecordById(entityId);
      return;
    }
    if (entityType === 'SCHEDULE') {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('schedule');
      pred.equalTo('ymd', entityId);
      await this.db().delete(pred);
      this.schedule.delete(entityId);
      return;
    }
    if (entityType === 'GOAL') {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
      pred.equalTo('sync_id', entityId);
      await this.db().delete(pred);
      const next: BeatGoal[] = [];
      this.goals.forEach((g: BeatGoal) => {
        if (g.syncId !== entityId) {
          next.push(g);
        }
      });
      this.goals = next;
      return;
    }
    if (entityType === 'PAYROLL') {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('payroll');
      pred.equalTo('sync_id', entityId);
      await this.db().delete(pred);
      const next: BeatPayroll[] = [];
      this.payroll.forEach((p: BeatPayroll) => {
        if (p.syncId !== entityId) {
          next.push(p);
        }
      });
      this.payroll = next;
      return;
    }
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
    pred.equalTo('sync_id', entityId);
    await this.db().delete(pred);
    const next: BeatNotification[] = [];
    this.notifications.forEach((n: BeatNotification) => {
      if (n.syncId !== entityId) {
        next.push(n);
      }
    });
    this.notifications = next;
  }

  /** 清理指向某实体的未发送队列变更（不在途行；服务端改 id 去重后旧 id 不再有效） */
  private async clearUnsentChanges(entityId: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', entityId).equalTo('request_id', '')
      .in('status', ['pending', 'rejected', 'failed', 'conflict']);
    await this.db().delete(pred);
  }

  /** 记录实体服务端版本（Pull 落地 / 冲突解决后），供后续修改的 baseVersion 使用 */
  private async syncRememberEntityVersion(entityId: string, version: number): Promise<void> {
    const ent: relationalStore.ValuesBucket = {
      'entity_id': entityId,
      'version': version,
      'synced_at': Date.now()
    };
    await this.insertSyncEntity(ent);
  }

  /** 清除实体的本地版本记录（删除墓碑落地 / 旧 id 清理） */
  private async dropSyncEntity(entityId: string): Promise<void> {
    const pred: relationalStore.RdbPredicates = this.entityPred();
    pred.equalTo('entity_id', entityId);
    await this.db().delete(pred);
  }

  /**
   * 按本地最新数据重建扩展实体载荷（手动"重试失败项"用）：
   * GOAL/PAYROLL 查内存（按 syncId），SCHEDULE 查内存映射，
   * NOTIFICATION 先查内存再查 DB（内存 50 上限可能已淘汰）；本地已删除返回 null。
   */
  private async rebuildEntityPayloadJson(entityType: string, entityId: string): Promise<string | null> {
    if (entityType === 'GOAL') {
      const g: BeatGoal | null = this.findGoalBySyncId(entityId);
      return g === null ? null : JSON.stringify(BeatSyncMapper.buildGoalPayload(g));
    }
    if (entityType === 'SCHEDULE') {
      const shift: string | undefined = this.schedule.get(entityId);
      if (shift === undefined || BeatSyncMapper.mapShift(shift) === null) {
        return null;
      }
      return JSON.stringify(BeatSyncMapper.buildSchedulePayload(entityId, shift));
    }
    if (entityType === 'PAYROLL') {
      const p: BeatPayroll | null = this.findPayrollBySyncId(entityId);
      return p === null ? null : JSON.stringify(BeatSyncMapper.buildPayrollPayload(p));
    }
    const local: BeatNotification | null = this.findNotificationBySyncId(entityId);
    if (local !== null) {
      return JSON.stringify(BeatSyncMapper.buildNotificationPayload(local));
    }
    const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
    pred.equalTo('sync_id', entityId);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    let n: BeatNotification | null = null;
    if (rs.goToNextRow()) {
      n = this.rowToNotification(rs);
    }
    rs.close();
    return n === null ? null : JSON.stringify(BeatSyncMapper.buildNotificationPayload(n));
  }

  private findGoalById(id: number): BeatGoal | null {
    for (let i = 0; i < this.goals.length; i++) {
      if (this.goals[i].id === id) {
        return this.goals[i];
      }
    }
    return null;
  }

  private findGoalBySyncId(syncId: string): BeatGoal | null {
    if (syncId.length === 0) {
      return null;
    }
    for (let i = 0; i < this.goals.length; i++) {
      if (this.goals[i].syncId === syncId) {
        return this.goals[i];
      }
    }
    return null;
  }

  private findPayrollById(id: number): BeatPayroll | null {
    for (let i = 0; i < this.payroll.length; i++) {
      if (this.payroll[i].id === id) {
        return this.payroll[i];
      }
    }
    return null;
  }

  private findPayrollBySyncId(syncId: string): BeatPayroll | null {
    if (syncId.length === 0) {
      return null;
    }
    for (let i = 0; i < this.payroll.length; i++) {
      if (this.payroll[i].syncId === syncId) {
        return this.payroll[i];
      }
    }
    return null;
  }

  private findPayrollByMonth(month: string): BeatPayroll | null {
    for (let i = 0; i < this.payroll.length; i++) {
      if (this.payroll[i].month === month) {
        return this.payroll[i];
      }
    }
    return null;
  }

  private findNotificationBySyncId(syncId: string): BeatNotification | null {
    if (syncId.length === 0) {
      return null;
    }
    for (let i = 0; i < this.notifications.length; i++) {
      if (this.notifications[i].syncId === syncId) {
        return this.notifications[i];
      }
    }
    return null;
  }

  /** 确保 goal 有 syncId（历史数据补生成；是否持久化由调用方决定），返回是否新生成 */
  private ensureGoalSyncId(g: BeatGoal): boolean {
    if (g.syncId.length > 0) {
      return false;
    }
    g.syncId = util.generateRandomUUID();
    return true;
  }

  /** 确保 payroll 有 syncId（历史数据补生成；是否持久化由调用方决定），返回是否新生成 */
  private ensurePayrollSyncId(p: BeatPayroll): boolean {
    if (p.syncId.length > 0) {
      return false;
    }
    p.syncId = util.generateRandomUUID();
    return true;
  }

  private goalToRow(g: BeatGoal): relationalStore.ValuesBucket {
    const row: relationalStore.ValuesBucket = {
      'id': g.id, 'name': g.name, 'amount': g.amount, 'date': g.date, 'reward': g.reward,
      'notified': g.notified ? 1 : 0, 'sync_id': g.syncId, 'updated_at': g.updatedAt,
      'achieved_at': g.achievedAt
    };
    return row;
  }

  private payrollToRow(p: BeatPayroll): relationalStore.ValuesBucket {
    const row: relationalStore.ValuesBucket = {
      'id': p.id, 'month': p.month, 'gross': p.gross, 'net': p.net, 'pay_date': p.payDate,
      'paid': p.paid ? 1 : 0, 'note': p.note, 'sync_id': p.syncId, 'updated_at': p.updatedAt
    };
    return row;
  }

  private notificationToRow(n: BeatNotification): relationalStore.ValuesBucket {
    const row: relationalStore.ValuesBucket = {
      'id': n.id, 'time': n.time, 'title': n.title, 'body': n.body, 'read': n.read ? 1 : 0,
      'type': n.type, 'goal_id': n.goalId, 'sync_id': n.syncId, 'updated_at': n.updatedAt
    };
    return row;
  }

  /** 查同实体最近一次入队载荷的 source（沿用记录原始来源），无记录回退 MANUAL */
  private async syncSourceOf(entityId: string): Promise<string> {
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', entityId).orderByDesc('created_at').limitAs(1);
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    let source: string = 'MANUAL';
    if (rs.goToNextRow()) {
      try {
        const old: BeatSyncWorkRecordPayload =
          JSON.parse(rs.getString(rs.getColumnIndex('payload'))) as BeatSyncWorkRecordPayload;
        if (old !== null && old.source !== undefined && old.source.length > 0) {
          source = old.source;
        }
      } catch (e) {
        // 旧载荷解析失败，回退 MANUAL
      }
    }
    rs.close();
    return source;
  }

  /**
   * 已同步记录被编辑后的 UPSERT 入队（payload 为编辑后的完整记录内容）：
   * - 可替换行 = 同实体且 request_id 为空且 status ∈ {pending, rejected, failed}
   *   （在途行 request_id 非空不可覆盖：改内容会破坏请求级幂等）
   * - 有未推送 pending 行：覆盖最新载荷，保留原 changeId 与 baseVersion（baseVersion 取最早），
   *   其余被拒/失败行（旧内容已失效）一并清除
   * - 仅有被拒/失败行：记录已被编辑（修正），旧拒绝不再适用于新内容——
   *   沿用原 changeId 原地重新入队重试（baseVersion = 当前 serverVersion）
   * - 无可替换行（仅在途行 / 全部已同步）：插入新行，新 changeId，
   *   baseVersion = 该记录当前 serverVersion（sync_entity 版本，未同步为 0）
   */
  private async syncUpsertRecord(ymd: string, rec: BeatWorkRecord): Promise<void> {
    const now: number = Date.now();
    const source: string = await this.syncSourceOf(rec.id);
    const payload: BeatSyncWorkRecordPayload =
      BeatSyncMapper.buildWorkRecordPayload(this.settings, ymd, rec, source);
    const payloadJson: string = JSON.stringify(payload);
    // 全部可替换行（未推送 / 被拒 / 失败，均不在途）
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', rec.id).equalTo('request_id', '')
      .in('status', ['pending', 'rejected', 'failed'])
      .orderByAsc('created_at');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const items: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    if (items.length > 0) {
      // 优先保留未推送行（保 changeId / baseVersion）；否则沿用原 changeId 重新入队被拒/失败行
      let primary: BeatSyncQueueItem = items[0];
      for (let i = 0; i < items.length; i++) {
        if (items[i].status === 'pending') {
          primary = items[i];
          break;
        }
      }
      let row: relationalStore.ValuesBucket;
      if (primary.status === 'pending') {
        row = {
          'op': 'UPSERT',
          'payload': payloadJson,
          'client_updated_at': now,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
      } else {
        row = {
          'op': 'UPSERT',
          'base_version': await this.syncEntityVersion(rec.id),
          'payload': payloadJson,
          'client_updated_at': now,
          'status': 'pending',
          'request_id': '',
          'retry_count': 0,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
      }
      const pred2: relationalStore.RdbPredicates = this.queuePred();
      pred2.equalTo('change_id', primary.changeId);
      await this.db().update(row, pred2);
      // 清除其余可替换行（内容已被本次编辑覆盖）
      for (let i = 0; i < items.length; i++) {
        if (items[i].changeId !== primary.changeId) {
          const pred3: relationalStore.RdbPredicates = this.queuePred();
          pred3.equalTo('change_id', items[i].changeId);
          await this.db().delete(pred3);
        }
      }
      return;
    }
    // 插入新行：新 changeId，baseVersion = 记录当前服务端版本（未同步为 0）
    const baseVersion: number = await this.syncEntityVersion(rec.id);
    const row: relationalStore.ValuesBucket = {
      'change_id': util.generateRandomUUID(),
      'entity_id': rec.id,
      'entity_type': 'WORK_RECORD',
      'op': 'UPSERT',
      'base_version': baseVersion,
      'payload': payloadJson,
      'client_updated_at': now,
      'status': 'pending',
      'request_id': '',
      'retry_count': 0,
      'next_retry_at': 0,
      'created_at': now
    };
    await this.insertQueueRow(row);
  }

  /** 编辑工时记录（时间/班次/标签/备注等）；登录且已同意云同步时入队 UPSERT 增量（同一本地事务） */
  async updateRecord(ymd: string, rec: BeatWorkRecord): Promise<void> {
    // 云同步：记录更新与入队同一本地事务，不允许"本地数据已变化但没入队"
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('work_record');
      pred.equalTo('id', rec.id);
      await this.db().update(this.recordToRow(rec, ymd), pred);
      if (syncOn) {
        await this.syncUpsertRecord(ymd, rec);
      }
    });
    const list: BeatWorkRecord[] | undefined = this.records.get(ymd);
    if (list !== undefined) {
      for (let i = 0; i < list.length; i++) {
        if (list[i].id === rec.id) {
          list[i] = rec;
          break;
        }
      }
    }
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  async deleteRecord(ymd: string, id: string): Promise<void> {
    // 云同步：DELETE 入队与本地删除同一本地事务，不允许"本地数据已变化但没入队"
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      if (syncOn) {
        await this.syncEnqueueDelete(id);
      }
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('work_record');
      pred.equalTo('id', id);
      await this.db().delete(pred);
    });
    const list: BeatWorkRecord[] | undefined = this.records.get(ymd);
    if (list !== undefined) {
      const next: BeatWorkRecord[] = [];
      list.forEach((r: BeatWorkRecord) => {
        if (r.id !== id) {
          next.push(r);
        }
      });
      if (next.length === 0) {
        this.records.delete(ymd);
      } else {
        this.records.set(ymd, next);
      }
    }
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /**
   * 按 ID 删除本地工时记录（他端结束时清理本机已保存的同会话记录用）：
   * 复用 deleteRecord 事务（从未同步的记录不产生 DELETE 墓碑）；找不到返回 false。
   */
  async deleteRecordById(id: string): Promise<boolean> {
    const ymd: string = this.findYmdByRecordId(id);
    if (ymd.length === 0) {
      return false;
    }
    await this.deleteRecord(ymd, id);
    return true;
  }

  /**
   * 删除记录入队（在本地删除前调用）：
   * - 从未同步成功（serverVersion = 0）：直接丢弃队列里该记录的全部变更，不发 DELETE
   * - 已同步：baseVersion = serverVersion，payload 省略（op = DELETE，队列行即墓碑）
   * - 合并规则：可替换行（request_id 为空且 status ∈ {pending, rejected, failed}）原地替换为
   *   DELETE，多余行清除；在途行不可覆盖（破坏请求级幂等），此时另插新行
   */
  private async syncEnqueueDelete(entityId: string): Promise<void> {
    const now: number = Date.now();
    const version: number = await this.syncEntityVersion(entityId);
    if (version === 0) {
      // 从未同步过：丢弃该记录全部队列变更
      const pred: relationalStore.RdbPredicates = this.queuePred();
      pred.equalTo('entity_id', entityId);
      await this.db().delete(pred);
      return;
    }
    // 全部可替换行（未推送 / 被拒 / 失败，均不在途）
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', entityId).equalTo('request_id', '')
      .in('status', ['pending', 'rejected', 'failed'])
      .orderByAsc('created_at');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const items: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    if (items.length > 0) {
      const primary: BeatSyncQueueItem = items[0];
      const pred2: relationalStore.RdbPredicates = this.queuePred();
      pred2.equalTo('change_id', primary.changeId);
      const row: relationalStore.ValuesBucket = {
        'op': 'DELETE',
        'base_version': version,
        'payload': '',
        'client_updated_at': now,
        'status': 'pending',
        'retry_count': 0,
        'next_retry_at': 0,
        'error_code': 0,
        'error_message': ''
      };
      await this.db().update(row, pred2);
      // 清除其余可替换行（UPSERT 后又 DELETE：整体替换成 DELETE）
      for (let i = 0; i < items.length; i++) {
        if (items[i].changeId !== primary.changeId) {
          const pred3: relationalStore.RdbPredicates = this.queuePred();
          pred3.equalTo('change_id', items[i].changeId);
          await this.db().delete(pred3);
        }
      }
      return;
    }
    const row: relationalStore.ValuesBucket = {
      'change_id': util.generateRandomUUID(),
      'entity_id': entityId,
      'entity_type': 'WORK_RECORD',
      'op': 'DELETE',
      'base_version': version,
      'payload': '',
      'client_updated_at': now,
      'status': 'pending',
      'request_id': '',
      'retry_count': 0,
      'next_retry_at': 0,
      'created_at': now
    };
    await this.insertQueueRow(row);
  }

  /** 清空全部工时记录；云同步开启时全部删除与 DELETE 墓碑入队同一事务（含 resetAll 路径） */
  async clearRecords(): Promise<void> {
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      if (syncOn) {
        // 已同步记录入队 DELETE 墓碑，从未同步记录丢弃其队列变更（不发 DELETE）
        const ids: string[] = [];
        this.records.forEach((list: BeatWorkRecord[]) => {
          list.forEach((r: BeatWorkRecord) => {
            ids.push(r.id);
          });
        });
        for (let i = 0; i < ids.length; i++) {
          await this.syncEnqueueDelete(ids[i]);
        }
      }
      await this.db().delete(new relationalStore.RdbPredicates('work_record'));
    });
    this.records = new Map<string, BeatWorkRecord[]>();
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  // ==================== 设置同步（SETTINGS，entity_id 固定 'settings'） ====================

  /** 读取字段级最后修改时间（fieldUpdatedAt，kv 持久化），无记录返回空表 */
  private async loadSettingsFieldUpdatedAt(): Promise<Record<string, number>> {
    const raw: string | null = await this.kvGet('settings_sync_fields');
    if (raw !== null && raw.length > 0) {
      try {
        const parsed: Record<string, number> = JSON.parse(raw) as Record<string, number>;
        if (parsed !== null && parsed !== undefined) {
          return parsed;
        }
      } catch (e) {
        // 解析失败视为无记录
      }
    }
    return {};
  }

  /**
   * 构建设置 Push 载荷 JSON（入队/手动重试共用）：
   * 与上次快照（settings_sync_snapshot）逐字段对比得出本次变更字段，
   * 写 fieldUpdatedAt（服务端字段级合并依据）；快照缺失（首次推送）时全部字段视为变更。
   */
  private async buildSettingsPayloadJson(): Promise<string> {
    const now: number = Date.now();
    const fields: Record<string, number> = await this.loadSettingsFieldUpdatedAt();
    const vals: Record<string, string> =
      BeatSyncMapper.settingsPathValues(this.settings, this.onboarded);
    let snap: Record<string, string> = {};
    const snapRaw: string | null = await this.kvGet('settings_sync_snapshot');
    if (snapRaw !== null && snapRaw.length > 0) {
      try {
        const parsed: Record<string, string> = JSON.parse(snapRaw) as Record<string, string>;
        if (parsed !== null && parsed !== undefined) {
          snap = parsed;
        }
      } catch (e) {
        // 快照损坏视为缺失
      }
    }
    const paths: string[] = Object.keys(vals);
    for (let i = 0; i < paths.length; i++) {
      const p: string = paths[i];
      if (snap[p] === undefined || snap[p] !== vals[p]) {
        fields[p] = now;
      }
    }
    await this.kvSet('settings_sync_snapshot', JSON.stringify(vals));
    await this.kvSet('settings_sync_fields', JSON.stringify(fields));
    const payload: BeatSyncSettingsPayload =
      BeatSyncMapper.buildSettingsPayload(this.settings, this.onboarded, fields);
    return JSON.stringify(payload);
  }

  /**
   * 设置变更入队（SETTINGS / entity_id 固定 'settings' / UPSERT，无 DELETE）：
   * 合并规则与工时记录 UPSERT 相同——可替换行（request_id 为空且 status ∈ {pending, rejected, failed}）
   * 原地更新（pending 保 changeId/baseVersion，被拒/失败沿用原 changeId 重新入队），在途行不覆盖；
   * 无可替换行时插入新行，baseVersion = 设置当前 serverVersion（sync_entity，未同步为 0）。
   */
  private async syncEnqueueSettings(): Promise<void> {
    const now: number = Date.now();
    const payloadJson: string = await this.buildSettingsPayloadJson();
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('entity_id', 'settings').equalTo('request_id', '')
      .in('status', ['pending', 'rejected', 'failed'])
      .orderByAsc('created_at');
    const rs: relationalStore.ResultSet = await this.db().query(pred);
    const items: BeatSyncQueueItem[] = this.rowsToQueueItems(rs);
    rs.close();
    if (items.length > 0) {
      // 优先保留未推送行（保 changeId / baseVersion）；否则沿用原 changeId 重新入队被拒/失败行
      let primary: BeatSyncQueueItem = items[0];
      for (let i = 0; i < items.length; i++) {
        if (items[i].status === 'pending') {
          primary = items[i];
          break;
        }
      }
      let row: relationalStore.ValuesBucket;
      if (primary.status === 'pending') {
        row = {
          'payload': payloadJson,
          'client_updated_at': now,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
      } else {
        row = {
          'base_version': await this.syncEntityVersion('settings'),
          'payload': payloadJson,
          'client_updated_at': now,
          'status': 'pending',
          'request_id': '',
          'retry_count': 0,
          'next_retry_at': 0,
          'error_code': 0,
          'error_message': ''
        };
      }
      const pred2: relationalStore.RdbPredicates = this.queuePred();
      pred2.equalTo('change_id', primary.changeId);
      await this.db().update(row, pred2);
      // 清除其余可替换行（内容已被本次修改覆盖）
      for (let i = 0; i < items.length; i++) {
        if (items[i].changeId !== primary.changeId) {
          const pred3: relationalStore.RdbPredicates = this.queuePred();
          pred3.equalTo('change_id', items[i].changeId);
          await this.db().delete(pred3);
        }
      }
      return;
    }
    const row: relationalStore.ValuesBucket = {
      'change_id': util.generateRandomUUID(),
      'entity_id': 'settings',
      'entity_type': 'SETTINGS',
      'op': 'UPSERT',
      'base_version': await this.syncEntityVersion('settings'),
      'payload': payloadJson,
      'client_updated_at': now,
      'status': 'pending',
      'request_id': '',
      'retry_count': 0,
      'next_retry_at': 0,
      'created_at': now
    };
    await this.insertQueueRow(row);
  }

  /**
   * 设置冲突落地（CONFLICT 或 DUPLICATE 重放，resolution=FIELD_MERGED）：
   * 服务端已按 fieldUpdatedAt 逐字段合并——用 serverPayload（合并后的完整设置）覆盖本地，
   * serverVersion 更新为 newVersion，行出队；其余 resolution 保留 conflict 待手动重试。
   */
  private async applySettingsConflict(it: BeatSyncQueueItem,
    r: BeatSyncPushItemResult): Promise<boolean> {
    if (r.resolution !== 'FIELD_MERGED' || r.serverPayload === null) {
      await this.syncMarkConflict(it.changeId, r.newVersion, r.resolution);
      return false;
    }
    const sp: BeatSyncSettingsPayload = r.serverPayload as BeatSyncSettingsPayload;
    await this.applyServerSettings(sp, r.newVersion);
    const pred: relationalStore.RdbPredicates = this.queuePred();
    pred.equalTo('change_id', it.changeId);
    const row: relationalStore.ValuesBucket = {
      'status': 'synced',
      'new_version': r.newVersion,
      'error_message': r.resolution
    };
    await this.db().update(row, pred);
    return true;
  }

  /**
   * 服务端合并结果落地（FIELD_MERGED）：覆盖本地可同步设置（深色模式/跟随系统/振动为
   * 设备本地设置保留），直接写 kv 不再入队（内容与服务器一致）；快照与 fieldUpdatedAt
   * 对齐合并后状态（沿用服务端 fieldUpdatedAt），onboarded 只升不降。
   */
  private async applyServerSettings(sp: BeatSyncSettingsPayload, newVersion: number): Promise<void> {
    this.settings = BeatSyncMapper.settingsPayloadToLocal(sp, this.settings);
    await this.kvSet('settings', JSON.stringify(this.settings));
    if (sp.onboarded === true && !this.onboarded) {
      this.onboarded = true;
      await this.kvSet('flag_onboarded', '1');
    }
    await this.kvSet('settings_sync_snapshot',
      JSON.stringify(BeatSyncMapper.settingsPathValues(this.settings, this.onboarded)));
    const fa: Record<string, number> = sp.fieldUpdatedAt !== undefined && sp.fieldUpdatedAt !== null
      ? sp.fieldUpdatedAt : {};
    await this.kvSet('settings_sync_fields', JSON.stringify(fa));
    const ent: relationalStore.ValuesBucket = {
      'entity_id': 'settings',
      'version': newVersion,
      'synced_at': Date.now()
    };
    await this.insertSyncEntity(ent);
    this.bumpVersion();
  }

  recordsOf(ymd: string): BeatWorkRecord[] {
    const list: BeatWorkRecord[] | undefined = this.records.get(ymd);
    if (list === undefined) {
      return [];
    }
    return list;
  }

  recordsH(ymd: string): number {
    const list: BeatWorkRecord[] | undefined = this.records.get(ymd);
    if (list === undefined) {
      return 0;
    }
    let ms: number = 0;
    list.forEach((r: BeatWorkRecord) => {
      ms += r.duration;
    });
    return BeatFmt.hourOf(ms);
  }

  /** 复制某日全部记录到目标日，按起始时刻顺延排布（间隔 1 小时），返回复制段数 */
  async copyDayTo(srcYmd: string, targetYmd: string, baseStartTs: number): Promise<number> {
    const src: BeatWorkRecord[] = this.recordsOf(srcYmd);
    if (src.length === 0) {
      return 0;
    }
    for (let idx: number = 0; idx < src.length; idx++) {
      const r: BeatWorkRecord = src[idx];
      const ns: number = baseStartTs + idx * 3600000;
      const laps: BeatLap[] = [];
      r.laps.forEach((l: BeatLap) => {
        laps.push(new BeatLap(l.ms, l.rate, l.earn));
      });
      const tags: string[] = [];
      r.tags.forEach((t: string) => {
        tags.push(t);
      });
      const shift: string | undefined = this.schedule.get(targetYmd);
      const copy: BeatWorkRecord = new BeatWorkRecord(
        this.nextId(), ns, ns + r.duration, r.duration, r.totalEarn,
        laps, shift === undefined ? '' : shift, tags, r.note);
      await this.addRecord(targetYmd, copy, 'COPY');
    }
    return src.length;
  }

  /** 沿用昨日同时刻记录到今天 */
  async reuseYesterday(): Promise<number> {
    const now: Date = new Date();
    const y: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
    const ymd: string = BeatFmt.fmtYmd(y);
    const src: BeatWorkRecord[] = this.recordsOf(ymd);
    if (src.length === 0) {
      return 0;
    }
    const today: string = BeatFmt.fmtYmd(now);
    for (let idx: number = 0; idx < src.length; idx++) {
      const r: BeatWorkRecord = src[idx];
      const s: Date = new Date(r.start);
      const ns: number = new Date(now.getFullYear(), now.getMonth(), now.getDate(),
        s.getHours(), s.getMinutes(), 0, 0).getTime();
      const laps: BeatLap[] = [];
      r.laps.forEach((l: BeatLap) => {
        laps.push(new BeatLap(l.ms, l.rate, l.earn));
      });
      const tags: string[] = [];
      r.tags.forEach((t: string) => {
        tags.push(t);
      });
      const shift: string | undefined = this.schedule.get(today);
      const copy: BeatWorkRecord = new BeatWorkRecord(
        this.nextId(), ns, ns + r.duration, r.duration, r.totalEarn,
        laps, shift === undefined ? '' : shift, tags, r.note);
      await this.addRecord(today, copy, 'YESTERDAY');
    }
    return src.length;
  }

  // ==================== 排班 ====================

  async setShift(ymd: string, shift: string): Promise<void> {
    const now: number = Date.now();
    // 云同步：排班写入/删除与入队同一本地事务（shift 可映射才入队；清除走 DELETE）
    const syncOn: boolean = this.canSyncNow();
    const mapped: string | null = BeatSyncMapper.mapShift(shift);
    if (shift.length > 0) {
      await this.withTx(async (): Promise<void> => {
        const row: relationalStore.ValuesBucket = { 'ymd': ymd, 'shift': shift, 'updated_at': now };
        await this.db().insert('schedule', row, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
        if (syncOn && mapped !== null) {
          await this.syncEnqueueEntityUpsert('SCHEDULE', ymd,
            JSON.stringify(BeatSyncMapper.buildSchedulePayload(ymd, shift)), now);
        }
      });
      this.schedule.set(ymd, shift);
    } else {
      await this.withTx(async (): Promise<void> => {
        if (syncOn) {
          await this.syncEnqueueEntityDelete('SCHEDULE', ymd);
        }
        const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('schedule');
        pred.equalTo('ymd', ymd);
        await this.db().delete(pred);
      });
      this.schedule.delete(ymd);
    }
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  getShift(ymd: string): string {
    const s: string | undefined = this.schedule.get(ymd);
    if (s === undefined) {
      return '';
    }
    return s;
  }

  // ==================== 目标 ====================

  /** 新建存钱目标：syncId/updatedAt 生成；登录且已同意云同步时 UPSERT 入队（同一事务） */
  async addGoal(name: string, amount: number, date: string, reward: string): Promise<BeatGoal> {
    const now: number = Date.now();
    const g: BeatGoal = new BeatGoal(this.nextNum(), name, amount, date, reward, false);
    g.syncId = util.generateRandomUUID();
    g.updatedAt = now;
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      await this.db().insert('goal', this.goalToRow(g));
      if (syncOn) {
        await this.syncEnqueueEntityUpsert('GOAL', g.syncId,
          JSON.stringify(BeatSyncMapper.buildGoalPayload(g)), now);
      }
    });
    this.goals.push(g);
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
    return g;
  }

  /** 删除存钱目标：登录且已同意云同步时先入队 DELETE 再物理删（同一事务） */
  async removeGoal(id: number): Promise<void> {
    const g: BeatGoal | null = this.findGoalById(id);
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      if (syncOn && g !== null && g.syncId.length > 0) {
        await this.syncEnqueueEntityDelete('GOAL', g.syncId);
      }
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
      pred.equalTo('id', id);
      await this.db().delete(pred);
    });
    const next: BeatGoal[] = [];
    this.goals.forEach((x: BeatGoal) => {
      if (x.id !== id) {
        next.push(x);
      }
    });
    this.goals = next;
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /** 清空存钱目标：登录且已同意云同步时逐个入队 DELETE 再清表（同一事务） */
  async clearGoals(): Promise<void> {
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      if (syncOn) {
        for (let i = 0; i < this.goals.length; i++) {
          const g: BeatGoal = this.goals[i];
          if (g.syncId.length > 0) {
            await this.syncEnqueueEntityDelete('GOAL', g.syncId);
          }
        }
      }
      await this.db().delete(new relationalStore.RdbPredicates('goal'));
    });
    this.goals = [];
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /**
   * 目标达成（进度 100% 时由界面调用）：置达成时间与已通知标记；
   * 达成通知由调用方通过 pushGoalNotification 生成（同一目标去重）。
   * 登录且已同意云同步时 UPSERT 入队（同一事务）。
   */
  async setGoalAchieved(id: number): Promise<void> {
    const g: BeatGoal | null = this.findGoalById(id);
    if (g === null || g.notified) {
      return;
    }
    const now: number = Date.now();
    g.achievedAt = now;
    g.notified = true;
    g.updatedAt = now;
    this.ensureGoalSyncId(g);
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
      pred.equalTo('id', id);
      await this.db().update(this.goalToRow(g), pred);
      if (syncOn) {
        await this.syncEnqueueEntityUpsert('GOAL', g.syncId,
          JSON.stringify(BeatSyncMapper.buildGoalPayload(g)), now);
      }
    });
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /**
   * 编辑存钱目标（名称/金额/日期/奖励/达成状态）：
   * - notified 不回退——清除达成标记后目标再达 100% 不重复触达成通知；
   * - achievedAt>0 且原未达成 → 记为传入时间；achievedAt=0 → 清除达成标记；
   * - 登录且已同意云同步时 UPSERT 入队（同一事务）。
   */
  async updateGoal(id: number, name: string, amount: number, date: string, reward: string,
    achievedAt: number): Promise<void> {
    const g: BeatGoal | null = this.findGoalById(id);
    if (g === null) {
      return;
    }
    const now: number = Date.now();
    g.name = name;
    g.amount = amount;
    g.date = date;
    g.reward = reward;
    if (achievedAt > 0) {
      if (g.achievedAt === 0) {
        g.achievedAt = achievedAt;
        g.notified = true;
      }
    } else {
      g.achievedAt = 0;
    }
    g.updatedAt = now;
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
      pred.equalTo('id', id);
      await this.db().update(this.goalToRow(g), pred);
      if (syncOn) {
        await this.syncEnqueueEntityUpsert('GOAL', g.syncId,
          JSON.stringify(BeatSyncMapper.buildGoalPayload(g)), now);
      }
    });
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  // ==================== 薪资台账 ====================

  /** 新建薪资台账：syncId/updatedAt 生成；登录且已同意云同步时 UPSERT 入队（同一事务） */
  async addPayroll(month: string, gross: number, net: number, payDate: string, paid: boolean, note: string): Promise<void> {
    const now: number = Date.now();
    const p: BeatPayroll = new BeatPayroll(this.nextNum(), month, gross, net, payDate, paid, note);
    p.syncId = util.generateRandomUUID();
    p.updatedAt = now;
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      await this.db().insert('payroll', this.payrollToRow(p));
      if (syncOn) {
        await this.syncEnqueueEntityUpsert('PAYROLL', p.syncId,
          JSON.stringify(BeatSyncMapper.buildPayrollPayload(p)), now);
      }
    });
    this.payroll.push(p);
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /**
   * 编辑薪资台账（同月已存在时的"编辑"路径）：
   * 登录且已同意云同步时 UPSERT 入队（同一事务）。
   */
  async updatePayroll(id: number, month: string, gross: number, net: number, payDate: string,
    paid: boolean, note: string): Promise<void> {
    const p: BeatPayroll | null = this.findPayrollById(id);
    if (p === null) {
      return;
    }
    const now: number = Date.now();
    p.month = month;
    p.gross = gross;
    p.net = net;
    p.payDate = payDate;
    p.paid = paid;
    p.note = note;
    p.updatedAt = now;
    this.ensurePayrollSyncId(p);
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('payroll');
      pred.equalTo('id', id);
      await this.db().update(this.payrollToRow(p), pred);
      if (syncOn) {
        await this.syncEnqueueEntityUpsert('PAYROLL', p.syncId,
          JSON.stringify(BeatSyncMapper.buildPayrollPayload(p)), now);
      }
    });
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /** 删除薪资台账：登录且已同意云同步时先入队 DELETE 再物理删（同一事务） */
  async removePayroll(id: number): Promise<void> {
    const p: BeatPayroll | null = this.findPayrollById(id);
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      if (syncOn && p !== null && p.syncId.length > 0) {
        await this.syncEnqueueEntityDelete('PAYROLL', p.syncId);
      }
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('payroll');
      pred.equalTo('id', id);
      await this.db().delete(pred);
    });
    const next: BeatPayroll[] = [];
    this.payroll.forEach((x: BeatPayroll) => {
      if (x.id !== id) {
        next.push(x);
      }
    });
    this.payroll = next;
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  // ==================== 通知中心 ====================

  async pushNotification(title: string, body: string): Promise<void> {
    // 静默通知开关：开启后通知照常入库与展示，但标记已读（不亮红点、不进未读计数）
    const read: boolean = this.settings.silentNotify;
    const n: BeatNotification = new BeatNotification(this.nextNum(), Date.now(), title, body, read);
    const row: relationalStore.ValuesBucket = {
      'id': n.id, 'time': n.time, 'title': n.title, 'body': n.body, 'read': read ? 1 : 0
    };
    await this.db().insert('notification', row);
    this.notifications.unshift(n);
    if (this.notifications.length > 50) {
      this.notifications.length = 50;
    }
    this.bumpVersion();
  }

  /**
   * 目标达成通知（type=GOAL_ACHIEVED，参与云同步；区别于 pushNotification 的本地通知）：
   * - 同一目标只生成一条达成通知（事务内按 DB goal_id 查重，含内存 50 上限已淘汰的旧通知）；
   * - goalId 用 goal.syncId（服务端按 goalId 去重），syncId 为通知自身同步 id；
   * - 未读状态遵循静默通知开关；内存 unshift + 上限 50（DB 全留）；
   * - 登录且已同意云同步时 UPSERT 入队（同一事务）。
   */
  async pushGoalNotification(goal: BeatGoal, title: string, body: string): Promise<void> {
    const now: number = Date.now();
    this.ensureGoalSyncId(goal);
    const predD: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
    predD.equalTo('type', 'GOAL_ACHIEVED').equalTo('goal_id', goal.syncId);
    const rsD: relationalStore.ResultSet = await this.db().query(predD);
    const exists: boolean = rsD.goToNextRow();
    rsD.close();
    if (exists) {
      return;
    }
    const n: BeatNotification = new BeatNotification(this.nextNum(), now, title, body, this.settings.silentNotify);
    n.type = 'GOAL_ACHIEVED';
    n.goalId = goal.syncId;
    n.syncId = util.generateRandomUUID();
    n.updatedAt = now;
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      await this.db().insert('notification', this.notificationToRow(n));
      if (syncOn) {
        await this.syncEnqueueEntityUpsert('NOTIFICATION', n.syncId,
          JSON.stringify(BeatSyncMapper.buildNotificationPayload(n)), now);
      }
    });
    this.notifications.unshift(n);
    if (this.notifications.length > 50) {
      this.notifications.length = 50;
    }
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /**
   * 全部通知标已读：所有通知（含本地通知）置 read=1；
   * 登录且已同意云同步时，把未读的已同步目标达成通知逐条 UPSERT 入队（同一事务）。
   */
  async markAllNotificationsRead(): Promise<void> {
    const now: number = Date.now();
    const syncOn: boolean = this.canSyncNow();
    let toSync: BeatNotification[] = [];
    if (syncOn) {
      const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
      predQ.equalTo('type', 'GOAL_ACHIEVED').notEqualTo('sync_id', '').equalTo('read', 0);
      const rsQ: relationalStore.ResultSet = await this.db().query(predQ);
      while (rsQ.goToNextRow()) {
        toSync.push(this.rowToNotification(rsQ));
      }
      rsQ.close();
    }
    // 本地已读状态独立落库，避免同步入队异常阻断"全部已读"界面效果
    await this.withTx(async (): Promise<void> => {
      const row: relationalStore.ValuesBucket = { 'read': 1, 'updated_at': now };
      const predAll: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
      predAll.equalTo('read', 0);
      await this.db().update(row, predAll);
    });
    this.notifications.forEach((n: BeatNotification) => {
      n.read = true;
    });
    // 云同步入队尽力而为，单条失败不影响本地已读生效
    if (syncOn) {
      for (let i = 0; i < toSync.length; i++) {
        const n: BeatNotification = toSync[i];
        try {
          await this.syncEnqueueEntityUpsert('NOTIFICATION', n.syncId,
            JSON.stringify(BeatSyncMapper.buildNotificationPayload(n)), now);
        } catch (e) {
          hilog.warn(DOMAIN, TAG, '全部已读同步入队失败（本地已读已生效）：ent=%{public}s',
            n.syncId);
        }
      }
      if (this.onSyncEnqueued !== null) {
        this.onSyncEnqueued();
      }
    }
    this.bumpVersion();
  }

  unreadCount(): number {
    let c: number = 0;
    this.notifications.forEach((n: BeatNotification) => {
      if (!n.read) {
        c++;
      }
    });
    return c;
  }

  /**
   * 单条通知标记已读：登录且已同意云同步时，未读的已同步目标达成通知 UPSERT 入队（同一事务）。
   */
  async markNotificationRead(id: number): Promise<void> {
    let hit: BeatNotification | null = null;
    for (let i = 0; i < this.notifications.length; i++) {
      if (this.notifications[i].id === id) {
        hit = this.notifications[i];
        break;
      }
    }
    if (hit === null || hit.read) {
      return;
    }
    const n: BeatNotification = hit;
    const now: number = Date.now();
    const syncOn: boolean = this.canSyncNow();
    const needSync: boolean = syncOn && n.type === 'GOAL_ACHIEVED' && n.syncId.length > 0;
    n.read = true;
    n.updatedAt = now;
    await this.withTx(async (): Promise<void> => {
      const row: relationalStore.ValuesBucket = { 'read': 1, 'updated_at': now };
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
      pred.equalTo('id', id);
      await this.db().update(row, pred);
      if (needSync) {
        await this.syncEnqueueEntityUpsert('NOTIFICATION', n.syncId,
          JSON.stringify(BeatSyncMapper.buildNotificationPayload(n)), now);
      }
    });
    if (needSync && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  /** 删除单条通知：登录且已同意云同步时先入队 DELETE（墓碑）再物理删（同一事务） */
  async removeNotification(id: number): Promise<void> {
    let hit: BeatNotification | null = null;
    for (let i = 0; i < this.notifications.length; i++) {
      if (this.notifications[i].id === id) {
        hit = this.notifications[i];
        break;
      }
    }
    if (hit === null) {
      return;
    }
    const n: BeatNotification = hit;
    const syncOn: boolean = this.canSyncNow();
    await this.withTx(async (): Promise<void> => {
      if (syncOn && n.type === 'GOAL_ACHIEVED' && n.syncId.length > 0) {
        await this.syncEnqueueEntityDelete('NOTIFICATION', n.syncId);
      }
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
      pred.equalTo('id', id);
      await this.db().delete(pred);
    });
    const next: BeatNotification[] = [];
    this.notifications.forEach((x: BeatNotification) => {
      if (x.id !== id) {
        next.push(x);
      }
    });
    this.notifications = next;
    if (syncOn && this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
    this.bumpVersion();
  }

  // ==================== 账号（后端已接入：华为账号登录态本地缓存） ====================

  private async loadAccountAndFlags(): Promise<void> {
    const raw: string | null = await this.kvGet('account');
    if (raw !== null && raw.length > 0) {
      const parsed: BeatAccount = JSON.parse(raw) as BeatAccount;
      if (parsed !== null && parsed !== undefined && parsed.nickname.length > 0) {
        if (parsed.userId === undefined) {
          parsed.userId = '';
        }
        if (parsed.avatarUrl === undefined) {
          parsed.avatarUrl = '';
        }
        this.account = parsed;
      }
    }
    this.privacyAgreed = await this.kvGet('flag_privacy_agreed') === '1';
    this.gstTipSettings = await this.kvGet('flag_gst_tip_settings') === '1';
    this.gstTipRecord = await this.kvGet('flag_gst_tip_record') === '1';
    await this.initLocalDataOwner();
    this.syncConsented = await this.kvGet(this.syncKey('sync_consented')) === '1';
    const pv: string | null = await this.kvGet(this.syncKey('sync_policy_version'));
    this.syncPolicyVersion = pv === null ? '' : pv;
  }

  /** 初始化本机数据归属并迁移旧版本全局同步键/队列行到归属账号命名空间 */
  private async initLocalDataOwner(): Promise<void> {
    const rawOwner: string | null = await this.kvGet('local_data_owner_id');
    if (rawOwner !== null) {
      this.dataOwnerId = rawOwner;
      return;
    }
    const initialOwner: string = this.account !== null ? this.account.userId : '';
    this.dataOwnerId = initialOwner;
    await this.kvSet('local_data_owner_id', initialOwner);
    if (initialOwner.length > 0) {
      const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
      predQ.equalTo('owner_id', '');
      const rowQ: relationalStore.ValuesBucket = { 'owner_id': initialOwner };
      await this.db().update(rowQ, predQ);
      const predE: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
      predE.equalTo('owner_id', '');
      const rowE: relationalStore.ValuesBucket = { 'owner_id': initialOwner };
      await this.db().update(rowE, predE);
    }
    const oldKeys: string[] = ['sync_consented', 'sync_policy_version', 'sync_cursor',
      'sync_backfill_done', 'sync_backfill_done_v2'];
    for (let i = 0; i < oldKeys.length; i++) {
      const oldVal: string | null = await this.kvGet(oldKeys[i]);
      if (oldVal !== null) {
        const newKey: string = this.syncKey(oldKeys[i]);
        if (await this.kvGet(newKey) === null) {
          await this.kvSet(newKey, oldVal);
        }
      }
    }
  }

  isLogged(): boolean {
    return this.account !== null;
  }

  /**
   * 账号登录核心提交：账号记录 + 游客数据归属 + 同步同意在同一个 DB 事务中完成。
   * 事务失败时 DB 自动回滚且不修改内存账号/归属/同意状态，由 applyLogin 再回滚 Token。
   */
  async commitLoginAuthData(userId: string, nickname: string, avatarUrl: string,
    createdAt: number, consent: boolean): Promise<void> {
    const acc: BeatAccount = new BeatAccount();
    acc.userId = userId;
    acc.nickname = nickname;
    acc.avatar = 'smile';
    acc.avatarUrl = avatarUrl;
    acc.createdAt = createdAt > 0 ? createdAt : Date.now();
    const canAdopt: boolean = userId.length > 0 && this.dataOwnerId.length === 0;
    const consentOwner: string = userId.length > 0 ? userId : this.dataOwnerId;
    let policyAfter: string = this.syncPolicyVersion;
    try {
      await this.withTx(async (): Promise<void> => {
        await this.kvSet('account', JSON.stringify(acc));
        if (canAdopt) {
          await this.kvSet('local_data_owner_id', userId);
          const predQ: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_queue');
          predQ.equalTo('owner_id', '');
          const rowQ: relationalStore.ValuesBucket = { 'owner_id': userId };
          await this.db().update(rowQ, predQ);
          const predE: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_entity');
          predE.equalTo('owner_id', '');
          const rowE: relationalStore.ValuesBucket = { 'owner_id': userId };
          await this.db().update(rowE, predE);
          const oldKeys: string[] = ['sync_consented', 'sync_policy_version', 'sync_cursor',
            'sync_backfill_done', 'sync_backfill_done_v2'];
          for (let i = 0; i < oldKeys.length; i++) {
            const oldVal: string | null = await this.kvGet(oldKeys[i]);
            if (oldVal !== null) {
              const newKey: string = this.syncKeyForOwner(userId, oldKeys[i]);
              if (await this.kvGet(newKey) === null) {
                await this.kvSet(newKey, oldVal);
              }
            }
          }
          const pv: string | null = await this.kvGet(this.syncKeyForOwner(userId, 'sync_policy_version'));
          policyAfter = pv === null ? '' : pv;
        }
        await this.kvSet(this.syncKeyForOwner(consentOwner, 'sync_consented'), consent ? '1' : '0');
        if (!consent) {
          await this.kvSet(this.syncKeyForOwner(consentOwner, 'sync_backfill_done'), '0');
          await this.kvSet(this.syncKeyForOwner(consentOwner, 'sync_backfill_done_v2'), '0');
        }
      });
    } catch (e) {
      throw e as Error;
    }
    this.account = acc;
    if (canAdopt) {
      this.dataOwnerId = userId;
    }
    this.syncConsented = consent;
    this.syncPolicyVersion = policyAfter;
    this.bumpVersion();
  }

  /** 华为账号登录成功：缓存后端返回的账号信息（AUTH-001） */
  async loginWithAccount(userId: string, nickname: string, avatarUrl: string,
    createdAt: number): Promise<void> {
    const acc: BeatAccount = new BeatAccount();
    acc.userId = userId;
    acc.nickname = nickname;
    acc.avatar = 'smile';
    acc.avatarUrl = avatarUrl;
    acc.createdAt = createdAt > 0 ? createdAt : Date.now();
    this.account = acc;
    await this.kvSet('account', JSON.stringify(acc));
    this.bumpVersion();
  }

  async logout(): Promise<void> {
    const ownerForLogout: string = this.queueOwnerId();
    this.account = null;
    this.syncConsented = false;
    await this.kvSet('account', '');
    await this.kvSet(this.syncKeyForOwner(ownerForLogout, 'sync_consented'), '0');
    // 退出登录：重置该账号补录标志，下次登录开启云同步需重新执行初次上传
    await this.kvSet(this.syncKeyForOwner(ownerForLogout, 'sync_backfill_done'), '0');
    await this.kvSet(this.syncKeyForOwner(ownerForLogout, 'sync_backfill_done_v2'), '0');
    this.bumpVersion();
  }

  /** 更新云同步同意状态（登录响应 / API-SYNC-04/05 刷新；policyVersion 传空则保留） */
  async setSyncConsented(v: boolean, policyVersion: string): Promise<void> {
    this.syncConsented = v;
    await this.kvSet(this.syncKey('sync_consented'), v ? '1' : '0');
    if (!v) {
      // 撤回同意：重置补录标志，下次重新开启云同步需重新执行初次上传
      await this.kvSet(this.syncKey('sync_backfill_done'), '0');
      await this.kvSet(this.syncKey('sync_backfill_done_v2'), '0');
    }
    if (policyVersion.length > 0) {
      this.syncPolicyVersion = policyVersion;
      await this.kvSet(this.syncKey('sync_policy_version'), policyVersion);
    }
    this.bumpVersion();
  }

  /** 补全/刷新本地账号 ID、昵称与头像（API-AUTH-05 返回，AUTH-010），仅在字段非空时覆盖 */
  async updateAccountInfo(userId: string, nickname: string, avatarUrl: string): Promise<void> {
    const acc: BeatAccount | null = this.account;
    if (acc === null) {
      return;
    }
    let changed: boolean = false;
    if (userId.length > 0 && userId !== acc.userId) {
      acc.userId = userId;
      changed = true;
    }
    if (nickname.length > 0 && nickname !== acc.nickname) {
      acc.nickname = nickname;
      changed = true;
    }
    if (avatarUrl.length > 0 && avatarUrl !== acc.avatarUrl) {
      acc.avatarUrl = avatarUrl;
      changed = true;
    }
    if (!changed) {
      return;
    }
    await this.kvSet('account', JSON.stringify(acc));
    this.bumpVersion();
  }

  async setPrivacyAgreed(): Promise<void> {
    this.privacyAgreed = true;
    await this.kvSet('flag_privacy_agreed', '1');
  }

  /** 本机是否存在游客数据（MIG-001 迁移检测） */
  hasLocalData(): boolean {
    let n: number = 0;
    this.records.forEach((list: BeatWorkRecord[]) => {
      n += list.length;
    });
    return n > 0 || this.goals.length > 0 || this.payroll.length > 0;
  }

  localDataSummary(): string {
    let n: number = 0;
    this.records.forEach((list: BeatWorkRecord[]) => {
      n += list.length;
    });
    return n + ' 条工时记录、' + this.goals.length + ' 个目标、' + this.payroll.length + ' 条台账';
  }

  /** GST-006：首次归档后一次性提示，返回是否应提示 */
  async tryGstTipRecord(): Promise<boolean> {
    if (this.gstTipRecord || this.account !== null) {
      return false;
    }
    this.gstTipRecord = true;
    await this.kvSet('flag_gst_tip_record', '1');
    return true;
  }

  /** GST-006：设置页一次性提示 */
  async tryGstTipSettings(): Promise<boolean> {
    if (this.gstTipSettings || this.account !== null) {
      return false;
    }
    this.gstTipSettings = true;
    await this.kvSet('flag_gst_tip_settings', '1');
    return true;
  }

  // ==================== 游客数据迁移（MIG，kv 'migration_state'） ====================

  /** 读取本地迁移任务状态（无/损坏返回 null；BeatStore 未初始化时抛错，由调用方捕获） */
  async loadMigrationState(): Promise<BeatMigrationState | null> {
    const raw: string | null = await this.kvGet('migration_state');
    if (raw === null || raw.length === 0) {
      return null;
    }
    try {
      const st: BeatMigrationState = JSON.parse(raw) as BeatMigrationState;
      if (st === null || st === undefined || st.migrationId === undefined ||
        st.migrationId === null || st.migrationId.length === 0) {
        return null;
      }
      if (st.idempotencyKey === undefined || st.idempotencyKey === null) {
        st.idempotencyKey = '';
      }
      if (st.status === undefined || st.status === null) {
        st.status = '';
      }
      if (st.failureReason === undefined || st.failureReason === null) {
        st.failureReason = '';
      }
      if (st.expectedCounts === undefined || st.expectedCounts === null) {
        st.expectedCounts = new BeatSyncEntityCounts();
      }
      return st;
    } catch (e) {
      return null;
    }
  }

  async saveMigrationState(st: BeatMigrationState): Promise<void> {
    st.savedAt = Date.now();
    await this.kvSet('migration_state', JSON.stringify(st));
  }

  async clearMigrationState(): Promise<void> {
    await this.kvSet('migration_state', '');
  }

  /**
   * 游客数据各类数量（API-MIG-01 expectedCounts）：
   * settings 恒 1（设置始终存在）；工时按记录数、分段按 laps 数；
   * 排班仅统计可映射班次键；通知仅统计已具备同步 id 的目标达成通知；
   * 数值取整并钳制 0..100000，无负数。
   */
  async buildMigrationExpectedCounts(): Promise<BeatSyncEntityCounts> {
    const c: BeatSyncEntityCounts = new BeatSyncEntityCounts();
    let workRecords: number = 0;
    let segments: number = 0;
    this.records.forEach((list: BeatWorkRecord[]) => {
      workRecords += list.length;
      list.forEach((r: BeatWorkRecord) => {
        segments += r.laps.length;
      });
    });
    let schedules: number = 0;
    this.schedule.forEach((shift: string) => {
      if (BeatSyncMapper.mapShift(shift) !== null) {
        schedules++;
      }
    });
    const predN: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
    predN.equalTo('type', 'GOAL_ACHIEVED').notEqualTo('sync_id', '');
    const rsN: relationalStore.ResultSet = await this.db().query(predN);
    const notifications: number = rsN.rowCount;
    rsN.close();
    c.settings = 1;
    c.workRecords = BeatStore.clampCount(workRecords);
    c.segments = BeatStore.clampCount(segments);
    c.goals = BeatStore.clampCount(this.goals.length);
    c.schedules = BeatStore.clampCount(schedules);
    c.payrolls = BeatStore.clampCount(this.payroll.length);
    c.notifications = BeatStore.clampCount(notifications);
    return c;
  }

  /** expectedCounts 数值钳制：取整、去负、上限 100000 */
  private static clampCount(n: number): number {
    const v: number = Math.floor(n);
    if (v < 0) {
      return 0;
    }
    if (v > 100000) {
      return 100000;
    }
    return v;
  }

  /**
   * 构建迁移导出（API-MIG-02 items / API-MIG-04 totals）：
   * - 确定性排序：实体间固定 SETTINGS → WORK_RECORD → GOAL → SCHEDULE → PAYROLL → NOTIFICATION，
   *   同实体按 entityId 升序——重启恢复从 lastBatchNo+1 续传时分批内容一致（批号幂等前提）；
   * - 工时记录 source=MIGRATION（与同步补录的 MANUAL 区分）；totals 汇总游客记录总时长/总金额，
   *   与工时载荷 durationMs/totalEarnCents 同源（分段时长之和）；
   * - GOAL/PAYROLL 遗留空 syncId 补生成并持久化（entityId 即 syncId，保证重试幂等去重稳定）；
   * - 排班仅导出可映射班次键、通知仅导出已具备 syncId 的目标达成通知（与 expectedCounts 口径一致）；
   * - 设置 fieldUpdatedAt 为空（迁移整包上送，无字段级修改时间，不影响常规同步队列快照状态）。
   */
  async buildMigrationExport(): Promise<BeatMigrationExport> {
    const ex: BeatMigrationExport = new BeatMigrationExport();
    // 1) 设置（entityId 固定 'settings'）
    const settingsItem: BeatMigrationItem = new BeatMigrationItem();
    settingsItem.entityType = 'SETTINGS';
    settingsItem.entityId = 'settings';
    settingsItem.clientUpdatedAt = 0;
    settingsItem.payload = BeatSyncMapper.buildSettingsPayload(this.settings, this.onboarded, {});
    ex.items.push(settingsItem);
    // 2) 工时记录（ymd + id 升序；source=MIGRATION）
    const recKeys: string[] = [];
    this.records.forEach((list: BeatWorkRecord[], ymd: string) => {
      list.forEach((rec: BeatWorkRecord) => {
        recKeys.push(ymd + '|' + rec.id);
      });
    });
    recKeys.sort();
    for (let i = 0; i < recKeys.length; i++) {
      const sep: number = recKeys[i].indexOf('|');
      const ymd: string = recKeys[i].substring(0, sep);
      const rid: string = recKeys[i].substring(sep + 1);
      const list: BeatWorkRecord[] = this.recordsOf(ymd);
      let rec: BeatWorkRecord | null = null;
      for (let j = 0; j < list.length; j++) {
        if (list[j].id === rid) {
          rec = list[j];
          break;
        }
      }
      if (rec === null) {
        continue;
      }
      const p: BeatSyncWorkRecordPayload =
        BeatSyncMapper.buildWorkRecordPayload(this.settings, ymd, rec, 'MIGRATION');
      const item: BeatMigrationItem = new BeatMigrationItem();
      item.entityType = 'WORK_RECORD';
      item.entityId = rec.id;
      item.clientUpdatedAt = rec.end;
      item.payload = p;
      ex.items.push(item);
      ex.totals.totalDurationMs += p.durationMs;
      ex.totals.totalEarnCents += p.totalEarnCents;
    }
    // 3) 存钱目标（syncId 升序；遗留空 syncId 补生成并持久化）
    const goals: BeatGoal[] = [];
    this.goals.forEach((g: BeatGoal) => {
      goals.push(g);
    });
    goals.sort((a: BeatGoal, b: BeatGoal): number => a.syncId.localeCompare(b.syncId));
    for (let i = 0; i < goals.length; i++) {
      const g: BeatGoal = goals[i];
      const needId: boolean = this.ensureGoalSyncId(g);
      const ts: number = g.updatedAt > 0 ? g.updatedAt : Date.now();
      if (needId || g.updatedAt === 0) {
        await this.withTx(async (): Promise<void> => {
          const predG: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('goal');
          predG.equalTo('id', g.id);
          const rowG: relationalStore.ValuesBucket = { 'sync_id': g.syncId, 'updated_at': ts };
          await this.db().update(rowG, predG);
        });
        g.updatedAt = ts;
      }
      const item: BeatMigrationItem = new BeatMigrationItem();
      item.entityType = 'GOAL';
      item.entityId = g.syncId;
      item.clientUpdatedAt = g.updatedAt;
      item.payload = BeatSyncMapper.buildGoalPayload(g);
      ex.items.push(item);
    }
    // 4) 排班（仅可映射班次键，ymd 升序；updatedAt 为 0 兜底当前时间）
    const sRows: BeatScheduleRow[] = [];
    const predS: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('schedule');
    const rsS: relationalStore.ResultSet = await this.db().query(predS);
    while (rsS.goToNextRow()) {
      const sr: BeatScheduleRow = new BeatScheduleRow();
      sr.ymd = rsS.getString(rsS.getColumnIndex('ymd'));
      sr.shift = rsS.getString(rsS.getColumnIndex('shift'));
      sr.updatedAt = rsS.getLong(rsS.getColumnIndex('updated_at'));
      if (BeatSyncMapper.mapShift(sr.shift) !== null) {
        sRows.push(sr);
      }
    }
    rsS.close();
    sRows.sort((a: BeatScheduleRow, b: BeatScheduleRow): number => a.ymd.localeCompare(b.ymd));
    for (let i = 0; i < sRows.length; i++) {
      const sr: BeatScheduleRow = sRows[i];
      const item: BeatMigrationItem = new BeatMigrationItem();
      item.entityType = 'SCHEDULE';
      item.entityId = sr.ymd;
      item.clientUpdatedAt = sr.updatedAt > 0 ? sr.updatedAt : Date.now();
      item.payload = BeatSyncMapper.buildSchedulePayload(sr.ymd, sr.shift);
      ex.items.push(item);
    }
    // 5) 薪资台账（syncId 升序；遗留空 syncId 补生成并持久化）
    const pays: BeatPayroll[] = [];
    this.payroll.forEach((p: BeatPayroll) => {
      pays.push(p);
    });
    pays.sort((a: BeatPayroll, b: BeatPayroll): number => a.syncId.localeCompare(b.syncId));
    for (let i = 0; i < pays.length; i++) {
      const p: BeatPayroll = pays[i];
      const needId: boolean = this.ensurePayrollSyncId(p);
      const ts: number = p.updatedAt > 0 ? p.updatedAt : Date.now();
      if (needId || p.updatedAt === 0) {
        await this.withTx(async (): Promise<void> => {
          const predP: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('payroll');
          predP.equalTo('id', p.id);
          const rowP: relationalStore.ValuesBucket = { 'sync_id': p.syncId, 'updated_at': ts };
          await this.db().update(rowP, predP);
        });
        p.updatedAt = ts;
      }
      const item: BeatMigrationItem = new BeatMigrationItem();
      item.entityType = 'PAYROLL';
      item.entityId = p.syncId;
      item.clientUpdatedAt = p.updatedAt;
      item.payload = BeatSyncMapper.buildPayrollPayload(p);
      ex.items.push(item);
    }
    // 6) 目标达成通知（仅已具备 syncId 的 GOAL_ACHIEVED，syncId 升序）
    const nRows: BeatNotification[] = [];
    const predN: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('notification');
    predN.equalTo('type', 'GOAL_ACHIEVED').notEqualTo('sync_id', '');
    const rsN: relationalStore.ResultSet = await this.db().query(predN);
    while (rsN.goToNextRow()) {
      nRows.push(this.rowToNotification(rsN));
    }
    rsN.close();
    nRows.sort((a: BeatNotification, b: BeatNotification): number => a.syncId.localeCompare(b.syncId));
    for (let i = 0; i < nRows.length; i++) {
      const n: BeatNotification = nRows[i];
      const item: BeatMigrationItem = new BeatMigrationItem();
      item.entityType = 'NOTIFICATION';
      item.entityId = n.syncId;
      item.clientUpdatedAt = n.updatedAt > 0 ? n.updatedAt : n.time;
      item.payload = BeatSyncMapper.buildNotificationPayload(n);
      ex.items.push(item);
    }
    return ex;
  }

  // ==================== 代理提醒 ID 持久化（TMR-022） ====================

  /** 登记的后台代理提醒 ID（持久化，应用重启后仍可撤销） */
  async saveAgentReminderId(reminderId: number): Promise<void> {
    await this.kvSet('agent_reminder_id', reminderId.toString());
  }

  async loadAgentReminderId(): Promise<number> {
    const raw: string | null = await this.kvGet('agent_reminder_id');
    if (raw === null || raw.length === 0) {
      return -1;
    }
    const id: number = Number(raw);
    return isNaN(id) ? -1 : id;
  }

  async clearAgentReminderId(): Promise<void> {
    await this.kvSet('agent_reminder_id', '');
  }

  /** TMR-028：旧版本日历提醒日程 ID（Calendar Kit 降级提醒，独立于代理提醒槽位） */
  async saveLegacyReminderId(eventId: number): Promise<void> {
    await this.kvSet('legacy_reminder_event_id', eventId.toString());
  }

  async loadLegacyReminderId(): Promise<number> {
    const raw: string | null = await this.kvGet('legacy_reminder_event_id');
    if (raw === null || raw.length === 0) {
      return -1;
    }
    const id: number = Number(raw);
    return isNaN(id) ? -1 : id;
  }

  async clearLegacyReminderId(): Promise<void> {
    await this.kvSet('legacy_reminder_event_id', '');
  }

  // ==================== 番茄钟状态 / 提醒 ID 持久化（TOOL-020a） ====================

  async savePomoState(raw: string): Promise<void> {
    await this.kvSet('pomo_state', raw);
  }

  async loadPomoState(): Promise<string | null> {
    return await this.kvGet('pomo_state');
  }

  async clearPomoState(): Promise<void> {
    await this.kvSet('pomo_state', '');
  }

  /** 番茄钟完成时刻代理提醒 ID（独立槽位，与计时提醒的 agent_reminder_id 互不影响） */
  async savePomoReminderId(reminderId: number): Promise<void> {
    await this.kvSet('pomo_reminder_id', reminderId.toString());
  }

  async loadPomoReminderId(): Promise<number> {
    const raw: string | null = await this.kvGet('pomo_reminder_id');
    if (raw === null || raw.length === 0) {
      return -1;
    }
    const id: number = Number(raw);
    return isNaN(id) ? -1 : id;
  }

  async clearPomoReminderId(): Promise<void> {
    await this.kvSet('pomo_reminder_id', '');
  }

  // ==================== 计时状态持久化 ====================

  async saveTimerState(st: BeatTimerState): Promise<void> {
    await this.kvSet('timer_state', JSON.stringify(st));
  }

  async clearTimerState(): Promise<void> {
    await this.kvSet('timer_state', '');
  }

  async loadTimerState(): Promise<BeatTimerState | null> {
    const raw: string | null = await this.kvGet('timer_state');
    if (raw === null || raw.length === 0) {
      return null;
    }
    const st: BeatTimerState = JSON.parse(raw) as BeatTimerState;
    if (st === null || st === undefined || (!st.running && !st.paused)) {
      return null;
    }
    const laps: BeatLap[] = [];
    if (st.laps !== null && st.laps !== undefined) {
      st.laps.forEach((l: BeatLap) => {
        laps.push(new BeatLap(l.ms, l.rate, l.earn));
      });
    }
    st.laps = laps;
    return st;
  }

  // ==================== 计时云端互斥状态与离线补报队列（API-TMR-02 ~ 06） ====================

  /** 服务端会话登记状态（timer_reg）：sessionId 生成 / TMR-02 登记成功回填 registered+version */
  async saveTimerReg(json: string): Promise<void> {
    await this.kvSet('timer_reg', json);
  }

  async loadTimerReg(): Promise<string | null> {
    return await this.kvGet('timer_reg');
  }

  async clearTimerReg(): Promise<void> {
    await this.kvSet('timer_reg', '');
  }

  /** 待补报计时操作队列（timer_op_queue）：JSON 数组，按发生顺序排列，含各自 Idempotency-Key */
  async saveTimerOpQueue(json: string): Promise<void> {
    await this.kvSet('timer_op_queue', json);
  }

  async loadTimerOpQueue(): Promise<string | null> {
    return await this.kvGet('timer_op_queue');
  }

  /**
   * 补推一条已有本地工时记录到常规同步队列（Push）：
   * TMR-05 补报遇 404/50003（会话不存在，视为本地会话）或未登记会话直接结束时转常规 Push。
   */
  async syncRequeueRecord(ymd: string, rec: BeatWorkRecord, source: string): Promise<void> {
    await this.syncEnqueueRecord(ymd, rec, source);
    if (this.onSyncEnqueued !== null) {
      this.onSyncEnqueued();
    }
  }

  /** 按 recordId 查找本地工时记录并补推到常规同步队列；找不到返回 false */
  async syncRequeueRecordById(recordId: string, source: string): Promise<boolean> {
    const ymd: string = this.findYmdByRecordId(recordId);
    if (ymd.length === 0) {
      return false;
    }
    const list: BeatWorkRecord[] | undefined = this.records.get(ymd);
    if (list === undefined) {
      return false;
    }
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === recordId) {
        await this.syncRequeueRecord(ymd, list[i], source);
        return true;
      }
    }
    return false;
  }

  /** 他端结束待决（timer_remote_end）：截取后的多计分段持久化，等待用户选择保存/丢弃 */
  async saveTimerRemoteEnd(json: string): Promise<void> {
    await this.kvSet('timer_remote_end', json);
  }

  async loadTimerRemoteEnd(): Promise<string | null> {
    return await this.kvGet('timer_remote_end');
  }

  async clearTimerRemoteEnd(): Promise<void> {
    await this.kvSet('timer_remote_end', '');
  }

  // ==================== 统计 ====================

  /** 区间统计（含标签过滤），日期为 YYYY-MM-DD 字符串闭区间 */
  rangeStats(aymd: string, bymd: string, tag: string): BeatRangeStat {
    const out: BeatRangeStat = new BeatRangeStat();
    this.records.forEach((list: BeatWorkRecord[], ymd: string) => {
      if (ymd >= aymd && ymd <= bymd) {
        let hasMatch: boolean = false;
        list.forEach((r: BeatWorkRecord) => {
          let match: boolean = tag.length === 0;
          if (tag.length > 0) {
            match = r.tags.indexOf(tag) >= 0;
          }
          if (match) {
            if (!hasMatch) {
              hasMatch = true;
              out.days++;
            }
            out.ms += r.duration;
            out.earn += r.totalEarn;
          }
        });
      }
    });
    return out;
  }

  /**
   * 区间统计摘要（API-STA-01 对账用）：与云端口径一致，
   * 排除冲突副本；overtimeMs 为每个 workDate 汇总后超过 8 小时的部分之和。
   */
  statSummary(aymd: string, bymd: string, tag: string): BeatStatSummary {
    const out: BeatStatSummary = new BeatStatSummary();
    const dayMs: Map<string, number> = new Map<string, number>();
    this.records.forEach((list: BeatWorkRecord[], ymd: string) => {
      if (ymd < aymd || ymd > bymd) {
        return;
      }
      let dayDuration: number = 0;
      let matched: boolean = false;
      list.forEach((r: BeatWorkRecord) => {
        if (r.conflictOf.length > 0) {
          return;
        }
        const match: boolean = tag.length === 0 || r.tags.indexOf(tag) >= 0;
        if (!match) {
          return;
        }
        matched = true;
        out.recordCount++;
        out.totalDurationMs += r.duration;
        out.totalEarnCents += Math.round(r.totalEarn * 100);
        dayDuration += r.duration;
      });
      if (matched) {
        out.workDays++;
        dayMs.set(ymd, dayDuration);
      }
    });
    const overtimeThreshold: number = 8 * 3600 * 1000;
    dayMs.forEach((ms: number) => {
      if (ms > overtimeThreshold) {
        out.overtimeMs += ms - overtimeThreshold;
      }
    });
    return out;
  }

  totalEarnAll(): number {    let e: number = 0;
    this.records.forEach((list: BeatWorkRecord[]) => {
      list.forEach((r: BeatWorkRecord) => {
        e += r.totalEarn;
      });
    });
    return e;
  }

  /** 近 7 天收入柱状数据 */
  weekBars(tag: string): BeatBarPoint[] {
    const out: BeatBarPoint[] = [];
    const now: Date = new Date();
    for (let i = 6; i >= 0; i--) {
      const d: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - i);
      const st: BeatRangeStat = this.rangeStats(BeatFmt.fmtYmd(d), BeatFmt.fmtYmd(d), tag);
      const p: BeatBarPoint = new BeatBarPoint();
      p.label = BeatFmt.pad2(d.getMonth() + 1) + '/' + BeatFmt.pad2(d.getDate());
      p.earn = st.earn;
      out.push(p);
    }
    return out;
  }

  /** 本月简报 */
  monthBrief(): BeatMonthBrief {
    const out: BeatMonthBrief = new BeatMonthBrief();
    const now: Date = new Date();
    const ay: string = now.getFullYear() + '-' + BeatFmt.pad2(now.getMonth() + 1) + '-01';
    const by: string = BeatFmt.fmtYmd(new Date(now.getFullYear(), now.getMonth() + 1, 0));
    let otMs: number = 0;
    let days: number = 0;
    let ms: number = 0;
    const threshold: number = this.settings.overtimeThreshold > 0 ? this.settings.overtimeThreshold : 8;
    this.records.forEach((list: BeatWorkRecord[], ymd: string) => {
      if (ymd < ay || ymd > by) {
        return;
      }
      if (list.length === 0) {
        return;
      }
      let dayH: number = 0;
      list.forEach((r: BeatWorkRecord) => {
        dayH += BeatFmt.hourOf(r.duration);
        ms += r.duration;
      });
      days++;
      if (dayH > threshold) {
        otMs += (dayH - threshold) * 3600000;
      }
      if (this.isWeekendYmd(ymd)) {
        out.weekendDays++;
      }
      if (this.isHolidayYmd(ymd)) {
        out.holidayDays++;
      }
    });
    out.otMs = otMs;
    out.avgH = days > 0 ? ms / days / 3600000 : 0;
    return out;
  }

  isWeekendYmd(ymd: string): boolean {
    const w: number = BeatFmt.parseYmd(ymd).getDay();
    return w === 0 || w === 6;
  }

  isHolidayYmd(ymd: string): boolean {
    return BeatHoliday.isHoliday(ymd);
  }

  // ==================== 备份导入导出 ====================

  buildBackup(): BeatBackup {
    const bp: BeatBackup = new BeatBackup();
    bp.exportedAt = Date.now();
    bp.settings = this.settings;
    const recs: Record<string, BeatWorkRecord[]> = {};
    this.records.forEach((list: BeatWorkRecord[], ymd: string) => {
      recs[ymd] = list;
    });
    bp.records = recs;
    const sch: Record<string, string> = {};
    this.schedule.forEach((shift: string, ymd: string) => {
      sch[ymd] = shift;
    });
    bp.schedule = sch;
    bp.goals = this.goals;
    bp.payroll = this.payroll;
    bp.notifications = this.notifications;
    return bp;
  }

  private async writePickedFile(suffix: string, fileName: string, content: string): Promise<boolean> {
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const opt: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opt.newFileNames = [fileName];
    const uris: string[] = await docPicker.save(opt);
    if (uris === null || uris === undefined || uris.length === 0) {
      return false;
    }
    const file: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, content);
    fs.closeSync(file);
    return true;
  }

  async exportBackupFile(): Promise<boolean> {
    const text: string = JSON.stringify(this.buildBackup(), null, 2);
    return this.writePickedFile('json', 'beat-worktime-backup.json', text);
  }

  async exportCsvFile(): Promise<boolean> {
    const rows: string[] = ['日期,开始,结束,时长(小时),收入(元),分段数'];
    const ymds: string[] = [];
    this.records.forEach((list: BeatWorkRecord[], ymd: string) => {
      if (list.length > 0) {
        ymds.push(ymd);
      }
    });
    ymds.sort();
    ymds.forEach((ymd: string) => {
      this.recordsOf(ymd).forEach((r: BeatWorkRecord) => {
        rows.push([ymd, BeatFmt.fmtClock(r.start), BeatFmt.fmtClock(r.end),
          BeatFmt.hourOf(r.duration).toFixed(2), r.totalEarn.toFixed(2), r.laps.length.toString()].join(','));
      });
    });
    return this.writePickedFile('csv', 'beat-worktime.csv', '\ufeff' + rows.join('\n'));
  }

  async importBackupFile(): Promise<string> {
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opt.maxSelectNumber = 1;
    const uris: string[] = await docPicker.select(opt);
    if (uris === null || uris === undefined || uris.length === 0) {
      return 'cancel';
    }
    let text: string = '';
    try {
      text = fs.readTextSync(uris[0]);
    } catch (err) {
      return '读取文件失败，请重试';
    }
    try {
      const bp: BeatBackup = JSON.parse(text) as BeatBackup;
      if (bp === null || bp === undefined || bp.records === null || bp.records === undefined) {
        return '备份文件格式不正确';
      }
      const syncOn: boolean = this.canSyncNow();
      // 备份中出现的记录 id（本地有而备份没有的记录 = 被导入覆盖删除）
      const incomingIds: Set<string> = new Set<string>();
      const keys: string[] = Object.keys(bp.records);
      keys.sort();
      for (let i = 0; i < keys.length; i++) {
        const list: BeatWorkRecord[] = bp.records[keys[i]];
        if (list !== null && list !== undefined) {
          list.forEach((r: BeatWorkRecord) => {
            if (r !== null && r !== undefined && r.id !== null && r.id !== undefined && r.id.length > 0) {
              incomingIds.add(r.id);
            }
          });
        }
      }
      // 队列里已有变更的实体（导入同 id 记录时原地合并，避免双行）
      const queuedIds: Set<string> = new Set<string>();
      if (syncOn) {
        const predQ: relationalStore.RdbPredicates = this.queuePred();
        const rsQ: relationalStore.ResultSet = await this.db().query(predQ);
        while (rsQ.goToNextRow()) {
          queuedIds.add(rsQ.getString(rsQ.getColumnIndex('entity_id')));
        }
        rsQ.close();
      }
      // 被备份覆盖删除的本地实体（按 syncId / 日期比对，不含备份内容）：导入后需入队 DELETE
      const oldGoalIds: string[] = [];
      const oldPayrollIds: string[] = [];
      const oldScheduleDates: string[] = [];
      if (syncOn) {
        const incomingGoalIds: Set<string> = new Set<string>();
        if (bp.goals !== null && bp.goals !== undefined) {
          bp.goals.forEach((g: BeatGoal) => {
            if (g.syncId !== undefined && g.syncId !== null && g.syncId.length > 0) {
              incomingGoalIds.add(g.syncId);
            }
          });
        }
        this.goals.forEach((g: BeatGoal) => {
          if (g.syncId.length > 0 && !incomingGoalIds.has(g.syncId)) {
            oldGoalIds.push(g.syncId);
          }
        });
        const incomingPayrollIds: Set<string> = new Set<string>();
        if (bp.payroll !== null && bp.payroll !== undefined) {
          bp.payroll.forEach((p: BeatPayroll) => {
            if (p.syncId !== undefined && p.syncId !== null && p.syncId.length > 0) {
              incomingPayrollIds.add(p.syncId);
            }
          });
        }
        this.payroll.forEach((p: BeatPayroll) => {
          if (p.syncId.length > 0 && !incomingPayrollIds.has(p.syncId)) {
            oldPayrollIds.push(p.syncId);
          }
        });
        const incomingScheduleDates: Set<string> = new Set<string>();
        if (bp.schedule !== null && bp.schedule !== undefined) {
          const sKeysPre: string[] = Object.keys(bp.schedule);
          for (let i = 0; i < sKeysPre.length; i++) {
            const sh: string = bp.schedule[sKeysPre[i]];
            if (sh !== null && sh !== undefined && sh.length > 0) {
              incomingScheduleDates.add(sKeysPre[i]);
            }
          }
        }
        this.schedule.forEach((shift: string, ymd: string) => {
          if (!incomingScheduleDates.has(ymd)) {
            oldScheduleDates.push(ymd);
          }
        });
      }
      // 云同步：本地数据整体替换与全部变更入队同一事务，不允许"本地数据已变化但没入队"
      await this.withTx(async (): Promise<void> => {
        if (syncOn) {
          // 不在备份中的本地记录：已同步的入队 DELETE 墓碑，从未同步的丢弃其队列变更
          const oldIds: string[] = [];
          this.records.forEach((list: BeatWorkRecord[]) => {
            list.forEach((r: BeatWorkRecord) => {
              if (!incomingIds.has(r.id)) {
                oldIds.push(r.id);
              }
            });
          });
          for (let i = 0; i < oldIds.length; i++) {
            await this.syncEnqueueDelete(oldIds[i]);
          }
          // 被备份覆盖的本地目标/台账/排班：入队 DELETE（导入内容随后按新行 UPSERT 入队）
          for (let i = 0; i < oldGoalIds.length; i++) {
            await this.syncEnqueueEntityDelete('GOAL', oldGoalIds[i]);
          }
          for (let i = 0; i < oldPayrollIds.length; i++) {
            await this.syncEnqueueEntityDelete('PAYROLL', oldPayrollIds[i]);
          }
          for (let i = 0; i < oldScheduleDates.length; i++) {
            await this.syncEnqueueEntityDelete('SCHEDULE', oldScheduleDates[i]);
          }
        }
        // 清空并重建
        await this.db().delete(new relationalStore.RdbPredicates('work_record'));
        await this.db().delete(new relationalStore.RdbPredicates('schedule'));
        await this.db().delete(new relationalStore.RdbPredicates('goal'));
        await this.db().delete(new relationalStore.RdbPredicates('payroll'));
        for (let i = 0; i < keys.length; i++) {
          const ymd: string = keys[i];
          const list: BeatWorkRecord[] = bp.records[ymd];
          if (list === null || list === undefined) {
            continue;
          }
          for (let j = 0; j < list.length; j++) {
            const r: BeatWorkRecord = list[j];
            const laps: BeatLap[] = [];
            if (r.laps !== null && r.laps !== undefined) {
              r.laps.forEach((l: BeatLap) => {
                laps.push(new BeatLap(l.ms, l.rate, l.earn));
              });
            }
            const tags: string[] = [];
            if (r.tags !== null && r.tags !== undefined) {
              r.tags.forEach((t: string) => {
                tags.push(t);
              });
            }
            const rec: BeatWorkRecord = new BeatWorkRecord(
              r.id !== null && r.id !== undefined && r.id.length > 0 ? r.id : this.nextId(),
              r.start, r.end, r.duration, r.totalEarn, laps, r.shift === undefined ? '' : r.shift,
              tags, r.note === undefined ? '' : r.note);
            const row: relationalStore.ValuesBucket = {
              'id': rec.id, 'ymd': ymd, 'start': rec.start, 'end': rec.end, 'duration': rec.duration,
              'total_earn': rec.totalEarn, 'laps': JSON.stringify(rec.laps), 'shift': rec.shift,
              'tags': JSON.stringify(rec.tags), 'note': rec.note, 'updated_at': Date.now()
            };
            await this.db().insert('work_record', row);
            // 云同步：导入的记录也属"新增"，同事务入队
            if (syncOn) {
              if (queuedIds.has(rec.id)) {
                await this.syncUpsertRecord(ymd, rec);
              } else {
                await this.syncEnqueueRecord(ymd, rec, 'IMPORT');
              }
            }
          }
        }
        if (bp.schedule !== null && bp.schedule !== undefined) {
          const sKeys: string[] = Object.keys(bp.schedule);
          for (let i = 0; i < sKeys.length; i++) {
            const ymd: string = sKeys[i];
            const shift: string = bp.schedule[ymd];
            if (shift !== null && shift !== undefined && shift.length > 0) {
              const tsS: number = Date.now();
              const row: relationalStore.ValuesBucket = { 'ymd': ymd, 'shift': shift, 'updated_at': tsS };
              await this.db().insert('schedule', row, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
              // 云同步：导入的排班（可映射班次）也属"新增/修改"，同事务入队
              if (syncOn && BeatSyncMapper.mapShift(shift) !== null) {
                await this.syncEnqueueEntityUpsert('SCHEDULE', ymd,
                  JSON.stringify(BeatSyncMapper.buildSchedulePayload(ymd, shift)), tsS);
              }
            }
          }
        }
        if (bp.goals !== null && bp.goals !== undefined) {
          for (let i = 0; i < bp.goals.length; i++) {
            const g: BeatGoal = bp.goals[i];
            const tsG: number = Date.now();
            const goal: BeatGoal = new BeatGoal(g.id, g.name, g.amount, g.date === undefined ? '' : g.date,
              g.reward === undefined ? '' : g.reward, g.notified === true);
            goal.syncId = g.syncId !== undefined && g.syncId !== null && g.syncId.length > 0
              ? g.syncId : util.generateRandomUUID();
            goal.achievedAt = g.achievedAt !== undefined && g.achievedAt !== null && g.achievedAt > 0
              ? g.achievedAt : (g.notified === true ? tsG : 0);
            goal.updatedAt = tsG;
            await this.db().insert('goal', this.goalToRow(goal));
            // 云同步：导入的目标也属"新增"，同事务入队
            if (syncOn) {
              await this.syncEnqueueEntityUpsert('GOAL', goal.syncId,
                JSON.stringify(BeatSyncMapper.buildGoalPayload(goal)), tsG);
            }
          }
        }
        if (bp.payroll !== null && bp.payroll !== undefined) {
          for (let i = 0; i < bp.payroll.length; i++) {
            const p: BeatPayroll = bp.payroll[i];
            const tsP: number = Date.now();
            const item: BeatPayroll = new BeatPayroll(p.id, p.month, p.gross, p.net,
              p.payDate === undefined ? '' : p.payDate, p.paid === true, p.note === undefined ? '' : p.note);
            item.syncId = p.syncId !== undefined && p.syncId !== null && p.syncId.length > 0
              ? p.syncId : util.generateRandomUUID();
            item.updatedAt = tsP;
            await this.db().insert('payroll', this.payrollToRow(item));
            // 云同步：导入的台账也属"新增"，同事务入队
            if (syncOn) {
              await this.syncEnqueueEntityUpsert('PAYROLL', item.syncId,
                JSON.stringify(BeatSyncMapper.buildPayrollPayload(item)), tsP);
            }
          }
        }
        if (bp.settings !== null && bp.settings !== undefined) {
          BeatStore.normalizeSettings(bp.settings);
          await this.kvSet('settings', JSON.stringify(bp.settings));
          // 云同步：导入的设置覆盖本地后同事务入队
          if (syncOn) {
            await this.syncEnqueueSettings();
          }
        }
      });
      // 内存态重建（事务提交成功后）：按库表统一重载（含新增同步元数据列与通知中心）
      await this.loadAllData();
      if (bp.settings !== null && bp.settings !== undefined) {
        this.settings = bp.settings;
      }
      if (syncOn && this.onSyncEnqueued !== null) {
        this.onSyncEnqueued();
      }
      this.bumpVersion();
      return 'ok';
    } catch (err) {
      return '导入失败：备份文件格式不正确';
    }
  }

  /** 全部重置：清工时记录与目标（保留设置） */
  async resetAll(): Promise<void> {
    await this.clearRecords();
    await this.clearGoals();
    this.bumpVersion();
  }
}
