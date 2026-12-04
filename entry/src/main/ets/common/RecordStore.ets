/**
 * 本地处理记录存储（Preferences）
 * 记录是「人在回路」的数据资产，导出 CSV 时按指南 7.5 / 9.6 的字段输出。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DecisionRecord, RecordStats } from '../model/Records';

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
