/**
 * 云同步 Push 服务（工时记录新建/编辑/删除 + 设置 + 目标/排班/台账/目标达成通知，
 * 接口文档 3.4 / API-SYNC-01）：
 * - 出队：sync_queue 中 pending 变更（WORK_RECORD / SETTINGS / GOAL / SCHEDULE / PAYROLL / NOTIFICATION），
 *   每批 ≤100 条（文档上限），按入队顺序
 * - 幂等：changeId 入队时生成并持久化，重试不变；requestId 与批次绑定，
 *   仅网络失败/超时/5xx 的原样重试沿用同一 requestId，指数退避（最大重试次数后转 failed）
 * - 结果处理：
 *   ACCEPTED/DUPLICATE → 写 serverVersion 并出队（DELETE 成功清除墓碑与本地版本）；
 *   DUPLICATE 携带冲突信息（响应丢失后重试）→ 按 CONFLICT 流程落地；
 *   RESTORED_BY_UPDATE → 仅更新 serverVersion；
 *   REJECTED → 数据校验类（10001/50004/50005）标"需修正"不自动重试（手动"重试失败项"），
 *   其它临时性错误按退避自动重推（超过上限停在失败）；
 *   CONFLICT → 记录：CONFLICT_COPY_CREATED 用 serverPayload 覆盖本地并插入冲突副本、
 *   SERVER_KEPT 用 serverPayload 恢复本地（撤销删除）；设置：FIELD_MERGED 用
 *   serverPayload（字段级合并结果）覆盖本地设置、serverVersion 更新为 newVersion；
 *   其余保留 conflict 待手动重试；20009 → 停止同步并引导用户开启云同步
 *   （Push 响应 serverCursor 不推进 Pull 游标——含未拉取变更，推进会跳过数据）
 * - 初次上传（补录）：用户同意并成功开启云同步后执行一次——本地全部未删除工时记录与
 *   用户设置生成变更入队（已在队列的实体不重复入队、REJECTED 沿用原 changeId 重新入队、
 *   durationMs 先校正为各分段之和）；doConsent 成功后立即执行，run() 起点兜底，
 *   每个开启周期仅一次（kv 标志持久化，失败不置标志下轮重试）
 * - Pull（API-SYNC-02，文档 3.5）：Push 结束后执行；读本地 cursor 拉取增量（首次为 "0"），
 *   先写入本地库成功再保存 nextCursor（hasMore 翻页）；fullSyncRequired/40002 →
 *   清空游标全量重拉；本地存在未上传修改或已应用的变更（版本比对）跳过；
 *   20009 → 停止同步并引导开启云同步
 * 触发点：新记录/删除/设置变更入队回调、编辑入队回调、启动/回前台、同意开启后、账号页手动操作。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { BeatStore } from '../data/BeatStore';
import { BeatTokenStore } from '../api/BeatTokenStore';
import { BeatSyncApi } from '../api/BeatSyncApi';
import { BeatApiError, BeatApiErrMsg, BeatLocalErr } from '../api/BeatHttp';
import { BeatRequestGate } from '../api/BeatRequestGate';
import {
  BeatSyncPushChange, BeatSyncPushReq, BeatSyncPushData, BeatSyncPushItemResult,
  BeatSyncWorkRecordPayload, BeatSyncSettingsPayload, BeatSyncPullData,
  BeatSyncServerChange, BeatSyncWorkSegment, BeatSyncPricingPart, BeatSyncGoalPayload,
  BeatSyncSchedulePayload, BeatSyncPayrollPayload, BeatSyncNotificationPayload,
  BeatSyncConsent
} from '../api/BeatApiModels';
import { BeatSyncQueueItem, BeatSyncQueueStats, BeatSyncRetryOutcome, BeatSyncPullApply } from '../model/BeatModels';
import { BeatSyncError } from '../utils/BeatSyncError';
import { BeatFmt } from '../utils/BeatFormat';

const TAG: string = 'BeatSync';
const DOMAIN: number = 0x0001;
/** 单次 Push 变更上限（接口文档 API-SYNC-01：每次最多 100 条） */
const MAX_BATCH: number = 100;
/** Pull 每页条数（API-SYNC-02：默认 200，最大 500） */
const PULL_PAGE_LIMIT: number = 200;
/** 单轮 Pull 最多页数（防御） */
const MAX_PULL_PAGES: number = 200;
/** 退避基准与上限（毫秒） */
const BASE_BACKOFF_MS: number = 15000;
const MAX_BACKOFF_MS: number = 600000;
/** 单轮循环最多批次数（防御） */
const MAX_LOOPS: number = 200;
/** 请求级失败（网络/超时/5xx）最大自动重试次数，超过标记 failed 停止自动重试 */
const MAX_NET_RETRY: number = 8;
/** 数据校验类被拒错误码（重试无意义，标"需修正"，仅手动重试） */
const VALIDATION_CODES: number[] = [10001, 50004, 50005];

/** 一轮同步的结果摘要 */
export class BeatSyncSummary {
  synced: number = 0;
  rejected: number = 0;
  conflict: number = 0;
  /** 设置 FIELD_MERGED 自动按字段合并的条数（文案感知"发生过字段合并"） */
  merged: number = 0;
  consentMissing: boolean = false;
  /** Pull：从云端落地到本机的变更条数 */
  pulled: number = 0;
  /** Pull：跳过的变更条数（本地有未上传修改 / 已应用 / 未接入实体） */
  pullSkipped: number = 0;
  /** 本轮推送/下载的请求级失败原因（网络异常等，手动同步结果提示用；空=无失败） */
  lastError: string = '';
}

export class BeatSync {
  /** 在途同步轮（非空时后续触发复用同一轮，手动同步等待其完成并采用其结果，不再静默空跑） */
  private static runningPromise: Promise<BeatSyncSummary> | null = null;
  private static timerId: number = -1;
  private static hooked: boolean = false;
  /** 初次上传（补录）执行中标志（防并发重入） */
  private static backfilling: boolean = false;
  /** 账号管理期间暂停自动同步（后台循环与定时器不再发起请求；用户手动操作仍可执行） */
  private static bgPaused: boolean = false;
  /** 他端结束感知（TMR-025/030）的 Pull 收集器：pullForRemoteEnd 期间非空，收集 Pull 读到的 WORK_RECORD 变更 */
  private static pullCollector: BeatSyncServerChange[] | null = null;

