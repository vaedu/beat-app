/**
 * 统一 HTTP 层：
 * - URL = BeatApiConfig.baseUrl() + apiPrefix + path（apiPrefix 默认 '/api/v1'，/api/v2 接口显式传入）
 * - 统一请求头：Content-Type / X-App-Version / Authorization Bearer
 * - 2xx 返回响应体文本，由上层按各自 Envelope 解析
 * - 非 2xx 解析统一包装提取业务错误码；网络异常归一为 BeatApiError（code < 0）
 * - Access Token 仅存内存，由 BeatAuthApi 从 Asset Store 加载 / 续期后注入
 */
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatApiConfig } from './BeatApiConfig';
import { BeatRequestGate } from './BeatRequestGate';

const TAG: string = 'BeatHttp';
const DOMAIN: number = 0x0001;

/** 本地错误码（业务错误码 >= 0，来自后端第 7 章错误码表） */
export class BeatLocalErr {
  static readonly NETWORK: number = -1;
  static readonly HTTP_FAIL: number = -2;
  static readonly CANCELLED: number = -3;
  static readonly USER_CANCEL: number = -100;
  static readonly NOT_LOGGED_IN: number = -101;
  static readonly APP_NOT_AUTHORIZED: number = -102;
  static readonly ACCOUNT_KIT_NETWORK: number = -103;
  static readonly ACCOUNT_KIT_FAIL: number = -104;
}

/** 可取消请求句柄：持有进行中的 HttpRequest，cancel() 主动 destroy 中止请求 */
export class BeatHttpCancel {
  cancelled: boolean = false;
  private client: http.HttpRequest | null = null;

  attach(c: http.HttpRequest): void {
    this.client = c;
  }

  detach(): void {
    this.client = null;
  }

  cancel(): void {
    this.cancelled = true;
    const c: http.HttpRequest | null = this.client;
    this.client = null;
    if (c !== null) {
      try {
        c.destroy();
      } catch (e) {
        // 请求已结束，忽略
      }
    }
  }
}

/** 原始响应（非 2xx 不抛错，保留状态码/响应体/Retry-After 供调用方按 body.code 判定） */
export class BeatHttpRawResp {
  status: number = 0;
  text: string = '';
  retryAfterSec: number = 0;
}

/** 统一错误对象：code >= 0 为后端业务错误码，< 0 为本地错误 */
export class BeatApiError extends Error {
  code: number = -1;
  msg: string = '';
  httpStatus: number = 0;
  /** 非 2xx 响应体原文（50001 冲突等需要读取 data.currentSession 的场景） */
  body: string = '';

  constructor(code: number, msg: string, httpStatus: number = 0, body: string = '') {
    super(msg);
    this.name = 'BeatApiError';
    this.code = code;
    this.msg = msg;
    this.httpStatus = httpStatus;
    this.body = body;
  }
}

/** 错误提示文案（接口文档第 7 章常用码 + 本地错误） */
export class BeatApiErrMsg {
  static of(e: BeatApiError): string {
    if (e.code === 10001) {
      return '请求参数错误';
    }
    if (e.code === 20006) {
      return '华为授权校验失败，请重新登录';
    }
    if (e.code === 20008) {
      return '账号已冻结';
    }
    if (e.code === 20009) {
      return '未同意云同步，请先开启云同步';
    }
    if (e.code === 30002) {
      return '云端没有这条记录';
    }
    if (e.code === 60001) {
      return '请求过于频繁，请稍后再试';
    }
    if (e.code === 70101) {
      return '反馈附件类型/大小不合规';
    }
    if (e.code === 90002) {
      return '反馈邮件服务暂不可用，请稍后重试';
    }
    if (e.code === BeatLocalErr.NETWORK) {
      return '网络异常，请检查网络或后端地址';
    }
    if (e.code === BeatLocalErr.USER_CANCEL) {
      return '已取消授权';
    }
    if (e.code === BeatLocalErr.NOT_LOGGED_IN) {
      return '未登录华为账号，请先在系统登录';
    }
    if (e.code === BeatLocalErr.APP_NOT_AUTHORIZED) {
      return '应用未获得华为账号授权';
    }
    if (e.msg.length > 0) {
      return e.msg;
    }
    return '请求失败（' + e.code + '）';
  }
}

/** 非业务响应解析用的最小包装 */
class BeatHttpRespEnvelope {
  code: number = -1;
  message: string = '';
}

