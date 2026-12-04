/** 图片加载：rawfile（演示数据）或板端 HTTP（section_img 剖面图） */
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';

export class ImageLoader {
  static async fromRawfile(ctx: common.Context, path: string): Promise<image.PixelMap | undefined> {
    try {
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(path);
      const source: image.ImageSource = image.createImageSource(bytes.buffer as ArrayBuffer);
      return await source.createPixelMap();
    } catch (e) {
      return undefined;
    }
  }

  static async fromUrl(url: string): Promise<image.PixelMap | undefined> {
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 3000,
        readTimeout: 5000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      });
      if (resp.responseCode !== 200) {
        return undefined;
      }
      const source: image.ImageSource = image.createImageSource(resp.result as ArrayBuffer);
      return await source.createPixelMap();
    } catch (e) {
      return undefined;
    } finally {
      req.destroy();
    }
  }
}
