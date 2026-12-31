/**
 * 认证 API 与登录态编排（接口文档 6.1）：
 * - API-AUTH-01 华为账号登录（授权码换 Token）
 * - API-AUTH-02 Refresh Token 续期（静默登录第一层）
 * - API-AUTH-03 退出当前设备
 * - API-AUTH-05 查询当前用户信息
 * - API-AUTH-06 注销账号（7 天冷静期，登录可撤销）
 * 启动恢复见 restoreOnLaunch()；Token 落 Asset Store（BeatTokenStore）。
 */
import { http } from '@kit.NetworkKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { bundleManager } from '@kit.AbilityKit';
import { BeatHttp, BeatApiError, BeatLocalErr } from './BeatHttp';
import { BeatTokenStore, BeatTokenBundle } from './BeatTokenStore';
import { BeatRequestGate } from './BeatRequestGate';
import { BeatStore } from '../data/BeatStore';
import { BeatMembershipEntitlement } from '../service/BeatMembershipEntitlement';
import {
  BeatApiDevice, BeatApiUser, BeatLoginReq, BeatLoginData, BeatLoginEnvelope,
  BeatRefreshReq, BeatRefreshData, BeatRefreshEnvelope, BeatVoidEnvelope,
  BeatUserEnvelope, BeatDeleteAccountReq
} from './BeatApiModels';

export class BeatAuthApi {
  /** 组装设备信息（deviceId 首次生成后持久化于 Asset Store） */
  static async buildDevice(): Promise<BeatApiDevice> {
    const d: BeatApiDevice = new BeatApiDevice();
    d.deviceId = await BeatTokenStore.getDeviceId();
    d.deviceName = deviceInfo.marketName.length > 0 ? deviceInfo.marketName : deviceInfo.productModel;
    d.deviceModel = deviceInfo.productModel;
    d.osVersion = deviceInfo.osFullName + ' API ' + deviceInfo.sdkApiVersion;
    try {
      const info: bundleManager.BundleInfo =
        await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      d.appVersion = info.versionName ?? '1.0.0';
    } catch (e) {
      d.appVersion = '1.1.0';
    }
    d.deviceType = 'PHONE';
    return d;
  }

  /** API-AUTH-01：华为账号登录（loginType：INTERACTIVE / SILENT） */
  static async login(loginType: string, authorizationCode: string): Promise<BeatLoginData> {
    const req: BeatLoginReq = new BeatLoginReq();
    req.loginType = loginType;
    req.authorizationCode = authorizationCode;
    req.device = await BeatAuthApi.buildDevice();
    const text: string = await BeatHttp.send(http.RequestMethod.POST, '/auth/huawei/login',
      JSON.stringify(req), false);
    const env: BeatLoginEnvelope = JSON.parse(text) as BeatLoginEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    const data: BeatLoginData = env.data;
    if (data.accessToken === undefined || data.accessToken.length === 0) {
      throw new BeatApiError(-20, '登录响应缺少 accessToken');
    }
    if (data.refreshToken === undefined || data.refreshToken.length === 0) {
      throw new BeatApiError(-21, '登录响应缺少 refreshToken');
    }
    return data;
  }

