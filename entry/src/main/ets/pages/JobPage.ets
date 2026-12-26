/**
 * 任务流页：/quality → /piece/upload → /fracture → /match → /report
 * 对应《实施指南》8.5 五个接口；带步骤进度、超时、失败重试。
 *
 * 开始分析前由用户选择两种方式：
 *  - 双片互拼（方案 A）：上传 2 个碎片视频，板端分别重建后互相匹配；
 *  - 库内比对（方案 B）：上传 1 个新碎片视频，在用户自建/选定的数据库里匹配已有碎片模型。
 * 没有采集页时，可以直接选手机里的视频/基准卡照片跑通整条链路。
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { ApiClient, QualityMetrics } from '../common/ApiClient';
import { PdfCache } from '../common/PdfCache';
import { MatchApi, DEFAULT_BOARD_URL } from '../common/MatchApi';
import { normalizeBoardUrl } from '../common/BoardUrl';
import { LibraryApi, LibraryInfo } from '../common/LibraryApi';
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
  mode: string;
  candidateId: string;
  libraryId: string;
}

interface LibraryRouteParams {
  baseUrl: string;
}

@Entry
@Component
struct JobPage {
  @State boardUrl: string = DEFAULT_BOARD_URL;
  @State analysisMode: string = 'pair';   // pair（方案 A 双片互拼） | library（方案 B 库内比对）
  @State pieceA: string = 'P03';
  @State pieceB: string = 'P07';
  @State steps: JobStep[] = [];
  @State running: boolean = false;
  @State progress: number = 0;
  @State videoNameA: string = '';
  @State videoNameB: string = '';
  @State cardName: string = '';
  @State reportPath: string = '';
  @State reportBytes: number = 0;
  @State hasMatch: boolean = false;
  @State matchResult: MatchResult = { piece_id: '', generated_at: '', elapsed_ms: 0, candidates: [] };
  @State mode: string = 'quick';
  @State scaleSource: string = 'none';
  @State scaleValue: number = 0;
  @State reference: string = '';
  @State libraries: LibraryInfo[] = [];
  @State libraryId: string = '';
  @State librariesLoading: boolean = false;
  @State libraryError: string = '';
  @State jobId: string = '';
  @State resultPieceId: string = '';
  @State resultMode: string = '';
  @State resultCandidateId: string = '';
  @State resultLibraryId: string = '';

  private videoPathA: string = '';
  private videoPathB: string = '';
  private cardPath: string = '';
  private qualityByPiece: Map<string, QualityMetrics> = new Map<string, QualityMetrics>();
  private framesByPiece: Map<string, number> = new Map<string, number>();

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
        this.pieceA = params.pieceId;
      }
      if (params.videoPath !== undefined && params.videoPath.length > 0) {
        this.videoPathA = params.videoPath;
        this.videoNameA = '来自采集页';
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
    this.loadLibraries();
  }

  onPageShow(): void {
    if (this.analysisMode === 'library') {
      this.loadLibraries();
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

  private hostContext(): common.Context | undefined {
    return this.getUIContext().getHostContext();
  }

  private async loadLibraries(): Promise<void> {
    if (this.librariesLoading) {
      return;
    }
    this.librariesLoading = true;
    this.libraryError = '';
    try {
      const list: LibraryInfo[] = await LibraryApi.list(this.boardUrl);
      this.libraries = list;
      let found: boolean = false;
      for (let i = 0; i < list.length; i++) {
        if (list[i].id === this.libraryId) {
          found = true;
          break;
        }
      }
      if (!found) {
        this.libraryId = list.length > 0 ? list[0].id : '';
      }
    } catch (e) {
      this.libraryError = (e as Error).message;
    }
    this.librariesLoading = false;
  }

  private switchMode(m: string): void {
    if (this.running || this.analysisMode === m) {
      return;
    }
    this.analysisMode = m;
    this.steps = this.initSteps();
    this.progress = 0;
    this.hasMatch = false;
    this.reportPath = '';
    this.reportBytes = 0;
    this.resultPieceId = '';
    this.resultMode = '';
    this.resultCandidateId = '';
    this.resultLibraryId = '';
    if (m === 'library') {
      this.loadLibraries();
    }
  }

  private initSteps(): JobStep[] {
    const pair: boolean = this.analysisMode === 'pair';
    return [
      {
        title: '① 质检 /quality',
        status: 'WAIT',
        detail: pair ? '上传 2 段视频 + 基准卡，不合格不进入后续' : '上传视频 + 基准卡，不合格不进入后续',
        ms: 0
      },
      {
        title: '② 上传 /piece/upload',
        status: 'WAIT',
        detail: pair ? '上传 2 片 glb + meta.json' : '上传 1 片 glb + meta.json',
        ms: 0
      },
      {
        title: '③ 断口 /fracture',
        status: 'WAIT',
        detail: pair ? '触发 2 片断口分割' : '触发断口分割',
        ms: 0
      },
      {
        title: '④ 匹配 /match',
        status: 'WAIT',
        detail: pair ? '两片互拼：主片 × 比对片' : '在所选数据库内匹配 Top-3',
        ms: 0
      },
      {
        title: '⑤ 报告 /report',
        status: 'WAIT',
        detail: '取缀合建议书',
        ms: 0
      }
    ];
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

  private async pick(kind: string, slot: string): Promise<void> {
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
      if (kind === 'video') {
        const dest: string = ctx.cacheDir + (slot === 'b' ? '/picked_video_b.mp4' : '/picked_video_a.mp4');
        this.copyTo(uris[0], dest);
        if (slot === 'b') {
          this.videoPathB = dest;
          this.videoNameB = '已选择视频';
        } else {
          this.videoPathA = dest;
          this.videoNameA = '已选择视频';
        }
      } else {
        const dest: string = ctx.cacheDir + '/picked_card.jpg';
        this.copyTo(uris[0], dest);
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

  /** 为指定碎片写 meta.json：只使用真实质检结果，模型由电脑桥接从视频重建 */
  private preparePieceFiles(ctx: common.Context, pieceId: string, tag: string): void {
    const cache: string = ctx.cacheDir;
    const m: QualityMetrics | undefined = this.qualityByPiece.get(pieceId);
    const frames: number = this.framesByPiece.get(pieceId) ?? 0;
    const d: Date = new Date();
    const mm: string = (d.getMonth() + 1) < 10 ? '0' + (d.getMonth() + 1).toString() : (d.getMonth() + 1).toString();
    const dd: string = d.getDate() < 10 ? '0' + d.getDate().toString() : d.getDate().toString();
    const shotDate: string = `${d.getFullYear()}-${mm}-${dd}`;
    const quality: MetaQuality = {
      pass: true,
      lap_var_median: m !== undefined ? (m.lap_var_median ?? 0) : 0,
      overexp_ratio: m !== undefined ? (m.overexp_ratio ?? 0) : 0,
      coverage_deg: 0
    };
    const metaObj: MetaInfo = {
      piece_id: pieceId,
      material: 'ceramic',
      capture_mode: this.mode === 'quick' ? 'quick' : 'product',
      scale_source: this.mode === 'quick' ? 'none' : this.scaleSource,
      card_version: 'v1',
      thickness_mm: 0,
      max_chord_mm: this.scaleValue > 0 ? this.scaleValue : 0,
      reference: this.scaleSource === 'reference' ? this.reference : '',
      shot_date: shotDate,
      operator: '',
      n_frames: frames > 0 ? frames : 1,
      quality: quality,
      notes: 'real upload: video analyzed on board, mesh rebuilt on PC via bridge'
    };
    this.writeText(cache + `/upload_${tag}_meta.json`, JSON.stringify(metaObj));
  }

  private async runStep(index: number): Promise<string> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      throw new Error('拿不到 Context');
    }
    const cache: string = ctx.cacheDir;
    const pair: boolean = this.analysisMode === 'pair';
    const pieces: string[] = pair ? [this.pieceA, this.pieceB] : [this.pieceA];
    const slots: string[] = pair ? ['a', 'b'] : ['a'];

    if (index === 0) {
      const parts: string[] = [];
      for (let i = 0; i < pieces.length; i++) {
        const video: string = slots[i] === 'b' ? this.videoPathB : this.videoPathA;
        const q = await ApiClient.quality(this.boardUrl, video, this.cardPath, this.jobId, pieces[i]);
        if (!q.pass) {
          throw new Error(`质检未通过（${pieces[i]}）：${q.reason} ${q.suggestion}`);
        }
        const metrics: QualityMetrics = q.metrics !== undefined ? q.metrics :
          { lap_var_median: 0, overexp_ratio: 0, underexp_ratio: 0 };
        this.qualityByPiece.set(pieces[i], metrics);
        this.framesByPiece.set(pieces[i], q.n_frames);
        parts.push(`${pieces[i]} 通过 · ${q.n_frames} 帧`);
      }
      return parts.join('；');
    }
    if (index === 1) {
      const parts: string[] = [];
      for (let i = 0; i < pieces.length; i++) {
        this.preparePieceFiles(ctx, pieces[i], slots[i]);
        const r = await ApiClient.uploadMetaOnly(this.boardUrl,
          cache + `/upload_${slots[i]}_meta.json`, pieces[i], this.jobId);
        if (!r.ok) {
          throw new Error(`上传失败（${pieces[i]}）`);
        }
        parts.push(`${r.piece_id} 已上传`);
      }
      return parts.join('；');
    }
    if (index === 2) {
      const parts: string[] = [];
      for (let i = 0; i < pieces.length; i++) {
        const f = await ApiClient.fracture(this.boardUrl, pieces[i], this.jobId);
        parts.push(`${pieces[i]} 断口 ${f.fracture_area_mm2.toFixed(1)} mm² · IoU ${f.iou_est.toFixed(2)}`);
      }
      return parts.join('；');
    }
    if (index === 3) {
      let m: MatchResult;
      if (pair) {
        m = await MatchApi.match(this.boardUrl, this.pieceA, 3, 'pair', '', this.pieceB, this.jobId);
        this.resultCandidateId = this.pieceB;
        this.resultLibraryId = '';
      } else {
        if (this.libraryId.length === 0) {
          throw new Error('请先选择要比对的数据库');
        }
        m = await MatchApi.match(this.boardUrl, this.pieceA, 3, 'library', this.libraryId, '', this.jobId);
        this.resultCandidateId = '';
        this.resultLibraryId = this.libraryId;
      }
      if (m.candidates.length === 0) {
        throw new Error('匹配未返回候选');
      }
      this.matchResult = m;
      this.hasMatch = true;
      this.resultPieceId = this.pieceA;
      this.resultMode = this.analysisMode;
      const top: CandidateItem = m.candidates[0];
      return `Top1 ${top.piece_id} · ${formatScore(top.score)} · ${m.elapsed_ms} ms`;
    }
    const reportPiece: string = this.resultPieceId.length > 0 ? this.resultPieceId : this.pieceA;
    const buf: ArrayBuffer = await ApiClient.reportPdf(this.boardUrl, reportPiece, false, this.jobId);
    const saved: string = PdfCache.save(ctx, reportPiece, buf);
    this.reportPath = saved;
    this.reportBytes = buf.byteLength;
    return `PDF ${(buf.byteLength / 1024).toFixed(0)} KB · 已缓存`;
  }

  private validate(): string {
    if (this.boardUrl.length === 0) {
      return '请先填写板端地址（电脑/板端的局域网 IP:端口）';
    }
    if (this.pieceA.trim().length === 0) {
      return this.analysisMode === 'pair' ? '请填写碎片 A 的片号' : '请填写碎片片号';
    }
    if (this.videoPathA.length === 0) {
      return '请先为碎片 A 选择或采集视频（真实分析不使用占位素材）';
    }
    if (!fs.accessSync(this.videoPathA)) {
      return '碎片 A 的视频文件不存在，请重新选择或采集';
    }
    if (this.analysisMode === 'pair') {
      if (this.pieceB.trim().length === 0) {
        return '请填写碎片 B 的片号';
      }
      if (this.pieceA.trim().toUpperCase() === this.pieceB.trim().toUpperCase()) {
        return '双片互拼的两个片号不能相同';
      }
      if (this.videoPathB.length === 0) {
        return '请先为碎片 B 选择或采集视频（真实分析不使用占位素材）';
      }
      if (!fs.accessSync(this.videoPathB)) {
        return '碎片 B 的视频文件不存在，请重新选择或采集';
      }
    } else {
      if (this.libraryId.length === 0) {
        return this.libraries.length === 0
          ? '还没有数据库，请先去「我的数据库」新建并导入碎片模型'
          : '请先选择要比对的数据库';
      }
    }
    return '';
  }

  /** 真实分析前必须确认对端是「电脑桥接 + 板端在线」，而不是演示 mock 服务 */
  private async ensureRealBridge(): Promise<void> {
    const info = await ApiClient.serviceInfo(this.boardUrl);
    if (info.bridge !== true) {
      throw new Error('当前连接的是演示服务，不是「电脑桥接 + 真实板端」。请用 tools/start-board-bridge.bat 启动桥接服务，并把板端地址设为电脑的局域网 IP:端口');
    }
    if (info.board_online === false) {
      throw new Error('电脑桥接在线，但板端不在线。请确认 RK3588 板端 server.py 已启动，且电脑的 BOARD_URL 指向正确');
    }
  }

  private async runFrom(start: number): Promise<void> {
    if (this.running) {
      return;
    }
    this.saveUrl();
    const err: string = this.validate();
    if (err.length > 0) {
      promptAction.showToast({ message: err, duration: 2800 });
      return;
    }
    this.pieceA = this.pieceA.trim().toUpperCase();
    if (this.analysisMode === 'pair') {
      this.pieceB = this.pieceB.trim().toUpperCase();
    }
    this.running = true;
    try {
      await this.ensureRealBridge();
    } catch (e) {
      this.running = false;
      promptAction.showToast({ message: (e as Error).message, duration: 3200 });
      return;
    }
    this.hasMatch = false;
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
    this.resultPieceId = '';
    this.resultMode = '';
    this.resultCandidateId = '';
    this.resultLibraryId = '';
    this.jobId = 'M' + Date.now().toString() + Math.floor(Math.random() * 1000).toString();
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

  private pieceOf(slot: string): string {
    return slot === 'b' ? this.pieceB : this.pieceA;
  }

  private videoNameOf(slot: string): string {
    return slot === 'b' ? this.videoNameB : this.videoNameA;
  }

  private libraryPieceCount(lib: LibraryInfo): number {
    if (lib.piece_count !== undefined) {
      return lib.piece_count;
    }
    return lib.pieces === undefined ? 0 : lib.pieces.length;
  }

  private selectedLibraryHint(): string {
    for (let i = 0; i < this.libraries.length; i++) {
      const lib: LibraryInfo = this.libraries[i];
      if (lib.id === this.libraryId) {
        if (lib.pieces === undefined || lib.pieces.length === 0) {
          return '该数据库还是空的，请先去导入 .glb 碎片模型';
        }
        const names: string[] = [];
        for (let j = 0; j < lib.pieces.length; j++) {
          names.push(lib.pieces[j].piece_id);
        }
        return '库内碎片：' + names.join('、');
      }
    }
    return '';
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

      Text('分析方式（开始前选择）')
        .fontSize(12)
        .fontColor('#8A8F99')
        .width('100%')
      Row({ space: 8 }) {
        Button('双片互拼（A）')
          .layoutWeight(1)
          .height(38)
          .fontSize(13)
          .backgroundColor(this.analysisMode === 'pair' ? '#4C8DFF' : '#EEF0F3')
          .fontColor(this.analysisMode === 'pair' ? '#FFFFFF' : '#5B6270')
          .enabled(!this.running)
          .onClick(() => {
            this.switchMode('pair');
          })
        Button('库内比对（B）')
          .layoutWeight(1)
          .height(38)
          .fontSize(13)
          .backgroundColor(this.analysisMode === 'library' ? '#4C8DFF' : '#EEF0F3')
          .fontColor(this.analysisMode === 'library' ? '#FFFFFF' : '#5B6270')
          .enabled(!this.running)
          .onClick(() => {
            this.switchMode('library');
          })
      }
      .width('100%')

      Text(this.analysisMode === 'pair'
        ? '方案 A：上传 2 个碎片视频（至少 2 个碎片采集任务），板端分别重建后互相匹配，电脑端实时看两片拼接结果。'
        : '方案 B：上传 1 个新碎片视频，在下方选定的数据库里匹配你预先导入的碎片模型。')
        .fontSize(10)
        .fontColor('#8A8F99')
      Text('说明：必须选择真实视频（不使用占位素材）；视频画面中请出现 40mm ArUco 基准卡，电脑重建时用于换算真实毫米尺度')
        .fontSize(10)
        .fontColor('#B9BEC7')
      Text(this.mode === 'quick'
        ? '当前：快速模式（scale_source=none；电脑重建末尾仍会自动做 ArUco 尺度换算，视频里需出现基准卡）'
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
  videoSlot(slot: string, title: string) {
    Column({ space: 8 }) {
      Text(title)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#1B1F26')
      Row({ space: 8 }) {
        Text('片号')
          .fontSize(12)
          .fontColor('#8A8F99')
          .width(40)
        TextInput({ text: this.pieceOf(slot) })
          .fontSize(12)
          .height(34)
          .layoutWeight(1)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            if (slot === 'b') {
              this.pieceB = v;
            } else {
              this.pieceA = v;
            }
          })
      }
      .width('100%')
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('采集视频')
            .fontSize(12)
            .fontColor('#1B1F26')
          Text(this.videoNameOf(slot).length > 0 ? this.videoNameOf(slot) : '未选择')
            .fontSize(11)
            .fontColor(this.videoNameOf(slot).length > 0 ? '#2E9E6B' : '#8A8F99')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('选择')
          .fontSize(12)
          .height(30)
          .backgroundColor('#EEF3FF')
          .fontColor('#2C62C4')
          .onClick(() => {
            this.pick('video', slot);
          })
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  filesCard() {
    Column({ space: 10 }) {
      if (this.analysisMode === 'pair') {
        this.videoSlot('a', '碎片 A（主片）')
        Divider().color('#F0F1F4')
        this.videoSlot('b', '碎片 B（比对片）')
      } else {
        this.videoSlot('a', '新碎片（待匹配）')
      }
      Divider().color('#F5F6F8')
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('基准卡照片')
            .fontSize(13)
            .fontColor('#1B1F26')
          Text(this.cardName.length > 0 ? this.cardName : '未选择')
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
            this.pick('card', '');
          })
      }
      .width('100%')

      if (this.analysisMode === 'library') {
        Divider().color('#F5F6F8')
        Row({ space: 8 }) {
          Text('比对数据库')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor('#1B1F26')
          Blank()
          Button(this.librariesLoading ? '读取中' : '刷新')
            .fontSize(11)
            .height(28)
            .backgroundColor('#EEF3FF')
            .fontColor('#2C62C4')
            .enabled(!this.librariesLoading)
            .onClick(() => {
              this.loadLibraries();
            })
          Button('管理')
            .fontSize(11)
            .height(28)
            .backgroundColor('#E8F6EF')
            .fontColor('#2E9E6B')
            .onClick(() => {
              const params: LibraryRouteParams = { baseUrl: normalizeBoardUrl(this.boardUrl) };
              router.pushUrl({ url: 'pages/LibraryPage', params: params });
            })
        }
        .width('100%')
        if (this.libraryError.length > 0) {
          Text('读取数据库失败：' + this.libraryError)
            .fontSize(11)
            .fontColor('#C0392B')
        }
        if (this.libraries.length === 0) {
          Text(this.librariesLoading ? '正在读取数据库…' : '还没有数据库，请点「管理」进入「我的数据库」新建并导入碎片模型')
            .fontSize(11)
            .fontColor('#8A8F99')
            .width('100%')
        } else {
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.libraries, (lib: LibraryInfo) => {
                Text(`${lib.name} · ${this.libraryPieceCount(lib)} 片`)
                  .fontSize(12)
                  .fontColor(this.libraryId === lib.id ? '#FFFFFF' : '#5B6270')
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .borderRadius(14)
                  .backgroundColor(this.libraryId === lib.id ? '#4C8DFF' : '#EEF0F3')
                  .onClick(() => {
                    this.libraryId = lib.id;
                  })
              }, (lib: LibraryInfo) => lib.id)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          Text(this.selectedLibraryHint())
            .fontSize(10)
            .fontColor('#8A8F99')
            .width('100%')
        }
      }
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
            params: {
              pieceId: this.resultPieceId.length > 0 ? this.resultPieceId : this.pieceA,
              baseUrl: this.boardUrl,
              path: this.reportPath
            }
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
              pieceId: this.resultPieceId.length > 0 ? this.resultPieceId : this.pieceA,
              source: 'BOARD',
              baseUrl: this.boardUrl,
              demo: '',
              mode: this.resultMode,
              candidateId: this.resultCandidateId,
              libraryId: this.resultLibraryId
            };
            router.pushUrl({ url: 'pages/ResultPage', params: params });
          })
      }
    }
    .width('100%')
  }
}
