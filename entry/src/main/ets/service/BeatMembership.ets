/**
 * 会员业务服务：本地持久化会员等级、积分、签到、兑换与到期提醒
 * 规则对齐三期需求：每日签到基础 5 分（会员 6 分），第 7/15/30 天额外 10/20/30 分，
 * 每 30 天一轮；积分兑换 1 日会员 300 分、7 日会员 700 分，终身会员不可兑换。
 */
import { BeatStore } from '../data/BeatStore';
import {
  BeatMembershipData, BeatPointsEntry, BeatCheckInResult, BeatRedeemResult
} from '../model/BeatMembership';

const MEMBER_KEY: string = 'membership';
const DAY_MS: number = 24 * 60 * 60 * 1000;

export class BeatMembership {
  private static readonly store: BeatStore = BeatStore.getInstance();

  /** 先锋终身版销售截止时间（毫秒）：上架时配置，0 表示尚未配置截止时间 */
  static readonly PIONEER_SALE_END_MS: number = 0;

  static async load(): Promise<BeatMembershipData> {
    const raw: string | null = await BeatMembership.store.kvTextGet(MEMBER_KEY);
    if (raw === null || raw.length === 0) {
      return new BeatMembershipData();
    }
    try {
      const parsed: BeatMembershipData = JSON.parse(raw) as BeatMembershipData;
      return BeatMembership.normalize(parsed);
    } catch (e) {
      return new BeatMembershipData();
    }
  }

  static async save(data: BeatMembershipData): Promise<void> {
    await BeatMembership.store.kvTextSet(MEMBER_KEY, JSON.stringify(data));
    BeatMembership.store.bumpVersion();
  }

  private static normalize(parsed: BeatMembershipData): BeatMembershipData {
    const out: BeatMembershipData = new BeatMembershipData();
    if (parsed === null || parsed === undefined) {
      return out;
    }
    out.tier = parsed.tier !== undefined && parsed.tier !== null ? parsed.tier : 'none';
    out.expireAt = parsed.expireAt !== undefined && parsed.expireAt !== null ? parsed.expireAt : 0;
    out.purchaseState = parsed.purchaseState !== undefined && parsed.purchaseState !== null
      ? parsed.purchaseState : '';
    out.availablePoints = parsed.availablePoints !== undefined && parsed.availablePoints !== null
      ? parsed.availablePoints : 0;
    out.frozenPoints = parsed.frozenPoints !== undefined && parsed.frozenPoints !== null
      ? parsed.frozenPoints : 0;
    out.streakDays = parsed.streakDays !== undefined && parsed.streakDays !== null
      ? parsed.streakDays : 0;
    out.lastCheckInYmd = parsed.lastCheckInYmd !== undefined && parsed.lastCheckInYmd !== null
      ? parsed.lastCheckInYmd : '';
    out.remind7 = parsed.remind7 !== undefined && parsed.remind7 !== null ? parsed.remind7 : true;
    out.remind3 = parsed.remind3 !== undefined && parsed.remind3 !== null ? parsed.remind3 : true;
    out.remind1 = parsed.remind1 !== undefined && parsed.remind1 !== null ? parsed.remind1 : true;
    out.history = parsed.history !== undefined && parsed.history !== null ? parsed.history : [];
    return out;
  }

  static isPioneerSaleActive(): boolean {
    return BeatMembership.PIONEER_SALE_END_MS === 0 || Date.now() < BeatMembership.PIONEER_SALE_END_MS;
  }

  /** 先锋终身版活动剩余时长文案（未配置截止时间时仅展示活动说明） */
  static pioneerDesc(): string {
    if (BeatMembership.PIONEER_SALE_END_MS <= 0) {
      return '限时30天 · 一次买断永久有效';
    }
    const left: number = BeatMembership.PIONEER_SALE_END_MS - Date.now();
    if (left <= 0) {
      return '活动已结束';
    }
    const totalHours: number = Math.floor(left / (60 * 60 * 1000));
    const days: number = Math.floor(totalHours / 24);
    const hours: number = totalHours % 24;
    return '剩余 ' + days.toString() + ' 天 ' + BeatMembership.pad2(hours) +
      ' 小时 · 一次买断永久有效';
  }

  static isLifetimeTier(tier: string): boolean {
    return tier === 'lifetime' || tier === 'pioneer';
  }