  /** 注册入队回调（幂等，启动时调用一次） */
  static init(): void {
    if (BeatSync.hooked) {
      return;
    }
    BeatSync.hooked = true;
    BeatStore.getInstance().onSyncEnqueued = (): void => {
      BeatSync.scheduleNow();
    };
  }

  /** 账号管理打开时暂停自动同步：取消在途定时器，后续后台触发不再发送请求 */
  static pauseBackground(): void {
    BeatSync.bgPaused = true;
    if (BeatSync.timerId >= 0) {
      clearTimeout(BeatSync.timerId);
      BeatSync.timerId = -1;
    }
  }

  /** 账号管理关闭后恢复自动同步：立即补跑一轮，接续暂停期间积压的变更 */
  static resumeBackground(): void {
    if (!BeatSync.bgPaused) {
      return;
    }
    BeatSync.bgPaused = false;
    BeatSync.scheduleNow();
  }

  /** 切换账号时取消在途同步轮：HTTP 已统一 destroy，等待当前轮落地退出避免与新账号并发 */
  static async cancelInFlightForSwitch(): Promise<void> {
    BeatSync.pauseBackground();
    const inflight: Promise<BeatSyncSummary> | null = BeatSync.runningPromise;
    if (inflight !== null) {
      try {
        await inflight;
      } catch (e) {
        // 取消失败忽略，轮次内部已捕获
      }
    }
  }

  private static isBackgroundPaused(): boolean {
    return BeatSync.bgPaused || BeatRequestGate.isBackgroundPaused();
  }

  private static hasOwnerMismatch(): boolean {
    return BeatStore.getInstance().hasOwnerMismatch();
  }

  private static syncBlockReason(): string {
    const store: BeatStore = BeatStore.getInstance();
    if (store.hasOwnerMismatch()) {
      return 'ACCOUNT_OWNER_MISMATCH';
    }
    if (BeatRequestGate.isBackgroundPaused()) {
      return BeatRequestGate.getPauseReason().length > 0 ? BeatRequestGate.getPauseReason() : 'PAUSED';
    }
    if (BeatSync.bgPaused) {
      return 'ACCOUNT_MANAGE';
    }
    return '';
  }

  private static logSyncGate(context: string, reason: string): void {
    const store: BeatStore = BeatStore.getInstance();
    const queueOwner: string = store.hasOwnerMismatch() ?
      store.getLocalDataOwnerId() : store.getSyncQueueOwnerId();
    hilog.info(DOMAIN, TAG,
      '同步门禁拦截：scene=%{public}s accountId=%{public}s dataOwnerId=%{public}s queueOwnerId=%{public}s reason=%{public}s',
      context, store.getCurrentAccountId(), store.getLocalDataOwnerId(), queueOwner, reason);
  }

  /** 后台触发：异步执行推送循环，不阻塞调用方 */
  static scheduleNow(): void {
    const blockReason: string = BeatSync.syncBlockReason();
    if (blockReason.length > 0) {
      BeatSync.logSyncGate('scheduleNow', blockReason);
      return;
    }
    BeatSync.init();
    BeatSync.runGuarded().catch((e: object) => {
      hilog.error(DOMAIN, TAG, 'sync loop failed: %{public}s', JSON.stringify(e));
    });
  }

  /** 账号页手动同步：Push 队列 + Pull 云端增量，返回结果提示文案 */
  static async syncNow(): Promise<string> {
    BeatSync.init();
    const store: BeatStore = BeatStore.getInstance();
    if (BeatRequestGate.isBackgroundPaused() && BeatRequestGate.getPauseReason() === 'ACCOUNT_SWITCHING') {
      BeatSync.logSyncGate('syncNow', BeatSync.syncBlockReason());
      return '账号切换中，已暂停同步';
    }
    if (!store.isLogged()) {
      return '请先登录华为账号';
    }
    if (store.hasOwnerMismatch()) {
      BeatSync.logSyncGate('syncNow', 'ACCOUNT_OWNER_MISMATCH');
      return '本机数据归属其他账号，云同步已暂停，请先处理账号数据归属';
    }
    if (!store.syncConsented) {
      return '云同步未开启，请先开启云同步';
    }
    // 手动同步：清零 pending 行的退避时间——之前推送失败的行在退避窗口内不到期，
    // 不清零时点"立即同步"会无请求可发，表现为"推送无反应"
    await store.syncForceDuePending();
    let s: BeatSyncSummary = await BeatSync.runGuarded(true);
    let after: BeatSyncQueueStats = await store.syncQueueCounts();
    // 边缘场景：首轮可能合入已过推送循环的在途轮（其 syncDueBatch 早于本次强制到期），
    // 刚清零退避的行未被推出——补跑一轮确保手动同步真正推送
    if (s.synced === 0 && after.pending > 0 && !s.consentMissing && s.lastError.length === 0) {
      await store.syncForceDuePending();
      s = await BeatSync.runGuarded(true);
      after = await store.syncQueueCounts();
    }
    if (s.consentMissing) {
      return '云同步已被关闭（可能在其他设备），请重新开启云同步';
    }
    let msg: string = '同步完成：上传 ' + s.synced + ' 条';
    if (s.pulled > 0) {
      msg += '，下载 ' + s.pulled + ' 条';
    }
    if (s.synced === 0 && s.pulled === 0 && s.lastError.length === 0) {
      msg += '，云端与本地均无新变更';
    }
    const waiting: number = after.pending + after.conflict;
    if (waiting > 0) {
      msg += '，待同步 ' + waiting + ' 条';
    }
    const failedCount: number = after.rejected + after.failed;
    if (failedCount > 0) {
      msg += '，' + failedCount + ' 条失败待修正';
    }
    if (s.merged > 0) {
      msg += '，设置已与云端按字段合并';
    }
    if (s.pullSkipped > 0) {
      msg += '，' + s.pullSkipped + ' 条云端变更暂缓（本地有未上传修改）';
    }
    if (s.lastError.length > 0) {
      msg += '；' + s.lastError + '，未成功项稍后自动重试';
    }
    return msg;
  }

