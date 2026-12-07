/**
 * 振动反馈（跟随设置开关与幅度档位；不可用时静默失败）
 * 时间型振动不支持直接调节振幅，以振动时长区分轻 / 中 / 强三档体感
 */
import { vibrator } from '@kit.SensorServiceKit';

export class BeatVibro {
  /** 幅度档位对应振动时长（毫秒）：light 轻 / mid 中 / strong 强 */
  private static durationOf(level: string): number {
    if (level === 'light') {
      return 15;
    }
    if (level === 'strong') {
      return 55;
    }
    return 32;
  }

  static buzz(on: boolean, level: string = 'mid'): void {
    if (!on) {
      return;
    }
    try {
      vibrator.startVibration(
        { type: 'time', duration: BeatVibro.durationOf(level) },
        { id: 0, usage: 'touch' }
      ).catch(() => {
        // 设备不支持振动时忽略
      });
    } catch (err) {
      // 设备不支持振动时忽略
    }
  }
}