  /** API-AUTH-02：Refresh Token 续期（每次轮换，旧 Token 作废） */
  static async refresh(): Promise<BeatRefreshData> {
    if (BeatRequestGate.isBackgroundPaused() || BeatRequestGate.isAuthRequestBlocked()) {
      throw new BeatApiError(BeatLocalErr.CANCELLED, '账号管理期间暂停 Token 续期');
    }
    if (BeatStore.getInstance().hasOwnerMismatch()) {
      throw new BeatApiError(BeatLocalErr.CANCELLED, '本地数据归属不一致，暂停 Token 续期');
    }
    const epoch: number = BeatRequestGate.currentEpoch();
    const refreshToken: string = await BeatTokenStore.getRefreshToken();
    if (refreshToken.length === 0) {
      throw new BeatApiError(-22, '本地无 Refresh Token');
    }
    const req: BeatRefreshReq = new BeatRefreshReq();
    req.refreshToken = refreshToken;
    req.deviceId = await BeatTokenStore.getDeviceId();
    const text: string = await BeatHttp.send(http.RequestMethod.POST, '/auth/token/refresh',
      JSON.stringify(req), false);
    if (BeatRequestGate.currentEpoch() !== epoch || BeatRequestGate.isBackgroundPaused() ||
      BeatRequestGate.isAuthRequestBlocked()) {
      throw new BeatApiError(BeatLocalErr.CANCELLED, '账号已切换，本次续期作废');
    }
    const env: BeatRefreshEnvelope = JSON.parse(text) as BeatRefreshEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    const data: BeatRefreshData = env.data;
    if (data.accessToken === undefined || data.accessToken.length === 0) {
      throw new BeatApiError(-23, '续期响应缺少 accessToken');
    }
    return data;
  }

