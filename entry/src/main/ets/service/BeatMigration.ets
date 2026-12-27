/**
 * 游客数据迁移编排（MIG-001~012，接口文档 6.3）：
 * - 迁移前置：已登录 + 已同意云同步 + 本机存在游客数据（MIG-001/003）
 * - 创建任务（API-MIG-01）：migrationId / Idempotency-Key / expectedCounts 三件套
 *   先持久化再创建，离线重试沿用同一值（服务端按 id 幂等去重）
 * - 40003（已存在其他未完成任务）：不弹错误，提示稍后重试并记日志
 * - 分批提交（API-MIG-02）：条目确定性排序（实体类型 + entityId）后按 200 条/批切分，
 *   从 lastBatchNo+1 连续提交（MIG-007 断点续传；同 batchNo 重试幂等，幂等键确定性派生）
 * - 完成确认（API-MIG-04）：全部批次提交后 commit，核对 expectedCounts 与总时长/总金额；
 *   COMPLETED → 触发云同步 Pull 落地云端合并结果（本机游客数据保留，MIG-010）；
 *   FAILED → mismatches 提示，可重传缺失批次后再次 commit（幂等）
 * - 恢复（API-MIG-03）：应用重启/回前台时若本地存在未完成迁移状态，先查进度再分支
 *   （CREATED/UPLOADING → 从 lastBatchNo+1 续传；FAILED → 提示失败原因；
 *    COMPLETED → 已完成；40005 → 清空本地状态换新 migrationId 重建）
 * - MIG-012：本地存在未完成迁移状态时拦截新一轮计时
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { bundleManager } from '@kit.AbilityKit';
import { BeatStore } from '../data/BeatStore';
import { BeatMigrationApi } from '../api/BeatMigrationApi';
import { BeatTokenStore } from '../api/BeatTokenStore';
import { BeatApiError, BeatApiErrMsg, BeatLocalErr } from '../api/BeatHttp';
import { BeatRequestGate } from '../api/BeatRequestGate';
import {
  BeatMigrationCreateReq, BeatMigrationTask, BeatMigrationBatchReq, BeatMigrationBatchData,
  BeatMigrationRejectedItem, BeatMigrationCommitReq, BeatMigrationCommitData, BeatMigrationExport
} from '../api/BeatApiModels';
import { BeatMigrationState } from '../model/BeatModels';
import { BeatSync } from './BeatSync';

const TAG: string = 'BeatMigration';
const DOMAIN: number = 0x0001;
/** API-MIG-02：每批条目数（文档建议 ≤200） */
const MIG_BATCH_SIZE: number = 200;
/** 单次迁移最大批数（防御：200×500=100000 条，与 expectedCounts 钳制上限一致） */
const MAX_MIG_BATCHES: number = 500;

export class BeatMigration {
  /** 恢复流程重入保护（onForeground 与启动流程可能并发触发） */
  private static resuming: boolean = false;
  /** 迁移推进中深度（>0 表示推进中；手动入口与后台恢复互斥，内部递归重建不拦截） */
  private static advancing: number = 0;
  /** 当前是否为静默后台恢复（账号管理期间只暂停后台恢复，不拦截账号页内手动迁移） */
  private static backgroundResume: boolean = false;

  private static isPausedBackground(): boolean {
    return BeatMigration.backgroundResume &&
      (BeatRequestGate.isBackgroundPaused() || BeatStore.getInstance().hasOwnerMismatch());
  }

  /** MIG-012：本地存在未完成迁移状态时拦截新一轮计时（暂停后继续不受影响） */
  static async isMigrationBlocking(): Promise<boolean> {
    try {
      const store: BeatStore = BeatStore.getInstance();
      if (!store.isLogged()) {
        return false;
      }
      const st: BeatMigrationState | null = await store.loadMigrationState();
      if (st === null) {
        return false;
      }
      return st.status !== 'COMPLETED';
    } catch (e) {
      return false;
    }
  }

