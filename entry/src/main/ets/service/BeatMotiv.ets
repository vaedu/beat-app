/**
 * 激励词服务：本地词库 / 自定义词库 / 网络一言（hitokoto，过滤消极词）
 */
import { http } from '@kit.NetworkKit';
import { BeatSettings } from '../model/BeatModels';

class BeatHitokotoRaw {
  hitokoto: string = '';
}

export class BeatMotiv {
  static readonly MOTIV_LIST: string[] = [
    '努力不会白费，每一秒都在变现！',
    '坚持记录工时，看清自己的付出。',
    '认真工作，未来的你会感谢现在。',
    '这一段工时已经存入档案，继续保持。',
    '节奏稳定，收入自然稳定。',
    '把每一分钟的付出，都变成看得见的收入。',
    '稳步积累，离目标更近一步。',
    '今天的努力，是明天的底气。',
    '好好记录，收入心里有数。',
    '专注当下，完成好每一段工时。',
    '一点一滴积累，目标终会达成。'
  ];

  static readonly WELCOME_QUOTES: string[] = [
    '每一分钟都算数！',
    '努力的汗水都会变成收入！',
    '坚持下去，时间不会辜负你。',
    '开工，认真记录你的每一段工时。',
    '今天也要好好工作，多多赚钱！',
    '星光不负赶路人，加油！'
  ];

  static readonly NEGATIVE_WORDS: string[] = [
    '对不起', '辜负', '愧疚', '亏欠', '委屈', '悔恨', '恨', '离别', '离开', '分手', '放弃', '绝望',
    '孤独', '寂寞', '伤心', '难过', '哭泣', '泪水', '流泪', '讨厌', '失败', '痛苦', '崩溃', '后悔',
    '遗憾', '自卑', '迷茫', '消沉', '堕落', '冷漠', '深渊', '黑暗', '害怕', '失去', '不爱', '结束了',
    '不甘心', '失望'
  ];

  static isPositiveQuote(q: string): boolean {
    if (q === null || q === undefined) {
      return false;
    }
    const t: string = q.trim();
    if (t.length < 4 || t.length > 44) {
      return false;
    }
    let positive: boolean = true;
    for (let i = 0; i < BeatMotiv.NEGATIVE_WORDS.length; i++) {
      if (t.indexOf(BeatMotiv.NEGATIVE_WORDS[i]) >= 0) {
        positive = false;
        break;
      }
    }
    return positive;
  }

  static randItem(arr: string[]): string {
    if (arr.length === 0) {
      return '';
    }
    return arr[Math.floor(Math.random() * arr.length)];
  }

  static customList(customMotiv: string): string[] {
    const out: string[] = [];
    const lines: string[] = customMotiv.split('\n');
    lines.forEach((s: string) => {
      const t: string = s.trim();
      if (t.length > 0) {
        out.push(t);
      }
    });
    return out;
  }

  /** 网络一言（hitokoto），失败或含消极词时返回空串 */
  static async fetchNetworkQuote(): Promise<string> {
    try {
      const req: http.HttpRequest = http.createHttp();
      const resp: http.HttpResponse = await req.request('https://v1.hitokoto.cn/', {
        method: http.RequestMethod.GET,
        connectTimeout: 5000,
        readTimeout: 5000,
        usingCache: false,
        expectDataType: http.HttpDataType.STRING
      });
      req.destroy();
      if (resp.responseCode === 200) {
        const body: string = String(resp.result);
        const raw: BeatHitokotoRaw = JSON.parse(body) as BeatHitokotoRaw;
        if (raw.hitokoto !== undefined && BeatMotiv.isPositiveQuote(raw.hitokoto)) {
          return raw.hitokoto;
        }
      }
      return '';
    } catch (err) {
      return '';
    }
  }

  /** 按设置来源挑选激励词，网络失败自动回退本地词库 */
  static async pickMotiv(s: BeatSettings): Promise<string> {
    const custom: string[] = BeatMotiv.customList(s.customMotiv);
    if (s.motivSource === 'custom') {
      if (custom.length > 0) {
        return BeatMotiv.randItem(custom);
      }
      return BeatMotiv.randItem(BeatMotiv.MOTIV_LIST);
    }
    if (s.motivSource === 'mixed') {
      const pool: string[] = BeatMotiv.MOTIV_LIST.concat(custom);
      return BeatMotiv.randItem(pool);
    }
    if (s.motivSource === 'network') {
      const online: string = await BeatMotiv.fetchNetworkQuote();
      if (online.length > 0) {
        return online;
      }
      return BeatMotiv.randItem(BeatMotiv.MOTIV_LIST);
    }
    return BeatMotiv.randItem(BeatMotiv.MOTIV_LIST);
  }
}
