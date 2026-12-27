/**
 * 会话状态校验（需求 TMR-024 / 025 / 030）：
 * 提醒通知点击拉起本应用后立即校验会话状态；
 * 若会话已在其他设备结束/取消（服务端已无本会话），统一走 BeatTimerSync.handleRemoteEnded：
 * 定位他端结束时间、停本地计时/撤销提醒/清理本机记录与登记、多计时间持久化待决，
 * 并置位 beatSessionEnded 信号（TimerTab 重置界面并弹保存/丢弃选择）。
 * 未登录或本地会话未登记到服务端（sessionId 为空）时不做服务端校验；
 * 网络异常等无法确认的情形一律不打断本地计时。
 */
import { BeatStore } from '../data/BeatStore';
import { BeatTimerApi } from '../api/BeatTimerApi';
import { BeatRequestGate } from '../api/BeatRequestGate';
import { BeatTimerSync } from './BeatTimerSync';

export class BeatSessionVerify {
  /**
   * 校验当前本地会话是否已在其他设备结束。
   * 返回 true 表示会话已被他端结束（本地计时状态已统一清理）。
   */
  static async verifyEndedElsewhere(): Promise<boolean> {
    const store: BeatStore = BeatStore.getInstance();
    if (BeatRequestGate.isBackgroundPaused() || store.hasOwnerMismatch()) {
      return false;
    }
    const st = await store.loadTimerState();
    if (st === null) {
      return false;
    }
    if (!store.isLogged() || st.sessionId.length === 0) {
      // 游客或本地会话未登记服务端（接入 API-TMR-02 后 sessionId 非空）
      return false;
    }
    try {
      const session = await BeatTimerApi.getCurrentSession();
      if (session !== null && session.sessionId === st.sessionId) {
        return false; // 会话仍有效
      }
      // 服务端已无本会话（被他端结束/取消）：统一走他端结束流程
      // （停提醒/删本机记录/丢待补报操作/多计分段待决/清计时状态/置位信号）
      await BeatTimerSync.handleRemoteEnded('');
      return true;
    } catch (e) {
      // 网络异常等：无法确认，不打断本地计时
      return false;
    }
  }
}
