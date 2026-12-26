/**
 * 华为账号授权（Account Kit 统一认证服务 @hms.core.authentication）：
 * - 交互式：forceAuthorization=true，未登录/未授权时拉起系统登录/授权页（AUTH-001 交互式）
 * - 静默：forceAuthorization=false，不拉起页面，失败按错误码返回（AUTH-001 SILENT）
 * - 授权请求携带 scopes=['openid','profile']（profile = 头像+昵称，AUTH-010），
 *   后端凭授权码可换取 UnionID 与头像昵称；仅 profile 需在授权页由用户确认
 * 仅获取一次性 Authorization Code，提交后端换取 Beat 计薪自有 Token；
 * 授权码一次性、用后即焚，失败（含超时）必须重新授权，不得重试（接口文档 6.1）。
 */
import { authentication } from '@kit.AccountKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { BeatApiError, BeatLocalErr } from './BeatHttp';

/** Account Kit 错误码（@hms.core.authentication） */
export class BeatAuthKitErr {
  static readonly NOT_LOGGED_IN: number = 1001502001;
  static readonly APP_NOT_AUTHORIZED: number = 1001502002;
  static readonly NETWORK: number = 1001502005;
  static readonly USER_CANCEL: number = 1001502012;
}

export class BeatHuaweiAuth {
  /**
   * 取消应用当前的华为账号授权（切换账号前调用）：
   * 已授权状态下直接发起授权请求会被系统静默返回缓存授权码、不拉起页面；
   * 先取消授权再以 forceAuthorization=true 请求授权，才会重新拉起系统授权页。
   * 未授权/未登录等失败场景无需中断，继续执行后续授权流程。
   */
  static async cancelAuthorization(ctx: common.UIAbilityContext): Promise<void> {
    const provider: authentication.HuaweiIDProvider = new authentication.HuaweiIDProvider();
    const req: authentication.CancelAuthorizationRequest = provider.createCancelAuthorizationRequest();
    req.state = util.generateRandomUUID();
    const controller: authentication.AuthenticationController =
      new authentication.AuthenticationController(ctx);
    try {
      const resp: authentication.AuthenticationResponse = await controller.executeRequest(req);
      const cancelResp: authentication.CancelAuthorizationResponse =
        resp as authentication.CancelAuthorizationResponse;
      const reqState: string = req.state ?? '';
      const respState: string = cancelResp.state ?? '';
      if (reqState.length > 0 && respState.length > 0 && reqState !== respState) {
        return;
      }
    } catch (e) {
      // 未授权/未登录等场景无需取消授权，继续走授权流程
    }
  }

  /**
    * 获取华为账号授权码（携带 profile scope，使后端可换取头像昵称）。
    * 失败抛 BeatApiError（code 用 BeatLocalErr / Account Kit 归一码）。
    */
  static async fetchAuthorizationCode(ctx: common.UIAbilityContext, forceLogin: boolean): Promise<string> {
    const provider: authentication.HuaweiIDProvider = new authentication.HuaweiIDProvider();
    const req: authentication.AuthorizationWithHuaweiIDRequest =
      provider.createAuthorizationWithHuaweiIDRequest();
    req.forceAuthorization = forceLogin;
    req.state = util.generateRandomUUID();
    req.scopes = ['openid', 'profile'];
    req.permissions = ['serviceauthcode'];
    const controller: authentication.AuthenticationController =
      new authentication.AuthenticationController(ctx);
    try {
      const resp: authentication.AuthenticationResponse = await controller.executeRequest(req);
      const authResp: authentication.AuthorizationWithHuaweiIDResponse =
        resp as authentication.AuthorizationWithHuaweiIDResponse;
      const reqState: string = req.state ?? '';
      const respState: string = authResp.state ?? '';
      if (reqState !== respState) {
        throw new BeatApiError(BeatLocalErr.ACCOUNT_KIT_FAIL, '授权 state 校验失败，请重试');
      }
      const cred: authentication.AuthorizationWithHuaweiIDCredential | undefined = authResp.data;
      if (cred === undefined || cred === null) {
        throw new BeatApiError(BeatLocalErr.ACCOUNT_KIT_FAIL, '未获取到华为账号凭据');
      }
      const code: string = cred.authorizationCode ?? '';
      if (code.length === 0) {
        throw new BeatApiError(BeatLocalErr.ACCOUNT_KIT_FAIL, '未获取到授权码');
      }
      return code;
    } catch (e) {
      if (e instanceof BeatApiError) {
        throw e;
      }
      const err: BusinessError = e as BusinessError;
      if (err.code === BeatAuthKitErr.USER_CANCEL) {
        throw new BeatApiError(BeatLocalErr.USER_CANCEL, '用户取消了授权');
      }
      if (err.code === BeatAuthKitErr.NOT_LOGGED_IN) {
        throw new BeatApiError(BeatLocalErr.NOT_LOGGED_IN, '未登录华为账号');
      }
      if (err.code === BeatAuthKitErr.APP_NOT_AUTHORIZED) {
        throw new BeatApiError(BeatLocalErr.APP_NOT_AUTHORIZED, '应用未获得华为账号授权');
      }
      if (err.code === BeatAuthKitErr.NETWORK) {
        throw new BeatApiError(BeatLocalErr.ACCOUNT_KIT_NETWORK, '华为账号服务网络异常');
      }
      throw new BeatApiError(BeatLocalErr.ACCOUNT_KIT_FAIL,
        '华为账号登录失败：' + err.code + ' ' + err.message);
    }
  }
}
