/**
 * 任务流页：/quality → /piece/upload → /fracture → /match → /report
 * 对应《实施指南》8.5 五个接口；带步骤进度、超时、失败重试。
 * 没有采集页时，可以直接选手机里的视频/基准卡照片跑通整条链路。
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { ApiClient } from '../common/ApiClient';
import { PdfCache } from '../common/PdfCache';
import { MatchApi, DEFAULT_BOARD_URL } from '../common/MatchApi';
import { normalizeBoardUrl } from '../common/BoardUrl';
import { MatchResult, CandidateItem, formatScore } from '../model/Candidate';

interface JobStep {
  title: string;
  status: string;   // WAIT | RUN | OK | FAIL
  detail: string;
  ms: number;
}

interface MetaQuality {
  pass: boolean;
  lap_var_median: number;
  overexp_ratio: number;
  coverage_deg: number;
}

interface MetaInfo {
  piece_id: string;
  material: string;
  capture_mode: string;
  scale_source: string;
  card_version: string;
  thickness_mm: number;
  max_chord_mm: number;
  reference: string;
  shot_date: string;
  operator: string;
  n_frames: number;
  quality: MetaQuality;
  notes: string;
}

interface JobParams {
  videoPath?: string;
  cardPath?: string;
  pieceId?: string;
  mode?: string;
  scaleSource?: string;
  scaleValue?: number;
  reference?: string;
  baseUrl?: string;
}

interface JobRouteParams {
  pieceId: string;
  source: string;
  baseUrl: string;
  demo: string;
}

@Entry
@Component
struct JobPage {
  @State boardUrl: string = DEFAULT_BOARD_URL;
  @State pieceId: string = 'P03';
  @State steps: JobStep[] = [];
  @State running: boolean = false;  @State progress: number = 0;
  @State videoName: string = '';
  @State cardName: string = '';
  @State reportPath: string = '';
  @State reportBytes: number = 0;
  @State hasMatch: boolean = false;
  @State matchResult: MatchResult = { piece_id: '', generated_at: '', elapsed_ms: 0, candidates: [] };
  @State mode: string = 'quick';
  @State scaleSource: string = 'none';
  @State scaleValue: number = 0;
  @State reference: string = '';

  private videoPath: string = '';
  private cardPath: string = '';

  aboutToAppear(): void {
    this.steps = this.initSteps();
    const params: JobParams = router.getParams() as JobParams;
    let hasParamBase: boolean = false;
    if (params !== undefined && params !== null) {
      if (params.baseUrl !== undefined && params.baseUrl.length > 0) {
        this.boardUrl = normalizeBoardUrl(params.baseUrl);
        hasParamBase = true;
      }
      if (params.pieceId !== undefined && params.pieceId.length > 0) {
        this.pieceId = params.pieceId;
      }
      if (params.videoPath !== undefined && params.videoPath.length > 0) {
        this.videoPath = params.videoPath;
        this.videoName = '来自采集页';
      }
      if (params.cardPath !== undefined && params.cardPath.length > 0) {
        this.cardPath = params.cardPath;
        this.cardName = '来自采集页';
      }
      if (params.mode !== undefined) {
        this.mode = params.mode;
      }
      if (params.scaleSource !== undefined) {
        this.scaleSource = params.scaleSource;
      }
      if (params.scaleValue !== undefined) {
        this.scaleValue = params.scaleValue;
      }
      if (params.reference !== undefined) {
        this.reference = params.reference;
      }
    }
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    if (!hasParamBase) {
      try {
        const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
        const v: string = store.getSync('board_url', DEFAULT_BOARD_URL) as string;
        if (v !== undefined && v.length > 0) {
          this.boardUrl = normalizeBoardUrl(v);
        }
      } catch (e) {
      }
    }
  }

  private saveUrl(): void {
    this.boardUrl = normalizeBoardUrl(this.boardUrl);
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
      store.putSync('board_url', this.boardUrl);
      store.flush().catch(() => {
      });
    } catch (e) {
    }
  }

  private initSteps(): JobStep[] {
    return [
      { title: '① 质检 /quality', status: 'WAIT', detail: '上传视频 + 基准卡，不合格不进入后续', ms: 0 },
      { title: '② 上传 /piece/upload', status: 'WAIT', detail: '上传 glb + meta.json', ms: 0 },
      { title: '③ 断口 /fracture', status: 'WAIT', detail: '触发断口分割', ms: 0 },
      { title: '④ 匹配 /match', status: 'WAIT', detail: '请求 Top-3 候选', ms: 0 },
      { title: '⑤ 报告 /report', status: 'WAIT', detail: '取缀合建议书', ms: 0 }
    ];
  }

  private hostContext(): common.Context | undefined {
    return this.getUIContext().getHostContext();
  }

  private setStep(index: number, status: string, detail: string, ms: number): void {
    const next: JobStep[] = [];
    for (let i = 0; i < this.steps.length; i++) {
      const s: JobStep = this.steps[i];
      if (i === index) {
        next.push({ title: s.title, status: status, detail: detail.length > 0 ? detail : s.detail, ms: ms });
      } else {
        next.push(s);
      }
    }
    this.steps = next;
  }

  private async pick(kind: string): Promise<void> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = kind === 'video' ? ['.mp4', '.mov'] : ['.jpg', '.jpeg', '.png'];
      const documentPicker = new picker.DocumentViewPicker(ctx);
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      const dest: string = ctx.cacheDir + (kind === 'video' ? '/picked_video.mp4' : '/picked_card.jpg');
      this.copyTo(uris[0], dest);
      if (kind === 'video') {
        this.videoPath = dest;
        this.videoName = '已选择视频';
      } else {
        this.cardPath = dest;
        this.cardName = '已选择基准卡';
      }
    } catch (e) {
      promptAction.showToast({ message: '选择文件失败', duration: 2000 });
    }
  }

  private copyTo(srcUri: string, dest: string): void {
    const src = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
    const stat = fs.statSync(src.fd);
    const buffer = new ArrayBuffer(stat.size);
    fs.readSync(src.fd, buffer);
    fs.closeSync(src);
    const dst = fs.openSync(dest, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(dst.fd, buffer);
    fs.closeSync(dst);
  }

  private writeText(path: string, text: string): void {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, text);
    fs.closeSync(file);
  }

  private writeBytes(path: string, bytes: ArrayBuffer): void {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, bytes);
    fs.closeSync(file);
  }

  /** 准备 payload：没选文件时写占位文件，glb/meta 从 rawfile 生成 */
  private async ensureFiles(): Promise<void> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      throw new Error('拿不到 Context');
    }
    const cache: string = ctx.cacheDir;
    if (this.videoPath.length === 0) {
      this.videoPath = cache + '/dummy_video.mp4';
      this.writeText(this.videoPath, 'shizhui dummy video');
    }
    if (this.cardPath.length === 0) {
      this.cardPath = cache + '/dummy_card.jpg';
      this.writeText(this.cardPath, 'shizhui dummy card');
    }

    const glbBytes: Uint8Array = ctx.resourceManager.getRawFileContentSync('models/piece.glb');
    this.writeBytes(cache + '/upload_piece.glb', glbBytes.buffer as ArrayBuffer);

    const quality: MetaQuality = {
      pass: true,
      lap_var_median: 214.7,
      overexp_ratio: 0.004,
      coverage_deg: 182
    };
    const metaObj: MetaInfo = {
      piece_id: this.pieceId,
      material: 'ceramic',
      capture_mode: this.mode === 'quick' ? 'quick' : 'product',
      scale_source: this.mode === 'quick' ? 'none' : this.scaleSource,
      card_version: 'v1',
      thickness_mm: 6.2,
      max_chord_mm: this.scaleValue > 0 ? this.scaleValue : 78.4,
      reference: this.scaleSource === 'reference' ? this.reference : '',
      shot_date: '2026-12-05',
      operator: 'A',
      n_frames: 38,
      quality: quality,
      notes: 'shizhui demo payload'
    };
    const meta: string = JSON.stringify(metaObj);
    this.writeText(cache + '/upload_meta.json', meta);
  }

  private async runStep(index: number): Promise<string> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      throw new Error('拿不到 Context');
    }
    const cache: string = ctx.cacheDir;
    if (index === 0) {
      const q = await ApiClient.quality(this.boardUrl, this.videoPath, this.cardPath);
      if (!q.pass) {
        throw new Error(`质检未通过：${q.reason} ${q.suggestion}`);
      }
      return `通过 · ${q.n_frames} 帧`;
    }
    if (index === 1) {
      const r = await ApiClient.uploadPiece(this.boardUrl, cache + '/upload_piece.glb',
        cache + '/upload_meta.json', this.pieceId);
      if (!r.ok) {
        throw new Error('上传失败');
      }
      return `${r.piece_id} 已上传`;
    }
    if (index === 2) {
      const f = await ApiClient.fracture(this.boardUrl, this.pieceId);
      return `断口 ${f.fracture_area_mm2.toFixed(1)} mm² · IoU ${f.iou_est.toFixed(2)}`;
    }
    if (index === 3) {
      const m: MatchResult = await MatchApi.match(this.boardUrl, this.pieceId, 3);
      this.matchResult = m;
      this.hasMatch = true;
      const top: CandidateItem = m.candidates[0];
      return `Top1 ${top.piece_id} · ${formatScore(top.score)} · ${m.elapsed_ms} ms`;
    }
    const buf: ArrayBuffer = await ApiClient.reportPdf(this.boardUrl, this.pieceId);
    const saved: string = PdfCache.save(ctx, this.pieceId, buf);
    this.reportPath = saved;
    this.reportBytes = buf.byteLength;
    return `PDF ${(buf.byteLength / 1024).toFixed(0)} KB · 已缓存`;
  }

  private async runFrom(start: number): Promise<void> {
    if (this.running) {
      return;
    }
    this.saveUrl();
    if (this.boardUrl.length === 0) {
      promptAction.showToast({ message: '请先填写板端地址（电脑/板端的局域网 IP:端口）', duration: 2500 });
      return;
    }
    this.running = true;
    this.hasMatch = false;
    try {
      await this.ensureFiles();
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message, duration: 2500 });
      this.running = false;
      return;
    }
    for (let i = start; i < this.steps.length; i++) {
      this.setStep(i, 'RUN', '', 0);
      const t0: number = Date.now();
      try {
        const detail: string = await this.runStep(i);
        this.setStep(i, 'OK', detail, Date.now() - t0);
        this.progress = i + 1;
      } catch (e) {
        this.setStep(i, 'FAIL', (e as Error).message, Date.now() - t0);
        this.running = false;
        const reason: string = (e as Error).message;
        const short: string = reason.length > 48 ? reason.substring(0, 48) : reason;
        promptAction.showToast({ message: `第 ${i + 1} 步失败：${short}`, duration: 3000 });
        return;
      }
    }
    this.running = false;
    promptAction.showToast({ message: '五步任务完成', duration: 2000 });
  }

  private start(): void {
    this.steps = this.initSteps();
    this.progress = 0;
    this.reportPath = '';
    this.reportBytes = 0;
    this.runFrom(0);
  }

  private retry(): void {
    let failed: number = -1;
    for (let i = 0; i < this.steps.length; i++) {
      if (this.steps[i].status === 'FAIL') {
        failed = i;
        break;
      }
    }
    if (failed < 0) {
      return;
    }
    this.setStep(failed, 'WAIT', '', 0);
    this.runFrom(failed);
  }

  private statusColor(status: string): string {
    if (status === 'OK') {
      return '#2E9E6B';
    }
    if (status === 'FAIL') {
      return '#C0392B';
    }
    if (status === 'RUN') {
      return '#4C8DFF';
    }
    return '#B9BEC7';
  }

  private statusIcon(status: string): string {
    if (status === 'OK') {
      return '✓';
    }
    if (status === 'FAIL') {
      return '✕';
    }
    if (status === 'RUN') {
      return '…';
    }
    return '·';
  }

  private hasFailed(): boolean {
    for (let i = 0; i < this.steps.length; i++) {
      if (this.steps[i].status === 'FAIL') {
        return true;
      }
    }
    return false;
  }

  build() {
    Column() {
      this.headerView()
      Scroll() {
        Column({ space: 12 }) {
          this.setupCard()
          this.filesCard()
          this.progressCard()
          if (this.reportPath.length > 0) {
            this.reportCard()
          }
          this.actionBar()
        }
        .width('100%')
        .padding({ bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 8 })
    .backgroundColor('#F5F6F8')
  }

  @Builder
  headerView() {
    Row({ space: 6 }) {
      Text('‹')
        .fontSize(26)
        .fontColor('#1B1F26')
        .width(24)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          router.back();
        })
      Text('板端任务流')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
      Blank()
      Text(this.running ? '运行中' : '就绪')
        .fontSize(11)
        .fontColor(this.running ? '#4C8DFF' : '#8A8F99')
    }
    .width('100%')
    .height(52)
  }

  @Builder
  setupCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('板端地址')
          .fontSize(12)
          .fontColor('#8A8F99')
          .width(56)
        TextInput({ text: this.boardUrl })
          .fontSize(12)
          .height(34)
          .layoutWeight(1)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            this.boardUrl = v;
          })
          .onBlur(() => {
            this.saveUrl();
          })
      }
      .width('100%')
      Row({ space: 8 }) {
        Text('片号')
          .fontSize(12)
          .fontColor('#8A8F99')
          .width(56)
        TextInput({ text: this.pieceId })
          .fontSize(12)
          .height(34)
          .layoutWeight(1)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            this.pieceId = v;
          })
      }
      .width('100%')
      Text('说明：未选择文件时使用占位文件（联调模式）；真实板端会严格质检，请选真实视频与基准卡')
        .fontSize(10)
        .fontColor('#B9BEC7')
      Text(this.mode === 'quick'
        ? '当前：快速模式（scale_source=none，板端按无尺度匹配）'
        : `当前：精细模式（scale_source=${this.scaleSource}${this.scaleValue > 0 ? '，' + this.scaleValue.toFixed(1) + ' mm' : ''}）`)
        .fontSize(10)
        .fontColor('#8A8F99')
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  filesCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('采集视频')
            .fontSize(13)
            .fontColor('#1B1F26')
          Text(this.videoName.length > 0 ? this.videoName : '未选择（占位）')
            .fontSize(11)
            .fontColor(this.videoName.length > 0 ? '#2E9E6B' : '#8A8F99')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('选择')
          .fontSize(12)
          .height(30)
          .backgroundColor('#EEF3FF')
          .fontColor('#2C62C4')
          .onClick(() => {
            this.pick('video');
          })
      }
      .width('100%')
      Divider().color('#F5F6F8')
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('基准卡照片')
            .fontSize(13)
            .fontColor('#1B1F26')
          Text(this.cardName.length > 0 ? this.cardName : '未选择（占位）')
            .fontSize(11)
            .fontColor(this.cardName.length > 0 ? '#2E9E6B' : '#8A8F99')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('选择')
          .fontSize(12)
          .height(30)
          .backgroundColor('#EEF3FF')
          .fontColor('#2C62C4')
          .onClick(() => {
            this.pick('card');
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  progressCard() {
    Column({ space: 10 }) {
      Row() {
        Text('任务进度')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        Text(`${this.progress}/5`)
          .fontSize(12)
          .fontColor('#8A8F99')
      }
      .width('100%')

      Progress({ value: this.progress, total: 5, type: ProgressType.Linear })
        .width('100%')
        .color('#4C8DFF')

      ForEach(this.steps, (step: JobStep, index: number) => {
        Row({ space: 8 }) {
          Text(this.statusIcon(step.status))
            .fontSize(14)
            .fontColor(this.statusColor(step.status))
            .width(18)
            .textAlign(TextAlign.Center)
          Column({ space: 2 }) {
            Text(step.title)
              .fontSize(13)
              .fontColor('#1B1F26')
            Text(step.detail)
              .fontSize(10)
              .fontColor('#8A8F99')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          if (step.ms > 0) {
            Text(`${step.ms} ms`)
              .fontSize(10)
              .fontColor('#B9BEC7')
          }
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })
      }, (step: JobStep) => step.title)
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  reportCard() {
    Column({ space: 8 }) {
      Row() {
        Text('缀合建议书 PDF')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        Text(`${(this.reportBytes / 1024).toFixed(0)} KB`)
          .fontSize(11)
          .fontColor('#8A8F99')
      }
      .width('100%')
      Text('A4 八页：封面、结论摘要、候选清单、形/纹证据、采集质量、人工核验、方法与限制')
        .fontSize(10)
        .fontColor('#8A8F99')
        .width('100%')
      Button('打开 PDF 预览')
        .width('100%')
        .height(34)
        .fontSize(13)
        .backgroundColor('#EEF3FF')
        .fontColor('#2C62C4')
        .onClick(() => {
          router.pushUrl({
            url: 'pages/ReportPage',
            params: { pieceId: this.pieceId, baseUrl: this.boardUrl, path: this.reportPath }
          });
        })
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionBar() {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        Button(this.running ? '运行中…' : '开始任务')
          .layoutWeight(1)
          .height(44)
          .fontSize(15)
          .backgroundColor('#4C8DFF')
          .fontColor('#FFFFFF')
          .enabled(!this.running)
          .onClick(() => {
            this.start();
          })
        if (this.hasFailed()) {
          Button('重试')
            .width(96)
            .height(44)
            .fontSize(15)
            .backgroundColor('#FFFFFF')
            .fontColor('#C0392B')
            .enabled(!this.running)
            .onClick(() => {
              this.retry();
            })
        }
      }
      .width('100%')

      if (this.hasMatch) {
        Button('查看候选结果')
          .width('100%')
          .height(42)
          .fontSize(14)
          .backgroundColor('#E8F6EF')
          .fontColor('#2E9E6B')
          .onClick(() => {
            const params: JobRouteParams = {
              pieceId: this.pieceId,
              source: 'BOARD',
              baseUrl: this.boardUrl,
              demo: ''
            };
            router.pushUrl({ url: 'pages/ResultPage', params: params });
          })
      }
    }
    .width('100%')
  }
}
