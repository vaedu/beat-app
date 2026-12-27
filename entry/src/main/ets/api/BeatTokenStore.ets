/**
 * Token 安全存储（Asset Store Kit，接口文档 2.2：Token 不得明文放 Preferences）：
 * - accessToken / refreshToken / deviceId 以系统关键资产（密文）存储
 * - deviceId 为客户端生成并持久化的 UUID（API-DEV-01 约定）
 */
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { BeatStore } from '../data/BeatStore';

const ALIAS_ACCESS: string = 'beat_access_token';
const ALIAS_REFRESH: string = 'beat_refresh_token';
const ALIAS_DEVICE: string = 'beat_device_id';

export class BeatTokenStore {
  private static encoder: util.TextEncoder = new util.TextEncoder();
  private static decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  /** 进程内缓存的设备 ID，保证登录、同步 Pull 等请求使用同一 deviceId */
  private static deviceIdCache: string = '';

  private static toBytes(s: string): Uint8Array {
    return BeatTokenStore.encoder.encodeInto(s);
  }

  private static fromBytes(b: Uint8Array): string {
    return BeatTokenStore.decoder.decodeToString(b);
  }

  /** 新增或覆盖一条关键资产（先删后增，规避 24000003 已存在冲突） */
  private static async upsert(alias: string, value: string): Promise<void> {
    const del: asset.AssetMap = new Map();
    del.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    try {
      await asset.remove(del);
    } catch (e) {
      // 24000002 不存在则忽略
    }
    const attr: asset.AssetMap = new Map();
    attr.set(asset.Tag.SECRET, BeatTokenStore.toBytes(value));
    attr.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attr.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    await asset.add(attr);
  }

  /** 查询单条资产明文，不存在或失败返回 '' */
  private static async get(alias: string): Promise<string> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const res: Array<asset.AssetMap> = await asset.query(query);
      if (res.length === 0) {
        return '';
      }
      const secret: Uint8Array = res[0].get(asset.Tag.SECRET) as Uint8Array;
      return BeatTokenStore.fromBytes(secret);
    } catch (e) {
      return '';
    }
  }

  private static async remove(alias: string): Promise<void> {
    const del: asset.AssetMap = new Map();
    del.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    try {
      await asset.remove(del);
    } catch (e) {
      // 24000002 不存在则忽略
    }
  }

  static async saveTokens(accessToken: string, refreshToken: string): Promise<void> {
    await BeatTokenStore.upsert(ALIAS_ACCESS, accessToken);
    await BeatTokenStore.upsert(ALIAS_REFRESH, refreshToken);
  }

  static async getAccessToken(): Promise<string> {
    return BeatTokenStore.get(ALIAS_ACCESS);
  }

  static async getRefreshToken(): Promise<string> {
    return BeatTokenStore.get(ALIAS_REFRESH);
  }

  /**
   * 设备唯一 ID：首次生成 UUID 后持久化。
   * 以本地数据库 kv 为主存储（Asset Store 对非敏感设备 ID 的查询/持久化不稳定，
   * 曾导致每次请求生成新 UUID，服务端 chkDevice 判定设备不属于当前用户返回 30001 无权限），
   * 同时保留内存缓存与旧 Asset Store 兼容回退。
   */
  static async getDeviceId(): Promise<string> {
    if (BeatTokenStore.deviceIdCache.length > 0) {
      return BeatTokenStore.deviceIdCache;
    }
    try {
      const kvVal: string | null = await BeatStore.getInstance().kvTextGet('beat_device_id');
      if (kvVal !== null && kvVal.length > 0) {
        BeatTokenStore.deviceIdCache = kvVal;
        return kvVal;
      }
    } catch (e) {
      // 本地库尚未初始化时继续回退
    }
    const existing: string = await BeatTokenStore.get(ALIAS_DEVICE);
    if (existing.length > 0) {
      BeatTokenStore.deviceIdCache = existing;
      try {
        await BeatStore.getInstance().kvTextSet('beat_device_id', existing);
      } catch (e) {
        // 本地库未就绪，忽略
      }
      return existing;
    }
    const id: string = util.generateRandomUUID();
    BeatTokenStore.deviceIdCache = id;
    try {
      await BeatStore.getInstance().kvTextSet('beat_device_id', id);
    } catch (e) {
      // 本地库未就绪时仍以进程缓存保证本次运行内一致
    }
    try {
      await BeatTokenStore.upsert(ALIAS_DEVICE, id);
    } catch (e) {
      // Asset Store 写入失败不影响本地库持久化的设备 ID
    }
    return id;
  }

  static async clearAll(): Promise<void> {
    await BeatTokenStore.remove(ALIAS_ACCESS);
    await BeatTokenStore.remove(ALIAS_REFRESH);
  }
}
