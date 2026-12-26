/**
 * 板端五接口客户端（指南表 8-3）
 *   /quality      上传 视频 + 基准卡，返回质检结果
 *   /piece/upload 上传 glb + meta.json
 *   /fracture     触发断口分割
 *   /report       取缀合建议书
 * /match 仍由 MatchApi 负责（结果页复用）。
 *
 * 说明：multipart 由内存拼装后走 http.request，便于直接拿到 JSON 响应；
 * 单文件上限 100 MB（10 秒 1080p 视频通常在 20–30 MB，录制比特率 8 Mbps）。
 * 上传上限放宽后单次请求内存峰值约为文件大小的 2–3 倍，超过 60 MB 的视频建议缩短时长；
 * 若后续要传更大的文件，改用 request.uploadFile（拿到不到响应体，需要板端配合回查任务结果）。
 */
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { normalizeBoardUrl } from './BoardUrl';

const MAX_UPLOAD_BYTES: number = 100 * 1024 * 1024;

export interface QualityMetrics {
  lap_var_median?: number;
  overexp_ratio?: number;
  underexp_ratio?: number;
}

export interface QualityResult {
  pass: boolean;
  reason: string;
  suggestion: string;
  n_frames: number;
  fps?: number;
  piece_id?: string;
  metrics?: QualityMetrics;
}

export interface ServiceInfo {
  version?: string;
  bridge?: boolean;
  board_online?: boolean;
  board_url?: string;
}

export interface UploadResult {
  piece_id: string;
  ok: boolean;
}

export interface FractureResult {
  fracture_area_mm2: number;
  iou_est: number;
  boundary_points: number;
  path: string;
}

interface FilePart {
  name: string;
  filename?: string;
  contentType?: string;
  path?: string;
  text?: string;
}

export class ApiClient {
  private static newBoundary(): string {
    return '----ShizhuiBoundary' + Date.now().toString();
  }

  private static readFile(path: string): ArrayBuffer {
    const stat = fs.statSync(path);
    if (stat.size > MAX_UPLOAD_BYTES) {
      throw new Error(`文件超过 100MB（${(stat.size / 1048576).toFixed(1)}MB），请缩短拍摄时长或降低录制分辨率`);
    }
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    fs.closeSync(file);
    return buffer;
  }

  private static buildMultipart(boundary: string, parts: FilePart[]): ArrayBuffer {
    const encoder: util.TextEncoder = util.TextEncoder.create('utf-8');
    const chunks: Uint8Array[] = [];
    for (let i = 0; i < parts.length; i++) {
      const p: FilePart = parts[i];
      let head: string = '';
      if (p.text !== undefined) {
        // 普通文本字段（例如 piece_id），不能带 filename
        head = `--${boundary}\r\n` +
          `Content-Disposition: form-data; name="${p.name}"\r\n\r\n`;
      } else {
        head = `--${boundary}\r\n` +
          `Content-Disposition: form-data; name="${p.name}"; filename="${p.filename ?? ''}"\r\n` +
          `Content-Type: ${p.contentType ?? 'application/octet-stream'}\r\n\r\n`;
      }
      chunks.push(encoder.encodeInto(head));
      if (p.text !== undefined) {
        chunks.push(encoder.encodeInto(p.text));
      } else {
        chunks.push(new Uint8Array(ApiClient.readFile(p.path ?? '')));
      }
      chunks.push(encoder.encodeInto('\r\n'));
    }
    chunks.push(encoder.encodeInto(`--${boundary}--\r\n`));

    let total: number = 0;
    for (let i = 0; i < chunks.length; i++) {
      total += chunks[i].length;
    }
    const out = new Uint8Array(total);
    let offset: number = 0;
    for (let i = 0; i < chunks.length; i++) {
      out.set(chunks[i], offset);
      offset += chunks[i].length;
    }
    return out.buffer as ArrayBuffer;
  }