  static isVipActive(data: BeatMembershipData): boolean {
    if (BeatMembership.isLifetimeTier(data.tier)) {
      return true;
    }
    return data.tier !== 'none' && data.expireAt > Date.now();
  }

  static tierLabel(data: BeatMembershipData, logged: boolean): string {
    if (!logged) {
      return '未开通';
    }
    if (BeatMembership.isLifetimeTier(data.tier)) {
      return '终身会员';
    }
    if (data.tier !== 'none' && data.expireAt > Date.now()) {
      return data.tier === 'annual' ? '年度会员' : '月度会员';
    }
    return '未开通';
  }

  static pad2(n: number): string {
    return n < 10 ? '0' + n.toString() : n.toString();
  }

  static ymdOf(ts: number): string {
    const d: Date = new Date(ts);
    return d.getFullYear().toString() + '-' + BeatMembership.pad2(d.getMonth() + 1) + '-' +
      BeatMembership.pad2(d.getDate());
  }

  static todayYmd(): string {
    return BeatMembership.ymdOf(Date.now());
  }

  static nowText(): string {
    const d: Date = new Date();
    return BeatMembership.ymdOf(d.getTime()) + ' ' + BeatMembership.pad2(d.getHours()) + ':' +
      BeatMembership.pad2(d.getMinutes());
  }

  static checkedInToday(data: BeatMembershipData): boolean {
    return data.lastCheckInYmd === BeatMembership.todayYmd();
  }

  static async checkIn(data: BeatMembershipData, isVip: boolean): Promise<BeatCheckInResult> {
    const res: BeatCheckInResult = new BeatCheckInResult();
    const today: string = BeatMembership.todayYmd();
    if (data.lastCheckInYmd === today) {
      res.already = true;
      res.message = '今日已签到，明天继续保持连续记录';
      return res;
    }
    const yesterday: string = BeatMembership.ymdOf(Date.now() - DAY_MS);
    let streak: number = data.lastCheckInYmd === yesterday ? data.streakDays : 0;
    if (streak >= 30) {
      streak = 0;
    }
    streak += 1;
    const base: number = isVip ? 6 : 5;
    let bonus: number = 0;
    if (streak === 7) {
      bonus = 10;
    } else if (streak === 15) {
      bonus = 20;
    } else if (streak === 30) {
      bonus = 30;
    }
    const total: number = base + bonus;
    data.streakDays = streak;
    data.lastCheckInYmd = today;
    data.availablePoints += total;
    const nowText: string = BeatMembership.nowText();
    const stamp: number = Date.now();
    data.history.unshift(new BeatPointsEntry('ci-' + stamp.toString(), '每日签到', nowText, base, false));
    if (bonus > 0) {
      data.history.unshift(new BeatPointsEntry('cb-' + stamp.toString(),
        '连续签到第' + streak.toString() + '天奖励', nowText, bonus, false));
    }
    await BeatMembership.save(data);
    res.ok = true;
    res.reward = total;
    res.message = bonus > 0
      ? '签到成功，获得 ' + total.toString() + ' 积分（含连续签到奖励 +' + bonus.toString() + '）'
      : '签到成功，获得 ' + total.toString() + ' 积分';
    return res;
  }

  static async redeem(data: BeatMembershipData, days: number, cost: number): Promise<BeatRedeemResult> {
    const res: BeatRedeemResult = new BeatRedeemResult();
    if (BeatMembership.isLifetimeTier(data.tier)) {
      res.message = '终身会员不可兑换会员时长';
      return res;
    }
    if (data.availablePoints < cost) {
      res.message = '可用积分不足，还差 ' + (cost - data.availablePoints).toString() + ' 积分';
      return res;
    }
    const now: number = Date.now();
    const wasActive: boolean = data.tier !== 'none' && data.expireAt > now;
    data.availablePoints -= cost;
    const base: number = wasActive ? data.expireAt : now;
    data.expireAt = base + days * DAY_MS;
    if (!wasActive) {
      data.tier = 'monthly';
    }
    data.history.unshift(new BeatPointsEntry('rd-' + now.toString(),
      '兑换' + days.toString() + '天会员', BeatMembership.nowText(), -cost, false));
    await BeatMembership.save(data);
    res.ok = true;
    res.message = '已兑换 ' + days.toString() + '天会员，消耗 ' + cost.toString() + ' 积分';
    return res;
  }
}
