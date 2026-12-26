/**
 * 账号管理门禁协调：管理账号半模态打开期间暂停所有自动后台请求与 Token 续期，
 * 关闭后恢复并补跑云同步、计时补报与迁移恢复。
 */
import { BeatRequestGate } from '../api/BeatRequestGate';
import { BeatSync } from './BeatSync';
import { BeatTimerSync } from './BeatTimerSync';
import { BeatMigration } from './BeatMigration';

export class BeatAccountGuard {
  static pause(): void {
    BeatRequestGate.pauseBackground();
    BeatSync.pauseBackground();
  }

  static resume(): void {
    if (!BeatRequestGate.isBackgroundPaused()) {
      return;
    }
    BeatRequestGate.resumeBackground();
    BeatSync.resumeBackground();
    BeatTimerSync.flush(null).catch((e: object) => {
    });
    BeatMigration.resumeSilently();
  }
}
