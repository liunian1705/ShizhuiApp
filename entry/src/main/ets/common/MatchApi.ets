/**
 * 板端接口层（指南表 8-3）
 * 目前只实现 POST /match —— 结果页唯一依赖的接口，其余等 P1 再加。
 */
import { http } from '@kit.NetworkKit';
import { MatchResult } from '../model/Candidate';
import { normalizeBoardUrl } from './BoardUrl';

interface BoardVersion {
  version?: string;
  name?: string;
}

/** 板端默认地址：演示前务必改成队友给的真实 IP:端口 */
export const DEFAULT_BOARD_URL: string = 'http://192.168.1.100:8080';

export class MatchApi {
  /**
   * POST /match  {"piece_id":"P03","topk":3}
   * 返回 {"candidates":[...],"elapsed_ms":...}
   *
   * 超时策略：连接 5s（IP 错了要快速失败），读 60s（板端预算 ≈25s，峰值 30s；
   * 指南 8.7 提醒 RK3588 会降频变慢，别把超时卡在 30s 上自己坑自己）。
   */
  static async match(baseUrl: string, pieceId: string, topk: number): Promise<MatchResult> {
    const base: string = normalizeBoardUrl(baseUrl);
    if (base.length === 0) {
      throw new Error('板端地址为空，请先在首页填写板端地址');
    }
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/match`, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' },
        extraData: JSON.stringify({ piece_id: pieceId, topk: topk }),
        connectTimeout: 5000,
        readTimeout: 60000,
        expectDataType: http.HttpDataType.STRING
      });

      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      const text: string = resp.result as string;
      const parsed: MatchResult = JSON.parse(text) as MatchResult;
      if (parsed.candidates === undefined || parsed.candidates.length === 0) {
        throw new Error('candidates 为空');
      }
      return parsed;
    } finally {
      // 必须销毁，否则每次请求都泄漏一个 http 句柄
      req.destroy();
    }
  }

  /** GET /version：板端版本。板端可以不实现，失败时返回空串，页面显示「—」 */
  static async version(baseUrl: string): Promise<string> {
    const base: string = normalizeBoardUrl(baseUrl);
    if (base.length === 0) {
      return '';
    }
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/version`, {
        method: http.RequestMethod.GET,
        connectTimeout: 2000,
        readTimeout: 2000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        return '';
      }
      const obj: BoardVersion = JSON.parse(resp.result as string) as BoardVersion;
      return obj.version === undefined ? '' : obj.version;
    } catch (e) {
      return '';
    } finally {
      req.destroy();
    }
  }

  /** GET /quality 之外的连通性探针：给引导页用（P1-4），失败不代表板端坏，也可能只是没开这个路由 */
  static async ping(baseUrl: string): Promise<boolean> {
    const base: string = normalizeBoardUrl(baseUrl);
    if (base.length === 0) {
      return false;
    }
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(base, {
        method: http.RequestMethod.GET,
        connectTimeout: 3000,
        readTimeout: 3000
      });
      return resp.responseCode > 0;
    } catch (e) {
      return false;
    } finally {
      req.destroy();
    }
  }
}