/** 认证请求上下文快照：发起时捕获，响应返回时校验 */
export class BeatAuthContext {
  userId: string = '';
  epoch: number = 0;
  authGeneration: string = '';
  accessToken: string = '';
}

export class BeatHttp {
  private static accessToken: string = '';
  /** 在途请求登记：账号切换时统一取消，避免旧账号请求与新登录并发 */
  private static activeClients: http.HttpRequest[] = [];

  private static registerClient(client: http.HttpRequest): void {
    if (BeatHttp.activeClients.indexOf(client) < 0) {
      BeatHttp.activeClients.push(client);
    }
  }

  private static unregisterClient(client: http.HttpRequest): void {
    const next: http.HttpRequest[] = [];
    BeatHttp.activeClients.forEach((c: http.HttpRequest) => {
      if (c !== client) {
        next.push(c);
      }
    });
    BeatHttp.activeClients = next;
  }

  static cancelAllInFlight(): void {
    const list: http.HttpRequest[] = BeatHttp.activeClients;
    BeatHttp.activeClients = [];
    list.forEach((c: http.HttpRequest) => {
      try {
        c.destroy();
      } catch (e) {
        // 请求已结束，忽略
      }
    });
  }

  static setAccessToken(token: string): void {
    BeatHttp.accessToken = token;
  }

  /** 完整设置认证会话：Token、userId、authGeneration 同步落地 */
  static setAuthSession(token: string, userId: string, authGeneration: string): void {
    BeatHttp.accessToken = token;
    BeatRequestGate.setAuthIdentity(userId, authGeneration);
  }

  static clearAccessToken(): void {
    BeatHttp.accessToken = '';
  }

  static clearAuthSession(): void {
    BeatHttp.accessToken = '';
    BeatRequestGate.clearAuthIdentity();
  }

  static setIdentityOnly(userId: string, authGeneration: string): void {
    BeatRequestGate.setAuthIdentity(userId, authGeneration);
  }

  /** 内部临时切换 Token 时的快照（保留兼容，不再用于登录身份解析） */
  static snapshotAccessToken(): string {
    return BeatHttp.accessToken;
  }

  /** 当前是否持有 Access Token（登录态判定，不暴露 Token 明文） */
  static hasAccessToken(): boolean {
    return BeatHttp.accessToken.length > 0;
  }

  /** 认证请求上下文：门禁关闭时拒绝发起 */
  static beginAuthenticatedRequest(): BeatAuthContext {
    if (BeatRequestGate.isAuthRequestBlocked()) {
      throw new BeatApiError(BeatLocalErr.CANCELLED, '账号切换/提交中，认证请求已拦截');
    }
    const ctx: BeatAuthContext = new BeatAuthContext();
    ctx.userId = BeatRequestGate.currentAuthUserId();
    ctx.epoch = BeatRequestGate.currentEpoch();
    ctx.authGeneration = BeatRequestGate.currentAuthGeneration();
    ctx.accessToken = BeatHttp.accessToken;
    return ctx;
  }

  static authHeadersFor(ctx: BeatAuthContext): Record<string, string> {
    const headers: Record<string, string> = {};
    if (ctx.accessToken.length > 0) {
      headers['Authorization'] = 'Bearer ' + ctx.accessToken;
    }
    return headers;
  }

  static validateAuthenticatedRequest(ctx: BeatAuthContext): void {
    if (BeatRequestGate.isAuthRequestBlocked() ||
      BeatRequestGate.currentEpoch() !== ctx.epoch ||
      BeatRequestGate.currentAuthGeneration() !== ctx.authGeneration ||
      BeatRequestGate.currentAuthUserId() !== ctx.userId) {
      throw new BeatApiError(BeatLocalErr.CANCELLED, '账号已切换，认证请求响应作废');
    }
  }

  /** 认证请求头（供 multipart 上传等独立请求复用；受统一门禁保护） */
  static authHeaders(): Record<string, string> {
    const ctx: BeatAuthContext = BeatHttp.beginAuthenticatedRequest();
    return BeatHttp.authHeadersFor(ctx);
  }

  /** 应用版本请求头值（与统一请求头保持一致） */
  static appVersion(): string {
    return '1.1.0';
  }

