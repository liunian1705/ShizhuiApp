/**
 * 板端用户碎片数据库接口（方案 B）
 * 数据库保存在板端：GET/POST /libraries、POST /libraries/<id>/rename、
 * DELETE /libraries/<id>、POST /libraries/<id>/pieces（multipart: model + meta）、
 * DELETE /libraries/<id>/pieces/<piece_id>、GET /library-models/<id>/<piece_id>.glb
 */
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { normalizeBoardUrl } from './BoardUrl';

export interface LibraryPiece {
  piece_id: string;
  name: string;
  origin?: string;
  size?: number;
  imported_at?: string;
}

export interface LibraryInfo {
  id: string;
  name: string;
  created_at?: string;
  updated_at?: string;
  piece_count?: number;
  pieces?: LibraryPiece[];
}

interface LibrariesResponse {
  libraries?: LibraryInfo[];
}

interface LibraryOneResponse {
  id?: string;
  name?: string;
  error?: string;
  ok?: boolean;
  piece?: LibraryPiece;
  library?: LibraryInfo;
}

interface UploadMeta {
  piece_id: string;
  name: string;
}

function parseError(resp: http.HttpResponse): string {
  try {
    const text: string = resp.result as string;
    const obj: LibraryOneResponse = JSON.parse(text) as LibraryOneResponse;
    if (obj.error !== undefined && obj.error.length > 0) {
      return `${obj.error}（HTTP ${resp.responseCode}）`;
    }
  } catch (e) {
  }
  return `HTTP ${resp.responseCode}`;
}

export class LibraryApi {
  private static baseOf(baseUrl: string): string {
    const base: string = normalizeBoardUrl(baseUrl);
    if (base.length === 0) {
      throw new Error('板端地址为空，请先在首页填写板端地址');
    }
    return base;
  }

  static async list(baseUrl: string): Promise<LibraryInfo[]> {
    const base: string = LibraryApi.baseOf(baseUrl);
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/libraries`, {
        method: http.RequestMethod.GET,
        connectTimeout: 4000,
        readTimeout: 8000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(parseError(resp));
      }
      const parsed: LibrariesResponse = JSON.parse(resp.result as string) as LibrariesResponse;
      return parsed.libraries === undefined ? [] : parsed.libraries;
    } finally {
      req.destroy();
    }
  }

  static async create(baseUrl: string, name: string): Promise<LibraryInfo> {
    const base: string = LibraryApi.baseOf(baseUrl);
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/libraries`, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' },
        extraData: JSON.stringify({ name: name }),
        connectTimeout: 5000,
        readTimeout: 10000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(parseError(resp));
      }
      return JSON.parse(resp.result as string) as LibraryInfo;
    } finally {
      req.destroy();
    }
  }

  static async rename(baseUrl: string, libraryId: string, name: string): Promise<void> {
    const base: string = LibraryApi.baseOf(baseUrl);
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/libraries/${libraryId}/rename`, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' },
        extraData: JSON.stringify({ name: name }),
        connectTimeout: 5000,
        readTimeout: 10000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(parseError(resp));
      }
    } finally {
      req.destroy();
    }
  }

  static async remove(baseUrl: string, libraryId: string): Promise<void> {
    const base: string = LibraryApi.baseOf(baseUrl);
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/libraries/${libraryId}`, {
        method: http.RequestMethod.DELETE,
        connectTimeout: 5000,
        readTimeout: 10000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(parseError(resp));
      }
    } finally {
      req.destroy();
    }
  }

  static async removePiece(baseUrl: string, libraryId: string, pieceId: string): Promise<void> {
    const base: string = LibraryApi.baseOf(baseUrl);
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(`${base}/libraries/${libraryId}/pieces/${pieceId}`, {
        method: http.RequestMethod.DELETE,
        connectTimeout: 5000,
        readTimeout: 10000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(parseError(resp));
      }
    } finally {
      req.destroy();
    }
  }

  /** 导入一个 .glb 到数据库；pieceId 为空时由服务端取文件名 */
  static async uploadPiece(baseUrl: string, libraryId: string, filePath: string,
    pieceId: string, name: string): Promise<LibraryPiece> {
    const base: string = LibraryApi.baseOf(baseUrl);
    let file: fs.File | undefined = undefined;
    try {
      file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      const stat = fs.statSync(file.fd);
      if (stat.size > 80 * 1024 * 1024) {
        throw new Error('模型文件超过 80MB');
      }
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fs.readSync(file.fd, buffer);
      const boundary: string = '----shizhui' + Date.now();
      const meta: UploadMeta = { piece_id: pieceId, name: name };
      const metaText: string = JSON.stringify(meta);
      const prefix: string = `--${boundary}\r\nContent-Disposition: form-data; name="meta"\r\nContent-Type: application/json\r\n\r\n${metaText}\r\n` +
        `--${boundary}\r\nContent-Disposition: form-data; name="model"; filename="model.glb"\r\nContent-Type: model/gltf-binary\r\n\r\n`;
      const suffix: string = `\r\n--${boundary}--\r\n`;
      const encoder: util.TextEncoder = util.TextEncoder.create('utf-8');
      const prefixBytes: Uint8Array = encoder.encodeInto(prefix);
      const suffixBytes: Uint8Array = encoder.encodeInto(suffix);
      const total: ArrayBuffer = new ArrayBuffer(prefixBytes.length + buffer.byteLength + suffixBytes.length);
      const out: Uint8Array = new Uint8Array(total);
      out.set(prefixBytes, 0);
      out.set(new Uint8Array(buffer), prefixBytes.length);
      out.set(suffixBytes, prefixBytes.length + buffer.byteLength);
      const req = http.createHttp();
      try {
        const resp: http.HttpResponse = await req.request(`${base}/libraries/${libraryId}/pieces`, {
          method: http.RequestMethod.POST,
          header: { 'Content-Type': `multipart/form-data; boundary=${boundary}` },
          extraData: total,
          connectTimeout: 8000,
          readTimeout: 120000,
          expectDataType: http.HttpDataType.STRING
        });
        if (resp.responseCode !== 200) {
          throw new Error(parseError(resp));
        }
        const parsed: LibraryOneResponse = JSON.parse(resp.result as string) as LibraryOneResponse;
        if (parsed.piece === undefined) {
          throw new Error('板端未返回导入结果');
        }
        return parsed.piece;
      } finally {
        req.destroy();
      }
    } finally {
      if (file !== undefined) {
        fs.closeSync(file);
      }
    }
  }
}
