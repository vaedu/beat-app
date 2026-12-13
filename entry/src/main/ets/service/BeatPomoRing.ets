/**
 * 番茄钟完成响铃（TOOL-020a）：AVPlayer 循环播放 rawfile/pomo_ring.wav，
 * 时长可配置（1~60 秒）到点自动停，期间可随时手动关闭。
 * 播放仅应用进程存活期间有效；应用退后台被挂起/被杀时由通知栏与代理提醒兜底。
 */
import { media } from '@kit.MediaKit';
import { common } from '@kit.AbilityKit';
import { resourceManager } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

const DOMAIN = 0x0001;
const TAG = 'BeatPomoRing';
const RING_FILE = 'pomo_ring.wav';

export class BeatPomoRing {
  private static ctx: common.Context | null = null;
  private static player: media.AVPlayer | null = null;
  private static stopTimerId: number = -1;
  private static playing: boolean = false;
  /** 进程级缓存的铃声文件描述符（首次响铃时打开，进程生命周期内复用） */
  private static rawFd: resourceManager.RawFileDescriptor | null = null;

  static init(ctx: common.Context): void {
    BeatPomoRing.ctx = ctx;
  }

  static isPlaying(): boolean {
    return BeatPomoRing.playing;
  }

  /** 开始响铃：循环播放铃声，seconds 秒后自动停止；已在响铃时忽略 */
  static ring(seconds: number): void {
    if (BeatPomoRing.ctx === null || BeatPomoRing.playing) {
      return;
    }
    BeatPomoRing.playing = true;
    BeatPomoRing.stopTimerId = setTimeout((): void => {
      BeatPomoRing.stop();
    }, seconds * 1000);
    BeatPomoRing.startPlayer();
  }

  /** 停止响铃（到点自动停 / 用户手动关闭） */
  static stop(): void {
    if (BeatPomoRing.stopTimerId >= 0) {
      clearTimeout(BeatPomoRing.stopTimerId);
      BeatPomoRing.stopTimerId = -1;
    }
    BeatPomoRing.playing = false;
    const player: media.AVPlayer | null = BeatPomoRing.player;
    if (player !== null) {
      BeatPomoRing.player = null;
      player.stop().catch((): void => {
        // prepared 之前 stop 报错属正常：直接释放
        player.release().catch((): void => {
        });
      });
    }
  }

  private static async ensureRawFd(): Promise<resourceManager.RawFileDescriptor | null> {
    if (BeatPomoRing.rawFd !== null) {
      return BeatPomoRing.rawFd;
    }
    const ctx: common.Context | null = BeatPomoRing.ctx;
    if (ctx === null) {
      return null;
    }
    try {
      BeatPomoRing.rawFd = await ctx.resourceManager.getRawFd(RING_FILE);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'getRawFd %{public}d %{public}s', err.code, err.message);
      return null;
    }
    return BeatPomoRing.rawFd;
  }

  private static async startPlayer(): Promise<void> {
    const rawFd: resourceManager.RawFileDescriptor | null = await BeatPomoRing.ensureRawFd();
    if (rawFd === null) {
      BeatPomoRing.playing = false;
      return;
    }
    let player: media.AVPlayer;
    try {
      player = await media.createAVPlayer();
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'createAVPlayer %{public}d %{public}s', err.code, err.message);
      BeatPomoRing.playing = false;
      return;
    }
    if (!BeatPomoRing.playing) {
      // 创建完成前已被停止（极端时序）：直接释放
      player.release().catch((): void => {
      });
      return;
    }
    BeatPomoRing.player = player;
    player.on('stateChange', (state: string, reason: media.StateChangeReason): void => {
      BeatPomoRing.onState(state, player);
    });
    player.fdSrc = { fd: rawFd.fd, offset: rawFd.offset, length: rawFd.length };
  }

  private static onState(state: string, player: media.AVPlayer): void {
    if (state === 'initialized') {
      player.prepare().catch((e: BusinessError): void => {
        hilog.warn(DOMAIN, TAG, 'prepare %{public}d %{public}s', e.code, e.message);
      });
      return;
    }
    if (state === 'prepared') {
      player.loop = true;
      player.play().catch((e: BusinessError): void => {
        hilog.warn(DOMAIN, TAG, 'play %{public}d %{public}s', e.code, e.message);
      });
      return;
    }
    if (state === 'stopped') {
      if (BeatPomoRing.player === player) {
        BeatPomoRing.player = null;
      }
      player.release().catch((): void => {
      });
    }
  }
}
