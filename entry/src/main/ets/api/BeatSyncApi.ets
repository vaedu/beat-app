/**
 * 云同步 API（接口文档 6.4）：
 * - API-SYNC-03　GET    /sync/status　 查询同步状态/对账
 * - API-SYNC-04　GET    /sync/consent　查询云同步同意状态
 * - API-SYNC-05　PUT    /sync/consent　开启/撤回云同步同意
 * - API-SYNC-01　POST   /sync/push　　 上传本地变更（幂等：Idempotency-Key = body.requestId）
 * - API-SYNC-02　GET    /sync/pull　　 拉取云端增量变更（cursor 为空从头拉取，hasMore 翻页）
 * - API-SYNC-06　DELETE /sync/data　　 关闭云同步并清除云端业务数据（不受同意校验限制）
 * Push 新建/编辑/删除工时记录与设置；Pull 按 cursor 拉取他设备及本设备产生的云端变更。
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';
import { BeatAuthApi } from './BeatAuthApi';
import { BeatTokenStore } from './BeatTokenStore';
import {
  BeatSyncConsent, BeatSyncConsentReq, BeatSyncConsentEnvelope,
  BeatSyncStatus, BeatSyncStatusEnvelope,
  BeatSyncClearReq, BeatSyncClearData, BeatSyncClearEnvelope,
  BeatSyncPushReq, BeatSyncPushData, BeatSyncPushEnvelope,
  BeatSyncPullData, BeatSyncPullEnvelope
} from './BeatApiModels';

export class BeatSyncApi {
  /** API-SYNC-04：查询云同步同意状态（不受同意校验限制） */
  static async getConsent(): Promise<BeatSyncConsent> {
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.GET, '/sync/consent', null, true);
    });
    const env: BeatSyncConsentEnvelope = JSON.parse(text) as BeatSyncConsentEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** API-SYNC-05：开启（consented=true 需带服务端当前政策版本）/ 撤回云同步同意 */
  static async putConsent(consented: boolean, policyVersion: string): Promise<BeatSyncConsent> {
    const req: BeatSyncConsentReq = new BeatSyncConsentReq();
    req.consented = consented;
    req.policyVersion = policyVersion;
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.PUT, '/sync/consent', JSON.stringify(req), true);
    });
    const env: BeatSyncConsentEnvelope = JSON.parse(text) as BeatSyncConsentEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** API-SYNC-03：查询同步状态/对账（服务端游标、云端各类数据数量、是否存在活动计时会话） */
  static async getStatus(): Promise<BeatSyncStatus> {
    const deviceId: string = await BeatTokenStore.getDeviceId();
    const path: string = '/sync/status?deviceId=' + encodeURIComponent(deviceId);
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.GET, path, null, true);
    });
    const env: BeatSyncStatusEnvelope = JSON.parse(text) as BeatSyncStatusEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** API-SYNC-06：关闭云同步并清除云端业务数据（撤回同意 + 物理删除，二次确认后调用；幂等） */
  static async clearData(): Promise<BeatSyncClearData> {
    const req: BeatSyncClearReq = new BeatSyncClearReq();
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.DELETE, '/sync/data', JSON.stringify(req), true);
    });
    const env: BeatSyncClearEnvelope = JSON.parse(text) as BeatSyncClearEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** API-SYNC-01：Push 上传本地变更；网络层失败/业务错误统一抛 BeatApiError */
  static async push(req: BeatSyncPushReq): Promise<BeatSyncPushData> {
    const headers: Record<string, string> = { 'Idempotency-Key': req.requestId };
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.POST, '/sync/push', JSON.stringify(req), true, headers);
    });
    const env: BeatSyncPushEnvelope = JSON.parse(text) as BeatSyncPushEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /**
   * API-SYNC-02：Pull 拉取云端增量变更（cursor 为空串表示首次从头拉取）。
   * 40002（游标无效）、20009（未同意云同步）等业务错误统一抛 BeatApiError。
   */
  static async pull(cursor: string, limit: number): Promise<BeatSyncPullData> {
    const deviceId: string = await BeatTokenStore.getDeviceId();
    let path: string = '/sync/pull?deviceId=' + encodeURIComponent(deviceId) +
      '&limit=' + limit;
    // 约定：首次/全量拉取（游标为 '0' 或空）不传 cursor 参数，避免服务端将 '0' 视为非法游标/无权限
    if (cursor.length > 0 && cursor !== '0') {
      path += '&cursor=' + encodeURIComponent(cursor);
    }
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.GET, path, null, true);
    });
    const env: BeatSyncPullEnvelope = JSON.parse(text) as BeatSyncPullEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }
}