  /** 同步互斥：已有在途同步轮时复用同一轮（等待其完成并采用其结果），不静默返回空结果 */
  private static runGuarded(allowWhilePaused: boolean = false): Promise<BeatSyncSummary> {
    const inflight: Promise<BeatSyncSummary> | null = BeatSync.runningPromise;
    if (inflight !== null) {
      return inflight;
    }
    const p: Promise<BeatSyncSummary> = BeatSync.run(allowWhilePaused).catch((e: object) => {
      // run() 未捕获异常（如本地库异常）：不向调用方抛出，手动/后台触发均安全落地
      hilog.error(DOMAIN, TAG, 'sync run failed: %{public}s', JSON.stringify(e));
      const fallback: BeatSyncSummary = new BeatSyncSummary();
      fallback.lastError = '同步执行异常，请稍后重试';
      return fallback;
    }).finally(() => {
      if (BeatSync.runningPromise === p) {
        BeatSync.runningPromise = null;
      }
    });
    BeatSync.runningPromise = p;
    return p;
  }

  /**
   * 他端结束会话感知（TMR-025/030）：执行一轮完整 Push+Pull，返回本轮 Pull 读到的
   * WORK_RECORD 变更（含 originDeviceId，供调用方按 source=TIMER、起始时间匹配本机会话、
   * 来源设备非本机查找他端结束生成的记录取其 endAt）。
   * 未登录/未同意云同步或同步互斥（已有同步在途）时返回空数组。
   */
  static async pullForRemoteEnd(): Promise<BeatSyncServerChange[]> {
    if (BeatSync.isBackgroundPaused()) {
      return [];
    }
    BeatSync.init();
    const store: BeatStore = BeatStore.getInstance();
    if (!store.isLogged() || !store.syncConsented || store.hasOwnerMismatch()) {
      if (store.hasOwnerMismatch()) {
        BeatSync.logSyncGate('pullForRemoteEnd', 'ACCOUNT_OWNER_MISMATCH');
      }
      return [];
    }
    const collector: BeatSyncServerChange[] = [];
    BeatSync.pullCollector = collector;
    try {
      await BeatSync.runGuarded();
    } finally {
      BeatSync.pullCollector = null;
    }
    return collector;
  }

