/**
 * 意见反馈附件上传（接口文档 API-FBK-01）：
 * - POST /api/v2/feedback/attachments，multipart/form-data（feedbackId + file）
 * - 需登录（Bearer Access Token），不受云同步同意约束
 * - 客户端预校验：仅 jpg / jpeg / png，单文件 ≤ 2 MB，并校验文件头魔数
 * - 返回附件访问 url，供反馈邮件正文引用
 */
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatApiConfig } from './BeatApiConfig';
import { BeatHttp, BeatApiError, BeatLocalErr, BeatAuthContext } from './BeatHttp';
import { BeatFeedbackAttachmentData, BeatFeedbackAttachmentEnvelope, BeatFeedbackSubmitReq,
  BeatFeedbackSubmitData, BeatFeedbackSubmitEnvelope } from './BeatApiModels';

const TAG: string = 'BeatFeedbackApi';
const DOMAIN: number = 0x0001;

/** 本地校验失败码（与后端 70101 对齐，便于统一文案） */
const ATTACHMENT_INVALID: number = 70101;

export class BeatFeedbackApi {
  /** 单个附件上限 2 MB（接口文档建议） */
  static readonly MAX_FILE_BYTES: number = 2 * 1024 * 1024;

  /**
   * 提交反馈（API-FBK-02），由服务端发送邮件。
   * content 由前端按约定组装（正文/回复邮箱/附件链接/署名），不含类型、编号与主题。
   * 网络失败重试时须沿用同一 feedbackId。
   */
  static async submit(feedbackId: string, type: string, content: string): Promise<BeatFeedbackSubmitData> {
    const req: BeatFeedbackSubmitReq = new BeatFeedbackSubmitReq();
    req.feedbackId = feedbackId;
    req.type = type;
    req.content = content;
    const text: string = await BeatHttp.send(http.RequestMethod.POST, '/feedback',
      JSON.stringify(req), true, null, '/api/v2');
    const env: BeatFeedbackSubmitEnvelope = JSON.parse(text) as BeatFeedbackSubmitEnvelope;
    if (env.code !== 0 || env.data === null || env.data === undefined) {
      throw new BeatApiError(env.code, env.message, 200);
    }
    return env.data;
  }

  /** 允许的图片扩展名 */
  static isAllowedName(fileName: string): boolean {
    const lower: string = fileName.toLowerCase();
    return lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.png');
  }

  /** 根据文件名返回 MIME；不支持返回空串 */
  static mimeOf(fileName: string): string {
    const lower: string = fileName.toLowerCase();
    if (lower.endsWith('.png')) {
      return 'image/png';
    }
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    return '';
  }

