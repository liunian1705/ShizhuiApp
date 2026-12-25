/**
 * 缀合建议书（PDF）预览页。
 *
 * 路线 B：PDF 由板端生成（Python + Pillow 画 A4 八页），手机只做两件事：
 *   GET /report/pdf?piece_id=P07  →  缓存到 cacheDir  →  PDF Kit 的 PdfView 预览。
 * 这样报告内容、字体、图表都在板端一次成型，手机端不重复排版。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { promptAction } from '@kit.ArkUI';
import { fileUri } from '@kit.CoreFileKit';
import { pdfService, pdfViewManager, PdfView } from '@kit.PDFKit';
import { ApiClient } from '../common/ApiClient';
import { PdfCache } from '../common/PdfCache';
import { DEFAULT_BOARD_URL } from '../common/MatchApi';
import { normalizeBoardUrl } from '../common/BoardUrl';

interface ReportParams {
  pieceId?: string;
  baseUrl?: string;
  path?: string;
}

@Entry
@Component
struct ReportPage {
  // 懒创建：部分设备（模拟器、部分平板）没有 PDF Kit，在成员初始化里直接
  // new PdfController() 会原生崩溃——页面还没起来就闪退，连请求都发不出去。
  // 改成用到时再建，失败就降级提示。
  private controller: pdfViewManager.PdfController | null = null;
  @State pdfUnsupported: boolean = false;

  private ensureController(): pdfViewManager.PdfController | null {
    if (this.controller !== null) {
      return this.controller;
    }
    try {
      this.controller = new pdfViewManager.PdfController();
    } catch (e) {
      this.controller = null;
      this.pdfUnsupported = true;
    }
    return this.controller;
  }

  @State pieceId: string = 'P07';
  @State baseUrl: string = DEFAULT_BOARD_URL;
  @State loading: boolean = true;
  @State error: string = '';
  @State filePath: string = '';
  @State pageCount: number = 0;
  @State bytes: number = 0;

  aboutToAppear(): void {
    const params: ReportParams = router.getParams() as ReportParams;
    let hasParamBase: boolean = false;
    if (params !== undefined && params !== null) {
      if (params.pieceId !== undefined && params.pieceId.length > 0) {
        this.pieceId = params.pieceId;
      }
      if (params.baseUrl !== undefined && params.baseUrl.length > 0) {
        this.baseUrl = normalizeBoardUrl(params.baseUrl);
        hasParamBase = true;
      }
      if (params.path !== undefined && params.path.length > 0) {
        this.filePath = params.path;
      }
    }
    this.loadCfg(hasParamBase);
  }

  aboutToDisappear(): void {
    try {
      this.controller?.releaseDocument();
    } catch (e) {
    }
  }

  private ctx(): common.Context | undefined {
    return this.getUIContext().getHostContext();
  }

  private loadCfg(hasParamBase: boolean): void {
    const ctx: common.Context | undefined = this.ctx();
    if (ctx !== undefined && !hasParamBase) {
      try {
        const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
        const v: string = store.getSync('board_url', DEFAULT_BOARD_URL) as string;
        if (v !== undefined && v.length > 0) {
          this.baseUrl = normalizeBoardUrl(v);
        }
      } catch (e) {
      }
    }
    this.baseUrl = normalizeBoardUrl(this.baseUrl);
    this.open(false);
  }

  private async open(fresh: boolean): Promise<void> {
    const ctx: common.Context | undefined = this.ctx();
    if (ctx === undefined) {
      this.error = '拿不到 Context，无法缓存 PDF';
      this.loading = false;
      return;
    }
    this.loading = true;
    this.error = '';
    if (fresh) {
      PdfCache.clear(ctx, this.pieceId);
    }
    let path: string = this.filePath;
    if (fresh || path.length === 0 || !PdfCache.exists(ctx, this.pieceId)) {
      try {
        const buf: ArrayBuffer = await ApiClient.reportPdf(this.baseUrl, this.pieceId, fresh);
        path = PdfCache.save(ctx, this.pieceId, buf);
        this.bytes = buf.byteLength;
      } catch (e) {
        this.error = `板端没有返回建议书：${(e as Error).message}`;
        this.loading = false;
        return;
      }
    }
    this.filePath = path;
    if (this.bytes === 0) {
      this.bytes = PdfCache.size(ctx, this.pieceId);
    }
    await this.render(path);
  }

  private async render(path: string): Promise<void> {
    const c: pdfViewManager.PdfController | null = this.ensureController();
    if (c === null) {
      // 设备不支持 PDF Kit：不预览，但文件已缓存，仍可分享出去
      this.error = '此设备不支持 PDF 预览。点右上角「浏览器」可直接查看板端生成的原始 PDF。';
      this.loading = false;
      this.pdfUnsupported = true;
      return;
    }
    try {
      const r: pdfService.ParseResult = await c.loadDocument(path);
      if (r !== pdfService.ParseResult.PARSE_SUCCESS) {
        this.error = `PDF 解析失败（code ${r}）`;
        this.loading = false;
        return;
      }
      this.pageCount = c.getPageCount();
      this.loading = false;
    } catch (e) {
      this.error = `PDF 预览失败：${(e as Error).message}`;
      this.loading = false;
    }
  }

  /**
   * 用系统浏览器打开板端的 PDF 地址。
   *
   * 为什么需要它：部分设备（模拟器、精简平板）既没有 PDF Kit，也没有能接收
   * application/pdf 的应用，本地「分享」会找不到接收方、跳到无关应用。
   * 板端本来就是 HTTP 服务，直接让浏览器去取同一份文件最稳。
   */
  private async openInBrowser(): Promise<void> {
    const ctx: common.Context | undefined = this.ctx();
    if (ctx === undefined) {
      return;
    }
    const url: string = `${this.baseUrl}/report/pdf?piece_id=${encodeURIComponent(this.pieceId)}`;
    try {
      await (ctx as common.UIAbilityContext).startAbility({
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url
      });
    } catch (e) {
      promptAction.showToast({ message: `打开浏览器失败：${(e as Error).message}`, duration: 2500 });
    }
  }

  private async share(): Promise<void> {
    if (this.filePath.length === 0) {
      return;
    }
    const ctx: common.Context | undefined = this.ctx();
    if (ctx === undefined) {
      return;
    }
    try {
      await (ctx as common.UIAbilityContext).startAbility({
        action: 'ohos.want.action.sendData',
        uri: fileUri.getUriFromPath(this.filePath),
        type: 'application/pdf',
        parameters: { 'ability.params.stream': [fileUri.getUriFromPath(this.filePath)] }
      });
    } catch (e) {
      promptAction.showToast({ message: `系统没有可用的 PDF 分享应用：${(e as Error).message}`, duration: 2500 });
    }
  }

  private sizeText(): string {
    if (this.bytes <= 0) {
      return '';
    }
    return `${(this.bytes / 1024).toFixed(0)} KB`;
  }

  build() {
    Column() {
      this.header()
      if (this.loading) {
        Column({ space: 14 }) {
          LoadingProgress().width(52).height(52).color('#4C8DFF')
          Text('正在向板端请求建议书…')
            .fontSize(15)
            .fontColor('#1B1F26')
          Text('首次生成约 3–5 秒，之后直接读本地缓存')
            .fontSize(12)
            .fontColor('#8A8F99')
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.error.length > 0) {
        Column({ space: 12 }) {
          Text('⚠︎').fontSize(34).fontColor('#C0392B')
          Text(this.error)
            .fontSize(14)
            .fontColor('#1B1F26')
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          Text('检查板端地址；mock 环境需 node tools/mock-server.js 且安装 Python + Pillow')
            .fontSize(12)
            .fontColor('#8A8F99')
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          Button('重试')
            .fontSize(14)
            .backgroundColor('#4C8DFF')
            .onClick(() => {
              this.open(true);
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.controller !== null) {
        Column() {
          PdfView({
            controller: this.controller,
            pageLayout: pdfService.PageLayout.LAYOUT_SINGLE,
            isContinuous: true,
            showScroll: true,
            pageFit: pdfService.PageFit.FIT_WIDTH
          })
            .width('100%')
            .height('100%')
        }
        .layoutWeight(1)
        .width('100%')
        .margin({ top: 6, bottom: 6 })
        .borderRadius(12)
        .clip(true)
        .backgroundColor('#FFFFFF')

        Row({ space: 16 }) {
          Text(`${this.pageCount} 页 · A4 · ${this.sizeText()}`)
            .fontSize(11)
            .fontColor('#8A8F99')
          Blank()
          Text('PDF 由板端生成')
            .fontSize(11)
            .fontColor('#B9BEC7')
        }
        .width('100%')
        .padding({ left: 6, right: 6, bottom: 4 })
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 4 })
    .backgroundColor('#F5F6F8')
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Text('‹')
        .fontSize(26)
        .fontColor('#1B1F26')
        .width(24)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          router.back();
        })
      Column() {
        Text('缀合建议书')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Text(`${this.pieceId} · ${this.baseUrl.replace('http://', '')}`)
          .fontSize(11)
          .fontColor('#8A8F99')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text('重取')
        .fontSize(13)
        .fontColor('#4C8DFF')
        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
        .onClick(() => {
          this.open(true);
        })
      Text('浏览器')
        .fontSize(13)
        .fontColor('#4C8DFF')
        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
        .onClick(() => {
          this.openInBrowser();
        })
      Text('分享')
        .fontSize(13)
        .fontColor('#4C8DFF')
        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
        .onClick(() => {
          this.share();
        })
    }
    .width('100%')
    .height(46)
    .alignItems(VerticalAlign.Center)
  }
}
