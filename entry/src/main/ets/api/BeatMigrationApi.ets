/**
 * 游客数据迁移 API（接口文档 6.3）：
 * - API-MIG-01　POST /migrations　　　　　　　　创建迁移任务（幂等：Idempotency-Key 客户端生成并持久化）
 * - API-MIG-02　POST /migrations/{migrationId}/batches　分批提交游客数据（batchNo 从 1 递增、≤200 条/批；
 *   同一 batchNo 重复提交幂等返回上次结果，幂等键由 migrationId+batchNo 确定性派生，重试沿用）
 * - API-MIG-03　GET  /migrations/{migrationId} 查询迁移进度（应用重启/回前台恢复）
 * - API-MIG-04　POST /migrations/{migrationId}/commit　 完成迁移确认（核对 expectedCounts/总时长/总金额；
 *   通过 → COMPLETED 返回 syncCursor；不一致 → FAILED 说明 mismatches，重复 commit 幂等）
 */
import { http } from '@kit.NetworkKit';
import { BeatHttp, BeatApiError } from './BeatHttp';
import { BeatAuthApi } from './BeatAuthApi';
import {
  BeatMigrationCreateReq, BeatMigrationTask, BeatMigrationTaskEnvelope,
  BeatMigrationBatchReq, BeatMigrationBatchData, BeatMigrationBatchEnvelope,
  BeatMigrationCommitReq, BeatMigrationCommitData, BeatMigrationCommitEnvelope
} from './BeatApiModels';

export class BeatMigrationApi {
  /** API-MIG-01：创建迁移任务（同 migrationId 重复创建返回同一任务；40003 已存在其他未完成任务） */
  static async create(req: BeatMigrationCreateReq, idempotencyKey: string): Promise<BeatMigrationTask> {
    const headers: Record<string, string> = { 'Idempotency-Key': idempotencyKey };
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.POST, '/migrations', JSON.stringify(req), true, headers);
    });
    const env: BeatMigrationTaskEnvelope = JSON.parse(text) as BeatMigrationTaskEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 201);
    }
    return env.data;
  }

  /**
   * API-MIG-02：分批提交游客数据（40005 任务不存在；40003 任务状态/批号非法；
   * 10001 逐条校验失败在 rejected 中返回）。幂等键 = migrationId:batch:N（确定性派生，
   * 同一批次离线/失败重试沿用同一值，无需额外持久化）。
   */
  static async submitBatch(migrationId: string, req: BeatMigrationBatchReq): Promise<BeatMigrationBatchData> {
    const path: string = '/migrations/' + encodeURIComponent(migrationId) + '/batches';
    const headers: Record<string, string> = {
      'Idempotency-Key': migrationId + ':batch:' + req.batchNo
    };
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.POST, path, JSON.stringify(req), true, headers);
    });
    const env: BeatMigrationBatchEnvelope = JSON.parse(text) as BeatMigrationBatchEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** API-MIG-03：查询迁移进度（40005 任务不存在/已过期；lastBatchNo 为已成功处理的最大连续批号） */
  static async get(migrationId: string): Promise<BeatMigrationTask> {
    const path: string = '/migrations/' + encodeURIComponent(migrationId);
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.GET, path, null, true);
    });
    const env: BeatMigrationTaskEnvelope = JSON.parse(text) as BeatMigrationTaskEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /**
   * API-MIG-04：完成迁移确认（40005 任务不存在；40003 状态非法；40004 迁移校验不通过）。
   * 通过 → status=COMPLETED（含 serverCounts/syncCursor）；不一致 → status=FAILED（mismatches）。
   * 幂等键 = migrationId:commit（重复 commit 幂等，确定性派生无需持久化）。
   */
  static async commit(migrationId: string, req: BeatMigrationCommitReq): Promise<BeatMigrationCommitData> {
    const path: string = '/migrations/' + encodeURIComponent(migrationId) + '/commit';
    const headers: Record<string, string> = { 'Idempotency-Key': migrationId + ':commit' };
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.POST, path, JSON.stringify(req), true, headers);
    });
    const env: BeatMigrationCommitEnvelope = JSON.parse(text) as BeatMigrationCommitEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }
}