  /**
   * 初次上传（补录）公开入口：doConsent 成功后立即调用（在途 run 不感知新同意，
   * 不能只靠 scheduleNow）；每个开启周期仅执行一次，失败不置完成标志、下轮重试。
   * 双阶段：v1（工时记录 + 设置）完成后补跑 v2（GOAL/SCHEDULE/PAYROLL/NOTIFICATION
   * 扩展补录），v1 已完成的旧用户仅补跑 v2；两标志独立，任一失败下轮重试该阶段。
   */
  static async backfillOnce(): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    if (store.hasOwnerMismatch()) {
      BeatSync.logSyncGate('backfillOnce', 'ACCOUNT_OWNER_MISMATCH');
      return;
    }
    if (!store.isLogged() || !store.syncConsented || BeatSync.backfilling) {
      return;
    }
    BeatSync.backfilling = true;
    try {
      if (!(await store.syncBackfillDone())) {
        const n: number = await store.syncInitialUpload();
        await store.markSyncBackfillDone();
        hilog.info(DOMAIN, TAG, '初次上传（补录）完成：本次入队 %{public}d 条', n);
      }
      if (!(await store.syncBackfillDoneV2())) {
        const n2: number = await store.syncInitialUploadExtended();
        await store.markSyncBackfillDoneV2();
        hilog.info(DOMAIN, TAG, '初次上传扩展（补录 v2）完成：本次入队 %{public}d 条', n2);
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, '初次上传（补录）失败，等待下次同步重试: %{public}s', JSON.stringify(e));
    } finally {
      BeatSync.backfilling = false;
    }
  }

  /** 同步轮兜底：开启云同步后尚未执行过补录（v1 或 v2）时先补录（doConsent 已直接执行过则跳过） */
  private static async ensureBackfill(): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    if (store.hasOwnerMismatch()) {
      BeatSync.logSyncGate('ensureBackfill', 'ACCOUNT_OWNER_MISMATCH');
      return;
    }
    if (!store.isLogged() || !store.syncConsented) {
      return;
    }
    if ((await store.syncBackfillDone()) && (await store.syncBackfillDoneV2())) {
      return;
    }
    await BeatSync.backfillOnce();
  }

  /** 推送循环：逐批推送直到无可推变更或遇到失败 */
  private static async run(allowWhilePaused: boolean = false): Promise<BeatSyncSummary> {
    const store: BeatStore = BeatStore.getInstance();
    const out: BeatSyncSummary = new BeatSyncSummary();
    if (store.hasOwnerMismatch()) {
      BeatSync.logSyncGate('run', 'ACCOUNT_OWNER_MISMATCH');
      out.lastError = '本机数据归属其他账号，云同步已暂停';
      return out;
    }
    if (!allowWhilePaused && BeatSync.isBackgroundPaused()) {
      BeatSync.logSyncGate('run', BeatSync.syncBlockReason());
      return out;
    }
    // 本机无业务数据时先自愈同步游标/版本，避免旧游标导致云端数据拉不下来
    await store.repairEmptyLocalSyncStateIfNeeded();
    // 兜底：开启云同步后的初次上传（补录）未执行时先入队历史数据
    await BeatSync.ensureBackfill();
    for (let iter: number = 0; iter < MAX_LOOPS; iter++) {
      if (store.hasOwnerMismatch()) {
        BeatSync.logSyncGate('runLoop', 'ACCOUNT_OWNER_MISMATCH');
        out.lastError = '本机数据归属其他账号，云同步已暂停';
        break;
      }
      if (!allowWhilePaused && BeatSync.isBackgroundPaused()) {
        BeatSync.logSyncGate('runLoop', BeatSync.syncBlockReason());
        break;
      }
      if (!store.isLogged() || !store.syncConsented) {
        hilog.info(DOMAIN, TAG, 'sync 循环退出：未登录或未同意云同步');
        break;
      }
      const items: BeatSyncQueueItem[] = await store.syncDueBatch(MAX_BATCH, Date.now());
      if (items.length === 0) {
        hilog.info(DOMAIN, TAG, 'sync 循环退出：无可推变更（到期 pending 为 0）');
        break;
      }
      // 每次请求前打印全量队列，便于排查
      await BeatSync.dumpQueue('push 前 iter=' + iter);
      let requestId: string = items[0].requestId;
      if (requestId.length === 0) {
        requestId = util.generateRandomUUID();
        await store.syncAssignRequestId(items, requestId);
        items.forEach((it: BeatSyncQueueItem) => {
          it.requestId = requestId;
        });
      }
      try {
        const data: BeatSyncPushData = await BeatSync.pushBatch(requestId, items);
        const missing: number = await BeatSync.applyResults(data, items, out);
        if (missing > 0) {
          // 响应缺少部分变更结果：保留批次稍后重试（同 requestId 幂等）
          BeatSync.scheduleTimer(BASE_BACKOFF_MS);
          break;
        }
      } catch (e) {
        // 非 BeatApiError（如响应解析异常）兜底为请求级失败，避免未分类异常走错重试分支
        const err: BeatApiError = e instanceof BeatApiError ? e
          : new BeatApiError(BeatLocalErr.NETWORK, '推送请求异常');
        await BeatSync.handlePushError(err, items, out);
        break;
      }
    }
    // Push 结束后执行 Pull（文档 3.4 第 4 步：队列清空后 Pull；含失败残留时也拉取，
    // 失败项本地有未上传修改会被 Pull 跳过规则保护，不会覆盖本地编辑）
    if (store.isLogged() && store.syncConsented && !out.consentMissing && !store.hasOwnerMismatch() &&
      (allowWhilePaused || !BeatSync.isBackgroundPaused())) {
      try {
        await BeatSync.pullAll(out, allowWhilePaused);
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'pull loop failed: %{public}s', JSON.stringify(e));
        out.lastError = '云端数据落地失败，请稍后重试';
      }
    }
    // 同步成功提示（通知中心，手动同步另有 Toast）
    if (out.synced > 0 || out.pulled > 0) {
      await store.pushNotification('云同步完成',
        '已上传 ' + out.synced + ' 条数据到云端' +
        (out.pulled > 0 ? '，从云端同步 ' + out.pulled + ' 条到本机' : '') +
        (out.merged > 0 ? '，设置冲突已按字段合并' : '') + '。');
    }
    return out;
  }

  /**
   * Pull 循环（API-SYNC-02，文档 3.5）：
    * 读本地 cursor 拉取增量（首次为 "0"，从头全量拉取）→ 应用到本地库（BeatStore.syncApplyPullChanges）→
   * 成功后保存 nextCursor → hasMore=true 继续；
   * fullSyncRequired=true / 40002（游标无效）→ 清空游标全量重拉（单轮仅重拉一次防循环）；
   * 20009 → 停止并引导开启云同步；网络等其它错误 → 中止本轮，等待下一触发点
   * （启动/回前台/入队/手动同步）重试。Pull 响应里本设备自己的变更由版本比对在应用层跳过。
   */
  private static async pullAll(out: BeatSyncSummary,
    allowWhilePaused: boolean = false): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    let fullResynced: boolean = false;
    for (let page: number = 0; page < MAX_PULL_PAGES; page++) {
      if (store.hasOwnerMismatch()) {
        BeatSync.logSyncGate('pullAll', 'ACCOUNT_OWNER_MISMATCH');
        break;
      }
      if (!allowWhilePaused && BeatSync.isBackgroundPaused()) {
        BeatSync.logSyncGate('pullAll', BeatSync.syncBlockReason());
        break;
      }
      const cursor: string = await store.syncGetCursor();
      let data: BeatSyncPullData;
      try {
        data = await BeatSyncApi.pull(cursor, PULL_PAGE_LIMIT);
      } catch (e) {
        const err: BeatApiError = e as BeatApiError;
        if (err.code === 40002) {
          // 游标无效（墓碑已清理等）：清空游标全量重拉（防服务端持续报错循环，仅重拉一次）
          if (!fullResynced && cursor.length > 0) {
            await store.syncClearCursor();
            fullResynced = true;
            hilog.warn(DOMAIN, TAG, 'pull 40002 游标无效，清空游标全量重拉');
            continue;
          }
          hilog.error(DOMAIN, TAG, 'pull 40002 持续失败，中止本轮 Pull');
          break;
        }
        if (err.code === 20009 || (err.httpStatus === 403 && await BeatSync.serverConsentMissing())) {
          await store.setSyncConsented(false, '');
          out.consentMissing = true;
          hilog.warn(DOMAIN, TAG,
            'pull 云同步未同意（code=%{public}d http=%{public}d），停止同步，等待用户开启云同步',
            err.code, err.httpStatus);
          break;
        }
        hilog.warn(DOMAIN, TAG,
          'pull 失败（code=%{public}d http=%{public}d msg=%{public}s），等待下一触发点重试',
          err.code, err.httpStatus, err.msg);
        out.lastError = '下载失败：' + BeatApiErrMsg.of(err);
        break;
      }
      if (data.fullSyncRequired) {
        if (!fullResynced && cursor.length > 0) {
          await store.syncClearCursor();
          fullResynced = true;
          hilog.warn(DOMAIN, TAG, 'pull fullSyncRequired，清空游标全量重拉');
          continue;
        }
        if (fullResynced) {
          hilog.error(DOMAIN, TAG, 'pull 全量重拉后仍 fullSyncRequired，中止本轮 Pull');
          break;
        }
      }
      const applied: BeatSyncPullApply = await store.syncApplyPullChanges(data.changes);
      out.pulled += applied.applied;
      out.pullSkipped += applied.skipped;
      hilog.info(DOMAIN, TAG,
        'pull 第 %{public}d 页：应用 %{public}d 条、跳过 %{public}d 条、失败 %{public}d 条，hasMore=%{public}s',
        page + 1, applied.applied, applied.skipped, applied.failed, String(data.hasMore));
      if (applied.failed > 0) {
        out.lastError = '部分云端数据落地失败（' + applied.failed + ' 条），请稍后重试';
      }
      // 他端结束感知收集：本轮 Pull 读到的 WORK_RECORD 变更（应用/跳过均收集，
      // 跳过仅表示本地已有更新或未上传修改，云端记录仍存在，可作结束时间依据）
      const collector: BeatSyncServerChange[] | null = BeatSync.pullCollector;
      if (collector !== null) {
        data.changes.forEach((ch: BeatSyncServerChange) => {
          if (ch.entityType === 'WORK_RECORD' && ch.op === 'UPSERT' && ch.payload !== null) {
            collector.push(ch);
          }
        });
      }
      // 先写入本地成功，再保存 nextCursor（文档 3.5 第 3 步）
      await store.syncSaveCursor(data.nextCursor);
      if (!data.hasMore) {
        break;
      }
    }
  }

  /**
   * 打印 sync_queue 全量（每次推送请求前调用，排查用）：
   * 每行一条：changeId/记录ID 前缀、op、baseVersion、状态、requestId、重试次数、
   * 下次重试时间、错误码与信息、载荷长度与开头
   */
  private static async dumpQueue(phase: string): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    const all: BeatSyncQueueItem[] = await store.syncAllQueueItems();
    hilog.info(DOMAIN, TAG, '===== sync_queue 全量（%{public}s，共 %{public}d 行）=====',
      phase, all.length);
    for (let i: number = 0; i < all.length; i++) {
      const it: BeatSyncQueueItem = all[i];
      const now: number = Date.now();
      const due: string = it.nextRetryAt <= now ? 'due'
        : (Math.ceil((it.nextRetryAt - now) / 1000) + 's后');
      hilog.info(DOMAIN, TAG,
        'queue[%{public}d] chg=%{public}s ent=%{public}s type=%{public}s op=%{public}s base=%{public}d status=%{public}s req=%{public}s retry=%{public}d next=%{public}s err=%{public}d payloadLen=%{public}d',
        i, it.changeId.substring(0, 8), it.entityId.substring(0, 8), it.entityType, it.op,
        it.baseVersion, it.status, it.requestId.substring(0, 8), it.retryCount, due,
        it.errorCode, it.payload.length);
    }
  }

  /** 组装并发送一批 Push 请求（Idempotency-Key = requestId，由 BeatSyncApi 设置） */
  private static async pushBatch(requestId: string,
    items: BeatSyncQueueItem[]): Promise<BeatSyncPushData> {
    const changes: BeatSyncPushChange[] = [];
    items.forEach((it: BeatSyncQueueItem) => {
      const ch: BeatSyncPushChange = new BeatSyncPushChange();
      ch.changeId = it.changeId;
      ch.entityType = it.entityType;
      ch.entityId = it.entityId;
      ch.op = it.op;
      ch.baseVersion = it.baseVersion;
      ch.clientUpdatedAt = it.clientUpdatedAt;
      // DELETE 载荷省略（null）；UPSERT 按实体类型解析（各实体载荷结构不同）
      if (it.op === 'DELETE') {
        ch.payload = null;
      } else if (it.entityType === 'SETTINGS') {
        ch.payload = JSON.parse(it.payload) as BeatSyncSettingsPayload;
      } else if (it.entityType === 'GOAL') {
        ch.payload = JSON.parse(it.payload) as BeatSyncGoalPayload;
      } else if (it.entityType === 'SCHEDULE') {
        ch.payload = JSON.parse(it.payload) as BeatSyncSchedulePayload;
      } else if (it.entityType === 'PAYROLL') {
        ch.payload = JSON.parse(it.payload) as BeatSyncPayrollPayload;
      } else if (it.entityType === 'NOTIFICATION') {
        ch.payload = JSON.parse(it.payload) as BeatSyncNotificationPayload;
      } else {
        ch.payload = JSON.parse(it.payload) as BeatSyncWorkRecordPayload;
      }
      changes.push(ch);
      hilog.info(DOMAIN, TAG,
        'push 变更：chg=%{public}s op=%{public}s ent=%{public}s base=%{public}d payloadLen=%{public}d',
        it.changeId, it.op, it.entityId, it.baseVersion,
        it.op === 'DELETE' ? 0 : it.payload.length);
    });
    const req: BeatSyncPushReq = new BeatSyncPushReq();
    req.requestId = requestId;
    req.deviceId = await BeatTokenStore.getDeviceId();
    req.changes = changes;
    const body: string = JSON.stringify(req);
    hilog.info(DOMAIN, TAG,
      'push 请求：requestId=%{public}s changes=%{public}d 请求体 %{public}d 字符（POST /api/v1/sync/push，Idempotency-Key 同 requestId）',
      requestId, changes.length, body.length);
    return BeatSyncApi.push(req);
  }

  /** 数据校验类错误码（重试无意义） */
  private static isValidationCode(code: number): boolean {
    for (let i = 0; i < VALIDATION_CODES.length; i++) {
      if (VALIDATION_CODES[i] === code) {
        return true;
      }
    }
    return false;
  }

  /**
   * 被拒/失败条目参数详情（hilog）：变更基础信息 + 按实体类型解析载荷——
   * WORK_RECORD：workDate、起止、durationMs、totalEarnCents、shift、source、
   *   ruleSnapshot 费率、每个分段（时长/金额）及每段计价片段（费率类型/时长/时薪/金额）；
   * SETTINGS：payRule 关键字段；DELETE：仅基础信息。
   */
  private static logRejectedDetail(it: BeatSyncQueueItem, errorCode: number,
    errorMessage: string): void {
    hilog.warn(DOMAIN, TAG,
      '被拒详情：chg=%{public}s ent=%{public}s type=%{public}s op=%{public}s base=%{public}d code=%{public}d msg=%{public}s',
      it.changeId, it.entityId, it.entityType, it.op, it.baseVersion, errorCode, errorMessage);
    if (it.op === 'DELETE' || it.payload.length === 0) {
      return;
    }
    if (it.entityType === 'SETTINGS') {
      const sp: BeatSyncSettingsPayload = JSON.parse(it.payload) as BeatSyncSettingsPayload;
      hilog.warn(DOMAIN, TAG,
        '被拒设置参数：payMode=%{public}s baseRateCents=%{public}d overtimeThresholdMinutes=%{public}d customRates=%{public}s',
        sp.payRule.payMode, sp.payRule.baseRateCents, sp.payRule.overtimeThresholdMinutes,
        JSON.stringify(sp.payRule.customRates));
      return;
    }
    if (it.entityType === 'GOAL' || it.entityType === 'SCHEDULE' ||
      it.entityType === 'PAYROLL' || it.entityType === 'NOTIFICATION') {
      // 扩展实体：字段较少，打印载荷摘要（前 200 字符）即可定位校验类问题
      hilog.warn(DOMAIN, TAG,
        '被拒扩展实体参数：type=%{public}s payload=%{public}s',
        it.entityType, it.payload.length > 200 ? it.payload.substring(0, 200) : it.payload);
      return;
    }
    const p: BeatSyncWorkRecordPayload = JSON.parse(it.payload) as BeatSyncWorkRecordPayload;
    hilog.warn(DOMAIN, TAG,
      '被拒记录参数：workDate=%{public}s start=%{public}d end=%{public}d durationMs=%{public}d totalEarnCents=%{public}d shift=%{public}s crossDay=%{public}s source=%{public}s payMode=%{public}s baseRateCents=%{public}d segments=%{public}d',
      p.workDate, p.startAt, p.endAt, p.durationMs, p.totalEarnCents,
      p.shift === null ? 'null' : p.shift, String(p.crossDay), p.source,
      p.ruleSnapshot.payMode, p.ruleSnapshot.baseRateCents, p.segments.length);
    for (let i = 0; i < p.segments.length; i++) {
      const seg: BeatSyncWorkSegment = p.segments[i];
      hilog.warn(DOMAIN, TAG,
        '被拒分段[%{public}d]：segmentNo=%{public}d startAt=%{public}d endAt=%{public}d durationMs=%{public}d earnCents=%{public}d parts=%{public}d',
        i, seg.segmentNo, seg.startAt, seg.endAt, seg.durationMs, seg.earnCents, seg.parts.length);
      for (let j = 0; j < seg.parts.length; j++) {
        const part: BeatSyncPricingPart = seg.parts[j];
        hilog.warn(DOMAIN, TAG,
          '被拒计价[%{public}d.%{public}d]：rateType=%{public}s durationMs=%{public}d rateCentsPerHour=%{public}d amountCents=%{public}d',
          i, j, part.rateType, part.durationMs, part.rateCentsPerHour, part.amountCents);
      }
    }
  }

  /**
   * 逐条处理 Push 结果，返回结果缺失的条数：
   * ACCEPTED/DUPLICATE → 写 serverVersion 出队（DELETE 成功则清墓碑与本地版本；
   *   RESTORED_BY_UPDATE 表示曾被删记录因本次修改恢复，仅更新 serverVersion）；
   *   DUPLICATE 若携带冲突信息（首次处理响应丢失后的重试）→ 按 CONFLICT 流程落地；
   * REJECTED → 数据校验类标"需修正"（不自动重试），其它临时性错误退避自动重推；
   * CONFLICT → 按 resolution 落地（记录覆盖/恢复/插入冲突副本；设置 FIELD_MERGED
   *   用 serverPayload 覆盖本地并更新 serverVersion），无法自动解决保留待手动重试；
   * 无结果 → 保留重试。Push 响应的 serverCursor 不用于推进 Pull 游标（Pull 未接入，
   *   Pull 游标将来只能由 Pull 结果在数据写入本地后推进）。
   */
  private static async applyResults(data: BeatSyncPushData, items: BeatSyncQueueItem[],
    out: BeatSyncSummary): Promise<number> {
    const store: BeatStore = BeatStore.getInstance();
    const resultMap: Map<string, BeatSyncPushItemResult> = new Map<string, BeatSyncPushItemResult>();
    data.results.forEach((r: BeatSyncPushItemResult) => {
      resultMap.set(r.changeId, r);
    });
    let missing: number = 0;
    let requeuedDelay: number = -1;
    for (let i: number = 0; i < items.length; i++) {
      const it: BeatSyncQueueItem = items[i];
      const r: BeatSyncPushItemResult | undefined = resultMap.get(it.changeId);
      if (r === undefined) {
        await store.syncMarkRetry(it.changeId, it.retryCount + 1, Date.now() + BASE_BACKOFF_MS);
        missing++;
        hilog.warn(DOMAIN, TAG, 'push result missing: changeId=%{public}s', it.changeId);
        continue;
      }
      if (r.status === 'ACCEPTED' || r.status === 'DUPLICATE') {
        // DUPLICATE 携带冲突信息（resolution ≠ NONE 或带 serverPayload/conflictCopy）：
        // 同 requestId 首次处理曾发生冲突但响应丢失，重试命中幂等——不能只当"已同步"，按 CONFLICT 流程落地
        const dupHasConflict: boolean = r.status === 'DUPLICATE' &&
          ((r.resolution !== 'NONE' && r.resolution !== '') ||
            r.serverPayload !== null || r.conflictCopy !== null);
        if (dupHasConflict) {
          const dupResolved: boolean = await store.syncApplyConflict(it, r);
          if (dupResolved) {
            out.synced++;
            if (r.resolution === 'FIELD_MERGED') {
              out.merged++;
            }
          } else {
            out.conflict++;
          }
          hilog.info(DOMAIN, TAG,
            'push duplicate with conflict: changeId=%{public}s resolution=%{public}s resolved=%{public}s',
            it.changeId, r.resolution, String(dupResolved));
          continue;
        }
        if (it.op === 'DELETE') {
          // 删除成功：本地记录已删，墓碑（队列行）出队，清除本地版本信息
          await store.syncMarkDeleted(it.changeId, it.entityId, r.newVersion);
        } else {
          await store.syncMarkSynced(it.changeId, it.entityId, r.newVersion);
        }
        out.synced++;
        if (r.resolution === 'RESTORED_BY_UPDATE') {
          hilog.info(DOMAIN, TAG,
            'push restored by update: changeId=%{public}s newVersion=%{public}d（曾删记录因修改恢复）',
            it.changeId, r.newVersion);
        }
      } else if (r.status === 'REJECTED') {
        // 打印被拒条目的完整参数（金额/时长/费率/分段），定位 50005 等校验类问题
        BeatSync.logRejectedDetail(it, r.errorCode, r.errorMessage);
        if (BeatSync.isValidationCode(r.errorCode)) {
          // 数据本身有问题：标"需修正"，不自动重试（手动"重试失败项"入口）
          await store.syncMarkRejected(it.changeId, r.errorCode, r.errorMessage);
          // 通知中心：定位到具体记录 + 按错误码给出失败原因与修正建议
          await BeatSync.notifyFail(store, it, r.errorCode, r.errorMessage);
          out.rejected++;
        } else {
          // 临时性错误：换新 changeId 原内容退避重推，超上限停在失败
          const delay: number = BeatSync.backoffMs(it.retryCount + 1);
          const requeued: boolean = await store.syncRetryRejectedItem(it.changeId, it.retryCount,
            r.errorCode, r.errorMessage, Date.now() + delay);
          if (requeued) {
            if (requeuedDelay < 0 || delay < requeuedDelay) {
              requeuedDelay = delay;
            }
          } else {
            await BeatSync.notifyFail(store, it, r.errorCode, r.errorMessage);
            out.rejected++;
          }
        }
        hilog.warn(DOMAIN, TAG, 'push rejected: changeId=%{public}s code=%{public}d msg=%{public}s',
          it.changeId, r.errorCode, r.errorMessage);
      } else if (r.status === 'CONFLICT') {
        const resolved: boolean = await store.syncApplyConflict(it, r);
        if (resolved) {
          out.synced++;
          if (r.resolution === 'FIELD_MERGED') {
            out.merged++;
          }
        } else {
          // 无法自动解决的冲突：通知用户到"重试失败项"按最新内容重新同步
          await BeatSync.notifyFail(store, it,
            r.errorCode !== 0 ? r.errorCode : 40001,
            r.errorMessage.length > 0 ? r.errorMessage : r.resolution);
          out.conflict++;
        }
        hilog.info(DOMAIN, TAG,
          'push conflict: changeId=%{public}s resolution=%{public}s resolved=%{public}s',
          it.changeId, r.resolution, String(resolved));
      } else {
        await store.syncMarkRetry(it.changeId, it.retryCount + 1, Date.now() + BASE_BACKOFF_MS);
        missing++;
      }
    }
    // 失败状态已落地（rejected/failed/conflict），刷新"记录同步失败"镜像供记录卡片标注
    await store.refreshSyncFailMap();
    if (requeuedDelay >= 0) {
      BeatSync.scheduleTimer(requeuedDelay);
    }
    return missing;
  }

  /**
   * 手动"重试失败项"：rejected/failed/conflict 行按本地最新内容重新生成并重新入队
   * （新 changeId / requestId / 幂等键）；记录已删除的行自动转 DELETE 补发或丢弃，
   * 随后立即推送。返回结果提示文案。
   */
  static async retryFailedManual(): Promise<string> {
    BeatSync.init();
    const store: BeatStore = BeatStore.getInstance();
    if (BeatRequestGate.isBackgroundPaused() && BeatRequestGate.getPauseReason() === 'ACCOUNT_SWITCHING') {
      BeatSync.logSyncGate('retryFailedManual', BeatSync.syncBlockReason());
      return '账号切换中，已暂停同步';
    }
    if (!store.isLogged()) {
      hilog.warn(DOMAIN, TAG, '手动重试失败项：未登录，直接返回');
      return '请先登录华为账号';
    }
    if (store.hasOwnerMismatch()) {
      BeatSync.logSyncGate('retryFailedManual', 'ACCOUNT_OWNER_MISMATCH');
      return '本机数据归属其他账号，云同步已暂停，请先处理账号数据归属';
    }
    if (!store.syncConsented) {
      hilog.warn(DOMAIN, TAG, '手动重试失败项：云同步未开启，直接返回');
      return '云同步未开启，请先开启云同步';
    }
    const outcome: BeatSyncRetryOutcome = await store.syncRetryFailedManual();
    if (outcome.requeued === 0 && outcome.dropped === 0) {
      hilog.warn(DOMAIN, TAG, '手动重试失败项：无可重试行（0 条重新入队），详见 BeatStore 日志');
      return '没有可重试的失败项';
    }
    if (outcome.requeued === 0) {
      return '已清理 ' + outcome.dropped + ' 条无效失败项（记录已删除且从未同步）';
    }
    const s: BeatSyncSummary = await BeatSync.runGuarded(true);
    let msg: string = '已重试 ' + outcome.requeued + ' 条：成功 ' + s.synced + ' 条';
    if (s.rejected > 0) {
      msg += '，' + s.rejected + ' 条仍被拒绝';
    }
    if (s.conflict > 0) {
      msg += '，' + s.conflict + ' 条冲突待处理';
    }
    if (outcome.dropped > 0) {
      msg += '；另清理 ' + outcome.dropped + ' 条无效项';
    }
    hilog.warn(DOMAIN, TAG, '手动重试失败项：重新入队 %{public}d 条、丢弃 %{public}d 条，%{public}s',
      outcome.requeued, outcome.dropped, msg);
    return msg;
  }

  /** 403 是否为服务端确认的云同步未同意（复核 consent，避免其他 403 被误判为未授权/清掉本地同意状态） */
  private static async serverConsentMissing(): Promise<boolean> {
    try {
      const c: BeatSyncConsent = await BeatSyncApi.getConsent();
      return !c.consented;
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      return err.code === 20009 || err.httpStatus === 403;
    }
  }

  /** Push 请求级失败处理：保留队列，按错误类型决定重试策略 */
  private static async handlePushError(err: BeatApiError, items: BeatSyncQueueItem[],
    out: BeatSyncSummary): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    if (err.code === 20009 || (err.httpStatus === 403 && await BeatSync.serverConsentMissing())) {
      // 云同步未同意/政策版本过期：停止同步，清 requestId（该请求未入幂等记录），
      // 重新同意后以新 requestId 重试（changeId 不变）
      await store.syncClearRequestIds(items);
      await store.setSyncConsented(false, '');
      out.consentMissing = true;
      hilog.warn(DOMAIN, TAG,
        'push 云同步未同意（code=%{public}d http=%{public}d），停止同步，等待用户开启云同步',
        err.code, err.httpStatus);
      return;
    }
    if (err.code === 10004 || err.code === 10005) {
      // 幂等键与内容不一致 / 单次变更数超限：重组新批次重试
      await store.syncClearRequestIds(items);
      BeatSync.scheduleTimer(BASE_BACKOFF_MS);
      out.lastError = '推送批次需重组重试';
      hilog.warn(DOMAIN, TAG, 'push %{public}d，重组批次后重试', err.code);
      return;
    }
    // 网络失败、超时、5xx 及其他错误：保留队列与 requestId，指数退避重试；
    // 超过最大自动重试次数后标记 failed（停止自动重试，手动"重试失败项"可复活）
    out.lastError = '推送失败：' + BeatApiErrMsg.of(err);
    const now: number = Date.now();
    let minNext: number = MAX_BACKOFF_MS;
    let exhausted: number = 0;
    for (let i: number = 0; i < items.length; i++) {
      const it: BeatSyncQueueItem = items[i];
      const nextRetry: number = it.retryCount + 1;
      if (nextRetry >= MAX_NET_RETRY) {
        await store.syncMarkFailed(it.changeId, err.code, err.msg);
        // 自动重试耗尽：通知定位到具体记录，按错误码给出原因与建议（手动"重试失败项"可复活）
        await BeatSync.notifyFail(store, it, err.code, err.msg);
        exhausted++;
        continue;
      }
      const next: number = now + BeatSync.backoffMs(nextRetry);
      await store.syncMarkRetry(it.changeId, nextRetry, next);
      if (next - now < minNext) {
        minNext = next - now;
      }
    }
    if (exhausted === 0) {
      BeatSync.scheduleTimer(minNext);
    } else {
      // 有行转为 failed：刷新"记录同步失败"镜像供记录卡片标注
      await store.refreshSyncFailMap();
    }
    hilog.warn(DOMAIN, TAG,
      'push 失败（code=%{public}d http=%{public}d msg=%{public}s），重试 %{public}d 条，failed %{public}d 条',
      err.code, err.httpStatus, err.msg, items.length - exhausted, exhausted);
  }

  /**
   * 失败条目的用户可读定位：工时记录（日期 时段（金额））/ 记录删除操作 / 计薪设置。
   * 通知与失败提示用，让用户知道具体是哪条数据失败。
   */
  private static describeEntity(it: BeatSyncQueueItem): string {
    if (it.entityType === 'SETTINGS') {
      return '计薪设置';
    }
    if (it.entityType === 'GOAL') {
      if (it.op === 'DELETE' || it.payload.length === 0) {
        return '一个存钱目标的删除操作';
      }
      try {
        const p: BeatSyncGoalPayload = JSON.parse(it.payload) as BeatSyncGoalPayload;
        return '存钱目标「' + p.name + '」';
      } catch (e) {
        return '一个存钱目标';
      }
    }
    if (it.entityType === 'SCHEDULE') {
      return it.op === 'DELETE' ? '一天排班的删除操作' : '一天排班的修改';
    }
    if (it.entityType === 'PAYROLL') {
      if (it.op === 'DELETE' || it.payload.length === 0) {
        return '一条薪资台账的删除操作';
      }
      try {
        const p: BeatSyncPayrollPayload = JSON.parse(it.payload) as BeatSyncPayrollPayload;
        return p.payMonth + ' 薪资台账';
      } catch (e) {
        return '一条薪资台账';
      }
    }
    if (it.entityType === 'NOTIFICATION') {
      return it.op === 'DELETE' ? '一条目标达成通知的删除操作' : '一条目标达成通知';
    }
    if (it.op === 'DELETE' || it.payload.length === 0) {
      return '一条工时记录的删除操作';
    }
    try {
      const p: BeatSyncWorkRecordPayload = JSON.parse(it.payload) as BeatSyncWorkRecordPayload;
      const d: Date = new Date(p.startAt);
      return (d.getMonth() + 1) + '月' + d.getDate() + '日 ' +
        BeatFmt.fmtClock(p.startAt) + '-' + BeatFmt.fmtClock(p.endAt) +
        '（' + BeatFmt.money(p.totalEarnCents / 100) + '）';
    } catch (e) {
      return '一条工时记录';
    }
  }

  /** 推送失败通知：具体记录定位 + 失败原因（按错误码映射）+ 修正建议 */
  private static async notifyFail(store: BeatStore, it: BeatSyncQueueItem,
    code: number, serverMsg: string): Promise<void> {
    const body: string = BeatSync.describeEntity(it) + '：' +
      BeatSyncError.summary(code, serverMsg) + '。' + BeatSyncError.advice(code);
    await store.pushNotification('云同步失败', body);
    hilog.warn(DOMAIN, TAG, '同步失败通知：%{public}s', body);
  }

  private static backoffMs(retryCount: number): number {
    const exp: number = retryCount < 0 ? 0 : (retryCount > 6 ? 6 : retryCount);
    const ms: number = BASE_BACKOFF_MS * Math.pow(2, exp);
    return ms > MAX_BACKOFF_MS ? MAX_BACKOFF_MS : ms;
  }

  private static scheduleTimer(delayMs: number): void {
    if (BeatSync.isBackgroundPaused()) {
      return;
    }
    if (BeatSync.timerId >= 0) {
      return;
    }
    const d: number = delayMs < 1000 ? 1000 : (delayMs > MAX_BACKOFF_MS ? MAX_BACKOFF_MS : delayMs);
    BeatSync.timerId = setTimeout(() => {
      BeatSync.timerId = -1;
      BeatSync.scheduleNow();
    }, d);
  }
}