  /**
   * 发起请求，返回响应体文本。
   * 失败统一抛 BeatApiError（含后端业务错误码或本地错误码）。
   * extraHeaders：附加请求头（如 Idempotency-Key），覆盖同名默认头。
   * apiPrefix：API 前缀，默认 '/api/v1'（既有调用零破坏）；传 '/api/v2' 时
   * URL = baseUrl + '/api/v2' + path。
   */
  static async send(method: http.RequestMethod, path: string, body: string | null,
    needAuth: boolean, extraHeaders: Record<string, string> | null = null,
    apiPrefix: string = '/api/v1', explicitToken: string | null = null): Promise<string> {
    const headers: Record<string, string> = {
      'Content-Type': 'application/json; charset=utf-8',
      'X-App-Version': '1.1.0'
    };
    let authCtx: BeatAuthContext | null = null;
    if (explicitToken !== null) {
      if (explicitToken.length > 0) {
        headers['Authorization'] = 'Bearer ' + explicitToken;
      }
    } else if (needAuth) {
      authCtx = BeatHttp.beginAuthenticatedRequest();
      if (authCtx.accessToken.length > 0) {
        headers['Authorization'] = 'Bearer ' + authCtx.accessToken;
      }
    }
    if (extraHeaders !== null) {
      const keys: string[] = Object.keys(extraHeaders);
      keys.forEach((k: string) => {
        headers[k] = extraHeaders[k];
      });
    }
    const url: string = BeatApiConfig.baseUrl() + apiPrefix + path;
    hilog.info(DOMAIN, TAG, 'HTTP 请求：%{public}s %{public}s（body %{public}d 字符，auth=%{public}s）',
      String(method), url, body === null ? 0 : body.length, String(needAuth));
    if (body !== null && body.length > 0) {
      const bodyHead: string = body.length > 1500
        ? body.substring(0, 1500) + '…(共 ' + body.length + ' 字符)' : body;
      hilog.info(DOMAIN, TAG, 'HTTP 请求体：%{public}s', bodyHead);
    }
    const client: http.HttpRequest = http.createHttp();
    BeatHttp.registerClient(client);
    try {
      const opts: http.HttpRequestOptions = {
        method: method,
        header: headers,
        extraData: body === null ? undefined : body,
        connectTimeout: 10000,
        readTimeout: 15000,
        expectDataType: http.HttpDataType.STRING
      };
      const resp: http.HttpResponse = await client.request(url, opts);
      if (authCtx !== null) {
        BeatHttp.validateAuthenticatedRequest(authCtx);
      }
      const status: number = resp.responseCode;
      let text: string = '';
      if (typeof resp.result === 'string') {
        text = resp.result;
      } else {
        text = String(resp.result);
      }
      const textHead: string = text.length > 800
        ? text.substring(0, 800) + '…(共 ' + text.length + ' 字符)' : text;
      hilog.info(DOMAIN, TAG, 'HTTP 响应：%{public}s → %{public}d（%{public}d 字符）：%{public}s',
        url, status, text.length, textHead);
      if (status < 200 || status >= 300) {
        const errHead: string = text.length > 1500 ? text.substring(0, 1500) : text;
        hilog.warn(DOMAIN, TAG, 'HTTP 非 2xx：%{public}s → %{public}d，响应体：%{public}s',
          url, status, errHead);
        throw BeatHttp.toApiError(text, status);
      }
      return text;
    } catch (e) {
      if (e instanceof BeatApiError) {
        throw e;
      }
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'HTTP 网络异常：%{public}s err.code=%{public}d msg=%{public}s',
        url, err.code, err.message);
      throw new BeatApiError(BeatLocalErr.NETWORK, '网络异常：' + err.code + ' ' + err.message);
    } finally {
      BeatHttp.unregisterClient(client);
      client.destroy();
    }
  }

  /** 显式 Token 请求：不读写全局认证状态，不参与 401 自动续期 */
  static async sendWithExplicitToken(method: http.RequestMethod, path: string, body: string | null,
    accessToken: string, extraHeaders: Record<string, string> | null = null,
    apiPrefix: string = '/api/v1'): Promise<string> {
    return BeatHttp.send(method, path, body, false, extraHeaders, apiPrefix, accessToken);
  }

  /**
   * 原始 GET 请求（用于需要读取响应头/自定义超时/可取消的公开接口）：
   * - 非 2xx 不抛错，返回 status + 响应体文本 + Retry-After 秒数，由调用方先读 body.code；
   * - 网络异常仍抛 BeatApiError(NETWORK)；
   * - cancel 非空时登记 HttpRequest，调用方 cancel() 可中止请求（此时抛 BeatApiError(CANCELLED)）。
   */
  static async sendRaw(method: http.RequestMethod, path: string, needAuth: boolean,
    apiPrefix: string, connectTimeout: number, readTimeout: number,
    cancel: BeatHttpCancel | null): Promise<BeatHttpRawResp> {
    const headers: Record<string, string> = {
      'Content-Type': 'application/json; charset=utf-8',
      'X-App-Version': '1.1.0'
    };
    let authCtx: BeatAuthContext | null = null;
    if (needAuth) {
      authCtx = BeatHttp.beginAuthenticatedRequest();
      if (authCtx.accessToken.length > 0) {
        headers['Authorization'] = 'Bearer ' + authCtx.accessToken;
      }
    }
    const url: string = BeatApiConfig.baseUrl() + apiPrefix + path;
    hilog.info(DOMAIN, TAG, 'HTTP 原始请求：%{public}s %{public}s', String(method), url);
    const client: http.HttpRequest = http.createHttp();
    BeatHttp.registerClient(client);
    if (cancel !== null) {
      cancel.attach(client);
    }
    try {
      const opts: http.HttpRequestOptions = {
        method: method,
        header: headers,
        connectTimeout: connectTimeout,
        readTimeout: readTimeout,
        expectDataType: http.HttpDataType.STRING
      };
      const resp: http.HttpResponse = await client.request(url, opts);
      if (authCtx !== null) {
        BeatHttp.validateAuthenticatedRequest(authCtx);
      }
      const out: BeatHttpRawResp = new BeatHttpRawResp();
      out.status = resp.responseCode;
      out.text = typeof resp.result === 'string' ? resp.result : String(resp.result);
      out.retryAfterSec = BeatHttp.retryAfterOf(resp.header);
      hilog.info(DOMAIN, TAG, 'HTTP 原始响应：%{public}s → %{public}d', url, out.status);
      return out;
    } catch (e) {
      if (e instanceof BeatApiError) {
        throw e;
      }
      if (cancel !== null && cancel.cancelled) {
        throw new BeatApiError(BeatLocalErr.CANCELLED, '请求已取消');
      }
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'HTTP 原始请求网络异常：%{public}s err.code=%{public}d msg=%{public}s',
        url, err.code, err.message);
      throw new BeatApiError(BeatLocalErr.NETWORK, '网络异常：' + err.code + ' ' + err.message);
    } finally {
      BeatHttp.unregisterClient(client);
      if (cancel !== null) {
        cancel.detach();
      }
      client.destroy();
    }
  }

  /** 从响应头读取 Retry-After（秒）；缺失/非数字返回 0（键名大小写不敏感） */
  private static retryAfterOf(header: Object): number {
    try {
      const h: Record<string, string> = header as Record<string, string>;
      const keys: string[] = Object.keys(h);
      for (let i = 0; i < keys.length; i++) {
        if (keys[i].toLowerCase() === 'retry-after') {
          return BeatHttp.parseLeadingInt(h[keys[i]]);
        }
      }
    } catch (e) {
      // 头解析失败按缺失处理
    }
    return 0;
  }

  /** 取字符串开头的连续数字（"60" / "60s" → 60；无数字返回 0） */
  private static parseLeadingInt(v: string): number {
    let digits: string = '';
    for (let i = 0; i < v.length; i++) {
      const ch: string = v.charAt(i);
      if (ch >= '0' && ch <= '9') {
        digits = digits + ch;
      } else {
        break;
      }
    }
    if (digits.length === 0) {
      return 0;
    }
    return Number(digits);
  }

  /** 非业务响应 -> BeatApiError（尽力提取业务错误码，保留响应体原文） */
  private static toApiError(text: string, status: number): BeatApiError {
    try {
      const env: BeatHttpRespEnvelope = JSON.parse(text) as BeatHttpRespEnvelope;
      if (env.code !== undefined && env.code !== null) {
        return new BeatApiError(env.code, env.message ?? '请求失败', status, text);
      }
    } catch (e) {
      // 响应体非 JSON，走通用错误
    }
    return new BeatApiError(BeatLocalErr.HTTP_FAIL, '请求失败（HTTP ' + status + '）', status, text);
  }
}
