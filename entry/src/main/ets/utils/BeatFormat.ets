/**
 * 通用格式化工具（纯函数，无状态）
 */

export class BeatFmt {
  static pad2(n: number): string {
    const v = Math.floor(Math.abs(n));
    if (v < 10) {
      return '0' + v.toString();
    }
    return v.toString();
  }

  static fmtYmd(d: Date): string {
    return d.getFullYear() + '-' + BeatFmt.pad2(d.getMonth() + 1) + '-' + BeatFmt.pad2(d.getDate());
  }

  static parseYmd(ymd: string): Date {
    const parts: string[] = ymd.split('-');
    return new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]));
  }

  static todayYmd(): string {
    return BeatFmt.fmtYmd(new Date());
  }

  static fmtClock(ts: number): string {
    const d = new Date(ts);
    return BeatFmt.pad2(d.getHours()) + ':' + BeatFmt.pad2(d.getMinutes());
  }

  /** 时长格式化为 HH:MM:SS */
  static fmtDuration(ms: number): string {
    const s = Math.floor(ms / 1000);
    return BeatFmt.pad2(Math.floor(s / 3600)) + ':' + BeatFmt.pad2(Math.floor((s % 3600) / 60)) + ':' + BeatFmt.pad2(s % 60);
  }

  /** 毫秒 → 小时 */
  static hourOf(ms: number): number {
    return ms / 3600000;
  }

  /** 金额格式化：¥12.34 */
  static money(n: number): string {
    const v = Math.round((n || 0) * 100) / 100;
    return '¥' + v.toFixed(2);
  }

  /** 小时显示：8.5h */
  static fmtHours(ms: number): string {
    return BeatFmt.hourOf(ms).toFixed(1) + 'h';
  }

  static clamp(v: number, min: number, max: number): number {
    if (v < min) {
      return min;
    }
    if (v > max) {
      return max;
    }
    return v;
  }
}
