/**
 * 会员积分服务：
 * - 调用 GET /api/v3/points 查询余额/冻结/可用/签到状态/连续周期/分页流水
 * - 调用 POST /api/v3/points/check-ins 每日签到
 * - 归一化后端数值/布尔/数组/分页字段（允许负数），恒返回结果不抛错，失败转 ok=false + errCode/errMsg
 * - 提供流水类型中文映射、流水展示行转换（标题/金额/时间/稳定列表键）
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BeatApiError } from '../api/BeatHttp';
import { BeatStore } from '../data/BeatStore';
import { BeatMembership } from './BeatMembership';
import { BeatMembershipEntitlement } from './BeatMembershipEntitlement';
import { MembershipStatusData } from '../api/BeatMembershipApi';
import {
  BeatPointsApi, PointsOverviewData, PointsCheckInData, PointsRecordItem, PointsRecordPage,
  PointsStoreItem, PointsRedemptionData
} from '../api/BeatPointsApi';
import {
  BeatPointsEntry, BeatPointsOverview, BeatPointsCheckInResult, BeatPointsRecord, BeatPointsPage,
  BeatAutoCheckInOutcome, BeatStoreProduct, BeatPointsStoreResult, BeatRedemptionResult
} from '../model/BeatMembership';

const TAG: string = 'BeatMembershipPoints';
const DOMAIN: number = 0x0001;
const DEFAULT_PAGE_SIZE: number = 20;

export class BeatMembershipPoints {
  /** 每次进程（App 启动）仅执行一次自动签到的守卫 */
  private static launchAttempted: boolean = false;

  /**
   * 冷启动自动签到：每次进程仅执行一次。
   * - 未登录（游客）返回 skipped，不请求积分接口；
   * - 已登录先查概览：失败 failed（errMsg 优先，否则“积分数据获取失败”）；
   *   今日已签到 already；否则调用签到：成功 done（携带结果），失败 failed（errMsg 优先）；
   * - 每次 await 后校验仍登录且账号 userId 未变化，变化则丢弃响应返回 skipped；
   * - 恒不抛错。
   */
  static async autoCheckInOnLaunch(): Promise<BeatAutoCheckInOutcome> {
    if (BeatMembershipPoints.launchAttempted) {
      return new BeatAutoCheckInOutcome('skipped', null, '');
    }
    BeatMembershipPoints.launchAttempted = true;
    try {
      const store: BeatStore = BeatStore.getInstance();
      if (!store.isLogged()) {
        hilog.info(DOMAIN, TAG, '自动签到跳过：未登录');
        return new BeatAutoCheckInOutcome('skipped', null, '');
      }
      const uid: string = store.getCurrentAccountId();
      const ov: BeatPointsOverview = await BeatMembershipPoints.fetchOverview(1, 1);
      if (!store.isLogged() || store.getCurrentAccountId() !== uid) {
        hilog.info(DOMAIN, TAG, '自动签到丢弃：查询概览期间账号变化');
        return new BeatAutoCheckInOutcome('skipped', null, '');
      }
      if (!ov.ok) {
        const msg: string = ov.errMsg.length > 0 ? ov.errMsg : '积分数据获取失败';
        hilog.warn(DOMAIN, TAG, '自动签到失败：概览查询失败 msg=%{public}s', msg);
        return new BeatAutoCheckInOutcome('failed', null, msg);
      }
      if (ov.checkedInToday) {
        hilog.info(DOMAIN, TAG, '自动签到跳过：今日已签到');
        return new BeatAutoCheckInOutcome('already', null, '');
      }
      const res: BeatPointsCheckInResult = await BeatMembershipPoints.checkIn(BeatMembership.todayYmd());
      if (!store.isLogged() || store.getCurrentAccountId() !== uid) {
        hilog.info(DOMAIN, TAG, '自动签到丢弃：签到期间账号变化');
        return new BeatAutoCheckInOutcome('skipped', null, '');
      }
      if (res.ok) {
        hilog.info(DOMAIN, TAG,
          '自动签到成功：cycleDay=%{public}d daily=%{public}d milestone=%{public}d balance=%{public}d',
          res.cycleDay, res.dailyPoints, res.milestonePoints, res.balance);
        return new BeatAutoCheckInOutcome('done', res, '');
      }
      const failMsg: string = res.errMsg.length > 0 ? res.errMsg : '签到失败，请稍后重试';
      hilog.warn(DOMAIN, TAG, '自动签到失败：签到接口失败 msg=%{public}s', failMsg);
      return new BeatAutoCheckInOutcome('failed', null, failMsg);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '自动签到异常：%{public}s', String(e));
      return new BeatAutoCheckInOutcome('failed', null, '自动签到失败，请稍后重试');
    }
  }

  /** 数值归一化：非有限数字按 0，允许负数原样保留 */
  private static numOf(v: number | null | undefined): number {
    if (typeof v === 'number' && Number.isFinite(v)) {
      return v;
    }
    return 0;
  }

  /** 字符串归一化：非字符串按空串 */
  private static strOf(v: string | null | undefined): string {
    if (typeof v === 'string') {
      return v;
    }
    return '';
  }

  private static normalizePage(rec: PointsRecordPage | null | undefined): BeatPointsPage {
    const out: BeatPointsPage = new BeatPointsPage();
    if (rec === null || rec === undefined) {
      return out;
    }
    const items: BeatPointsRecord[] = [];
    const rawItems: PointsRecordItem[] | null | undefined = rec.items;
    if (Array.isArray(rawItems)) {
      for (let i = 0; i < rawItems.length; i++) {
        const it: PointsRecordItem | null | undefined = rawItems[i];
        if (it === null || it === undefined) {
          continue;
        }
        const r: BeatPointsRecord = new BeatPointsRecord();
        r.id = BeatMembershipPoints.strOf(it.id);
        r.changeType = BeatMembershipPoints.strOf(it.changeType);
        r.pointsDelta = BeatMembershipPoints.numOf(it.pointsDelta);
        r.balanceAfter = BeatMembershipPoints.numOf(it.balanceAfter);
        r.description = BeatMembershipPoints.strOf(it.description);
        r.createdAt = BeatMembershipPoints.numOf(it.createdAt);
        items.push(r);
      }
    }
    out.items = items;
    const p: number = BeatMembershipPoints.numOf(rec.page);
    out.page = p >= 1 ? Math.floor(p) : 1;
    const s: number = BeatMembershipPoints.numOf(rec.size);
    out.size = s >= 1 ? Math.floor(s) : DEFAULT_PAGE_SIZE;
    const t: number = BeatMembershipPoints.numOf(rec.total);
    out.total = t >= 0 ? Math.floor(t) : 0;
    out.hasNext = rec.hasNext === true;
    return out;
  }

  private static normalizeOverview(data: PointsOverviewData | null | undefined): BeatPointsOverview {
    const out: BeatPointsOverview = new BeatPointsOverview();
    if (data === null || data === undefined) {
      out.ok = false;
      out.errCode = -35;
      out.errMsg = '积分数据为空';
      return out;
    }
    out.ok = true;
    out.balance = BeatMembershipPoints.numOf(data.balance);
    out.frozen = BeatMembershipPoints.numOf(data.frozen);
    out.available = BeatMembershipPoints.numOf(data.available);
    out.checkedInToday = data.checkedInToday === true;
    out.cycleDay = BeatMembershipPoints.numOf(data.cycleDay);
    out.records = BeatMembershipPoints.normalizePage(data.records);
    return out;
  }

  private static normalizeCheckIn(data: PointsCheckInData | null | undefined): BeatPointsCheckInResult {
    const out: BeatPointsCheckInResult = new BeatPointsCheckInResult();
    if (data === null || data === undefined) {
      out.ok = false;
      out.errCode = -36;
      out.errMsg = '签到结果数据为空';
      return out;
    }
    out.ok = true;
    out.checkinDate = BeatMembershipPoints.strOf(data.checkinDate);
    out.cycleDay = BeatMembershipPoints.numOf(data.cycleDay);
    out.dailyPoints = BeatMembershipPoints.numOf(data.dailyPoints);
    out.milestonePoints = BeatMembershipPoints.numOf(data.milestonePoints);
    out.totalPoints = BeatMembershipPoints.numOf(data.totalPoints);
    out.balance = BeatMembershipPoints.numOf(data.balance);
    return out;
  }

  /**
   * 归一化积分商城原始数组：
   * - 非数组视为空列表（ok=true items=[]）；
   * - 逐项忽略 null/undefined 与 productCode/name 均空项；
   * - name 为空用 productCode 兜底；
   * - pointsCost/durationDays 非有限数字按 0（durationDays 负数按 0）；
   * - skinCode 非字符串按空串；owned === true；isMembership = type === 'MEMBERSHIP_DURATION'；
   * - 未知 type 保留为普通商品。
   */
  private static normalizeStore(data: PointsStoreItem[] | null | undefined): BeatPointsStoreResult {
    const out: BeatPointsStoreResult = new BeatPointsStoreResult();
    out.ok = true;
    const items: BeatStoreProduct[] = [];
    if (!Array.isArray(data)) {
      out.items = items;
      return out;
    }
    for (let i = 0; i < data.length; i++) {
      const it: PointsStoreItem | null | undefined = data[i];
      if (it === null || it === undefined) {
        continue;
      }
      const productCode: string = BeatMembershipPoints.strOf(it.productCode);
      const rawName: string = BeatMembershipPoints.strOf(it.name);
      if (productCode.length === 0 && rawName.length === 0) {
        continue;
      }
      const name: string = rawName.length > 0 ? rawName : productCode;
      const type: string = BeatMembershipPoints.strOf(it.type);
      const durationRaw: number = BeatMembershipPoints.numOf(it.durationDays);
      const p: BeatStoreProduct = new BeatStoreProduct();
      p.productCode = productCode;
      p.name = name;
      p.type = type;
      p.pointsCost = BeatMembershipPoints.numOf(it.pointsCost);
      p.durationDays = durationRaw > 0 ? durationRaw : 0;
      p.skinCode = BeatMembershipPoints.strOf(it.skinCode);
      p.owned = it.owned === true;
      p.isMembership = type === 'MEMBERSHIP_DURATION';
      items.push(p);
    }
    out.items = items;
    return out;
  }

  private static errOf(e: Object, fallback: string): BeatApiError {
    let code: number = -1;
    let msg: string = fallback;
    if (e instanceof BeatApiError) {
      code = e.code;
      if (e.msg.length > 0) {
        msg = e.msg;
      }
    }
    return new BeatApiError(code, msg);
  }

  /** 查询积分概览与流水分页：恒返回结果，不向调用方抛错 */
  static async fetchOverview(page: number, size: number): Promise<BeatPointsOverview> {
    try {
      const data: PointsOverviewData = await BeatPointsApi.fetchPoints(page, size);
      const res: BeatPointsOverview = BeatMembershipPoints.normalizeOverview(data);
      hilog.info(DOMAIN, TAG,
        '积分查询成功：page=%{public}d balance=%{public}d frozen=%{public}d available=%{public}d cycleDay=%{public}d hasNext=%{public}s',
        page, res.balance, res.frozen, res.available, res.cycleDay, String(res.records.hasNext));
      return res;
    } catch (e) {
      const err: BeatApiError = BeatMembershipPoints.errOf(e as Object, '积分数据获取失败');
      hilog.warn(DOMAIN, TAG, '积分查询失败：page=%{public}d code=%{public}d msg=%{public}s',
        page, err.code, err.msg);
      const fail: BeatPointsOverview = new BeatPointsOverview();
      fail.ok = false;
      fail.errCode = err.code;
      fail.errMsg = err.msg;
      return fail;
    }
  }

  /** 每日签到：恒返回结果，不向调用方抛错 */
  static async checkIn(clientDate: string): Promise<BeatPointsCheckInResult> {
    try {
      const data: PointsCheckInData = await BeatPointsApi.checkIn(clientDate);
      const res: BeatPointsCheckInResult = BeatMembershipPoints.normalizeCheckIn(data);
      hilog.info(DOMAIN, TAG,
        '签到成功：cycleDay=%{public}d daily=%{public}d milestone=%{public}d total=%{public}d balance=%{public}d',
        res.cycleDay, res.dailyPoints, res.milestonePoints, res.totalPoints, res.balance);
      return res;
    } catch (e) {
      const err: BeatApiError = BeatMembershipPoints.errOf(e as Object, '签到失败，请稍后重试');
      hilog.warn(DOMAIN, TAG, '签到失败：code=%{public}d msg=%{public}s', err.code, err.msg);
      const fail: BeatPointsCheckInResult = new BeatPointsCheckInResult();
      fail.ok = false;
      fail.errCode = err.code;
      fail.errMsg = err.msg;
      return fail;
    }
  }

  /** 查询积分商城商品：恒返回结果，不向调用方抛错；非数组或全非法项返回 ok=true items=[] */
  static async fetchStore(): Promise<BeatPointsStoreResult> {
    try {
      const raw: PointsStoreItem[] = await BeatPointsApi.fetchStore();
      const res: BeatPointsStoreResult = BeatMembershipPoints.normalizeStore(raw);
      hilog.info(DOMAIN, TAG, '积分商城查询成功：count=%{public}d', res.items.length);
      return res;
    } catch (e) {
      const err: BeatApiError = BeatMembershipPoints.errOf(e as Object, '积分商城加载失败');
      hilog.warn(DOMAIN, TAG, '积分商城查询失败：code=%{public}d msg=%{public}s', err.code, err.msg);
      const fail: BeatPointsStoreResult = new BeatPointsStoreResult();
      fail.ok = false;
      fail.errCode = err.code;
      fail.errMsg = err.msg;
      return fail;
    }
  }

  /**
   * 积分兑换（API-PTS-04）：调用 POST /api/v3/points/redemptions，恒返回结果不抛错。
   * - 成功：归一化 redemptionId/balance；原始 membership 存在则用权益归一化否则 null；
   * - 失败：区分网络类错误（本地负错误码/非 BeatApiError，errMsg 固定“网络异常，请稍后重试”）
   *   与业务错误（errMsg 优先服务端 msg，空则“兑换失败，请稍后重试”），供页面决定幂等键保留/清除。
   */
  static async redeem(productCode: string, idempotencyKey: string): Promise<BeatRedemptionResult> {
    try {
      const data: PointsRedemptionData = await BeatPointsApi.redeem(productCode, idempotencyKey);
      const out: BeatRedemptionResult = new BeatRedemptionResult();
      out.ok = true;
      out.redemptionId = BeatMembershipPoints.strOf(data.redemptionId);
      out.balance = BeatMembershipPoints.numOf(data.balance);
      const rawMembership: MembershipStatusData | null | undefined = data.membership;
      if (rawMembership !== null && rawMembership !== undefined) {
        out.membership = BeatMembershipEntitlement.normalize(rawMembership);
      } else {
        out.membership = null;
      }
      hilog.info(DOMAIN, TAG,
        '积分兑换成功：productCode=%{public}s redemptionId=%{public}s balance=%{public}d',
        productCode, out.redemptionId, out.balance);
      return out;
    } catch (e) {
      let code: number = -1;
      let serverMsg: string = '';
      if (e instanceof BeatApiError) {
        code = e.code;
        serverMsg = e.msg;
      }
      const networkError: boolean = !(e instanceof BeatApiError) || code < 0;
      const fail: BeatRedemptionResult = new BeatRedemptionResult();
      fail.ok = false;
      fail.networkError = networkError;
      fail.errCode = code;
      if (networkError) {
        fail.errMsg = '网络异常，请稍后重试';
      } else {
        fail.errMsg = serverMsg.length > 0 ? serverMsg : '兑换失败，请稍后重试';
      }
      hilog.warn(DOMAIN, TAG,
        '积分兑换失败：productCode=%{public}s code=%{public}d network=%{public}s msg=%{public}s',
        productCode, code, String(networkError), fail.errMsg);
      return fail;
    }
  }

  /** 流水类型中文映射（未知类型兜底为“积分变动”） */
  static changeTypeLabel(type: string): string {
    if (type === 'CHECK_IN') {
      return '每日签到';
    }
    if (type === 'CONSECUTIVE_BONUS') {
      return '连续签到奖励';
    }
    if (type === 'PURCHASE') {
      return '购买会员赠送';
    }
    if (type === 'REFUND') {
      return '退款扣回';
    }
    if (type === 'REDEMPTION') {
      return '积分兑换';
    }
    return '积分变动';
  }

  private static pad2(n: number): string {
    return n < 10 ? '0' + n.toString() : n.toString();
  }

  /** 时间格式化：yyyy-MM-dd HH:mm；非法/<=0 返回空串 */
  private static formatTime(ts: number): string {
    if (typeof ts !== 'number' || !Number.isFinite(ts) || ts <= 0) {
      return '';
    }
    const d: Date = new Date(ts);
    if (isNaN(d.getTime())) {
      return '';
    }
    return d.getFullYear().toString() + '-' + BeatMembershipPoints.pad2(d.getMonth() + 1) + '-' +
      BeatMembershipPoints.pad2(d.getDate()) + ' ' + BeatMembershipPoints.pad2(d.getHours()) + ':' +
      BeatMembershipPoints.pad2(d.getMinutes());
  }

  /**
   * 流水记录转积分明细展示行：
   * - 标题优先 description（非空），否则 changeType 中文映射；
   * - delta = pointsDelta（保留正负）；frozen = false；
   * - 时间 yyyy-MM-dd HH:mm（非法/缺失为空串）；
   * - 列表键优先后端 id，否则 createdAt-pointsDelta-balanceAfter-page-index 组合保证跨页唯一。
   */
  static toEntries(records: BeatPointsRecord[], page: number): BeatPointsEntry[] {
    const out: BeatPointsEntry[] = [];
    if (!Array.isArray(records)) {
      return out;
    }
    for (let i = 0; i < records.length; i++) {
      const r: BeatPointsRecord | null | undefined = records[i];
      if (r === null || r === undefined) {
        continue;
      }
      const desc: string = BeatMembershipPoints.strOf(r.description);
      const title: string = desc.trim().length > 0
        ? desc : BeatMembershipPoints.changeTypeLabel(BeatMembershipPoints.strOf(r.changeType));
      const timeText: string = BeatMembershipPoints.formatTime(BeatMembershipPoints.numOf(r.createdAt));
      let key: string = BeatMembershipPoints.strOf(r.id);
      if (key.length === 0) {
        key = BeatMembershipPoints.numOf(r.createdAt).toString() + '-' +
          BeatMembershipPoints.numOf(r.pointsDelta).toString() + '-' +
          BeatMembershipPoints.numOf(r.balanceAfter).toString() + '-' + page.toString() + '-' + i.toString();
      }
      out.push(new BeatPointsEntry(key, title, timeText, BeatMembershipPoints.numOf(r.pointsDelta), false));
    }
    return out;
  }
}