  /**
    * 发起/继续迁移（账号页"数据迁移"入口，返回提示文案，不抛异常）：
    * 前置：已登录 → 已同意云同步 → 本机有游客数据；
    * 本地已有任务：COMPLETED 提示完成，其余先查进度恢复（MIG-011）；
    * 本地无任务（或仅三件套未创建成功）：创建任务（离线重试沿用同一 migrationId/Key/Counts）。
    */
  static async startMigration(): Promise<string> {
    if (BeatMigration.advancing > 0) {
      return '迁移正在进行中，请稍候';
    }
    BeatMigration.advancing++;
    try {
      const store: BeatStore = BeatStore.getInstance();
      if (!store.isLogged()) {
        return '请先登录华为账号';
      }
      if (!store.syncConsented) {
        return '请先开启云同步';
      }
      if (!store.hasLocalData()) {
        return '本机暂无游客数据，无需迁移';
      }
      let st: BeatMigrationState | null = null;
      try {
        st = await store.loadMigrationState();
      } catch (e) {
        st = null;
      }
      if (st !== null && st.status === 'COMPLETED') {
        return '迁移已全部完成';
      }
      if (st !== null && st.status.length > 0) {
        return await BeatMigration.recover(st);
      }
      return await BeatMigration.createTask();
    } finally {
      BeatMigration.advancing--;
    }
  }