  /**
   * 上传单个反馈附件，返回附件访问 url。
   * 失败抛 BeatApiError（code 70101 为类型/大小/内容不合规）。
   */
  static async uploadAttachment(feedbackId: string, filePath: string, fileName: string,
    fileSize: number): Promise<BeatFeedbackAttachmentData> {
    const mime: string = BeatFeedbackApi.mimeOf(fileName);
    if (mime.length === 0) {
      throw new BeatApiError(ATTACHMENT_INVALID, '仅支持 jpg、jpeg、png 格式的图片');
    }
    if (fileSize <= 0) {
      throw new BeatApiError(ATTACHMENT_INVALID, '图片读取失败，请重新选择');
    }
    if (fileSize > BeatFeedbackApi.MAX_FILE_BYTES) {
      throw new BeatApiError(ATTACHMENT_INVALID, '图片大小不能超过 2 MB');
    }
    const magicMime: string = BeatFeedbackApi.probeImageMime(filePath);
    if (magicMime.length === 0) {
      throw new BeatApiError(ATTACHMENT_INVALID, '图片内容不合法，仅支持 jpg、jpeg、png');
    }
    const bytes: ArrayBuffer = BeatFeedbackApi.readBytes(filePath, fileSize);
    if (bytes.byteLength === 0) {
      throw new BeatApiError(ATTACHMENT_INVALID, '图片读取失败，请重新选择');
    }
    const boundary: string = '----BeatFormBoundary' + Date.now().toString() + Math.floor(Math.random() * 100000);
    const head: string = '--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="feedbackId"\r\n\r\n' + feedbackId + '\r\n' +
      '--' + boundary + '\r\n' +
      'Content-Disposition: form-data; name="file"; filename="' + fileName + '"\r\n' +
      'Content-Type: ' + mime + '\r\n\r\n';
    const tail: string = '\r\n--' + boundary + '--\r\n';
    const encoder: util.TextEncoder = new util.TextEncoder();
    const headBytes: Uint8Array = encoder.encodeInto(head);
    const tailBytes: Uint8Array = encoder.encodeInto(tail);
    const body: Uint8Array = new Uint8Array(headBytes.length + bytes.byteLength + tailBytes.length);
    body.set(headBytes, 0);
    body.set(new Uint8Array(bytes), headBytes.length);
    body.set(tailBytes, headBytes.length + bytes.byteLength);

    const authCtx: BeatAuthContext = BeatHttp.beginAuthenticatedRequest();
    const headers: Record<string, string> = {
      'Content-Type': 'multipart/form-data; boundary=' + boundary,
      'X-App-Version': BeatHttp.appVersion()
    };
    const auth: Record<string, string> = BeatHttp.authHeadersFor(authCtx);
    const authKeys: string[] = Object.keys(auth);
    authKeys.forEach((k: string) => {
      headers[k] = auth[k];
    });
    const url: string = BeatApiConfig.baseUrl() + '/api/v2/feedback/attachments';
    hilog.info(DOMAIN, TAG, '上传反馈附件：%{public}s（%{public}d 字节，%{public}s）', url, fileSize, mime);
    const client: http.HttpRequest = http.createHttp();
    try {
      const opts: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: body.buffer,
        connectTimeout: 15000,
        readTimeout: 30000,
        expectDataType: http.HttpDataType.STRING
      };
      const resp: http.HttpResponse = await client.request(url, opts);
      BeatHttp.validateAuthenticatedRequest(authCtx);
      const status: number = resp.responseCode;
      const text: string = typeof resp.result === 'string' ? resp.result : String(resp.result);
      hilog.info(DOMAIN, TAG, '上传反馈附件响应：%{public}d → %{public}s', status, text);
      if (status < 200 || status >= 300) {
        throw BeatFeedbackApi.toError(text, status);
      }
      const env: BeatFeedbackAttachmentEnvelope = JSON.parse(text) as BeatFeedbackAttachmentEnvelope;
      if (env.code !== 0 || env.data === null || env.data === undefined) {
        throw new BeatApiError(env.code, env.message, status);
      }
      if (env.data.url === undefined || env.data.url.length === 0) {
        throw new BeatApiError(BeatLocalErr.HTTP_FAIL, '上传成功但未返回附件地址', status);
      }
      return env.data;
    } catch (e) {
      if (e instanceof BeatApiError) {
        throw e;
      }
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, '上传反馈附件网络异常：err.code=%{public}d msg=%{public}s', err.code, err.message);
      throw new BeatApiError(BeatLocalErr.NETWORK, '网络异常：' + err.code + ' ' + err.message);
    } finally {
      client.destroy();
    }
  }

  /** 读取文件前 8 字节判定真实图片类型；非 jpg/jpeg/png 返回空串 */
  static probeImageMime(filePath: string): string {
    const file: fs.File = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    try {
      const buf: ArrayBuffer = new ArrayBuffer(8);
      const len: number = fs.readSync(file.fd, buf);
      if (len < 3) {
        return '';
      }
      const head: Uint8Array = new Uint8Array(buf, 0, len);
      if (head[0] === 0xFF && head[1] === 0xD8 && head[2] === 0xFF) {
        return 'image/jpeg';
      }
      if (len >= 8 && head[0] === 0x89 && head[1] === 0x50 && head[2] === 0x4E && head[3] === 0x47 &&
        head[4] === 0x0D && head[5] === 0x0A && head[6] === 0x1A && head[7] === 0x0A) {
        return 'image/png';
      }
      return '';
    } finally {
      fs.closeSync(file);
    }
  }

  /** 读取整个文件为 ArrayBuffer */
  private static readBytes(filePath: string, fileSize: number): ArrayBuffer {
    const file: fs.File = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    try {
      const buf: ArrayBuffer = new ArrayBuffer(fileSize);
      const readLen: number = fs.readSync(file.fd, buf);
      if (readLen !== fileSize) {
        return buf.slice(0, readLen);
      }
      return buf;
    } finally {
      fs.closeSync(file);
    }
  }

  /** 非 2xx 响应转 BeatApiError（尽力读取业务错误码） */
  private static toError(text: string, status: number): BeatApiError {
    try {
      const env: BeatFeedbackAttachmentEnvelope = JSON.parse(text) as BeatFeedbackAttachmentEnvelope;
      if (env.code !== undefined && env.code !== null) {
        return new BeatApiError(env.code, env.message ?? '上传失败', status, text);
      }
    } catch (e) {
      // 响应体非 JSON，走通用错误
    }
    return new BeatApiError(BeatLocalErr.HTTP_FAIL, '上传失败（HTTP ' + status + '）', status, text);
  }
}
