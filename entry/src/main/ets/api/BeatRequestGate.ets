/**
 * 网络请求门禁：
 * - backgroundPaused：账号管理半模态打开期间暂停自动后台请求（云同步/计时补报/城市数据/迁移恢复等），
 *   避免旧 Token 被这些请求继续使用；
 * - accountSwitching：beginAccountSwitch() 到 endAccountSwitch() 期间禁止所有使用全局 Token 的认证请求；
 * - accountCommitDepth：applyLogin() 核心提交期间禁止认证请求，避免账号/Token 半切换窗口；
 * - authGeneration：认证生命周期代次，登录/退出/重新登录会变化，自动续期保持不变；
 * - epoch：账号操作代际，暂停后台请求、登录落地、清理本地登录态时递增；
 *   旧代际请求返回后一律作废，401 也不得再用旧 Refresh Token 续期或覆盖新 Token。
 */
import { util } from '@kit.ArkTS';

export class BeatRequestGate {
  private static backgroundPaused: boolean = false;
  private static pauseReason: string = '';
  private static epoch: number = 0;
  private static accountSwitching: boolean = false;
  private static accountCommitDepth: number = 0;
  private static authGeneration: string = '';
  private static authUserId: string = '';

  static pauseBackground(reason: string = 'ACCOUNT_MANAGE'): void {
    BeatRequestGate.backgroundPaused = true;
    BeatRequestGate.pauseReason = reason;
    BeatRequestGate.epoch++;
  }

  static beginAccountSwitch(): void {
    BeatRequestGate.backgroundPaused = true;
    BeatRequestGate.pauseReason = 'ACCOUNT_SWITCHING';
    BeatRequestGate.accountSwitching = true;
    BeatRequestGate.epoch++;
  }

  static endAccountSwitch(): void {
    BeatRequestGate.accountSwitching = false;
    if (BeatRequestGate.backgroundPaused) {
      BeatRequestGate.pauseReason = 'ACCOUNT_MANAGE';
    }
  }

  static beginAccountCommit(): void {
    BeatRequestGate.accountCommitDepth++;
  }

  static endAccountCommit(): void {
    if (BeatRequestGate.accountCommitDepth > 0) {
      BeatRequestGate.accountCommitDepth--;
    }
  }

  static resumeBackground(): void {
    BeatRequestGate.backgroundPaused = false;
    BeatRequestGate.pauseReason = '';
    BeatRequestGate.accountSwitching = false;
    BeatRequestGate.accountCommitDepth = 0;
  }

  static isBackgroundPaused(): boolean {
    return BeatRequestGate.backgroundPaused;
  }

  static getPauseReason(): string {
    return BeatRequestGate.pauseReason;
  }

  static isAccountSwitching(): boolean {
    return BeatRequestGate.accountSwitching;
  }

  /** 所有使用全局 Token 的认证请求在切换/提交期间必须拦截 */
  static isAuthRequestBlocked(): boolean {
    return BeatRequestGate.accountSwitching || BeatRequestGate.accountCommitDepth > 0;
  }

  /** 会员查询沿用统一认证门禁 */
  static isMembershipQueryBlocked(): boolean {
    return BeatRequestGate.isAuthRequestBlocked();
  }

  static currentEpoch(): number {
    return BeatRequestGate.epoch;
  }

  static nextEpoch(): void {
    BeatRequestGate.epoch++;
  }

  static generateAuthGeneration(): string {
    return util.generateRandomUUID();
  }

  static currentAuthGeneration(): string {
    return BeatRequestGate.authGeneration;
  }

  static currentAuthUserId(): string {
    return BeatRequestGate.authUserId;
  }

  static setAuthIdentity(userId: string, authGeneration: string): void {
    BeatRequestGate.authUserId = userId;
    BeatRequestGate.authGeneration = authGeneration;
  }

  static clearAuthIdentity(): void {
    BeatRequestGate.authUserId = '';
    BeatRequestGate.authGeneration = '';
  }
}
