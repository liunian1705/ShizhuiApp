/**
 * 本地处理记录存储（Preferences）
 * 记录是「人在回路」的数据资产，导出 CSV 时按指南 7.5 / 9.6 的字段输出。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DecisionRecord, RecordStats, ReasonCount, PieceStat } from '../model/Records';
import { VETO_REASONS } from '../model/Candidate';

const STORE_NAME: string = 'shizhui_records';
const KEY: string = 'records';

export class RecordStore {
  private static getStore(ctx: common.Context): preferences.Preferences {
    return preferences.getPreferencesSync(ctx, { name: STORE_NAME });
  }

  static list(ctx: common.Context): DecisionRecord[] {
    try {
      const store: preferences.Preferences = RecordStore.getStore(ctx);
      const raw: string = store.getSync(KEY, '[]') as string;
      return JSON.parse(raw) as DecisionRecord[];
    } catch (e) {
      return [];
    }
  }

  static add(ctx: common.Context, record: DecisionRecord): void {
    try {
      const list: DecisionRecord[] = RecordStore.list(ctx);
      list.unshift(record);
      const store: preferences.Preferences = RecordStore.getStore(ctx);
      store.putSync(KEY, JSON.stringify(list));
      store.flush().catch(() => {
      });
    } catch (e) {
      // 记录失败不影响页面
    }
  }

  static clear(ctx: common.Context): void {
    try {
      const store: preferences.Preferences = RecordStore.getStore(ctx);
      store.putSync(KEY, '[]');
      store.flush().catch(() => {
      });
    } catch (e) {
    }
  }

  static stats(ctx: common.Context): RecordStats {
    const list: DecisionRecord[] = RecordStore.list(ctx);
    const today: string = RecordStore.dateKey(new Date());
    let accept: number = 0;
    let veto: number = 0;
    let todayCount: number = 0;
    for (let i = 0; i < list.length; i++) {
      if (list[i].action === 'ACCEPT') {
        accept++;
      } else if (list[i].action === 'VETO') {
        veto++;
      }
      if (list[i].time.startsWith(today)) {
        todayCount++;
      }
    }
    return { total: list.length, accept: accept, veto: veto, today: todayCount };
  }

  /** 否决理由分布：固定四条理由，没出现的计 0 */
  static reasonStats(ctx: common.Context): ReasonCount[] {
    const list: DecisionRecord[] = RecordStore.list(ctx);
    const result: ReasonCount[] = [];
    for (let i = 0; i < VETO_REASONS.length; i++) {
      result.push({ reason: VETO_REASONS[i], count: 0 });
    }
    for (let i = 0; i < list.length; i++) {
      if (list[i].action !== 'VETO') {
        continue;
      }
      for (let j = 0; j < result.length; j++) {
        if (result[j].reason === list[i].reason) {
          result[j].count++;
          break;
        }
      }
    }
    return result;
  }

  /** 按碎片汇总：每片多少条记录、最近一次处理时间（列表按时间倒序） */
  static pieceStats(ctx: common.Context): PieceStat[] {
    const list: DecisionRecord[] = RecordStore.list(ctx);
    const result: PieceStat[] = [];
    for (let i = 0; i < list.length; i++) {
      let found: number = -1;
      for (let j = 0; j < result.length; j++) {
        if (result[j].piece_id === list[i].piece_id) {
          found = j;
          break;
        }
      }
      if (found >= 0) {
        result[found].total++;
      } else {
        result.push({ piece_id: list[i].piece_id, total: 1, lastTime: list[i].time });
      }
    }
    return result;
  }

  static dateKey(d: Date): string {
    const y: string = d.getFullYear().toString();
    const m: string = (d.getMonth() + 1).toString().padStart(2, '0');
    const day: string = d.getDate().toString().padStart(2, '0');
    return `${y}-${m}-${day}`;
  }

  static now(): string {
    const d: Date = new Date();
    const hh: string = d.getHours().toString().padStart(2, '0');
    const mm: string = d.getMinutes().toString().padStart(2, '0');
    const ss: string = d.getSeconds().toString().padStart(2, '0');
    return `${RecordStore.dateKey(d)} ${hh}:${mm}:${ss}`;
  }
}
