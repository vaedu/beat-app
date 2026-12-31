/**
 * 账号管理门禁协调：管理账号半模态打开期间暂停所有自动后台请求与 Token 续期，
 * 关闭后恢复并补跑云同步、计时补报与迁移恢复。
 */
import { BeatRequestGate } from '../api/BeatRequestGate';
import { BeatHttp } from '../api/BeatHttp';
import { BeatSync } from './BeatSync';
import { BeatTimerSync } from './BeatTimerSync';
import { BeatMigration } from './BeatMigration';
import { BeatMembershipEntitlement } from './BeatMembershipEntitlement';

export class BeatAccountGuard {
  static pause(): void {
    BeatRequestGate.pauseBackground('ACCOUNT_MANAGE');
    BeatSync.pauseBackground();
  }

  /** 切换账号开始：暂停所有后台/同步请求与续期，取消在途 HTTP，并等待同步轮退出 */
  static async beginAccountSwitch(): Promise<void> {
    BeatRequestGate.beginAccountSwitch();
    BeatSync.pauseBackground();
    BeatHttp.cancelAllInFlight();
    await BeatSync.cancelInFlightForSwitch();
  }

  /** 切换授权/登录阶段结束：保持账号管理暂停态，等待用户选择或关闭半模态 */
  static endAccountSwitch(): void {
    BeatRequestGate.endAccountSwitch();
    BeatMembershipEntitlement.notifyAccountSettled();
  }

  static resume(): void {
    if (!BeatRequestGate.isBackgroundPaused()) {
      BeatRequestGate.resumeBackground();
      BeatMembershipEntitlement.notifyAccountSettled();
      return;
    }
    BeatRequestGate.resumeBackground();
    BeatSync.resumeBackground();
    BeatTimerSync.flush(null).catch((e: object) => {
    });
    BeatMigration.resumeSilently();
    BeatMembershipEntitlement.notifyAccountSettled();
  }
}