  private static async postJson(url: string, body: string, readTimeout: number,
    jobId: string = ''): Promise<string> {
    const req = http.createHttp();
    try {
      const header: Record<string, string> = { 'Content-Type': 'application/json' };
      if (jobId.length > 0) {
        header['X-Job-Id'] = jobId;
      }
      const resp: http.HttpResponse = await req.request(url, {
        method: http.RequestMethod.POST,
        header: header,
        extraData: body,
        connectTimeout: 5000,
        readTimeout: readTimeout,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return resp.result as string;
    } finally {
      req.destroy();
    }
  }

  private static async postMultipart(url: string, parts: FilePart[], readTimeout: number,
    jobId: string = ''): Promise<string> {
    const boundary: string = ApiClient.newBoundary();
    const body: ArrayBuffer = ApiClient.buildMultipart(boundary, parts);
    const req = http.createHttp();
    try {
      const header: Record<string, string> = { 'Content-Type': `multipart/form-data; boundary=${boundary}` };
      if (jobId.length > 0) {
        header['X-Job-Id'] = jobId;
      }
      const resp: http.HttpResponse = await req.request(url, {
        method: http.RequestMethod.POST,
        header: header,
        extraData: body,
        connectTimeout: 5000,
        readTimeout: readTimeout,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return resp.result as string;
    } catch (err) {
      const be = err as BusinessError;
      if (be.code === 2300028) {
        throw new Error('请求超时：板端无响应或上传耗时过长，请确认手机与板端在同一网络、板端服务已启动，并尽量缩短视频时长');
      }
      if (be.code === 2300007) {
        throw new Error('无法连接板端：连接被拒绝，请检查板端地址和端口、板端服务是否启动');
      }
      if (be.code === 2300006) {
        throw new Error('无法连接板端：地址解析失败，请检查板端地址');
      }
      throw err as Error;
    } finally {
      req.destroy();
    }
  }

  /** 上传前先做一次轻量连通性探测，避免大视频盲目上传后才报连接超时 */
  private static async pingBoard(base: string): Promise<void> {
    const req = http.createHttp();
    try {
      await req.request(`${base}/`, {
        method: http.RequestMethod.GET,
        connectTimeout: 4000,
        readTimeout: 4000,
        expectDataType: http.HttpDataType.STRING
      });
    } catch (err) {
      const be = err as BusinessError;
      let hint: string = `网络错误 ${be.code}`;
      if (be.code === 2300028) {
        hint = '连接超时';
      } else if (be.code === 2300007) {
        hint = '连接被拒绝';
      } else if (be.code === 2300006) {
        hint = '地址解析失败';
      }
      throw new Error(`无法连接板端 ${base}（${hint}）：请确认手机与板端在同一 Wi-Fi，板端服务已启动，端口未被防火墙拦截`);
    } finally {
      req.destroy();
    }
  }

  /** ① 质检：失败不进入后续流程 */
  static async quality(baseUrl: string, videoPath: string, cardPath: string,
    jobId: string = '', pieceId: string = ''): Promise<QualityResult> {
    const base: string = normalizeBoardUrl(baseUrl);
    await ApiClient.pingBoard(base);
    const parts: FilePart[] = [];
    if (pieceId.length > 0) {
      parts.push({ name: 'piece_id', text: pieceId });
    }
    parts.push({ name: 'raw.mp4', filename: 'raw.mp4', contentType: 'video/mp4', path: videoPath });
    if (cardPath.length > 0) {
      parts.push({ name: 'card.jpg', filename: 'card.jpg', contentType: 'image/jpeg', path: cardPath });
    }
    const text: string = await ApiClient.postMultipart(`${base}/quality`, parts, 180000, jobId);
    return JSON.parse(text) as QualityResult;
  }

  /** ② 上传单品重建结果：P0X.glb + meta.json */
  static async uploadPiece(baseUrl: string, glbPath: string, metaPath: string, pieceId: string,
    jobId: string = ''): Promise<UploadResult> {
    const base: string = normalizeBoardUrl(baseUrl);
    const parts: FilePart[] = [
      { name: 'piece_id', text: pieceId },
      { name: 'model', filename: `${pieceId}.glb`, contentType: 'model/gltf-binary', path: glbPath },
      { name: 'meta.json', filename: 'meta.json', contentType: 'application/json', path: metaPath }
    ];
    // 电脑桥接可能在这里做 COLMAP 重建，给足等待时间
    const text: string = await ApiClient.postMultipart(`${base}/piece/upload`, parts, 600000, jobId);
    return JSON.parse(text) as UploadResult;
  }

  /** ② 真实链路：只上传 meta.json；模型由电脑桥接从视频重建，不接受手机占位 GLB */
  static async uploadMetaOnly(baseUrl: string, metaPath: string, pieceId: string,
    jobId: string = ''): Promise<UploadResult> {
    const base = normalizeBoardUrl(baseUrl);
    const parts: FilePart[] = [
      { name: 'piece_id', text: pieceId },
      { name: 'meta.json', filename: 'meta.json', contentType: 'application/json', path: metaPath }
    ];
    const text: string = await ApiClient.postMultipart(`${base}/piece/upload`, parts, 600000, jobId);
    return JSON.parse(text) as UploadResult;
  }

  /** 服务版本：用于判断对端是不是「电脑桥接 + 真实板端」模式 */
  static async serviceInfo(baseUrl: string): Promise<ServiceInfo> {
    const base = normalizeBoardUrl(baseUrl);
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/version`, {
        method: http.RequestMethod.GET,
        connectTimeout: 4000,
        readTimeout: 6000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return JSON.parse(resp.result as string) as ServiceInfo;
    } finally {
      req.destroy();
    }
  }

  /** ③ 断口分割 */
  static async fracture(baseUrl: string, pieceId: string, jobId: string = ''): Promise<FractureResult> {
    const base: string = normalizeBoardUrl(baseUrl);
    const body: string = JSON.stringify({ piece_id: pieceId, auto: true });
    const text: string = await ApiClient.postJson(`${base}/fracture`, body, 120000, jobId);
    return JSON.parse(text) as FractureResult;
  }

  /** ⑤ 缀合建议书 PDF（板端生成，手机只负责预览/导出） */
  static async reportPdf(baseUrl: string, pieceId: string, fresh: boolean = false,
    jobId: string = ''): Promise<ArrayBuffer> {
    const base: string = normalizeBoardUrl(baseUrl);
    const req = http.createHttp();
    try {
      const q: string = fresh ? '&fresh=1' : '';
      const header: Record<string, string> = {};
      if (jobId.length > 0) {
        header['X-Job-Id'] = jobId;
      }
      const resp: http.HttpResponse = await req.request(`${base}/report/pdf?piece_id=${encodeURIComponent(pieceId)}${q}`, {
        method: http.RequestMethod.GET,
        header: header,
        connectTimeout: 5000,
        readTimeout: 120000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      });
      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return resp.result as ArrayBuffer;
    } finally {
      req.destroy();
    }
  }

  /** ⑤ 缀合建议书（原样返回文本，页面直接展示） */
  static async reportText(baseUrl: string, pieceId: string): Promise<string> {
    const base: string = normalizeBoardUrl(baseUrl);
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/report?piece_id=${encodeURIComponent(pieceId)}`, {
        method: http.RequestMethod.GET,
        connectTimeout: 5000,
        readTimeout: 60000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return resp.result as string;
    } finally {
      req.destroy();
    }
  }
}
