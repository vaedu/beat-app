/**
 * 后端接口环境配置（唯一联调切换处）：
 * - LOCAL：本机后端 localhost:8080
 * - REMOTE：调试联调路径（默认 ngrok 隧道）
 * - PROD：正式服务域名（HTTPS）
 * 安全策略：
 * - 发布版本（编译模式 release / 发布证书 / 非调试运行态 / 应用市场分发等任一信号命中）
 *   强制使用 PROD，忽略且禁止任何运行时环境覆盖；
 * - 仅调试包（debug 编译模式 + debug 证书 + debug 运行态）默认优先 REMOTE（ngrok），
 *   并保留账号管理页调试入口的 REMOTE/PROD 运行时切换。
 */
import { bundleManager, common } from '@kit.AbilityKit';
import BuildProfile from '../../../../build/default/generated/profile/default/BuildProfile';

export enum BeatEnv {
  LOCAL = 'LOCAL',
  REMOTE = 'REMOTE',
  PROD = 'PROD'
}

export class BeatApiConfig {
  /** 调试默认联调环境（ngrok 隧道地址）；发布版本会被强制覆盖为 PROD */
  static readonly ENV: BeatEnv = BeatEnv.REMOTE;

  /** AGC 应用 Client ID（与 module.json5 中 client_id metadata 保持一致） */
  static readonly CLIENT_ID: string = '6917622401841386858';

  private static readonly BASE_URLS: Record<string, string> = {
    'LOCAL': 'http://localhost:8080',
    'REMOTE': 'https://chosen-slouching-antler.ngrok-free.dev',
    'PROD': 'https://bate.vaedu.top'
  };

  /** 是否已确认为可切换环境的调试包（未初始化时按发布态保守处理） */
  private static debugBuild: boolean = false;
  private static initialized: boolean = false;

  /**
   * 初始化构建类型判定（Index 启动最早阶段调用）：
   * 同时校验编译模式、签名证书类型、运行 debug 标志与分发类型，任一为发布信号即锁定正式服。
   */
  static async init(ctx: common.Context): Promise<void> {
    let profileDebug: boolean = false;
    try {
      // 使用显式宽化变量，避免 release 构建中 BuildProfile 字面量类型导致恒等比较报错
      let profileDebugFlag: boolean = false;
      profileDebugFlag = BuildProfile.DEBUG;
      let buildModeName: string = '';
      buildModeName = BuildProfile.BUILD_MODE_NAME;
      profileDebug = profileDebugFlag && buildModeName === 'debug';
    } catch (e) {
      profileDebug = false;
    }
    let runtimeDebug: boolean = false;
    try {
      const info: bundleManager.BundleInfo = await bundleManager.getBundleInfoForSelf(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const app = info.appInfo;
      if (app !== undefined && app !== null) {
        const provisionDebug: boolean = app.appProvisionType === 'debug';
        const runtimeDebugFlag: boolean = app.debug === true;
        const dist: string = app.appDistributionType !== undefined && app.appDistributionType !== null
          ? app.appDistributionType : '';
        const releaseDist: boolean = dist === 'app_gallery' || dist === 'crowdtesting' ||
          dist === 'internaltesting' || dist === 'os_integration';
        runtimeDebug = provisionDebug && runtimeDebugFlag && !releaseDist;
      }
    } catch (e) {
      runtimeDebug = false;
    }
    BeatApiConfig.debugBuild = profileDebug && runtimeDebug;
    BeatApiConfig.initialized = true;
    if (!BeatApiConfig.debugBuild) {
      // 发布态清理历史覆盖值，强制锁定正式服务
      AppStorage.setOrCreate('beatApiEnvOverride', '');
    }
  }

  /** 是否为可切换后端环境的调试包（仅供调试入口展示与开关判定） */
  static isDebugBuild(): boolean {
    return BeatApiConfig.initialized && BeatApiConfig.debugBuild;
  }

  /** 当前生效环境：发布态恒为 PROD；调试态优先运行时覆盖，否则默认 REMOTE（ngrok） */
  static currentEnv(): BeatEnv {
    if (!BeatApiConfig.isDebugBuild()) {
      return BeatEnv.PROD;
    }
    const v: string | undefined = AppStorage.get<string>('beatApiEnvOverride');
    if (v === 'REMOTE') {
      return BeatEnv.REMOTE;
    }
    if (v === 'PROD') {
      return BeatEnv.PROD;
    }
    if (v === 'LOCAL') {
      return BeatEnv.LOCAL;
    }
    return BeatApiConfig.ENV;
  }

  /** 调试切换后端环境（仅调试包生效；发布态忽略；传 null 恢复默认 REMOTE） */
  static setEnvOverride(env: BeatEnv | null): void {
    if (!BeatApiConfig.isDebugBuild()) {
      AppStorage.setOrCreate('beatApiEnvOverride', '');
      return;
    }
    if (env === null) {
      AppStorage.setOrCreate('beatApiEnvOverride', '');
    } else {
      AppStorage.setOrCreate('beatApiEnvOverride', env);
    }
  }

  static baseUrl(): string {
    const env: BeatEnv = BeatApiConfig.currentEnv();
    const url: string | undefined = BeatApiConfig.BASE_URLS[env];
    if (url !== undefined) {
      return url;
    }
    return BeatApiConfig.BASE_URLS['PROD'];
  }

  static isHttps(): boolean {
    return BeatApiConfig.baseUrl().startsWith('https');
  }
}
