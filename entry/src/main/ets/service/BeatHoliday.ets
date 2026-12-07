/**
 * 法定节假日服务：内置 rawfile/holidays.json（holiday-cn，国务院办公厅通知，2026 定稿 + 2027 已发布）
 * 提供：法定节假日（3x）、周末（2x，调休上班日除外）、调休补班日识别
 */
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BeatFmt } from '../utils/BeatFormat';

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
}
