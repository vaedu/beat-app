/**
 * 计薪引擎（对齐需求 5 计薪规则与 HTML 原型 splitEarn/rateFor 逻辑）
 * - 法定模式：节假日 3x / 周末 2x / 加班 1.5x
 * - 自定义模式：三档费率支持 "37.5"（直接单价）或 "1.5X"（基础时薪×倍数）
 * - 每日加班阈值（默认 8h）内为正常时段，超出部分按加班费率
 */
import { BeatSettings, BeatSplitEarn } from '../model/BeatModels';
import { BeatHoliday } from './BeatHoliday';
import { BeatFmt } from '../utils/BeatFormat';

export class BeatPayCalc {
  /** 解析费率输入：末尾 x/X/* 识别为倍数，纯数字为直接单价；非法返回 0 */
  static parseRateInput(raw: string, base: number): number {
    const s: string = raw.trim();
    if (s.length === 0) {
      return 0;
    }
    const m: RegExpMatchArray | null = s.match(/^([0-9]+(?:\.[0-9]+)?)\s*[xX*]?$/);
    if (m === null || m.length < 2) {
      return 0;
    }
    const val: number = Number(m[1]);
    if (isNaN(val) || val <= 0) {
      return 0;
    }
    if (/[xX*]$/.test(s)) {
      return base * val;
    }
    return val;
  }

  static customRateOf(raw: string, base: number): number {
    const r: number = BeatPayCalc.parseRateInput(raw, base);
    if (r > 0) {
      return r;
    }
    return base;
  }

  /** 当前时段适用时薪（元/小时） */
  static rateFor(s: BeatSettings, ymd: string, existingH: number): number {
    if (s.rateMode === 'custom') {
      if (BeatHoliday.isHoliday(ymd)) {
        return BeatPayCalc.customRateOf(s.customHoliday, s.baseRate);
      }
      if (BeatHoliday.isWeekend(ymd)) {
        return BeatPayCalc.customRateOf(s.customRest, s.baseRate);
      }
      if (existingH >= s.overtimeThreshold) {
        return BeatPayCalc.customRateOf(s.customOvertime, s.baseRate);
      }
      return s.baseRate;
    }
    if (BeatHoliday.isHoliday(ymd)) {
      return s.baseRate * 3;
    }
    if (BeatHoliday.isWeekend(ymd)) {
      return s.baseRate * 2;
    }
    if (existingH >= s.overtimeThreshold) {
      return s.baseRate * 1.5;
    }
    return s.baseRate;
  }

  /**
   * 分段计薪：normalH（阈值内）与 otH（超出阈值）分别按不同费率
   * ymd：记录归属日；existingH：当日已有工时（小时）；durMs：本段时长（毫秒）
   */
  static splitEarn(s: BeatSettings, ymd: string, existingH: number, durMs: number): BeatSplitEarn {
    const out: BeatSplitEarn = new BeatSplitEarn();
    const h: number = BeatFmt.hourOf(durMs);
    const th: number = s.overtimeThreshold;
    let normalH: number = 0;
    let otH: number = 0;
    if (existingH >= th) {
      otH = h;
    } else if (existingH + h <= th) {
      normalH = h;
    } else {
      normalH = th - existingH;
      otH = h - normalH;
    }
    const normalRate: number = BeatPayCalc.rateFor(s, ymd, existingH);
    let otRate: number = 0;
    if (BeatHoliday.isHoliday(ymd) || BeatHoliday.isWeekend(ymd)) {
      otRate = normalRate;
    } else if (s.rateMode === 'legal') {
      otRate = s.baseRate * 1.5;
    } else {
      otRate = BeatPayCalc.customRateOf(s.customOvertime, s.baseRate);
    }
    const normalEarn: number = normalH * normalRate;
    const otEarn: number = otH * otRate;
    out.normalH = normalH;
    out.otH = otH;
    out.normalRate = normalRate;
    out.otRate = otRate;
    out.totalEarn = normalEarn + otEarn;
    return out;
  }
}
