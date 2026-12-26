/**
 * 网络请求门禁：
 * - backgroundPaused：账号管理半模态打开期间暂停自动后台请求（云同步/计时补报/城市数据/迁移恢复等），
 *   避免旧 Token 被这些请求继续使用；
 * - epoch：账号操作代际，暂停后台请求、登录落地、清理本地登录态时递增；
 *   旧代际请求返回后一律作废，401 也不得再用旧 Refresh Token 续期或覆盖新 Token。
 */
export class BeatRequestGate {
  private static backgroundPaused: boolean = false;
  private static epoch: number = 0;

  static pauseBackground(): void {
    BeatRequestGate.backgroundPaused = true;
    BeatRequestGate.epoch++;
  }

  static resumeBackground(): void {
    BeatRequestGate.backgroundPaused = false;
  }

  static isBackgroundPaused(): boolean {
    return BeatRequestGate.backgroundPaused;
  }

  static currentEpoch(): number {
    return BeatRequestGate.epoch;
  }

  static nextEpoch(): void {
    BeatRequestGate.epoch++;
  }
}
