/**
 * 计时云端互斥与离线补报服务（API-TMR-02 ~ 06，文档 6.5 / 第 4.4 节）：
 * - 仅"已登录且已同意云同步"时调用计时写接口；游客/未同意云同步纯本地（TMR-018），
 *   登录/开启云同步后由待补报队列自动补报（TMR-014）
 * - 写操作本地先执行并记录 occurredAt（操作实际发生的客户端时间，非请求时间）；
 *   每次操作生成一个 Idempotency-Key 并随队列持久化，网络重试复用同一 key
 * - 队列持久化于 kv（timer_op_queue），按发生顺序补报：
 *   · 网络错误：停止本轮，等待下一触发点（启动/回前台/登录/下一次操作）重试
 *   · 409/50002（状态非法/版本不一致）：会话状态核对（文档第三节）——本机会话仍在
 *     则用返回 version 和分段刷新本地登记后换新 Idempotency-Key 重试一次
 *     （已重试过则提示用户，不自动重试）；会话已被他端结束/取消走 handleRemoteEnded
 *     统一流程，绝不降级保存记录、绝不 Push
 *   · 404/50003（会话不存在）：视为本地会话——丢弃该会话全部待补报操作；
 *     若含 STOP（带工时记录）则该记录转常规 Push（文档第三节）
 *   · 409/50001（他端占用互斥，仅 START）：TMR-031 三选项冲突流，由 UI 弹窗处理；
 *     无 UI 回调时置冲突挂起标志避免重试风暴，并写入通知中心
 *   · 其余非网络错误（50004/50005/50006/20009 等）：停止补报并写入通知中心
 * - TMR-05 成功后以服务端返回 record 覆盖本地（applyServerRecord，含 version），
 *   返回的 syncCursor 不用于推进 Pull 游标（Pull 游标只在 Pull 写入成功后推进）
 * - 结束记录按"会话真实分段边界"构造（文档第三节，暂停/继续时随登记状态维护 segments）：
 *   startAt = 第一段开始时间、endAt = 最后一段结束时间（暂停中结束 = 暂停时刻，
 *   不是点击结束的时间；点击时间即 occurredAt 单独随请求体发送），
 *   segments 与会话分段一一对应、起止时间一致（容差 1 秒），不能用本地虚拟起点推算
 * - 未登记会话（START 仍在队列）结束时按 TMR-015 不调计时接口：
 *   本地直接保存工时记录走常规 Push，并丢弃该会话待补报操作
 * - 交互式停止/暂停/继续（stopSessionInteractive 等）：API 优先——本地先不改持久化
 *   状态、先调接口、成功才落本地；50002 走会话核对（OURS 刷新重试一次 / GONE 走
 *   handleRemoteEnded），50003 视为纯本地会话，50004/50005 提示用户会话保持原状态，
 *   网络错误写待补报队列复用同一 Idempotency-Key 重试，其他错误提示不降级
 * - 他端结束/取消（handleRemoteEnded，TMR-025/030）：确定 remoteEndAt（Pull 找
 *   source=TIMER、起始一致、来源非本机的记录取其 endAt，未知视为取消）→ 停止本地
 *   计时/撤销提醒/删本机记录/清登记 → 多计分段截取后持久化待决（timer_remote_end）
 *   → 置位 beatSessionEnded 信号；TimerTab 弹窗让用户选择保存独立记录或丢弃
 */
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatStore } from '../data/BeatStore';
import { BeatTokenStore } from '../api/BeatTokenStore';
import { BeatTimerApi } from '../api/BeatTimerApi';
import { BeatApiError, BeatLocalErr } from '../api/BeatHttp';
import { BeatRequestGate } from '../api/BeatRequestGate';
import {
  BeatApiTimerSession,
  BeatApiTimerSegment,
  BeatSyncPayRule,
  BeatSyncWorkRecordPayload,
  BeatSyncWorkSegment,
  BeatSyncPricingPart,
  BeatSyncServerChange,
  BeatSyncServerRecord,
  BeatStartSessionReq,
  BeatTimerOpReq,
  BeatStopSessionReq,
  BeatStopSessionData
} from '../api/BeatApiModels';
import { BeatWorkRecord, BeatLap, BeatSplitEarn, BeatSettings, BeatTimerState } from '../model/BeatModels';
import { BeatPayCalc } from './BeatPayCalc';
import { BeatSync } from './BeatSync';
import { BeatReminder } from './BeatReminder';
import { BeatSyncMapper } from '../utils/BeatSyncMapper';
import { BeatFmt } from '../utils/BeatFormat';

const DOMAIN: number = 0x0001;
const TAG: string = 'BeatTimerSync';
/** 服务端校验：记录总跨度（startAt → endAt）不超过 48 小时 */
const MAX_SPAN_MS: number = 48 * 60 * 60 * 1000;

/** 会话真实分段边界（随 BeatTimerReg 持久化；endAt = 0 表示运行中未关闭） */
export class BeatTimerRegSeg {
  startAt: number = 0;
  endAt: number = 0;
}

/** 服务端会话登记状态（kv: timer_reg）；一个本地会话生命周期内至多一条 */
export class BeatTimerReg {
  sessionId: string = '';
  /** TMR-02 登记成功（true 后写接口才有效；false 表示 START 仍在待补报队列） */
  registered: boolean = false;
  version: number = 0;
  startedAt: number = 0;
  workDate: string = '';
  /** 开始时刻定格的计薪规则快照 JSON（结束记录的 ruleSnapshot 用会话快照） */
  ruleSnapshotJson: string = '';
  /** 会话真实分段边界（暂停关闭/继续开启，结束记录据此构造） */
  segments: BeatTimerRegSeg[] = [];
}

/** 待补报计时操作（kv: timer_op_queue，JSON 数组按发生顺序） */
export class BeatTimerOp {
  /** 即 Idempotency-Key：每次操作生成一个，网络重试复用同一 key */
  idemKey: string = '';
  sessionId: string = '';
  op: string = ''; // START / PAUSE / RESUME / STOP / CANCEL
  occurredAt: number = 0;
  /** START：BeatTimerStartDetail JSON；STOP：BeatSyncWorkRecordPayload JSON；其余 '' */
  detailJson: string = '';
  createdAt: number = 0;
  /** 50002 会话核对后已刷新重试过一次（不再自动重试，防循环） */
  retried50002: boolean = false;
}

/** START 操作快照：startedAt 与计薪规则按开始时刻定格（补报沿用原值） */
export class BeatTimerStartDetail {
  startedAt: number = 0;
  workDate: string = '';
  ruleSnapshotJson: string = '';
}

/**
 * 他端结束待决（kv: timer_remote_end）：他端结束后本机多计分段的截取结果，
 * 等待用户在弹窗中选择"保存为独立记录"或"丢弃"。
 */
export class BeatTimerRemoteEndPending {
  /** 他端结束时间（毫秒）；-1 表示结束时间未知（会话被取消），此时保留全部已计分段 */
  remoteEndAt: number = -1;
  /** 会话归属日（YYYY-MM-DD，独立记录的 workDate） */
  workDate: string = '';
  /** 截取后的多计分段（remoteEndAt 未知时为本机全部分段） */
  segments: BeatTimerRegSeg[] = [];
  /** 会话开始时刻定格的计薪规则快照 JSON（独立记录计价用） */
  ruleSnapshotJson: string = '';
  savedAt: number = 0;
}

/** 409/50001 冲突响应体（data.currentSession 为占用互斥的他端会话） */
class BeatTimerConflictData {
  currentSession: BeatApiTimerSession | null = null;
}

class BeatTimerConflictEnvelope {
  code: number = -1;
  message: string = '';
  data: BeatTimerConflictData | null = null;
}

export class BeatTimerSync {
  /** 补报循环执行中（防并发重入） */
  private static running: boolean = false;
  /** 50001 冲突挂起：等待用户三选项决策（或下一次新会话开始），期间不再补报 START */
  private static conflictPending: boolean = false;