  /**
   * API-AUTH-05：查询当前用户信息。
   * accessToken 非空时使用独立请求头查询，不读写全局内存 Token、不参与 401 自动续期。
   */
  static async getUserInfo(accessToken: string | null = null): Promise<BeatApiUser> {
    let text: string = '';
    if (accessToken !== null) {
      text = await BeatHttp.sendWithExplicitToken(http.RequestMethod.GET, '/users/me', null, accessToken);
    } else {
      text = await BeatAuthApi.authed((): Promise<string> => {
        return BeatHttp.send(http.RequestMethod.GET, '/users/me', null, true);
      });
    }
    const env: BeatUserEnvelope = JSON.parse(text) as BeatUserEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** API-AUTH-03：退出当前设备（尽力调用，失败不阻塞本地清理） */
  static async logout(): Promise<void> {
    try {
      await BeatAuthApi.authed((): Promise<string> => {
        return BeatHttp.send(http.RequestMethod.POST, '/auth/logout', null, true);
      });
    } catch (e) {
      // 网络失败不阻塞本地退出
    }
    await BeatAuthApi.clearLocal();
  }

  /** API-AUTH-06：注销账号（立即吊销全部会话，进入 7 天冷静期） */
  static async deleteAccount(): Promise<void> {
    const req: BeatDeleteAccountReq = new BeatDeleteAccountReq();
    req.confirm = true;
    req.reason = '';
    const text: string = await BeatAuthApi.authed((): Promise<string> => {
      return BeatHttp.send(http.RequestMethod.DELETE, '/users/me', JSON.stringify(req), true);
    });
    const env: BeatVoidEnvelope = JSON.parse(text) as BeatVoidEnvelope;
    if (env.code !== 0) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    await BeatAuthApi.clearLocal();
  }

  /** 带鉴权请求：Access Token 过期（HTTP 401）时先续期再重试一次（供其他 API 模块复用） */
  static async authed(fn: () => Promise<string>): Promise<string> {
    const epoch: number = BeatRequestGate.currentEpoch();
    try {
      const text: string = await fn();
      if (BeatRequestGate.currentEpoch() !== epoch) {
        throw new BeatApiError(BeatLocalErr.CANCELLED, '账号已切换，旧请求响应作废');
      }
      return text;
    } catch (e) {
      if (BeatRequestGate.currentEpoch() !== epoch) {
        throw new BeatApiError(BeatLocalErr.CANCELLED, '账号已切换，旧请求响应作废');
      }
      const err: BeatApiError = e as BeatApiError;
      if (err.httpStatus !== 401) {
        throw err;
      }
      if (BeatRequestGate.isBackgroundPaused()) {
        throw new BeatApiError(BeatLocalErr.CANCELLED, '账号管理期间暂停 Token 续期');
      }
      const data: BeatRefreshData = await BeatAuthApi.refresh();
      if (BeatRequestGate.currentEpoch() !== epoch) {
        throw new BeatApiError(BeatLocalErr.CANCELLED, '账号已切换，本次续期作废');
      }
      await BeatTokenStore.saveTokens(data.accessToken, data.refreshToken,
        BeatRequestGate.currentAuthUserId(), BeatRequestGate.currentAuthGeneration());
      BeatTokenStore.finalizeTokenBundle().catch((e: object) => {
      });
      BeatHttp.setAccessToken(data.accessToken);
      const retryText: string = await fn();
      if (BeatRequestGate.currentEpoch() !== epoch) {
        throw new BeatApiError(BeatLocalErr.CANCELLED, '账号已切换，旧请求响应作废');
      }
      return retryText;
    }
  }

  /**
   * 解析登录账号身份：登录响应未携带 user 或 userId 缺失时，
   * 使用本次 accessToken 的独立请求头调 API-AUTH-05 补全，不修改全局内存 Token。
   */
  static async resolveLoginIdentity(data: BeatLoginData): Promise<BeatApiUser | null> {
    const existing: BeatApiUser | null = data.user;
    if (existing !== null && existing.userId !== undefined && existing.userId.length > 0) {
      return existing;
    }
    try {
      const resolved: BeatApiUser = await BeatAuthApi.getUserInfo(data.accessToken);
      data.user = resolved;
      return resolved;
    } catch (e) {
      return existing;
    }
  }

  /** 登录成功后的本地落地：Token Bundle、账号、游客归属、同步同意原子提交 */
  static async applyLogin(data: BeatLoginData): Promise<void> {
    let user: BeatApiUser | null = data.user;
    if (user === null || user.userId === undefined || user.userId.length === 0) {
      try {
        user = await BeatAuthApi.getUserInfo(data.accessToken);
        data.user = user;
      } catch (e) {
        // 保留登录响应已有信息，后续 ensureAccountInfo 重试补全
      }
    }
    const userId: string = user !== null && user.userId !== undefined ? user.userId : '';
    let nickname: string = '华为用户';
    if (user !== null && user.nickname !== null && user.nickname !== undefined &&
      user.nickname.length > 0) {
      nickname = user.nickname;
    }
    let avatarUrl: string = '';
    if (user !== null && user.avatarUrl !== null && user.avatarUrl !== undefined) {
      avatarUrl = user.avatarUrl;
    }
    const createdAt: number = user !== null && user.createdAt !== undefined
      ? user.createdAt : Date.now();
    const authGeneration: string = BeatRequestGate.generateAuthGeneration();
    const oldBundle: BeatTokenBundle | null = await BeatTokenStore.snapshotTokenBundle();
    const store: BeatStore = BeatStore.getInstance();
    let tokenSaved: boolean = false;
    BeatRequestGate.beginAccountCommit();
    try {
      BeatRequestGate.nextEpoch();
      await BeatTokenStore.saveTokens(data.accessToken, data.refreshToken, userId, authGeneration);
      tokenSaved = true;
      store.beginVersionBatch();
      try {
        await store.commitLoginAuthData(userId, nickname, avatarUrl, createdAt, data.syncConsented === true);
      } catch (e) {
        store.endVersionBatch();
        tokenSaved = false;
        await BeatTokenStore.rollbackTokenBundle(oldBundle);
        throw e as Error;
      }
      BeatHttp.setAuthSession(data.accessToken, userId, authGeneration);
      store.endVersionBatch();
      await BeatTokenStore.finalizeTokenBundle();
    } catch (e) {
      if (tokenSaved) {
        tokenSaved = false;
        await BeatTokenStore.rollbackTokenBundle(oldBundle);
      }
      throw e as Error;
    } finally {
      BeatRequestGate.endAccountCommit();
      BeatMembershipEntitlement.notifyAccountSettled();
    }
    try {
      await BeatAuthApi.ensureAccountInfo(true);
    } catch (e) {
      // 资料补全沿用原有静默失败语义
    }
  }

  /**
   * 账号信息补全（AUTH-010）：本地昵称/头像缺失或强制刷新时，
   * 通过 API-AUTH-05 拉取更新；网络失败静默忽略，保留本地缓存。
   */
  static async ensureAccountInfo(force: boolean): Promise<void> {
    const store: BeatStore = BeatStore.getInstance();
    const acc = store.account;
    if (acc === null) {
      return;
    }
    const need: boolean = force || acc.nickname.length === 0 || acc.nickname === '华为用户'
      || acc.avatarUrl.length === 0;
    if (!need) {
      return;
    }
    try {
      const user: BeatApiUser = await BeatAuthApi.getUserInfo();
      let nickname: string = '';
      if (user.nickname !== null && user.nickname !== undefined) {
        nickname = user.nickname;
      }
      let avatarUrl: string = '';
      if (user.avatarUrl !== null && user.avatarUrl !== undefined) {
        avatarUrl = user.avatarUrl;
      }
      const resolvedUserId: string = user.userId !== undefined ? user.userId : '';
      if (resolvedUserId.length > 0 || nickname.length > 0 || avatarUrl.length > 0) {
        await store.updateAccountInfo(resolvedUserId, nickname, avatarUrl);
      }
    } catch (e) {
      // 静默失败，保留本地缓存账号信息
    }
  }

  /** 清除本地登录态（Token + 账号信息，不影响游客数据） */
  static async clearLocal(): Promise<void> {
    BeatRequestGate.nextEpoch();
    BeatHttp.clearAuthSession();
    await BeatTokenStore.clearAll();
    await BeatStore.getInstance().logout();
    BeatMembershipEntitlement.notifyAccountSettled();
  }

  /**
   * 启动静默登录（第一层，AUTH-005/007）：
   * 本地有 Refresh Token 则续期恢复登录态；20004/20005 或 401 清除本地保持游客。
   * 本地账号信息缺失时通过 API-AUTH-05 补拉。
   * 返回是否恢复登录态。
   */
  static async restoreOnLaunch(): Promise<boolean> {
    const store: BeatStore = BeatStore.getInstance();
    const bundle: BeatTokenBundle | null = await BeatTokenStore.recoverOnLaunch(store.getCurrentAccountId());
    if (bundle === null || bundle.refreshToken.length === 0) {
      return false;
    }
    try {
      BeatHttp.setAuthSession(bundle.accessToken, bundle.userId, bundle.authGeneration);
      const epoch: number = BeatRequestGate.currentEpoch();
      const data: BeatRefreshData = await BeatAuthApi.refresh();
      if (BeatRequestGate.currentEpoch() !== epoch) {
        return false;
      }
      await BeatTokenStore.saveTokens(data.accessToken, data.refreshToken,
        bundle.userId, bundle.authGeneration);
      BeatTokenStore.finalizeTokenBundle().catch((e: object) => {
      });
      BeatHttp.setAccessToken(data.accessToken);
      if (!store.isLogged()) {
        // 本地账号信息缺失（如数据被部分清理）：补拉用户信息
        const user: BeatApiUser = await BeatAuthApi.getUserInfo();
        let nickname: string = '华为用户';
        if (user.nickname !== null && user.nickname !== undefined && user.nickname.length > 0) {
          nickname = user.nickname;
        }
        let avatarUrl: string = '';
        if (user.avatarUrl !== null && user.avatarUrl !== undefined) {
          avatarUrl = user.avatarUrl;
        }
        await store.loginWithAccount(user.userId, nickname, avatarUrl, user.createdAt);
        await store.adoptUnownedLegacyData(user.userId);
      } else {
        // 已登录：每次启动都从后端刷新昵称/头像，确保展示华为账号最新昵称
        await BeatAuthApi.ensureAccountInfo(true);
        // 旧版本升上来时账号 ID 可能刚补全：把原本未归属的数据/队列归属到当前已登录账号
        const acc = store.account;
        const accId: string = acc !== null ? acc.userId : '';
        if (accId.length > 0) {
          await store.adoptUnownedLegacyData(accId);
        }
      }
      return true;
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      if (err.code === 20004 || err.code === 20005 || err.httpStatus === 401) {
        await BeatAuthApi.clearLocal();
      }
      return false;
    }
  }
}
