/**
 * 网络请求门禁：
 * - backgroundPaused：账号管理半模态打开期间暂停自动后台请求（云同步/计时补报/城市数据/迁移恢复等），
 *   避免旧 Token 被这些请求继续使用；
 * - epoch：账号操作代际，暂停后台请求、登录落地、清理本地登录态时递增；
 *   旧代际请求返回后一律作废，401 也不得再用旧 Refresh Token 续期或覆盖新 Token。
 */
export class BeatRequestGate {
  private static backgroundPaused: boolean = false;
  private static pauseReason: string = '';
  private static epoch: number = 0;

  static pauseBackground(reason: string = 'ACCOUNT_MANAGE'): void {
    BeatRequestGate.backgroundPaused = true;
    BeatRequestGate.pauseReason = reason;
    BeatRequestGate.epoch++;
  }

  static beginAccountSwitch(): void {
    BeatRequestGate.backgroundPaused = true;
    BeatRequestGate.pauseReason = 'ACCOUNT_SWITCHING';
    BeatRequestGate.epoch++;
  }

  static endAccountSwitch(): void {
    if (BeatRequestGate.backgroundPaused) {
      BeatRequestGate.pauseReason = 'ACCOUNT_MANAGE';
    }
  }

  static resumeBackground(): void {
    BeatRequestGate.backgroundPaused = false;
    BeatRequestGate.pauseReason = '';
  }

  static isBackgroundPaused(): boolean {
    return BeatRequestGate.backgroundPaused;
  }

  static getPauseReason(): string {
    return BeatRequestGate.pauseReason;
  }

  static currentEpoch(): number {
    return BeatRequestGate.epoch;
  }

  static nextEpoch(): void {
    BeatRequestGate.epoch++;
  }
}