  /** 会话开始（新一轮计时）：本地已开始后调用；sessionId 由调用方生成并写入计时状态 */
  static async onSessionStarted(sessionId: string, startedAt: number, workDate: string,
    onConflict: ((other: BeatApiTimerSession) => void) | null): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    BeatTimerSync.conflictPending = false;
    // 计薪规则快照按开始时刻定格（结束记录的 ruleSnapshot 用会话快照，文档第三节）
    const detail: BeatTimerStartDetail = new BeatTimerStartDetail();
    detail.startedAt = startedAt;
    detail.workDate = workDate;
    detail.ruleSnapshotJson = JSON.stringify(BeatSyncMapper.buildRule(store.settings));
    const reg: BeatTimerReg = new BeatTimerReg();
    reg.sessionId = sessionId;
    reg.startedAt = startedAt;
    reg.workDate = workDate;
    reg.ruleSnapshotJson = detail.ruleSnapshotJson;
    // 会话真实分段边界：首段随开始时间开启（record 的 startAt/endAt/segments 据此构造）
    const first: BeatTimerRegSeg = new BeatTimerRegSeg();
    first.startAt = startedAt;
    first.endAt = 0;
    reg.segments.push(first);
    await BeatTimerSync.saveReg(reg);
    const op: BeatTimerOp = BeatTimerSync.newOp(sessionId, 'START', startedAt, JSON.stringify(detail));
    await BeatTimerSync.enqueue(op);
    await BeatTimerSync.flush(onConflict);
  }

  /** 暂停（本地已暂停后调用；occurredAt = 实际暂停时间）：关闭会话当前真实分段 */
  static async onSessionPaused(occurredAt: number): Promise<void> {
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg !== null) {
      BeatTimerSync.closeOpenSeg(reg, occurredAt);
      await BeatTimerSync.saveReg(reg);
      await BeatTimerSync.enqueueSimple('PAUSE', occurredAt);
    }
    await BeatTimerSync.flush(null);
  }

  /** 继续（本地已继续后调用；occurredAt = 实际继续时间）：开启新的真实分段 */
  static async onSessionResumed(occurredAt: number): Promise<void> {
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg !== null) {
      const seg: BeatTimerRegSeg = new BeatTimerRegSeg();
      seg.startAt = occurredAt;
      seg.endAt = 0;
      reg.segments.push(seg);
      await BeatTimerSync.saveReg(reg);
      await BeatTimerSync.enqueueSimple('RESUME', occurredAt);
    }
    await BeatTimerSync.flush(null);
  }

  /**
   * 结束前的分流决策（保存工时记录前调用）：
   * - TIMER_API：会话已在服务端登记 → 记录不入 Push 队列，由 TMR-05 服务端事务落库
   * - PUSH：会话未登记（含从未登录）→ TMR-015，本地记录直接走常规 Push
   */
  static async stopPlan(): Promise<string> {
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg === null || !reg.registered) {
      return 'PUSH';
    }
    return 'TIMER_API';
  }

  /**
   * 会话已登记的结束（本地记录已按 push=false 保存）：
   * STOP 操作携带完整工时记录入队补报；occurredAt = 点击结束的时间（与记录 endAt 不同：
   * 暂停中结束时记录 endAt = 暂停时刻，即会话最后一段早已关闭的结束时间）。
   */
  static async onSessionStopped(occurredAt: number, rec: BeatWorkRecord): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg === null || !reg.registered) {
      return;
    }
    // 运行中结束：会话最后一段在结束时刻关闭（endAt = 点击结束的时间）
    BeatTimerSync.closeOpenSeg(reg, occurredAt);
    await BeatTimerSync.saveReg(reg);
    // record 按会话真实分段构造（文档第三节）；无分段信息（历史会话升级兜底）退回旧构造
    const payload: BeatSyncWorkRecordPayload = reg.segments.length > 0
      ? BeatTimerSync.buildTimerRecordPayload(reg, rec)
      : BeatSyncMapper.buildWorkRecordPayload(store.settings, reg.workDate, rec, 'TIMER');
    const op: BeatTimerOp = BeatTimerSync.newOp(reg.sessionId, 'STOP', occurredAt, JSON.stringify(payload));
    await BeatTimerSync.enqueue(op);
    await BeatTimerSync.flush(null);
  }

  /** 未登记会话的结束（TMR-015）：丢弃待补报操作并清登记状态，记录由调用方走常规 Push */
  static async onSessionStoppedLocal(): Promise<void> {
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg !== null) {
      await BeatTimerSync.dropSessionOps(reg.sessionId);
      await BeatTimerSync.clearReg();
    }
  }

  /** 他端已结束/取消本地会话（TMR-025/030）：服务端已释放互斥，丢弃全部待补报操作 */
  static async onRemoteEnded(): Promise<void> {
    await BeatTimerSync.onSessionStoppedLocal();
  }

  /** TMR-031 三选项——保留对方（放弃本机计时）：丢弃待补报操作并清登记状态 */
  static async abandonLocalSession(): Promise<void> {
    BeatTimerSync.conflictPending = false;
    await BeatTimerSync.onSessionStoppedLocal();
  }

  /**
   * TMR-031 选项 2——保留本机（远程结束他端会话，需求 10.4）：
   * - occurredAt（结束时间）默认取本机会话开始时间（与他端记录无重叠）；
   *   服务端要求不早于他端最后一次已知操作时间（最后一段结束时间或未关闭分段开始时间，
   *   取会话分段里最晚的时间戳），且总跨度不超过 48 小时——不满足返回 'NEED_TIME'，
   *   由 UI 提示改选不早于对方最后操作时间的结束时间（会与本机计时重叠）或放弃本机
   * - 以他端会话分段和规则快照在本地计价（文档第七节），按第三节构造 record，
   *   deviceId 填本机（服务端据此识别他端结束）；提交 TMR-05（他端记录由服务端落库，
   *   经 Pull 拉回本机）；成功后继续补报本机 START
   * - 返回 'DONE' | 'NEED_TIME'（含服务端 422/50004 拒绝）
   */
  static async keepLocalSession(other: BeatApiTimerSession, endAt: number | null): Promise<string> {
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    const chosen: number = endAt !== null ? endAt : (reg !== null ? reg.startedAt : Date.now());
    const lastOp: number = BeatTimerSync.lastOpTimeOf(other);
    if (chosen < lastOp || chosen - other.startedAt > MAX_SPAN_MS) {
      return 'NEED_TIME';
    }
    const req: BeatStopSessionReq = new BeatStopSessionReq();
    req.deviceId = await BeatTokenStore.getDeviceId();
    req.occurredAt = chosen;
    req.expectedVersion = other.version;
    req.record = BeatTimerSync.buildRemoteStopPayload(other, chosen);
    try {
      await BeatTimerApi.stopSession(other.sessionId, req, util.generateRandomUUID());
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.code === 50004) {
        // 结束时间早于对方最后一次操作 / 时间不合法：交由 UI 改选结束时间
        return 'NEED_TIME';
      }
      if (err.code === 50002) {
        // 可能上次提交已成功但响应丢失（会话已非 RUNNING）：核实他端会话确已结束后按成功处理
        const cur: BeatApiTimerSession | null = await BeatTimerApi.getCurrentSession();
        if (cur === null || cur.sessionId !== other.sessionId) {
          BeatTimerSync.conflictPending = false;
          await BeatTimerSync.flush(null);
          return 'DONE';
        }
      }
      throw err;
    }
    BeatTimerSync.conflictPending = false;
    hilog.info(DOMAIN, TAG, '远程结束他端会话成功：%{public}s', other.sessionId);
    await BeatTimerSync.flush(null);
    return 'DONE';
  }

  /** 会话最后一次已知操作时间：取会话分段里最晚的时间戳（已闭段 endAt / 未闭段 startAt） */
  static lastOpTimeOf(s: BeatApiTimerSession): number {
    let last: number = s.startedAt;
    s.segments.forEach((seg: BeatApiTimerSegment) => {
      const t: number = seg.endAt !== null ? seg.endAt : seg.startAt;
      if (t > last) {
        last = t;
      }
    });
    return last;
  }

  // ==================== 交互式操作（API 优先：本地先不改持久化状态，成功才落本地） ====================

  /**
   * 交互式结束（TMR-05 API 优先）。endTs = 点击结束的时间（occurredAt）；
   * rec = 点击时刻按当前状态构建的本地记录（成功前不落库）。
   * 返回 'DONE'（服务端事务落库并覆盖本地）| 'OFFLINE'（网络错误，记录 + STOP 已入
   * 待补报队列复用同一 Idempotency-Key）| 'LOCAL_ONLY'（未登记/服务端已无会话，
   * 调用方本地保存走常规 Push）| 'REMOTE_ENDED'（会话已被他端结束/取消，本地已统一清理）
   * | 'REJECTED'（50004/50005，会话保持原状态）| 'RETRY_FAIL'（50002 刷新重试一次后仍失败）
   * | 'OTHER'（其他错误，会话保持原状态）。
   */
  static async stopSessionInteractive(endTs: number, rec: BeatWorkRecord): Promise<string> {
    const store: BeatStore = BeatStore.getInstance();
    if (!store.isLogged() || !store.syncConsented) {
      return 'LOCAL_ONLY';
    }
    let reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg === null || !reg.registered) {
      return 'LOCAL_ONLY';
    }
    // 先补报在途操作（离线暂停/继续等），使版本对齐后再提交结束
    await BeatTimerSync.flush(null);
    reg = await BeatTimerSync.loadReg();
    if (reg === null || !reg.registered) {
      // 补报期间会话被他端结束并已统一清理
      return 'REMOTE_ENDED';
    }
    // 构造请求：克隆登记仅在副本上关闭最后一段（成功前不落任何本地持久化）
    const regTry: BeatTimerReg = BeatTimerSync.cloneReg(reg);
    BeatTimerSync.closeOpenSeg(regTry, endTs);
    const payload: BeatSyncWorkRecordPayload = regTry.segments.length > 0
      ? BeatTimerSync.buildTimerRecordPayload(regTry, rec)
      : BeatSyncMapper.buildWorkRecordPayload(store.settings, regTry.workDate, rec, 'TIMER');
    const idemKey: string = util.generateRandomUUID();
    const req: BeatStopSessionReq = new BeatStopSessionReq();
    req.deviceId = await BeatTokenStore.getDeviceId();
    req.occurredAt = endTs;
    req.expectedVersion = reg.version;
    req.record = payload;
    try {
      const data: BeatStopSessionData = await BeatTimerApi.stopSession(reg.sessionId, req, idemKey);
      await BeatTimerSync.finishStop(data);
      return 'DONE';
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.code === BeatLocalErr.NETWORK) {
        await BeatTimerSync.saveOfflineStop(reg, endTs, rec, payload, idemKey);
        return 'OFFLINE';
      }
      if (err.code === 50003) {
        return 'LOCAL_ONLY';
      }
      if (err.code === 50002) {
        // 会话核对：他端已结束 → 统一清理；本机仍在 → 刷新 version/分段后新 Key 重试一次
        const cur: BeatApiTimerSession | null = await BeatTimerApi.getCurrentSession();
        if (cur === null || cur.sessionId !== reg.sessionId) {
          await BeatTimerSync.handleRemoteEnded(rec.id);
          return 'REMOTE_ENDED';
        }
        reg.version = cur.version;
        const segs: BeatTimerRegSeg[] = BeatTimerSync.mapApiSegments(cur.segments);
        if (segs.length > 0) {
          reg.segments = segs;
        }
        await BeatTimerSync.saveReg(reg);
        const regRetry: BeatTimerReg = BeatTimerSync.cloneReg(reg);
        BeatTimerSync.closeOpenSeg(regRetry, endTs);
        const payload2: BeatSyncWorkRecordPayload = regRetry.segments.length > 0
          ? BeatTimerSync.buildTimerRecordPayload(regRetry, rec)
          : payload;
        const key2: string = util.generateRandomUUID();
        const req2: BeatStopSessionReq = new BeatStopSessionReq();
        req2.deviceId = await BeatTokenStore.getDeviceId();
        req2.occurredAt = endTs;
        req2.expectedVersion = reg.version;
        req2.record = payload2;
        try {
          const data2: BeatStopSessionData = await BeatTimerApi.stopSession(reg.sessionId, req2, key2);
          await BeatTimerSync.finishStop(data2);
          return 'DONE';
        } catch (e2) {
          const err2: BeatApiError = e2 as BeatApiError;
          if (err2.code === BeatLocalErr.NETWORK) {
            await BeatTimerSync.saveOfflineStop(reg, endTs, rec, payload2, key2);
            return 'OFFLINE';
          }
          if (err2.code === 50003) {
            return 'LOCAL_ONLY';
          }
          if (err2.code === 50002) {
            return 'RETRY_FAIL';
          }
          if (err2.code === 50004 || err2.code === 50005) {
            return 'REJECTED';
          }
          return 'OTHER';
        }
      }
      if (err.code === 50004 || err.code === 50005) {
        return 'REJECTED';
      }
      return 'OTHER';
    }
  }

  /** 交互式暂停（TMR-03 API 优先）：成功/离线入队后才由调用方落本地暂停；返回值同 stopSessionInteractive */
  static async pauseSessionInteractive(occurredAt: number): Promise<string> {
    return BeatTimerSync.interactiveOp('PAUSE', occurredAt);
  }

  /** 交互式继续（TMR-04 API 优先）：成功/离线入队后才由调用方落本地继续；返回值同 stopSessionInteractive */
  static async resumeSessionInteractive(occurredAt: number): Promise<string> {
    return BeatTimerSync.interactiveOp('RESUME', occurredAt);
  }

  private static async interactiveOp(opName: string, occurredAt: number): Promise<string> {
    const store: BeatStore = BeatStore.getInstance();
    if (!store.isLogged() || !store.syncConsented) {
      return 'LOCAL_ONLY';
    }
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg === null || !reg.registered) {
      return 'LOCAL_ONLY';
    }
    const deviceId: string = await BeatTokenStore.getDeviceId();
    const idemKey: string = util.generateRandomUUID();
    try {
      const session: BeatApiTimerSession =
        await BeatTimerSync.execInteractiveOp(reg, opName, occurredAt, idemKey, deviceId);
      BeatTimerSync.alignRegAfterOp(reg, session, opName, occurredAt);
      await BeatTimerSync.saveReg(reg);
      return 'DONE';
    } catch (e) {
      return BeatTimerSync.handleInteractiveOpError(e as BeatApiError, opName, reg, idemKey,
        occurredAt, deviceId);
    }
  }

  private static async execInteractiveOp(reg: BeatTimerReg, opName: string, occurredAt: number,
    idemKey: string, deviceId: string): Promise<BeatApiTimerSession> {
    const req: BeatTimerOpReq = new BeatTimerOpReq();
    req.deviceId = deviceId;
    req.occurredAt = occurredAt;
    req.expectedVersion = reg.version;
    if (opName === 'PAUSE') {
      return BeatTimerApi.pauseSession(reg.sessionId, req, idemKey);
    }
    return BeatTimerApi.resumeSession(reg.sessionId, req, idemKey);
  }

  /** 交互式暂停/继续失败处理（50002 会话核对；OFFLINE 在此内部完成分段对齐与入队） */
  private static async handleInteractiveOpError(e: BeatApiError, opName: string, reg: BeatTimerReg,
    idemKey: string, occurredAt: number, deviceId: string): Promise<string> {
    if (e.code === BeatLocalErr.NETWORK) {
      // 网络错误：本地分段对齐 + 操作入待补报队列（复用同一 Idempotency-Key），联网后补报
      BeatTimerSync.alignRegOffline(reg, opName, occurredAt);
      await BeatTimerSync.saveReg(reg);
      const op: BeatTimerOp = BeatTimerSync.newOpWithKey(idemKey, reg.sessionId, opName, occurredAt, '');
      await BeatTimerSync.enqueue(op);
      await BeatTimerSync.flush(null);
      return 'OFFLINE';
    }
    if (e.code === 50003) {
      // 会话不存在：纯本地会话，丢弃待补报操作并清登记，调用方按本地会话处理
      await BeatTimerSync.dropSessionOps(reg.sessionId);
      await BeatTimerSync.clearReg();
      return 'LOCAL_ONLY';
    }
    if (e.code === 50002) {
      const cur: BeatApiTimerSession | null = await BeatTimerApi.getCurrentSession();
      if (cur === null || cur.sessionId !== reg.sessionId) {
        // 他端已结束/取消：统一清理（含多计分段待决与信号置位）
        await BeatTimerSync.handleRemoteEnded('');
        return 'REMOTE_ENDED';
      }
      // 本机仍在（版本漂移）：刷新 version/分段后新 Key 重试一次
      reg.version = cur.version;
      const segs: BeatTimerRegSeg[] = BeatTimerSync.mapApiSegments(cur.segments);
      if (segs.length > 0) {
        reg.segments = segs;
      }
      await BeatTimerSync.saveReg(reg);
      const key2: string = util.generateRandomUUID();
      try {
        const session: BeatApiTimerSession =
          await BeatTimerSync.execInteractiveOp(reg, opName, occurredAt, key2, deviceId);
        BeatTimerSync.alignRegAfterOp(reg, session, opName, occurredAt);
        await BeatTimerSync.saveReg(reg);
        return 'DONE';
      } catch (e2) {
        const err2: BeatApiError = e2 as BeatApiError;
        if (err2.code === BeatLocalErr.NETWORK) {
          BeatTimerSync.alignRegOffline(reg, opName, occurredAt);
          await BeatTimerSync.saveReg(reg);
          const op: BeatTimerOp = BeatTimerSync.newOpWithKey(key2, reg.sessionId, opName, occurredAt, '');
          await BeatTimerSync.enqueue(op);
          await BeatTimerSync.flush(null);
          return 'OFFLINE';
        }
        if (err2.code === 50003) {
          await BeatTimerSync.dropSessionOps(reg.sessionId);
          await BeatTimerSync.clearReg();
          return 'LOCAL_ONLY';
        }
        if (err2.code === 50002) {
          return 'RETRY_FAIL';
        }
        if (err2.code === 50004 || err2.code === 50005) {
          return 'REJECTED';
        }
        return 'OTHER';
      }
    }
    if (e.code === 50004 || e.code === 50005) {
      return 'REJECTED';
    }
    return 'OTHER';
  }

  /** 暂停/继续成功后本地登记对齐：优先采用服务端返回分段（服务端为准），版本刷新 */
  private static alignRegAfterOp(reg: BeatTimerReg, session: BeatApiTimerSession,
    opName: string, occurredAt: number): void {
    const fresh: BeatTimerRegSeg[] = BeatTimerSync.mapApiSegments(session.segments);
    if (fresh.length > 0) {
      reg.segments = fresh;
    } else {
      BeatTimerSync.alignRegOffline(reg, opName, occurredAt);
    }
    reg.version = session.version;
  }

  /** 离线时本地登记对齐（无服务端返回，按操作语义关闭/开启分段） */
  private static alignRegOffline(reg: BeatTimerReg, opName: string, occurredAt: number): void {
    if (opName === 'PAUSE') {
      BeatTimerSync.closeOpenSeg(reg, occurredAt);
    } else {
      const seg: BeatTimerRegSeg = new BeatTimerRegSeg();
      seg.startAt = occurredAt;
      reg.segments.push(seg);
    }
  }

  /** TMR-05 成功：服务端返回 record 覆盖本地（含 version）；丢弃该会话待补报操作并清登记 */
  private static async finishStop(data: BeatStopSessionData): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    if (data.record !== null) {
      await store.applyServerRecord(data.record);
    }
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg !== null) {
      await BeatTimerSync.dropSessionOps(reg.sessionId);
      await BeatTimerSync.clearReg();
    }
  }

  /**
   * 网络错误下的离线归档：关闭登记最后一段并保存，本地保存记录（不 Push，由 STOP 补报落库），
   * STOP 入待补报队列（复用同一 Idempotency-Key），随后立即尝试补报一轮。
   */
  private static async saveOfflineStop(reg: BeatTimerReg, endTs: number, rec: BeatWorkRecord,
    payload: BeatSyncWorkRecordPayload, idemKey: string): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    BeatTimerSync.closeOpenSeg(reg, endTs);
    await BeatTimerSync.saveReg(reg);
    await store.addRecord(reg.workDate, rec, 'TIMER', false);
    const op: BeatTimerOp = BeatTimerSync.newOpWithKey(idemKey, reg.sessionId, 'STOP', endTs,
      JSON.stringify(payload));
    await BeatTimerSync.enqueue(op);
    await BeatTimerSync.flush(null);
  }

  // ==================== 他端结束/取消统一流程（TMR-025/030） ====================

  /**
   * 他端结束/取消统一流程（由 50002 会话核对确认服务端已无本机会话后调用）。
   * ownRecordId：本机已保存的同会话记录 ID（未保存传 ''，一并删除避免重复计薪）。
   * 固定顺序：①Pull 定位他端结束时间（未知视为取消）→ ②撤销提醒/删本机记录/丢待补报
   * 操作/清登记 → ③关闭最后分段并截取多计部分，持久化待决（timer_remote_end）→
   * ④清计时状态（待决已持久化，此后 tick 不得再复活运行态）→ ⑤置位 beatSessionEnded
   * 信号（TimerTab 重置界面并弹保存/丢弃选择）→ ⑥通知中心留痕。
   */
  static async handleRemoteEnded(ownRecordId: string): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    const st: BeatTimerState | null = await store.loadTimerState();
    if (reg === null && st === null) {
      return;
    }
    // 本机会话首段开始时间（定位他端结束生成的记录用）
    const firstStart: number = reg !== null && reg.segments.length > 0
      ? reg.segments[0].startAt
      : (st !== null && st.startTs > 0 ? st.startTs : Date.now());
    // ① 定位他端结束时间：登录且已同意云同步时先 Pull（他端记录经 Pull 可见），失败退本地兜底
    let remoteEndAt: number = -1;
    if (store.isLogged() && store.syncConsented) {
      try {
        const changes: BeatSyncServerChange[] = await BeatSync.pullForRemoteEnd();
        const myDeviceId: string = await BeatTokenStore.getDeviceId();
        remoteEndAt = BeatTimerSync.findRemoteEndAt(changes, firstStart, ownRecordId, myDeviceId);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, '他端结束定位：Pull 失败，退本地记录兜底');
      }
    }
    if (remoteEndAt < 0) {
      remoteEndAt = BeatTimerSync.findRemoteEndAtLocal(firstStart, ownRecordId);
    }
    // ② 清理：撤销提醒、删本机同会话记录（防重复计薪）、丢待补报操作、清登记
    await BeatReminder.cancel();
    await store.deleteRecordById(ownRecordId);
    if (reg !== null) {
      await BeatTimerSync.dropSessionOps(reg.sessionId);
      await BeatTimerSync.clearReg();
    }
    // ③ 截取多计分段：remoteEndAt 已知保留其后部分（B 的记录已覆盖其之前的时间）；
    //    未知（取消）保留全部；截取后总时长为 0 不产生待决（直接清除本地会话）
    if (reg !== null) {
      BeatTimerSync.closeOpenSeg(reg, Date.now());
      const kept: BeatTimerRegSeg[] = BeatTimerSync.truncateSegments(reg.segments, remoteEndAt);
      let extraMs: number = 0;
      kept.forEach((seg: BeatTimerRegSeg) => {
        extraMs += seg.endAt - seg.startAt;
      });
      if (extraMs > 0) {
        const pending: BeatTimerRemoteEndPending = new BeatTimerRemoteEndPending();
        pending.remoteEndAt = remoteEndAt;
        pending.workDate = reg.workDate;
        pending.segments = kept;
        pending.ruleSnapshotJson = reg.ruleSnapshotJson;
        pending.savedAt = Date.now();
        await store.saveTimerRemoteEnd(JSON.stringify(pending));
      }
    }
    // ④ 清计时状态（待决已持久化，此后 tick 不得再复活运行态）
    await store.clearTimerState();
    store.activeTimer = null;
    // ⑤ 置位他端结束信号（TimerTab 重置界面并弹多计时间待决）
    const n: number | undefined = AppStorage.get<number>('beatSessionEnded');
    AppStorage.setOrCreate('beatSessionEnded', (n === undefined ? 0 : n) + 1);
    hilog.info(DOMAIN, TAG, '会话已被他端结束/取消，本地已清理 remoteEndAt=%{public}d', remoteEndAt);
    // ⑥ 通知中心留痕
    await store.pushNotification('计时已在其他设备' + (remoteEndAt >= 0 ? '结束' : '取消'),
      remoteEndAt >= 0
        ? '本机计时已在他端结束，多计时间可在计时页选择保存为独立记录或丢弃。'
        : '本机计时已在他端取消，本机已计时间可在计时页选择保存为独立记录或丢弃。');
  }

  /**
   * 从 Pull 变更中定位他端结束时间：找 source=TIMER、起始时间与本机会话一致（±1 秒）的
   * 记录，取其 endAt（多条取最大）；找不到返回 -1（视为取消）。
   * 本机自己的结束记录也参与（停止请求响应丢失时本机记录已落库，据此可正确归零多计时间）。
   */
  private static findRemoteEndAt(changes: BeatSyncServerChange[], firstStart: number,
    ownRecordId: string, myDeviceId: string): number {
    let end: number = -1;
    changes.forEach((ch: BeatSyncServerChange) => {
      if (ch.entityType !== 'WORK_RECORD' || ch.op !== 'UPSERT' || ch.payload === null) {
        return;
      }
      const sr: BeatSyncServerRecord = ch.payload as BeatSyncServerRecord;
      if (sr.source !== 'TIMER') {
        return;
      }
      if (Math.abs(sr.startAt - firstStart) > 1000) {
        return;
      }
      if (sr.endAt > end) {
        end = sr.endAt;
      }
    });
    return end;
  }

  /** 本地记录兜底定位他端结束时间：本机已拉取的记录中找起始一致（±1 秒）的取最大 end；找不到返回 -1 */
  private static findRemoteEndAtLocal(firstStart: number, ownRecordId: string): number {
    const store: BeatStore = BeatStore.getInstance();
    let end: number = -1;
    // 会话跨度上限 48 小时，覆盖前后各 3 天足够
    const now: number = Date.now();
    for (let d: number = -3; d <= 3; d++) {
      const ymd: string = BeatFmt.fmtYmd(new Date(now + d * 24 * 60 * 60 * 1000));
      store.recordsOf(ymd).forEach((r: BeatWorkRecord) => {
        if (r.id === ownRecordId) {
          return;
        }
        if (Math.abs(r.start - firstStart) <= 1000 && r.end > end) {
          end = r.end;
        }
      });
    }
    return end;
  }

  /**
   * 截取他端结束后本机多计的分段（B 的记录已覆盖 remoteEndAt 之前的时间）：
   * 丢弃 endAt ≤ remoteEndAt 的整段、跨界段的 startAt 提到 remoteEndAt；
   * remoteEndAt < 0（结束时间未知/取消）保留全部。
   */
  private static truncateSegments(segs: BeatTimerRegSeg[], remoteEndAt: number): BeatTimerRegSeg[] {
    const kept: BeatTimerRegSeg[] = [];
    if (remoteEndAt < 0) {
      segs.forEach((s: BeatTimerRegSeg) => {
        kept.push(s);
      });
      return kept;
    }
    segs.forEach((s: BeatTimerRegSeg) => {
      if (s.endAt <= remoteEndAt) {
        return;
      }
      const seg: BeatTimerRegSeg = new BeatTimerRegSeg();
      seg.startAt = s.startAt > remoteEndAt ? s.startAt : remoteEndAt;
      seg.endAt = s.endAt;
      if (seg.endAt > seg.startAt) {
        kept.push(seg);
      }
    });
    return kept;
  }

  /**
   * 他端结束后多计时间保存为独立记录（用户在待决弹窗选择"保存"）：
   * 新 UUID、source=TIMER、按会话分段与开始时刻规则快照重新计价，
   * 分段金额按时长比例分摊（尾差归最后一段），记录与指定载荷同一事务入队 Push。
   */
  static async saveIndependentRecord(pending: BeatTimerRemoteEndPending): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    if (pending.segments.length === 0) {
      return;
    }
    const rule: BeatSyncPayRule = pending.ruleSnapshotJson.length > 0
      ? JSON.parse(pending.ruleSnapshotJson) as BeatSyncPayRule
      : BeatSyncMapper.buildRule(store.settings);
    const snap: BeatSettings = BeatTimerSync.snapshotToSettings(rule);
    let totalMs: number = 0;
    pending.segments.forEach((seg: BeatTimerRegSeg) => {
      totalMs += seg.endAt - seg.startAt;
    });
    if (totalMs <= 0) {
      return;
    }
    // 总额按快照计价（加班基数为该日已有工时）
    const sp: BeatSplitEarn = BeatPayCalc.splitEarn(snap, pending.workDate,
      store.recordsH(pending.workDate), totalMs);
    const totalCents: number = Math.round(sp.totalEarn * 100);
    const rateCents: number = Math.round(sp.normalRate * 100);
    const shift: string = store.getShift(pending.workDate);
    // 载荷：分段与待决分段一一对应，金额按时长比例分摊、尾差归最后一段
    const p: BeatSyncWorkRecordPayload = new BeatSyncWorkRecordPayload();
    p.id = util.generateRandomUUID();
    p.workDate = pending.workDate;
    p.startAt = pending.segments[0].startAt;
    p.endAt = pending.segments[pending.segments.length - 1].endAt;
    p.shift = BeatSyncMapper.mapShift(shift);
    p.tags = [];
    p.note = '';
    p.crossDay = pending.workDate !== BeatFmt.fmtYmd(new Date(p.endAt));
    p.source = 'TIMER';
    p.ruleSnapshot = rule;
    let allocated: number = 0;
    p.segments = [];
    for (let i: number = 0; i < pending.segments.length; i++) {
      const src: BeatTimerRegSeg = pending.segments[i];
      const dur: number = src.endAt - src.startAt;
      let cents: number = 0;
      if (i === pending.segments.length - 1) {
        cents = totalCents - allocated;
      } else {
        cents = Math.round(totalCents * dur / totalMs);
        allocated += cents;
      }
      const seg: BeatSyncWorkSegment = new BeatSyncWorkSegment();
      seg.id = util.generateRandomUUID();
      seg.segmentNo = i + 1;
      seg.startAt = src.startAt;
      seg.endAt = src.endAt;
      seg.durationMs = dur;
      seg.earnCents = cents;
      const part: BeatSyncPricingPart = new BeatSyncPricingPart();
      part.rateType = 'NORMAL';
      part.durationMs = dur;
      part.rateCentsPerHour = rateCents;
      part.amountCents = cents;
      seg.parts = [part];
      p.segments.push(seg);
    }
    p.durationMs = totalMs;
    p.totalEarnCents = totalCents;
    // 本地记录（金额元；laps 由载荷分段映射）
    const laps: BeatLap[] = [];
    p.segments.forEach((seg: BeatSyncWorkSegment) => {
      laps.push(new BeatLap(seg.durationMs, seg.parts[0].rateCentsPerHour / 100, seg.earnCents / 100));
    });
    const rec: BeatWorkRecord = new BeatWorkRecord(p.id, p.startAt, p.endAt, totalMs,
      totalCents / 100, laps, shift, [], '');
    await store.addRecordWithPayload(pending.workDate, rec, JSON.stringify(p));
  }

  /** 会话规则快照 → 本地计薪设置（保存独立记录时按开始时刻快照计价；仅填计价相关字段） */
  private static snapshotToSettings(rule: BeatSyncPayRule): BeatSettings {
    const s: BeatSettings = new BeatSettings();
    s.rateMode = rule.payMode === 'CUSTOM' ? 'custom' : 'legal';
    s.baseRate = rule.baseRateCents / 100;
    s.overtimeThreshold = rule.overtimeThresholdMinutes > 0 ? rule.overtimeThresholdMinutes / 60 : 8;
    if (rule.customRates !== null && rule.customRates !== undefined) {
      s.customOvertime = BeatSyncMapper.rateToRaw(rule.customRates['overtime']);
      s.customRest = BeatSyncMapper.rateToRaw(rule.customRates['restDay']);
      s.customHoliday = BeatSyncMapper.rateToRaw(rule.customRates['holiday']);
    }
    return s;
  }

  /**
   * 补报循环：按发生顺序逐条执行待补报操作（持久化的 Idempotency-Key 原样复用）。
   * onConflict 仅对 START 的 409/50001 生效（UI 三选项弹窗）；无回调时置冲突挂起并通知。
   */
  static async flush(onConflict: ((other: BeatApiTimerSession) => void) | null): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    if (BeatRequestGate.isBackgroundPaused() || store.hasOwnerMismatch()) {
      hilog.info(DOMAIN, TAG,
        '计时补报暂停：accountId=%{public}s dataOwnerId=%{public}s reason=%{public}s',
        store.getCurrentAccountId(), store.getLocalDataOwnerId(),
        store.hasOwnerMismatch() ? 'ACCOUNT_OWNER_MISMATCH' : BeatRequestGate.getPauseReason());
      return;
    }
    if (BeatTimerSync.running) {
      return;
    }
    BeatTimerSync.running = true;
    try {
      for (let round: number = 0; round < 64; round++) {
        if (BeatRequestGate.isBackgroundPaused() || store.hasOwnerMismatch()) {
          break;
        }
        if (BeatTimerSync.conflictPending) {
          break;
        }
        const ops: BeatTimerOp[] = await BeatTimerSync.loadOps();
        if (ops.length === 0) {
          break;
        }
        const op: BeatTimerOp = ops[0];
        if (!store.isLogged() || !store.syncConsented) {
          break;
        }
        const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
        if (reg === null || reg.sessionId !== op.sessionId) {
          // 登记状态已丢失（异常清理）：丢弃该会话全部待补报操作
          await BeatTimerSync.dropSessionOps(op.sessionId);
          continue;
        }
        try {
          if (op.op === 'STOP') {
            const data: BeatStopSessionData = await BeatTimerSync.execStop(op, reg);
            // TMR-05 成功：服务端事务落库，返回 record 覆盖本地（含 version）；
            // syncCursor 不推进 Pull 游标
            if (data.record !== null) {
              await store.applyServerRecord(data.record);
            }
            if (data.session !== null) {
              reg.version = data.session.version;
              await BeatTimerSync.saveReg(reg);
            }
            await BeatTimerSync.dropSessionOps(op.sessionId);
            await BeatTimerSync.clearReg();
            hilog.info(DOMAIN, TAG, 'STOP 补报成功：%{public}s', op.sessionId);
            continue;
          }
          const session: BeatApiTimerSession = await BeatTimerSync.execOp(op, reg);
          reg.version = session.version;
          if (op.op === 'START') {
            reg.registered = true;
          }
          await BeatTimerSync.saveReg(reg);
          await BeatTimerSync.dequeue(op.idemKey);
          hilog.info(DOMAIN, TAG, '%{public}s 补报成功，version=%{public}d', op.op, session.version);
        } catch (e) {
          const stop: boolean = await BeatTimerSync.handleOpError(e as BeatApiError, op, reg, onConflict);
          if (stop) {
            break;
          }
        }
      }
    } finally {
      BeatTimerSync.running = false;
    }
  }

  /** 单条操作失败处理；返回 true 表示终止本轮补报 */
  private static async handleOpError(e: BeatApiError, op: BeatTimerOp, reg: BeatTimerReg,
    onConflict: ((other: BeatApiTimerSession) => void) | null): Promise<boolean> {
    const store: BeatStore = BeatStore.getInstance();
    hilog.warn(DOMAIN, TAG, '%{public}s 补报失败 code=%{public}d http=%{public}d msg=%{public}s',
      op.op, e.code, e.httpStatus, e.msg);
    if (e.code === 50001) {
      // 他端占用互斥（仅 START 会遇到）：TMR-031 三选项冲突流
      const other: BeatApiTimerSession | null = BeatTimerSync.parseConflict(e.body);
      BeatTimerSync.conflictPending = true;
      if (onConflict !== null && other !== null) {
        onConflict(other);
        return true;
      }
      await store.pushNotification('计时冲突',
        '云端已有正在计时的会话（可能来自其他设备），本机计时暂未同步，打开计时页处理。');
      return true;
    }
    if (e.code === 50003) {
      // 会话不存在：视为本地会话，丢弃待补报操作；STOP 携带的记录转常规 Push
      await BeatTimerSync.handleGone(op);
      return false;
    }
    if (e.code === 50002) {
      // 状态非法/版本不一致：会话状态核对（文档第三节），绝不降级保存记录、绝不 Push
      const cur: BeatApiTimerSession | null = await BeatTimerApi.getCurrentSession();
      if (cur === null || cur.sessionId !== op.sessionId) {
        // 会话已被他端结束/取消：统一走 handleRemoteEnded（定位结束时间、清理、多计分段待决）
        await BeatTimerSync.handleRemoteEnded(BeatTimerSync.stopRecordIdOf(op));
        return true;
      }
      if (op.retried50002) {
        // 已按服务端状态刷新并换 Key 重试过一次仍 50002：提示人工介入，不再自动重试
        await store.pushNotification('计时同步失败',
          '计时操作“' + op.op + '”补报失败（' + e.msg + '），已保留待重试。');
        return true;
      }
      // 本机会话仍在：以服务端状态刷新登记（version/分段），换新 Idempotency-Key 重试一次
      reg.version = cur.version;
      if (!reg.registered && op.op !== 'START') {
        reg.registered = true;
      }
      const segs: BeatTimerRegSeg[] = BeatTimerSync.mapApiSegments(cur.segments);
      if (segs.length > 0) {
        reg.segments = segs;
      }
      await BeatTimerSync.saveReg(reg);
      await BeatTimerSync.prepareOpRetryAfter50002(op, reg);
      return false;
    }
    // 网络错误 / 50004 / 50005 / 50006 / 20009 等：保留队列等待下一触发点；
    // 非网络错误写入通知中心提示人工介入
    if (e.code >= 0) {
      await store.pushNotification('计时同步失败',
        '计时操作“' + op.op + '”补报失败（' + e.msg + '），已保留待重试。');
    }
    return true;
  }

  /** 会话已不存在（404/50003 或 50002 校正发现）：丢弃该会话待补报操作；STOP 记录转常规 Push */
  private static async handleGone(op: BeatTimerOp): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    const ops: BeatTimerOp[] = await BeatTimerSync.loadOps();
    const remain: BeatTimerOp[] = [];
    for (let i = 0; i < ops.length; i++) {
      if (ops[i].sessionId !== op.sessionId) {
        remain.push(ops[i]);
        continue;
      }
      if (ops[i].op === 'STOP' && ops[i].detailJson.length > 0) {
        const payload: BeatSyncWorkRecordPayload =
          JSON.parse(ops[i].detailJson) as BeatSyncWorkRecordPayload;
        const ok: boolean = await store.syncRequeueRecordById(payload.id, 'TIMER');
        hilog.info(DOMAIN, TAG, '会话已不存在，STOP 记录转常规 Push：%{public}s ok=%{public}s',
          payload.id, String(ok));
      }
    }
    await BeatTimerSync.saveOps(remain);
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg !== null && reg.sessionId === op.sessionId) {
      await BeatTimerSync.clearReg();
    }
  }

  /** 执行 STOP（TMR-05） */
  private static async execStop(op: BeatTimerOp, reg: BeatTimerReg): Promise<BeatStopSessionData> {
    const req: BeatStopSessionReq = new BeatStopSessionReq();
    req.deviceId = await BeatTokenStore.getDeviceId();
    req.occurredAt = op.occurredAt;
    req.expectedVersion = reg.version;
    req.record = JSON.parse(op.detailJson) as BeatSyncWorkRecordPayload;
    return BeatTimerApi.stopSession(op.sessionId, req, op.idemKey);
  }

  /** 执行 START / PAUSE / RESUME / CANCEL（TMR-02/03/04/06） */
  private static async execOp(op: BeatTimerOp, reg: BeatTimerReg): Promise<BeatApiTimerSession> {
    if (op.op === 'START') {
      const detail: BeatTimerStartDetail = JSON.parse(op.detailJson) as BeatTimerStartDetail;
      const req: BeatStartSessionReq = new BeatStartSessionReq();
      req.sessionId = op.sessionId;
      req.deviceId = await BeatTokenStore.getDeviceId();
      req.startedAt = detail.startedAt;
      req.workDate = detail.workDate;
      req.ruleSnapshot = JSON.parse(detail.ruleSnapshotJson) as BeatSyncPayRule;
      return BeatTimerApi.startSession(req, op.idemKey);
    }
    const req: BeatTimerOpReq = new BeatTimerOpReq();
    req.deviceId = await BeatTokenStore.getDeviceId();
    req.occurredAt = op.occurredAt;
    req.expectedVersion = reg.version;
    if (op.op === 'PAUSE') {
      return BeatTimerApi.pauseSession(op.sessionId, req, op.idemKey);
    }
    if (op.op === 'RESUME') {
      return BeatTimerApi.resumeSession(op.sessionId, req, op.idemKey);
    }
    return BeatTimerApi.cancelSession(op.sessionId, req, op.idemKey);
  }

  /** 409/50001 响应体 → 占用互斥的他端会话（data.currentSession） */
  private static parseConflict(body: string): BeatApiTimerSession | null {
    try {
      const env: BeatTimerConflictEnvelope = JSON.parse(body) as BeatTimerConflictEnvelope;
      if (env.data !== null && env.data.currentSession !== null) {
        return env.data.currentSession;
      }
    } catch (e) {
      // 响应体非 JSON 或缺 currentSession：走通用冲突提示
    }
    return null;
  }

  /** 关闭会话当前未关闭的真实分段（endAt = 0 表示运行中未关闭；已关闭则不动） */
  private static closeOpenSeg(reg: BeatTimerReg, endAt: number): void {
    if (reg.segments.length === 0) {
      return;
    }
    const last: BeatTimerRegSeg = reg.segments[reg.segments.length - 1];
    if (last.endAt === 0) {
      last.endAt = endAt;
    }
  }

  /** STOP 操作携带的记录 ID（他端结束时清理本机已保存记录用）；非 STOP 返回 '' */
  private static stopRecordIdOf(op: BeatTimerOp): string {
    if (op.op !== 'STOP' || op.detailJson.length === 0) {
      return '';
    }
    const payload: BeatSyncWorkRecordPayload = JSON.parse(op.detailJson) as BeatSyncWorkRecordPayload;
    return payload.id;
  }

  /** 服务端会话分段 → 本地登记分段（endAt null → 0 表示运行中；空数组返回空） */
  private static mapApiSegments(apiSegs: BeatApiTimerSegment[]): BeatTimerRegSeg[] {
    const out: BeatTimerRegSeg[] = [];
    apiSegs.forEach((s: BeatApiTimerSegment) => {
      const seg: BeatTimerRegSeg = new BeatTimerRegSeg();
      seg.startAt = s.startAt;
      seg.endAt = s.endAt === null ? 0 : s.endAt;
      out.push(seg);
    });
    return out;
  }

  /** 深拷贝登记（交互式操作构造请求用，成功前不落本地） */
  private static cloneReg(reg: BeatTimerReg): BeatTimerReg {
    return JSON.parse(JSON.stringify(reg)) as BeatTimerReg;
  }

  /** 以指定 Idempotency-Key 构造操作（离线入队复用首次请求的 key） */
  private static newOpWithKey(idemKey: string, sessionId: string, op: string, occurredAt: number,
    detailJson: string): BeatTimerOp {
    const o: BeatTimerOp = BeatTimerSync.newOp(sessionId, op, occurredAt, detailJson);
    o.idemKey = idemKey;
    return o;
  }

  /**
   * 50002 会话核对（本机会话仍在）后的重试准备：队列中该操作换新 Idempotency-Key、
   * 标记 retried50002（不再自动重试）；STOP 的载荷按刷新后的分段重建。
   */
  private static async prepareOpRetryAfter50002(op: BeatTimerOp, reg: BeatTimerReg): Promise<void> {
    const ops: BeatTimerOp[] = await BeatTimerSync.loadOps();
    for (let i: number = 0; i < ops.length; i++) {
      if (ops[i].idemKey !== op.idemKey) {
        continue;
      }
      ops[i].idemKey = util.generateRandomUUID();
      ops[i].retried50002 = true;
      if (ops[i].op === 'STOP' && ops[i].detailJson.length > 0 && reg.segments.length > 0) {
        const oldPayload: BeatSyncWorkRecordPayload =
          JSON.parse(ops[i].detailJson) as BeatSyncWorkRecordPayload;
        ops[i].detailJson = JSON.stringify(BeatTimerSync.rebuildStopPayload(oldPayload, reg));
      }
      break;
    }
    await BeatTimerSync.saveOps(ops);
  }

  /**
   * 50002 刷新后按最新分段重建 STOP 载荷：记录字段（id/班次/标签/备注）沿用原载荷，
   * 起止/分段边界以刷新后的登记分段为准（服务端真相），计价分段（laps）由原载荷
   * 分段计价片段展平反推，再走标准构造重新铺入。
   */
  private static rebuildStopPayload(oldPayload: BeatSyncWorkRecordPayload,
    reg: BeatTimerReg): BeatSyncWorkRecordPayload {
    if (reg.segments.length === 0) {
      return oldPayload;
    }
    const laps: BeatLap[] = [];
    oldPayload.segments.forEach((seg: BeatSyncWorkSegment) => {
      seg.parts.forEach((part: BeatSyncPricingPart) => {
        laps.push(new BeatLap(part.durationMs, part.rateCentsPerHour / 100, part.amountCents / 100));
      });
    });
    const rec: BeatWorkRecord = new BeatWorkRecord(oldPayload.id,
      reg.segments[0].startAt, reg.segments[reg.segments.length - 1].endAt,
      oldPayload.durationMs, oldPayload.totalEarnCents / 100, laps,
      BeatSyncMapper.reverseShift(oldPayload.shift), oldPayload.tags, oldPayload.note);
    return BeatTimerSync.buildTimerRecordPayload(reg, rec);
  }

  /**
   * 结束记录构造（文档第三节）：startAt/endAt/segments 取会话真实分段边界——
   * startAt = 第一段开始时间、endAt = 最后一段结束时间（暂停中结束 = 暂停时刻，
   * 不是点击结束的时间）、segments 与会话分段一一对应且起止时间一致；
   * 本地计价分段（laps）按发生顺序装入真实分段（段内 laps 时长之和恰等于段时长，
   * 暂停/继续/结束均以同一时间戳闭段）；durationMs = 各分段时长之和（不含暂停）；
   * ruleSnapshot = 会话开始时刻快照。
   */
  private static buildTimerRecordPayload(reg: BeatTimerReg,
    rec: BeatWorkRecord): BeatSyncWorkRecordPayload {
    const store: BeatStore = BeatStore.getInstance();
    const rule: BeatSyncPayRule = reg.ruleSnapshotJson.length > 0
      ? JSON.parse(reg.ruleSnapshotJson) as BeatSyncPayRule
      : BeatSyncMapper.buildRule(store.settings);
    const p: BeatSyncWorkRecordPayload = new BeatSyncWorkRecordPayload();
    p.id = rec.id;
    p.workDate = reg.workDate;
    p.startAt = reg.segments[0].startAt;
    p.endAt = reg.segments[reg.segments.length - 1].endAt;
    p.shift = BeatSyncMapper.mapShift(rec.shift);
    const tags: string[] = [];
    rec.tags.forEach((t: string) => {
      tags.push(t);
    });
    p.tags = tags;
    p.note = rec.note;
    p.crossDay = reg.workDate !== BeatFmt.fmtYmd(new Date(p.endAt));
    p.source = 'TIMER';
    p.ruleSnapshot = rule;
    p.segments = [];
    let li: number = 0;
    let totalMs: number = 0;
    let totalCents: number = 0;
    for (let i: number = 0; i < reg.segments.length; i++) {
      const src: BeatTimerRegSeg = reg.segments[i];
      const seg: BeatSyncWorkSegment = new BeatSyncWorkSegment();
      seg.id = util.generateRandomUUID();
      seg.segmentNo = i + 1;
      seg.startAt = src.startAt;
      seg.endAt = src.endAt;
      seg.durationMs = src.endAt - src.startAt;
      seg.parts = [];
      // 按发生顺序把本地计价分段装入该真实分段：段内 laps 连续铺满，时长之和 = 段时长
      let filled: number = 0;
      while (filled < seg.durationMs && li < rec.laps.length) {
        const lap: BeatLap = rec.laps[li];
        const part: BeatSyncPricingPart = new BeatSyncPricingPart();
        part.rateType = 'NORMAL';
        part.durationMs = lap.ms;
        part.rateCentsPerHour = Math.round(lap.rate * 100);
        part.amountCents = Math.round(lap.earn * 100);
        seg.parts.push(part);
        seg.earnCents += part.amountCents;
        totalCents += part.amountCents;
        filled += lap.ms;
        li++;
      }
      if (seg.parts.length === 0) {
        // 零时长分段（继续后立即暂停）：补一个零计价片段，保持分段与会话一一对应
        const part: BeatSyncPricingPart = new BeatSyncPricingPart();
        part.rateType = 'NORMAL';
        part.durationMs = 0;
        part.rateCentsPerHour = rule.baseRateCents;
        part.amountCents = 0;
        seg.parts.push(part);
      }
      totalMs += seg.durationMs;
      p.segments.push(seg);
    }
    p.durationMs = totalMs;
    p.totalEarnCents = totalCents;
    return p;
  }

  /**
   * 远程结束他端会话的记录构造（文档第三节/第七节）：
   * 分段取 TMR-01 返回的会话分段（运行中的最后一段以所选结束时间关闭）；
   * 暂停中的会话最后一段早已关闭——记录 endAt 是暂停时刻，不是所选结束时间；
   * 在本地按会话分段与规则快照计价（总时长整体计价后按时长比例分摊，尾差归最后一段）。
   */
  private static buildRemoteStopPayload(other: BeatApiTimerSession,
    chosen: number): BeatSyncWorkRecordPayload {
    const store: BeatStore = BeatStore.getInstance();
    const p: BeatSyncWorkRecordPayload = new BeatSyncWorkRecordPayload();
    p.id = util.generateRandomUUID();
    p.workDate = other.workDate;
    p.source = 'TIMER';
    p.tags = [];
    p.note = '';
    p.shift = BeatSyncMapper.mapShift(store.getShift(other.workDate));
    p.ruleSnapshot = other.ruleSnapshot !== null
      ? other.ruleSnapshot : BeatSyncMapper.buildRule(store.settings);
    // 会话分段快照：运行中的最后一段以所选结束时间关闭
    const segs: BeatApiTimerSegment[] = [];
    other.segments.forEach((s: BeatApiTimerSegment) => {
      const copy: BeatApiTimerSegment = new BeatApiTimerSegment();
      copy.segmentNo = s.segmentNo;
      copy.startAt = s.startAt;
      copy.endAt = s.endAt;
      segs.push(copy);
    });
    if (segs.length > 0 && segs[segs.length - 1].endAt === null) {
      segs[segs.length - 1].endAt = chosen;
    }
    if (segs.length === 0) {
      // 无分段信息（异常兜底）：单段覆盖整个会话
      const fallback: BeatApiTimerSegment = new BeatApiTimerSegment();
      fallback.segmentNo = 1;
      fallback.startAt = other.startedAt;
      fallback.endAt = chosen;
      segs.push(fallback);
    }
    const rawLastEnd: number | null = segs[segs.length - 1].endAt;
    const lastEnd: number = rawLastEnd === null ? segs[segs.length - 1].startAt : rawLastEnd;
    p.startAt = segs[0].startAt;
    p.endAt = lastEnd;
    p.crossDay = other.workDate !== BeatFmt.fmtYmd(new Date(lastEnd));
    let totalMs: number = 0;
    for (let i: number = 0; i < segs.length; i++) {
      const rawEnd: number | null = segs[i].endAt;
      const segEnd: number = rawEnd === null ? segs[i].startAt : rawEnd;
      totalMs += segEnd - segs[i].startAt;
    }
    p.durationMs = totalMs;
    const sp: BeatSplitEarn = BeatPayCalc.splitEarn(store.settings, other.workDate,
      store.recordsH(other.workDate), totalMs);
    const totalCents: number = Math.round(sp.totalEarn * 100);
    const rateCents: number = Math.round(sp.normalRate * 100);
    let allocated: number = 0;
    p.segments = [];
    for (let i: number = 0; i < segs.length; i++) {
      const rawEnd: number | null = segs[i].endAt;
      const segEnd: number = rawEnd === null ? segs[i].startAt : rawEnd;
      const dur: number = segEnd - segs[i].startAt;
      // 按时长比例分摊金额，最后一段取尾差，保证分摊之和 = 总额
      let cents: number = 0;
      if (totalMs > 0) {
        if (i === segs.length - 1) {
          cents = totalCents - allocated;
        } else {
          cents = Math.round(totalCents * dur / totalMs);
          allocated += cents;
        }
      }
      const seg: BeatSyncWorkSegment = new BeatSyncWorkSegment();
      seg.id = util.generateRandomUUID();
      seg.segmentNo = i + 1;
      seg.startAt = segs[i].startAt;
      seg.endAt = segEnd;
      seg.durationMs = dur;
      seg.earnCents = cents;
      const part: BeatSyncPricingPart = new BeatSyncPricingPart();
      part.rateType = 'NORMAL';
      part.durationMs = dur;
      part.rateCentsPerHour = rateCents;
      part.amountCents = cents;
      seg.parts = [part];
      p.segments.push(seg);
    }
    p.totalEarnCents = totalCents;
    return p;
  }

  /** PAUSE/RESUME/CANCEL 入队（登记状态存在才需要补报） */
  private static async enqueueSimple(op: string, occurredAt: number): Promise<void> {
    const reg: BeatTimerReg | null = await BeatTimerSync.loadReg();
    if (reg === null) {
      return;
    }
    const opItem: BeatTimerOp = BeatTimerSync.newOp(reg.sessionId, op, occurredAt, '');
    await BeatTimerSync.enqueue(opItem);
  }

  private static newOp(sessionId: string, op: string, occurredAt: number,
    detailJson: string): BeatTimerOp {
    const o: BeatTimerOp = new BeatTimerOp();
    o.idemKey = util.generateRandomUUID();
    o.sessionId = sessionId;
    o.op = op;
    o.occurredAt = occurredAt;
    o.detailJson = detailJson;
    o.createdAt = Date.now();
    return o;
  }

  /** 追加到待补报队列尾部（按发生顺序） */
  private static async enqueue(op: BeatTimerOp): Promise<void> {
    const ops: BeatTimerOp[] = await BeatTimerSync.loadOps();
    ops.push(op);
    await BeatTimerSync.saveOps(ops);
  }

  /** 移除指定 Idempotency-Key 的操作（补报成功） */
  private static async dequeue(idemKey: string): Promise<void> {
    const ops: BeatTimerOp[] = await BeatTimerSync.loadOps();
    const remain: BeatTimerOp[] = [];
    for (let i = 0; i < ops.length; i++) {
      if (ops[i].idemKey !== idemKey) {
        remain.push(ops[i]);
      }
    }
    await BeatTimerSync.saveOps(remain);
  }

  /** 丢弃指定会话的全部待补报操作 */
  private static async dropSessionOps(sessionId: string): Promise<void> {
    const ops: BeatTimerOp[] = await BeatTimerSync.loadOps();
    const remain: BeatTimerOp[] = [];
    for (let i = 0; i < ops.length; i++) {
      if (ops[i].sessionId !== sessionId) {
        remain.push(ops[i]);
      }
    }
    await BeatTimerSync.saveOps(remain);
  }

  private static async loadOps(): Promise<BeatTimerOp[]> {
    const store: BeatStore = BeatStore.getInstance();
    const raw: string | null = await store.loadTimerOpQueue();
    if (raw === null || raw.length === 0) {
      return [];
    }
    const parsed: BeatTimerOp[] = JSON.parse(raw) as BeatTimerOp[];
    if (parsed === null || parsed === undefined) {
      return [];
    }
    return parsed;
  }

  private static async saveOps(ops: BeatTimerOp[]): Promise<void> {
    await BeatStore.getInstance().saveTimerOpQueue(JSON.stringify(ops));
  }

  private static async loadReg(): Promise<BeatTimerReg | null> {
    const store: BeatStore = BeatStore.getInstance();
    const raw: string | null = await store.loadTimerReg();
    if (raw === null || raw.length === 0) {
      return null;
    }
    const reg: BeatTimerReg = JSON.parse(raw) as BeatTimerReg;
    if (reg === null || reg === undefined || reg.sessionId.length === 0) {
      return null;
    }
    return reg;
  }

  private static async saveReg(reg: BeatTimerReg): Promise<void> {
    await BeatStore.getInstance().saveTimerReg(JSON.stringify(reg));
  }

  private static async clearReg(): Promise<void> {
    await BeatStore.getInstance().clearTimerReg();
  }
}
