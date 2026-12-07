/**
 * 云同步错误码 → 用户可读提示（对照后端 ErrorCode 枚举，接口文档第 7 章）：
 * - reason：失败原因（按错误码给出明确说法，未识别码回退服务端消息）
 * - advice：修正建议（引导用户修正记录 / 到「账号 → 重试失败项」重试）
 * - summary：带错误码的概要（通知与记录卡片展示用）
 */
export class BeatSyncError {
  /** 失败原因（用户可读） */
  static reason(code: number, serverMsg: string): string {
    if (code === 50005) {
      return '金额超出合理区间';
    }
    if (code === 50004) {
      return '记录时间不合法';
    }
    if (code === 10001) {
      return '数据格式不合法';
    }
    if (code === 10002) {
      return '请求数据格式错误';
    }
    if (code === 10003) {
      return '请求缺少幂等标识';
    }
    if (code === 10004) {
      return '请求重复提交校验失败';
    }
    if (code === 10005) {
      return '单次提交数据过多';
    }
    if (code === 20001 || code === 20002 || code === 20003 || code === 20004 ||
      code === 20005 || code === 20006 || code === 20007 || code === 20008) {
      return '登录状态异常';
    }
    if (code === 30001 || code === 30002) {
      return '没有权限操作该数据';
    }
    if (code === 40001) {
      return '云端版本冲突，该数据已在其他设备修改';
    }
    if (code === 40002) {
      return '同步游标无效';
    }
    if (code === 50001 || code === 50002 || code === 50003 || code === 50006) {
      return '计时会话状态异常';
    }
    if (code === 60001) {
      return '操作过于频繁';
    }
    if (code === 90001 || code === 90002) {
      return '服务器异常';
    }
    if (code === 0) {
      return '网络连接失败';
    }
    if (serverMsg.length > 0) {
      return serverMsg;
    }
    return '同步失败';
  }

  /** 修正建议（按错误码给出可执行指引） */
  static advice(code: number): string {
    if (code === 50005) {
      return '请检查该记录的金额与时薪是否异常（过高或过低），修正后到「账号 → 重试失败项」重试';
    }
    if (code === 50004) {
      return '请检查该记录的起止时间（结束不得早于开始、单条跨度不超过 48 小时），修正后到「账号 → 重试失败项」重试';
    }
    if (code === 10001 || code === 10002 || code === 10003 || code === 10004 || code === 10005) {
      return '请将 App 升级到最新版本后到「账号 → 重试失败项」重试';
    }
    if (code === 40001) {
      return '可在「账号 → 重试失败项」按最新内容重新同步';
    }
    if (code === 20001 || code === 20002 || code === 20003 || code === 20004 ||
      code === 20005 || code === 20006 || code === 20007 || code === 20008) {
      return '请退出登录后重新登录，再到「账号 → 重试失败项」重试';
    }
    if (code === 60001) {
      return '请稍后到「账号 → 重试失败项」重试';
    }
    if (code === 0 || code === 90001 || code === 90002) {
      return '网络或服务恢复后到「账号 → 重试失败项」重试';
    }
    return '可到「账号 → 重试失败项」重试';
  }

  /** 带错误码的概要：如「金额超出合理区间（50005）」 */
  static summary(code: number, serverMsg: string): string {
    return BeatSyncError.reason(code, serverMsg) + '（' + code + '）';
  }
}
