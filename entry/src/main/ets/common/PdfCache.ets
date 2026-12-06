/**
 * 建议书 PDF 的本地缓存。
 * 板端生成一次，手机缓存到 cacheDir/report_Pxx.pdf，重进页面不再重复下载。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

export class PdfCache {
  static pathOf(ctx: common.Context, pieceId: string): string {
    return `${ctx.cacheDir}/report_${pieceId}.pdf`;
  }

  static exists(ctx: common.Context, pieceId: string): boolean {
    try {
      const stat = fs.statSync(PdfCache.pathOf(ctx, pieceId));
      return stat.size > 1024;
    } catch (e) {
      return false;
    }
  }

  static size(ctx: common.Context, pieceId: string): number {
    try {
      return fs.statSync(PdfCache.pathOf(ctx, pieceId)).size;
    } catch (e) {
      return 0;
    }
  }

  static save(ctx: common.Context, pieceId: string, data: ArrayBuffer): string {
    const path: string = PdfCache.pathOf(ctx, pieceId);
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, data);
    } finally {
      fs.closeSync(file);
    }
    return path;
  }

  static clear(ctx: common.Context, pieceId: string): void {
    try {
      fs.unlinkSync(PdfCache.pathOf(ctx, pieceId));
    } catch (e) {
    }
  }
}
