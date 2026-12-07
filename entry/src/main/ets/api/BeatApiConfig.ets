/**
 * 后端接口环境配置（唯一联调切换处）：
 * - LOCAL：本机后端 localhost:8080（注意：真机/模拟器上 localhost 指设备自身，
 *   需改为电脑局域网 IP 并保持 REMOTE 同步）
 * - REMOTE：局域网/测试服务器（当前为占位 IP，拿到真实地址后替换）
 * - PROD：生产域名（HTTPS，上线启用）
 * 切换环境只改 ENV 一行；/api/v1 前缀由 BeatHttp 统一拼接。
 */

export enum BeatEnv {
  LOCAL = 'LOCAL',
  REMOTE = 'REMOTE',
  PROD = 'PROD'
}

export class BeatApiConfig {
  /** 当前使用的后端环境：联调切换处 */
  static readonly ENV: BeatEnv = BeatEnv.PROD;

  /** AGC 应用 Client ID（与 module.json5 中 client_id metadata 保持一致） */
  static readonly CLIENT_ID: string = '6917622401841386858';

  private static readonly BASE_URLS: Record<string, string> = {
    'LOCAL': 'http://localhost:8080',
    'REMOTE': 'https://chosen-slouching-antler.ngrok-free.dev',
    'PROD': 'https://bate.vaedu.top'
  };

  static baseUrl(): string {
    const url: string | undefined = BeatApiConfig.BASE_URLS[BeatApiConfig.ENV];
    return url !== undefined ? url : 'http://localhost:8080';
  }

  static isHttps(): boolean {
    return BeatApiConfig.baseUrl().startsWith('https');
  }
}
