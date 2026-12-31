/**
 * Token 安全存储（Asset Store Kit）：
 * - accessToken / refreshToken / userId / authGeneration 作为一个完整 Bundle 存储；
 * - canonical + staging + backup 三 alias，写入后读回校验，异常/崩溃后可恢复；
 * - deviceId 为客户端生成并持久化的 UUID（API-DEV-01 约定）。
 */
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { BeatStore } from '../data/BeatStore';

const ALIAS_BUNDLE: string = 'beat_auth_bundle';
const ALIAS_STAGING: string = 'beat_auth_bundle_staging';
const ALIAS_BACKUP: string = 'beat_auth_bundle_backup';
const ALIAS_ACCESS: string = 'beat_access_token';
const ALIAS_REFRESH: string = 'beat_refresh_token';
const ALIAS_DEVICE: string = 'beat_device_id';
const NOT_FOUND_CODE: number = 24000002;

export class BeatTokenBundle {
  schemaVersion: number = 1;
  userId: string = '';
  authGeneration: string = '';
  tokenRevision: number = 0;
  accessToken: string = '';
  refreshToken: string = '';
  checksum: string = '';
}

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

  private static async getRaw(alias: string): Promise<string> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const res: Array<asset.AssetMap> = await asset.query(query);
      if (res.length === 0) {
        return '';
      }
      const secret: Uint8Array = res[0].get(asset.Tag.SECRET) as Uint8Array;
      if (secret === undefined || secret === null) {
        return '';
      }
      return BeatTokenStore.fromBytes(secret);
    } catch (e) {
      return '';
    }
  }

  private static async removeAlias(alias: string): Promise<void> {
    const del: asset.AssetMap = new Map();
    del.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    try {
      await asset.remove(del);
    } catch (e) {
      // 不存在则忽略
    }
  }

  private static async addAlias(alias: string, value: string): Promise<void> {
    const attr: asset.AssetMap = new Map();
    attr.set(asset.Tag.SECRET, BeatTokenStore.toBytes(value));
    attr.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attr.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    await asset.add(attr);
  }

  /** 已存在则 update，不存在（24000002）则 add；不先删旧值 */
  private static async updateOrAddAlias(alias: string, value: string): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, BeatTokenStore.toBytes(alias));
    const attrs: asset.AssetMap = new Map();
    attrs.set(asset.Tag.SECRET, BeatTokenStore.toBytes(value));
    try {
      await asset.update(query, attrs);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      if (err.code === NOT_FOUND_CODE) {
        await BeatTokenStore.addAlias(alias, value);
      } else {
        throw e as Error;
      }
    }
  }

  private static async get(alias: string): Promise<string> {
    return BeatTokenStore.getRaw(alias);
  }

  private static calcChecksum(b: BeatTokenBundle): string {
    const raw: string = b.schemaVersion.toString() + '|' + b.userId + '|' + b.authGeneration + '|' +
      b.tokenRevision.toString() + '|' + b.accessToken + '|' + b.refreshToken;
    let h: number = 2166136261;
    for (let i = 0; i < raw.length; i++) {
      h = h ^ raw.charCodeAt(i);
      h = Math.imul(h, 16777619);
    }
    return (h >>> 0).toString(16) + ':' + raw.length.toString();
  }

  private static serializeBundle(b: BeatTokenBundle): string {
    b.checksum = BeatTokenStore.calcChecksum(b);
    return JSON.stringify(b);
  }

  private static parseBundle(raw: string): BeatTokenBundle | null {
    if (raw.length === 0) {
      return null;
    }
    try {
      const b: BeatTokenBundle = JSON.parse(raw) as BeatTokenBundle;
      if (b === null || b === undefined || b.accessToken === undefined || b.refreshToken === undefined ||
        b.userId === undefined || b.authGeneration === undefined || b.checksum === undefined) {
        return null;
      }
      if (b.accessToken.length === 0 || b.refreshToken.length === 0) {
        return null;
      }
      const expected: string = BeatTokenStore.calcChecksum(b);
      if (expected !== b.checksum) {
        return null;
      }
      return b;
    } catch (e) {
      return null;
    }
  }

  private static makeBundle(accessToken: string, refreshToken: string, userId: string,
    authGeneration: string, tokenRevision: number): BeatTokenBundle {
    const b: BeatTokenBundle = new BeatTokenBundle();
    b.schemaVersion = 1;
    b.userId = userId;
    b.authGeneration = authGeneration;
    b.tokenRevision = tokenRevision;
    b.accessToken = accessToken;
    b.refreshToken = refreshToken;
    b.checksum = BeatTokenStore.calcChecksum(b);
    return b;
  }

  private static async readValidAlias(alias: string): Promise<BeatTokenBundle | null> {
    const raw: string = await BeatTokenStore.getRaw(alias);
    return BeatTokenStore.parseBundle(raw);
  }

  private static async readLegacyPair(userId: string): Promise<BeatTokenBundle | null> {
    const access: string = await BeatTokenStore.get(ALIAS_ACCESS);
    const refresh: string = await BeatTokenStore.get(ALIAS_REFRESH);
    if (access.length === 0 || refresh.length === 0) {
      return null;
    }
    return BeatTokenStore.makeBundle(access, refresh, userId, util.generateRandomUUID(), 1);
  }

  /** 读取当前完整 Token 对：canonical 优先，缺失时兼容旧版两个 alias（必须成对存在） */
  private static async readCurrentBundle(): Promise<BeatTokenBundle | null> {
    const raw: string = await BeatTokenStore.getRaw(ALIAS_BUNDLE);
    if (raw.length > 0) {
      return BeatTokenStore.parseBundle(raw);
    }
    let accountId: string = '';
    try {
      accountId = BeatStore.getInstance().getCurrentAccountId();
    } catch (e) {
      accountId = '';
    }
    return BeatTokenStore.readLegacyPair(accountId);
  }

  private static async writeCanonical(bundle: BeatTokenBundle): Promise<void> {
    const serialized: string = BeatTokenStore.serializeBundle(bundle);
    await BeatTokenStore.updateOrAddAlias(ALIAS_BUNDLE, serialized);
    const check: string = await BeatTokenStore.getRaw(ALIAS_BUNDLE);
    if (check !== serialized) {
      throw new Error('Token Bundle 读回校验失败');
    }
  }

  /** 写入一对 Token；失败时恢复旧完整 Bundle 或清理为无 Token，不产生混合对 */
  static async saveTokens(accessToken: string, refreshToken: string, userId: string = '',
    authGeneration: string = ''): Promise<void> {
    const old: BeatTokenBundle | null = await BeatTokenStore.readCurrentBundle();
    const effectiveUser: string = userId.length > 0 ? userId : (old !== null ? old.userId : '');
    let effectiveGen: string = authGeneration;
    if (effectiveGen.length === 0) {
      effectiveGen = old !== null && old.authGeneration.length > 0
        ? old.authGeneration : util.generateRandomUUID();
    }
    const revision: number = old !== null ? old.tokenRevision + 1 : 1;
    const next: BeatTokenBundle = BeatTokenStore.makeBundle(accessToken, refreshToken,
      effectiveUser, effectiveGen, revision);
    const nextSerialized: string = BeatTokenStore.serializeBundle(next);

    try {
      if (old !== null) {
        const oldSerialized: string = BeatTokenStore.serializeBundle(old);
        await BeatTokenStore.updateOrAddAlias(ALIAS_BACKUP, oldSerialized);
        const backupCheck: string = await BeatTokenStore.getRaw(ALIAS_BACKUP);
        if (backupCheck !== oldSerialized) {
          throw new Error('Token backup 写入校验失败');
        }
      }
      await BeatTokenStore.removeAlias(ALIAS_STAGING);
      await BeatTokenStore.addAlias(ALIAS_STAGING, nextSerialized);
      const stageCheck: string = await BeatTokenStore.getRaw(ALIAS_STAGING);
      if (stageCheck !== nextSerialized) {
        throw new Error('Token staging 写入校验失败');
      }
      await BeatTokenStore.updateOrAddAlias(ALIAS_BUNDLE, nextSerialized);
      const canonicalCheck: string = await BeatTokenStore.getRaw(ALIAS_BUNDLE);
      if (canonicalCheck !== nextSerialized) {
        throw new Error('Token Bundle canonical 写入校验失败');
      }
    } catch (e) {
      if (old !== null) {
        try {
          await BeatTokenStore.writeCanonical(old);
        } catch (restoreErr) {
          // 恢复失败时清除 canonical，避免留下半 Token
          await BeatTokenStore.removeAlias(ALIAS_BUNDLE);
        }
      } else {
        await BeatTokenStore.removeAlias(ALIAS_BUNDLE);
      }
      await BeatTokenStore.removeAlias(ALIAS_STAGING);
      throw e as Error;
    }
  }

  /** 本地账号提交完成后清理备份/暂存；失败不影响已提交 Token */
  static async finalizeTokenBundle(): Promise<void> {
    await BeatTokenStore.removeAlias(ALIAS_STAGING);
    await BeatTokenStore.removeAlias(ALIAS_BACKUP);
  }

  /** 回滚到旧 Bundle；old 为 null 表示恢复为无 Token 状态 */
  static async rollbackTokenBundle(oldBundle: BeatTokenBundle | null): Promise<void> {
    if (oldBundle === null) {
      await BeatTokenStore.clearAll();
      return;
    }
    try {
      await BeatTokenStore.writeCanonical(oldBundle);
    } catch (e) {
      await BeatTokenStore.removeAlias(ALIAS_BUNDLE);
    }
    await BeatTokenStore.removeAlias(ALIAS_STAGING);
    await BeatTokenStore.removeAlias(ALIAS_BACKUP);
  }

  static async snapshotTokenBundle(): Promise<BeatTokenBundle | null> {
    return BeatTokenStore.readCurrentBundle();
  }

  /** 启动时恢复 Token：处理 canonical 损坏、切换半提交、旧版 alias 迁移 */
  static async recoverOnLaunch(accountUserId: string): Promise<BeatTokenBundle | null> {
    const canonicalRaw: string = await BeatTokenStore.getRaw(ALIAS_BUNDLE);
    const canonical: BeatTokenBundle | null = BeatTokenStore.parseBundle(canonicalRaw);
    if (canonical !== null) {
      if (accountUserId.length > 0 && canonical.userId !== accountUserId) {
        const backup: BeatTokenBundle | null = await BeatTokenStore.readValidAlias(ALIAS_BACKUP);
        if (backup !== null && backup.userId === accountUserId) {
          await BeatTokenStore.writeCanonical(backup);
          await BeatTokenStore.removeAlias(ALIAS_STAGING);
          await BeatTokenStore.removeAlias(ALIAS_BACKUP);
          return backup;
        }
        await BeatTokenStore.clearAll();
        return null;
      }
      await BeatTokenStore.removeAlias(ALIAS_STAGING);
      await BeatTokenStore.removeAlias(ALIAS_BACKUP);
      return canonical;
    }
    if (canonicalRaw.length > 0) {
      const backup: BeatTokenBundle | null = await BeatTokenStore.readValidAlias(ALIAS_BACKUP);
      if (backup !== null && (accountUserId.length === 0 || backup.userId.length === 0 ||
        backup.userId === accountUserId)) {
        await BeatTokenStore.writeCanonical(backup);
        await BeatTokenStore.removeAlias(ALIAS_STAGING);
        await BeatTokenStore.removeAlias(ALIAS_BACKUP);
        return backup;
      }
      await BeatTokenStore.clearAll();
      return null;
    }
    const legacy: BeatTokenBundle | null = await BeatTokenStore.readLegacyPair(accountUserId);
    if (legacy !== null) {
      try {
        await BeatTokenStore.writeCanonical(legacy);
        await BeatTokenStore.removeAlias(ALIAS_ACCESS);
        await BeatTokenStore.removeAlias(ALIAS_REFRESH);
        await BeatTokenStore.removeAlias(ALIAS_STAGING);
        await BeatTokenStore.removeAlias(ALIAS_BACKUP);
        return legacy;
      } catch (e) {
        return null;
      }
    }
    await BeatTokenStore.removeAlias(ALIAS_STAGING);
    return null;
  }

  static async getAccessToken(): Promise<string> {
    const raw: string = await BeatTokenStore.getRaw(ALIAS_BUNDLE);
    if (raw.length > 0) {
      const b: BeatTokenBundle | null = BeatTokenStore.parseBundle(raw);
      return b !== null ? b.accessToken : '';
    }
    const legacy: BeatTokenBundle | null = await BeatTokenStore.readLegacyPair('');
    return legacy !== null ? legacy.accessToken : '';
  }

  static async getRefreshToken(): Promise<string> {
    const raw: string = await BeatTokenStore.getRaw(ALIAS_BUNDLE);
    if (raw.length > 0) {
      const b: BeatTokenBundle | null = BeatTokenStore.parseBundle(raw);
      return b !== null ? b.refreshToken : '';
    }
    const legacy: BeatTokenBundle | null = await BeatTokenStore.readLegacyPair('');
    return legacy !== null ? legacy.refreshToken : '';
  }

  /**
   * 设备唯一 ID：首次生成 UUID 后持久化。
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
      await BeatTokenStore.updateOrAddAlias(ALIAS_DEVICE, id);
    } catch (e) {
      // Asset Store 写入失败不影响本地库持久化的设备 ID
    }
    return id;
  }

  static async clearAll(): Promise<void> {
    await BeatTokenStore.removeAlias(ALIAS_BUNDLE);
    await BeatTokenStore.removeAlias(ALIAS_STAGING);
    await BeatTokenStore.removeAlias(ALIAS_BACKUP);
    await BeatTokenStore.removeAlias(ALIAS_ACCESS);
    await BeatTokenStore.removeAlias(ALIAS_REFRESH);
  }
}
