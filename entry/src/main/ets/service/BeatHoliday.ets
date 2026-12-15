/**
 * 法定节假日服务：内置 rawfile/holidays.json（holiday-cn，国务院办公厅通知，2026 定稿 + 2027 已发布）
 * 提供：法定节假日（3x）、周末（2x，调休上班日除外）、调休补班日识别
 */
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatHolidayDay } from '../api/BeatHolidayApi';

class BeatHolidayDayRaw {
  name: string = '';
  date: string = '';
  isOffDay: boolean = false;
}

class BeatHolidayFileRaw {
  days: BeatHolidayDayRaw[] = [];
}

export class BeatHoliday {
  private static offDays: Set<string> = new Set<string>();
  private static makeupDays: Set<string> = new Set<string>();
  private static names: Map<string, string> = new Map<string, string>();
  private static inited: boolean = false;
  /** 已应用远端数据的年份（API-CFG-01 合并记录：同一年份重复应用时合并幂等，无实际变化不触发刷新） */
  private static appliedYears: Set<number> = new Set<number>();

  static async init(ctx: common.Context): Promise<void> {
    if (BeatHoliday.inited) {
      return;
    }
    try {
      const bytes: Uint8Array = await ctx.resourceManager.getRawFileContent('holidays.json');
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const raw: BeatHolidayFileRaw = JSON.parse(text) as BeatHolidayFileRaw;
      if (raw.days && raw.days.length > 0) {
        raw.days.forEach((d: BeatHolidayDayRaw) => {
          if (d.isOffDay) {
            BeatHoliday.offDays.add(d.date);
            BeatHoliday.names.set(d.date, d.name);
          } else {
            BeatHoliday.makeupDays.add(d.date);
          }
        });
      }
      BeatHoliday.inited = true;
    } catch (err) {
      // 解析失败时保持空表：节假日按无处理，仅周末规则生效
      BeatHoliday.inited = true;
    }
  }

  /** 法定节假日（休息日） */
  static isHoliday(ymd: string): boolean {
    return BeatHoliday.offDays.has(ymd);
  }

  /** 调休补班日（周末上班） */
  static isMakeupWorkday(ymd: string): boolean {
    return BeatHoliday.makeupDays.has(ymd);
  }

  static holidayName(ymd: string): string {
    const n = BeatHoliday.names.get(ymd);
    if (n !== undefined) {
      return n;
    }
    return '';
  }

  /** 周末（周六/周日，且非调休补班日） */
  static isWeekend(ymd: string): boolean {
    if (BeatHoliday.makeupDays.has(ymd)) {
      return false;
    }
    const w: number = BeatFmt.parseYmd(ymd).getDay();
    return w === 0 || w === 6;
  }

  /**
   * 应用远端某年份节假日数据（API-CFG-01，"校正/补充"语义）：
   * - type === 'HOLIDAY'：offDays 加、makeupDays 删、names 写（name 非空覆盖，空保留既有）
   * - type === 'MAKEUP_WORKDAY'：makeupDays 加、offDays 删、names 删
   * - date 须为合法 YYYY-MM-DD 且年份前缀等于请求年份，type 未知时跳过该条
   * - 后端未返回的日期不删除（内置/既有规则继续生效）
   * 返回是否发生实际变化（供调用方决定是否 bumpVersion 触发界面刷新；
   * 同一数据重复应用天然无变化，保证"合并 → 刷新 → 再合并"链路终止）
   */
  static applyRemoteYear(year: number, days: BeatHolidayDay[]): boolean {
    if (isNaN(year) || year < 1 || year > 9999 || days === null || days === undefined) {
      return false;
    }
    let changed: boolean = false;
    const yearStr: string = year.toString();
    days.forEach((d: BeatHolidayDay) => {
      if (d === null || d === undefined) {
        return;
      }
      const date: string = d.date !== null && d.date !== undefined ? d.date : '';
      const type: string = d.type !== null && d.type !== undefined ? d.type : '';
      if (!BeatHoliday.validRemoteYmd(date, yearStr)) {
        return;
      }
      if (type === 'HOLIDAY') {
        if (!BeatHoliday.offDays.has(date)) {
          BeatHoliday.offDays.add(date);
          changed = true;
        }
        if (BeatHoliday.makeupDays.delete(date)) {
          changed = true;
        }
        const name: string = d.name !== null && d.name !== undefined ? d.name : '';
        if (name.length > 0) {
          const existing: string = BeatHoliday.names.get(date) ?? '';
          if (existing !== name) {
            BeatHoliday.names.set(date, name);
            changed = true;
          }
        }
      } else if (type === 'MAKEUP_WORKDAY') {
        if (!BeatHoliday.makeupDays.has(date)) {
          BeatHoliday.makeupDays.add(date);
          changed = true;
        }
        if (BeatHoliday.offDays.delete(date)) {
          changed = true;
        }
        if (BeatHoliday.names.delete(date)) {
          changed = true;
        }
      }
      // 其余未知 type 条目跳过
    });
    BeatHoliday.appliedYears.add(year);
    return changed;
  }

  /** 合法 YYYY-MM-DD 且年份前缀等于指定年份（远端条目校验，防跨年数据污染） */
  private static validRemoteYmd(date: string, yearStr: string): boolean {
    if (date.length !== 10 || date.charAt(4) !== '-' || date.charAt(7) !== '-') {
      return false;
    }
    if (date.substring(0, 4) !== yearStr) {
      return false;
    }
    for (let i = 0; i < 10; i++) {
      if (i === 4 || i === 7) {
        continue;
      }
      const ch: string = date.charAt(i);
      if (ch < '0' || ch > '9') {
        return false;
      }
    }
    const month: number = Number(date.substring(5, 7));
    const day: number = Number(date.substring(8, 10));
    return month >= 1 && month <= 12 && day >= 1 && day <= 31;
  }
}
