/**
 * 计时会话 API（对齐《Beat计薪_后端接口设计文档》API-TMR-01 ~ 06）：
 * - TMR-01 GET  /timer/sessions/current          查询当前活动计时会话
 * - TMR-02 POST /timer/sessions                  开始计时（兼作离线/游客会话登录后的补报开始）
 * - TMR-03 POST /timer/sessions/{id}/pause       暂停计时
 * - TMR-04 POST /timer/sessions/{id}/resume      继续计时
 * - TMR-05 POST /timer/sessions/{id}/stop        结束计时并生成工时记录（服务端事务落库，无需再 Push）
 * - TMR-06 POST /timer/sessions/{id}/cancel      取消计时（不生成记录）
 * 写接口（02~06）均要求 Idempotency-Key 请求头：每次"操作"生成一个 key 并持久化，
 * 网络重试复用同一 key；occurredAt 为操作实际发生的客户端时间（离线补报时与请求时间不同）。
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';
import { BeatAuthApi } from './BeatAuthApi';
import {
  BeatApiTimerSession,
  BeatTimerSessionEnvelope,
  BeatStartSessionReq,
  BeatTimerOpReq,
  BeatStopSessionReq,
  BeatStopSessionData,
  BeatStopSessionEnvelope
} from './BeatApiModels';

export class BeatTimerApi {
  /** API-TMR-01：查询当前活动计时会话，无活动会话返回 null */
  static async getCurrentSession(): Promise<BeatApiTimerSession | null> {
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.GET, '/timer/sessions/current', null, true);
    });
    const env: BeatTimerSessionEnvelope = JSON.parse(text) as BeatTimerSessionEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** API-TMR-02：开始计时（补报开始沿用本地 sessionId 与原 startedAt，重复提交幂等） */
  static async startSession(req: BeatStartSessionReq, idempotencyKey: string): Promise<BeatApiTimerSession> {
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.POST, '/timer/sessions', JSON.stringify(req), true,
        { 'Idempotency-Key': idempotencyKey });
    });
    const env: BeatTimerSessionEnvelope = JSON.parse(text) as BeatTimerSessionEnvelope;
    if (env.code !== 0 || env.data === null) {
      throw new BeatApiError(env.code, env.message, 200, text);
    }
    return env.data;
  }

  /** API-TMR-03：暂停计时（RUNNING → PAUSED，关闭当前分段；离线暂停后可联网补报） */
  static async pauseSession(sessionId: string, req: BeatTimerOpReq,
    idempotencyKey: string): Promise<BeatApiTimerSession> {
    return BeatTimerApi.opSession('/pause', sessionId, req, idempotencyKey);
  }

  /** API-TMR-04：继续计时（PAUSED → RUNNING，开启新分段） */
  static async resumeSession(sessionId: string, req: BeatTimerOpReq,
    idempotencyKey: string): Promise<BeatApiTimerSession> {
    return BeatTimerApi.opSession('/resume', sessionId, req, idempotencyKey);
  }

  /** API-TMR-06：取消计时（RUNNING|PAUSED → CANCELED，释放互斥占用，不生成工时记录） */
  static async cancelSession(sessionId: string, req: BeatTimerOpReq,
    idempotencyKey: string): Promise<BeatApiTimerSession> {
    return BeatTimerApi.opSession('/cancel', sessionId, req, idempotencyKey);
  }

  /** API-TMR-03/04/06 共用：POST /timer/sessions/{sessionId}{suffix} */
  private static async opSession(suffix: string, sessionId: string, req: BeatTimerOpReq,
    idempotencyKey: string): Promise<BeatApiTimerSession> {
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.POST, '/timer/sessions/' + sessionId + suffix,
        JSON.stringify(req), true, { 'Idempotency-Key': idempotencyKey });
    });
    const env: BeatTimerSessionEnvelope = JSON.parse(text) as BeatTimerSessionEnvelope;
    if (env.code !== 0 || env.data === null) {
      throw new BeatApiError(env.code, env.message, 200, text);
    }
    return env.data;
  }

  /**
   * API-TMR-05：结束计时并生成工时记录（RUNNING|PAUSED → STOPPED）。
   * 请求携带客户端生成的完整 record（record.id 即 recordId），服务端校验通过后
   * 同一事务内写入工时记录并产生同步变更；重复提交（同 recordId）幂等返回已落库结果。
   */
  static async stopSession(sessionId: string, req: BeatStopSessionReq,
    idempotencyKey: string): Promise<BeatStopSessionData> {
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.POST, '/timer/sessions/' + sessionId + '/stop',
        JSON.stringify(req), true, { 'Idempotency-Key': idempotencyKey });
    });
    const env: BeatStopSessionEnvelope = JSON.parse(text) as BeatStopSessionEnvelope;
    if (env.code !== 0 || env.data === null) {
      throw new BeatApiError(env.code, env.message, 200, text);
    }
    return env.data;
  }
}