  /**
    * 应用重启/回前台静默恢复（MIG-011）：本地存在未完成迁移状态时先查进度（API-MIG-03），
    * 以服务端状态覆盖本地后继续推进（CREATED/UPLOADING 从 lastBatchNo+1 续传后 commit）；
    * 未初始化/未登录/未同意/无状态时自然跳过。
    */
  static async resumeSilently(): Promise<void> {
    const ownerStore: BeatStore = BeatStore.getInstance();
    if (BeatRequestGate.isBackgroundPaused() || ownerStore.hasOwnerMismatch()) {
      if (ownerStore.hasOwnerMismatch()) {
        hilog.info(DOMAIN, TAG,
          '迁移恢复暂停：accountId=%{public}s dataOwnerId=%{public}s reason=ACCOUNT_OWNER_MISMATCH',
          ownerStore.getCurrentAccountId(), ownerStore.getLocalDataOwnerId());
      }
      return;
    }
    if (BeatMigration.resuming || BeatMigration.advancing > 0) {
      return;
    }
    BeatMigration.resuming = true;
    BeatMigration.advancing++;
    BeatMigration.backgroundResume = true;
    try {
      const store: BeatStore = BeatStore.getInstance();
      let st: BeatMigrationState | null = null;
      try {
        st = await store.loadMigrationState();
      } catch (e) {
        // BeatStore 未初始化（冷启动 onForeground 早于启动流程），跳过本次
        return;
      }
      if (st === null || st.status === 'COMPLETED') {
        return;
      }
      if (!store.isLogged() || !store.syncConsented) {
        return;
      }
      let msg: string = '';
      if (st.status.length > 0) {
        msg = await BeatMigration.recover(st);
      } else {
        msg = await BeatMigration.createTask();
      }
      hilog.info(DOMAIN, TAG, '迁移恢复：%{public}s', msg);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '迁移恢复异常：%{public}s', JSON.stringify(e));
    } finally {
      BeatMigration.backgroundResume = false;
      BeatMigration.advancing--;
      BeatMigration.resuming = false;
    }
  }

  /** 创建迁移任务（API-MIG-01）：三件套先持久化再创建，重试沿用同一值（幂等） */
  private static async createTask(): Promise<string> {
    if (BeatMigration.isPausedBackground()) {
      return '账号管理期间已暂停迁移';
    }
    const store: BeatStore = BeatStore.getInstance();
    let st: BeatMigrationState | null = null;
    try {
      st = await store.loadMigrationState();
    } catch (e) {
      st = null;
    }
    if (st === null) {
      st = new BeatMigrationState();
      st.migrationId = util.generateRandomUUID();
      st.idempotencyKey = util.generateRandomUUID();
      st.expectedCounts = await store.buildMigrationExpectedCounts();
      await store.saveMigrationState(st);
    }
    const req: BeatMigrationCreateReq = new BeatMigrationCreateReq();
    req.migrationId = st.migrationId;
    req.deviceId = await BeatTokenStore.getDeviceId();
    req.appVersion = await BeatMigration.appVersion();
    req.schemaVersion = 1;
    req.expectedCounts = st.expectedCounts;
    try {
      const task: BeatMigrationTask = await BeatMigrationApi.create(req, st.idempotencyKey);
      await BeatMigration.applyTask(st, task);
      hilog.info(DOMAIN, TAG, '迁移任务已创建：mig=%{public}s status=%{public}s expiresAt=%{public}d',
        task.migrationId, task.status, task.expiresAt);
      return await BeatMigration.advance(st);
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.code === 20009) {
        return '请先开启云同步';
      }
      if (err.code === 40003) {
        // 服务端已存在其他未完成任务（本机无其任务记录，如重装）：不弹错误，提示稍后重试
        await store.clearMigrationState();
        hilog.warn(DOMAIN, TAG,
          '创建迁移任务被拒（40003，已存在未完成的其他迁移任务），已清除本地未创建成功的状态');
        return '存在未完成的迁移，请稍后重试';
      }
      hilog.warn(DOMAIN, TAG, '创建迁移任务失败：code=%{public}d msg=%{public}s', err.code, err.msg);
      return '创建迁移任务失败：' + BeatApiErrMsg.of(err);
    }
  }

  /** 查询迁移进度并按服务端状态分支（MIG-007/011），返回提示文案 */
  private static async recover(st: BeatMigrationState): Promise<string> {
    if (BeatMigration.isPausedBackground()) {
      return '账号管理期间已暂停迁移';
    }
    const store: BeatStore = BeatStore.getInstance();
    try {
      const task: BeatMigrationTask = await BeatMigrationApi.get(st.migrationId);
      await BeatMigration.applyTask(st, task);
      return await BeatMigration.advance(st);
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.code === 40005) {
        // 任务不存在/已过期：清空本地状态，换新 migrationId 重建（服务端按 id/指纹去重，无需重传）
        await store.clearMigrationState();
        hilog.info(DOMAIN, TAG, '迁移任务不存在/已过期（40005），已清空本地状态并重建');
        return await BeatMigration.createTask();
      }
      if (err.code === 20009) {
        return '请先开启云同步';
      }
      hilog.warn(DOMAIN, TAG, '查询迁移进度失败：code=%{public}d msg=%{public}s', err.code, err.msg);
      return '查询迁移进度失败：' + BeatApiErrMsg.of(err);
    }
  }

  /**
    * 按服务端状态推进迁移（MIG-005~010）：
    * COMPLETED → 已完成；FAILED → 提示失败原因（可点击重试，commit 幂等）；
    * CREATED/UPLOADING → 从 lastBatchNo+1 续传剩余批次后 commit。
    */
  private static async advance(st: BeatMigrationState): Promise<string> {
    if (BeatMigration.isPausedBackground()) {
      return '账号管理期间已暂停迁移';
    }
    if (st.status === 'COMPLETED') {
      return '迁移已完成';
    }
    if (st.status === 'FAILED') {
      return BeatMigration.describeFailure(st.failureReason);
    }
    const store: BeatStore = BeatStore.getInstance();
    const ex: BeatMigrationExport = await store.buildMigrationExport();
    const uploadErr: string | null = await BeatMigration.uploadBatches(st, ex);
    if (uploadErr !== null) {
      return uploadErr;
    }
    if (st.status === 'COMPLETED') {
      return '迁移已完成';
    }
    if (st.status === 'FAILED') {
      return BeatMigration.describeFailure(st.failureReason);
    }
    return await BeatMigration.commitMigration(st, ex);
  }

  /** FAILED 提示文案（failureReason 可能为空） */
  private static describeFailure(reason: string): string {
    const r: string = reason === null || reason === undefined ? '' : reason;
    return r.length > 0 ? '迁移失败：' + r + '，可点击重试' : '迁移失败，可点击重试';
  }

  /**
    * 分批提交游客数据（API-MIG-02，MIG-007 断点续传）：
    * 确定性条目按 200 条/批切分，从 lastBatchNo+1 连续提交到末批；
    * 同 batchNo 幂等（重试沿用确定性派生的 Idempotency-Key）；被拒条目记日志（422/10001）。
    * 返回 null 表示全部批次已提交成功，否则为错误/重建后的提示文案。
    */
  private static async uploadBatches(st: BeatMigrationState,
    ex: BeatMigrationExport): Promise<string | null> {
    const store: BeatStore = BeatStore.getInstance();
    const total: number = Math.ceil(ex.items.length / MIG_BATCH_SIZE);
    if (BeatMigration.isPausedBackground()) {
      return '账号管理期间已暂停迁移';
    }
    if (total === 0) {
      return '本机暂无游客数据，无需迁移';
    }
    if (total > MAX_MIG_BATCHES) {
      return '本机数据过多（超过 ' + (MIG_BATCH_SIZE * MAX_MIG_BATCHES) + ' 条），请联系客服';
    }
    for (let batchNo: number = st.lastBatchNo + 1; batchNo <= total; batchNo++) {
      if (BeatMigration.isPausedBackground()) {
        return '账号管理期间已暂停迁移';
      }
      const from: number = (batchNo - 1) * MIG_BATCH_SIZE;
      const to: number = batchNo * MIG_BATCH_SIZE > ex.items.length
        ? ex.items.length : batchNo * MIG_BATCH_SIZE;
      const req: BeatMigrationBatchReq = new BeatMigrationBatchReq();
      req.batchNo = batchNo;
      for (let i: number = from; i < to; i++) {
        req.items.push(ex.items[i]);
      }
      try {
        const data: BeatMigrationBatchData = await BeatMigrationApi.submitBatch(st.migrationId, req);
        if (data.task !== null) {
          await BeatMigration.applyTask(st, data.task);
        }
        if (data.rejected !== null && data.rejected !== undefined) {
          data.rejected.forEach((r: BeatMigrationRejectedItem) => {
            hilog.warn(DOMAIN, TAG, '迁移条目被拒：batchNo=%{public}d entity=%{public}s reason=%{public}s',
              batchNo, r.entityId, r.reason);
          });
        }
        const rejectedCount: number = data.rejected === null || data.rejected === undefined
          ? 0 : data.rejected.length;
        hilog.info(DOMAIN, TAG,
          '迁移批次 %{public}d/%{public}d 提交成功：accepted=%{public}d dedup=%{public}d conflict=%{public}d rejected=%{public}d',
          batchNo, total, data.accepted, data.deduplicated, data.conflictCopies, rejectedCount);
        if (st.status === 'COMPLETED' || st.status === 'FAILED') {
          // 服务端已终结任务（如数据已由先前批次收齐/校验失败）：停止后续提交，交由上层分支处理
          return null;
        }
      } catch (e) {
        const err: BeatApiError = e as BeatApiError;
        if (err.code === 40005) {
          // 任务不存在/已过期：清空本地状态换新 migrationId 重建（服务端按 id/指纹去重）
          await store.clearMigrationState();
          hilog.info(DOMAIN, TAG, '迁移任务不存在/已过期（40005），已清空本地状态并重建');
          return await BeatMigration.createTask();
        }
        if (err.code === 20009) {
          return '请先开启云同步';
        }
        hilog.warn(DOMAIN, TAG, '迁移批次 %{public}d 提交失败：code=%{public}d msg=%{public}s',
          batchNo, err.code, err.msg);
        if (err.code === BeatLocalErr.NETWORK || err.code === BeatLocalErr.HTTP_FAIL) {
          return '网络异常，迁移已进行到第 ' + st.lastBatchNo + ' 批，请稍后重试';
        }
        return '迁移数据提交失败（第 ' + batchNo + ' 批）：' + BeatApiErrMsg.of(err);
      }
    }
    return null;
  }

  /**
    * 完成迁移确认（API-MIG-04，MIG-009/010）：
    * 核对 expectedCounts（创建任务时持久化的三件套）与总时长/总金额；
    * COMPLETED → 触发云同步 Pull 落地云端合并结果（本机游客数据保留），发完成通知；
    * FAILED → mismatches 提示（重传缺失批次后可再次 commit，幂等）。
    */
  private static async commitMigration(st: BeatMigrationState,
    ex: BeatMigrationExport): Promise<string> {
    if (BeatMigration.isPausedBackground()) {
      return '账号管理期间已暂停迁移';
    }
    const store: BeatStore = BeatStore.getInstance();
    const req: BeatMigrationCommitReq = new BeatMigrationCommitReq();
    req.expectedCounts = st.expectedCounts;
    req.totals = ex.totals;
    try {
      const data: BeatMigrationCommitData = await BeatMigrationApi.commit(st.migrationId, req);
      if (data.task !== null) {
        await BeatMigration.applyTask(st, data.task);
      }
      if (data.status === 'COMPLETED') {
        // MIG-010：云端确认迁移成功后本机数据保留；触发一次云同步（Push 队列 + Pull）
        // 将云端合并结果（含冲突副本、他设备数据）落地本机
        BeatSync.scheduleNow();
        await store.pushNotification('数据迁移完成',
          '游客数据已全部迁移到云端并完成合并，可继续正常使用。');
        hilog.info(DOMAIN, TAG, '迁移 commit 完成：mig=%{public}s cursor=%{public}s',
          st.migrationId, data.syncCursor);
        const task: BeatMigrationTask | null = data.task;
        const accepted: number = task === null ? 0 : task.acceptedCount;
        const dedup: number = task === null ? 0 : task.dedupedCount;
        let msg: string = '迁移完成：新写入 ' + accepted + ' 条';
        if (dedup > 0) {
          msg += '、去重 ' + dedup + ' 条';
        }
        if (task !== null && task.conflictCopyCount > 0) {
          msg += '、冲突副本 ' + task.conflictCopyCount + ' 条';
        }
        return msg;
      }
      const mismatches: string[] = data.mismatches === null || data.mismatches === undefined
        ? [] : data.mismatches;
      const detail: string = mismatches.length > 0 ? mismatches.join('；') : '数量或金额校验不一致';
      hilog.warn(DOMAIN, TAG, '迁移 commit 校验未通过：%{public}s', detail);
      return '迁移校验未通过：' + detail + '，可点击重试';
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.code === 40004) {
        hilog.warn(DOMAIN, TAG, '迁移 commit 校验不通过（40004）：%{public}s', err.msg);
        return '迁移校验未通过：' + BeatApiErrMsg.of(err) + '，可点击重试';
      }
      if (err.code === 40005) {
        await store.clearMigrationState();
        hilog.info(DOMAIN, TAG, '迁移任务不存在/已过期（40005），已清空本地状态并重建');
        return await BeatMigration.createTask();
      }
      if (err.code === 20009) {
        return '请先开启云同步';
      }
      hilog.warn(DOMAIN, TAG, '迁移 commit 失败：code=%{public}d msg=%{public}s', err.code, err.msg);
      return '完成迁移确认失败：' + BeatApiErrMsg.of(err);
    }
  }

  /** 服务端任务状态覆盖本地（migrationId/Key/Counts 三件套保留不变） */
  private static async applyTask(st: BeatMigrationState, task: BeatMigrationTask): Promise<void> {
    st.status = task.status;
    st.lastBatchNo = task.lastBatchNo;
    st.expiresAt = task.expiresAt;
    st.failureReason = task.failureReason !== null && task.failureReason !== undefined
      ? task.failureReason : '';
    await BeatStore.getInstance().saveMigrationState(st);
  }

  /** 当前应用版本号（创建任务 appVersion 字段） */
  private static async appVersion(): Promise<string> {
    try {
      const info: bundleManager.BundleInfo =
        await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName ?? '1.1.0';
    } catch (e) {
      return '1.1.0';
    }
  }
}
