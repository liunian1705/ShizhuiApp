/**
 * 引导页：板端连接、数据源切换、碎片选择、今日概况、最近记录
 * 对应《实施指南》9.2 ① 引导页
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { PieceInfo, PiecesFile } from '../model/Piece';
import { DecisionRecord, RecordStats } from '../model/Records';
import { RecordStore } from '../common/RecordStore';
import { MatchApi, DEFAULT_BOARD_URL } from '../common/MatchApi';
import { normalizeBoardUrl } from '../common/BoardUrl';
import { scanBarcode, scanCore } from '@kit.ScanKit';

interface ResultParams {
  pieceId: string;
  source: string;
  baseUrl: string;
  demo: string;
}

interface LibraryParams {
  baseUrl: string;
}

@Entry
@Component
struct HomePage {
  @State boardUrl: string = DEFAULT_BOARD_URL;
  @State testing: boolean = false;
  @State connected: boolean = false;
  @State boardVersion: string = '';
  @State todayNew: number = 0;
  @State useBoard: boolean = false;
  @State pieces: PieceInfo[] = [];
  @State customPieces: PieceInfo[] = [];
  @State stats: RecordStats = { total: 0, accept: 0, veto: 0, today: 0 };
  @State recent: DecisionRecord[] = [];
  @State newOpen: boolean = false;
  @State newId: string = '';
  @State newName: string = '';
  @State newDemo: string = 'P03';

  aboutToAppear(): void {
    this.loadUrl();
    this.loadPieces();
    this.refresh();
  }

  onPageShow(): void {
    this.refresh();
    this.refreshTodayNew();
  }

  private hostContext(): common.Context | undefined {
    return this.getUIContext().getHostContext();
  }

  private loadUrl(): void {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
      const v: string = store.getSync('board_url', DEFAULT_BOARD_URL) as string;
      if (v !== undefined && v.length > 0) {
        this.boardUrl = normalizeBoardUrl(v);
      }
    } catch (e) {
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

  private loadPieces(): void {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    let builtin: PieceInfo[] = [];
    try {
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync('mock/pieces.json');
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const data: PiecesFile = JSON.parse(text) as PiecesFile;
      builtin = data.pieces;
    } catch (e) {
      builtin = [];
    }
    this.customPieces = this.loadCustomPieces(ctx);
    this.pieces = builtin.concat(this.customPieces);
    this.refreshTodayNew();
  }

  private loadCustomPieces(ctx: common.Context): PieceInfo[] {
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_pieces' });
      const raw: string = store.getSync('custom', '[]') as string;
      return JSON.parse(raw) as PieceInfo[];
    } catch (e) {
      return [];
    }
  }

  private persistCustomPieces(ctx: common.Context): void {
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: 'shizhui_pieces' });
      store.putSync('custom', JSON.stringify(this.customPieces));
      store.flush().catch(() => {
      });
    } catch (e) {
    }
  }

  /** 取下一个可用片号：扫描已有 P 数字编号，取 max+1；非 P 编号忽略 */
  private suggestNextId(): string {
    const re: RegExp = new RegExp('^P(\\d+)$');
    let max: number = 0;
    for (let i = 0; i < this.pieces.length; i++) {
      const m: RegExpMatchArray | null = this.pieces[i].id.match(re);
      if (m !== null) {
        const n: number = Number.parseInt(m[1], 10);
        if (n > max) {
          max = n;
        }
      }
    }
    const next: number = max + 1;
    return 'P' + (next < 10 ? '0' + next.toString() : next.toString());
  }

  private openNew(): void {
    this.newId = this.suggestNextId();
    this.newName = '';
    this.newDemo = 'P03';
    this.newOpen = true;
  }

  private validId(id: string): boolean {
    if (id.length === 0) {
      return false;
    }
    for (let i = 0; i < id.length; i++) {
      const c: string = id.charAt(i);
      const ok: boolean = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
        (c >= '0' && c <= '9') || c === '_' || c === '-';
      if (!ok) {
        return false;
      }
    }
    return true;
  }

  private saveNew(): void {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    const id: string = this.newId.trim().toUpperCase();
    if (!this.validId(id)) {
      promptAction.showToast({ message: '片号只能用字母、数字、- 和 _', duration: 2000 });
      return;
    }
    for (let i = 0; i < this.pieces.length; i++) {
      if (this.pieces[i].id === id) {
        promptAction.showToast({ message: `片号 ${id} 已存在`, duration: 2000 });
        return;
      }
    }
    const name: string = this.newName.trim().length > 0 ? this.newName.trim() : '自定义碎片';
    const piece: PieceInfo = {
      id: id,
      name: name,
      candidates: 3,
      demo: this.newDemo,
      custom: true,
      created: RecordStore.dateKey(new Date())
    };
    this.customPieces.push(piece);
    this.persistCustomPieces(ctx);
    this.pieces = this.pieces.concat([piece]);
    this.refreshTodayNew();
    this.newOpen = false;
    promptAction.showToast({ message: `已新建 ${id}`, duration: 1500 });
  }

  private refresh(): void {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    this.stats = RecordStore.stats(ctx);
    this.recent = RecordStore.list(ctx).slice(0, 3);
  }

  private async testConnection(): Promise<void> {
    if (this.testing) {
      return;
    }
    this.saveUrl();
    if (this.boardUrl.length === 0) {
      promptAction.showToast({ message: '请先填写板端地址，例如 http://10.0.0.2:8080', duration: 2500 });
      return;
    }
    this.testing = true;
    const ok: boolean = await MatchApi.ping(this.boardUrl);
    this.connected = ok;
    this.boardVersion = ok ? await MatchApi.version(this.boardUrl) : '';
    this.testing = false;
    promptAction.showToast({ message: ok ? '板端已连通' : '连不上板端，已保持演示数据', duration: 2000 });
  }

  private async scanBoard(): Promise<void> {
    const ctx: common.Context | undefined = this.hostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableMultiMode: false,
        enableAlbum: false
      };
      const result: scanBarcode.ScanResult = await scanBarcode.startScanForResult(ctx, options);
      let value: string = result.originalValue;
      if (value === undefined || value.length === 0) {
        return;
      }
      this.boardUrl = normalizeBoardUrl(value);
      this.saveUrl();
      promptAction.showToast({ message: '已填入板端地址', duration: 1500 });
    } catch (e) {
      promptAction.showToast({ message: '未完成扫码', duration: 1500 });
    }
  }

  private refreshTodayNew(): void {
    const today: string = RecordStore.dateKey(new Date());
    let n: number = 0;
    for (let i = 0; i < this.customPieces.length; i++) {
      const created: string | undefined = this.customPieces[i].created;
      if (created !== undefined && created.startsWith(today)) {
        n++;
      }
    }
    this.todayNew = n;
  }

  private openPiece(piece: PieceInfo): void {
    this.saveUrl();
    const params: ResultParams = {
      pieceId: piece.id,
      source: this.useBoard ? 'BOARD' : 'MOCK',
      baseUrl: this.boardUrl,
      demo: piece.demo === undefined ? '' : piece.demo
    };
    router.pushUrl({ url: 'pages/ResultPage', params: params });
  }

  build() {
    Column() {
      this.headerView()
      Scroll() {
        Column({ space: 12 }) {
          this.connectionCard()
          this.actionCard()
          this.statsCard()
          this.piecesCard()
          this.recentCard()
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
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text('拾缀')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1B1F26')
        Text('文物碎片智能缀合')
          .fontSize(11)
          .fontColor('#8A8F99')
      }
      .alignItems(HorizontalAlign.Start)
      Blank()
      Button('历史记录')
        .fontSize(12)
        .height(30)
        .padding({ left: 10, right: 10 })
        .backgroundColor('#FFFFFF')
        .fontColor('#4C8DFF')
        .onClick(() => {
          router.pushUrl({ url: 'pages/HistoryPage' });
        })
    }
    .width('100%')
    .height(56)
  }

  @Builder
  connectionCard() {
    Column({ space: 10 }) {
      Row() {
        Text('板端连接')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        if (this.testing) {
          Text('检测中…')
            .fontSize(12)
            .fontColor('#C98A00')
        } else {
          Text(this.connected ? (this.boardVersion.length > 0 ? `已连通 · ${this.boardVersion}` : '已连通') : '未连接')
            .fontSize(12)
            .fontColor(this.connected ? '#2E9E6B' : '#8A8F99')
        }
      }
      .width('100%')

      Row({ space: 8 }) {
        TextInput({ text: this.boardUrl, placeholder: 'http://192.168.1.100:8080' })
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
        Button(this.testing ? '检测中…' : '检测')
          .fontSize(12)
          .height(34)
          .padding({ left: 14, right: 14 })
          .backgroundColor('#4C8DFF')
          .fontColor('#FFFFFF')
          .enabled(!this.testing)
          .onClick(() => {
            this.testConnection();
          })
        Button('扫码')
          .fontSize(12)
          .height(34)
          .padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF')
          .fontColor('#2C62C4')
          .onClick(() => {
            this.scanBoard();
          })
      }
      .width('100%')

      Row({ space: 8 }) {
        Text('数据源')
          .fontSize(12)
          .fontColor('#8A8F99')
        this.sourceChip('演示数据', false)
        this.sourceChip('板端实时', true)
        Blank()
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
  actionCard() {
    Row({ space: 8 }) {
      Button('开始采集')
        .layoutWeight(1)
        .height(42)
        .fontSize(13)
        .backgroundColor('#4C8DFF')
        .fontColor('#FFFFFF')
        .onClick(() => {
          router.pushUrl({ url: 'pages/CapturePage' });
        })
      Button('板端任务流')
        .layoutWeight(1)
        .height(42)
        .fontSize(13)
        .backgroundColor('#FFFFFF')
        .fontColor('#2C62C4')
        .onClick(() => {
          router.pushUrl({ url: 'pages/JobPage' });
        })
      Button('我的数据库')
        .layoutWeight(1)
        .height(42)
        .fontSize(13)
        .backgroundColor('#FFFFFF')
        .fontColor('#2E9E6B')
        .onClick(() => {
          const params: LibraryParams = { baseUrl: normalizeBoardUrl(this.boardUrl) };
          router.pushUrl({ url: 'pages/LibraryPage', params: params });
        })
    }
    .width('100%')
  }

  @Builder
  sourceChip(label: string, board: boolean) {
    Text(label)
      .fontSize(12)
      .fontColor(this.useBoard === board ? '#FFFFFF' : '#5B6270')
      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
      .borderRadius(12)
      .backgroundColor(this.useBoard === board ? '#4C8DFF' : '#EEF0F3')
      .onClick(() => {
        this.useBoard = board;
      })
  }

  @Builder
  statsCard() {
    Row() {
      this.statCell('今日处理', this.stats.today.toString(), '#1B1F26')
      Divider().vertical(true).height(28).color('#EEF0F3')
      this.statCell('接受', this.stats.accept.toString(), '#2E9E6B')
      Divider().vertical(true).height(28).color('#EEF0F3')
      this.statCell('否决', this.stats.veto.toString(), '#C0392B')
      Divider().vertical(true).height(28).color('#EEF0F3')
      this.statCell('今日新增', this.todayNew.toString(), '#4C8DFF')
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
  }

  @Builder
  statCell(label: string, value: string, color: string) {
    Column({ space: 4 }) {
      Text(value)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(color)
      Text(label)
        .fontSize(11)
        .fontColor('#8A8F99')
    }
    .layoutWeight(1)
  }

  @Builder
  newPieceForm() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        TextInput({ text: this.newId, placeholder: '片号 P08' })
          .fontSize(12)
          .height(34)
          .width(110)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            this.newId = v;
          })
        TextInput({ text: this.newName, placeholder: '名称（可选）' })
          .fontSize(12)
          .height(34)
          .layoutWeight(1)
          .backgroundColor('#F5F6F8')
          .borderRadius(8)
          .onChange((v: string) => {
            this.newName = v;
          })
      }
      .width('100%')

      Row({ space: 8 }) {
        Text('演示数据')
          .fontSize(12)
          .fontColor('#8A8F99')
        this.demoChip('P03')
        this.demoChip('P07')
        this.demoChip('P01')
        Blank()
      }
      .width('100%')

      Row({ space: 8 }) {
        Button('保存')
          .fontSize(12)
          .height(32)
          .layoutWeight(1)
          .backgroundColor('#4C8DFF')
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.saveNew();
          })
        Button('取消')
          .fontSize(12)
          .height(32)
          .width(80)
          .backgroundColor('#F0F1F4')
          .fontColor('#5B6270')
          .onClick(() => {
            this.newOpen = false;
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(10)
    .borderRadius(10)
    .backgroundColor('#F8F9FB')
    .margin({ bottom: 6 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  demoChip(label: string) {
    Text(label)
      .fontSize(11)
      .fontColor(this.newDemo === label ? '#FFFFFF' : '#5B6270')
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .borderRadius(10)
      .backgroundColor(this.newDemo === label ? '#4C8DFF' : '#EEF0F3')
      .onClick(() => {
        this.newDemo = label;
      })
  }

  @Builder
  piecesCard() {
    Column({ space: 2 }) {
      Row() {
        Text('选择碎片')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        Text('演示数据 · ' + this.pieces.length + ' 片')
          .fontSize(11)
          .fontColor('#8A8F99')
        Text('＋ 新建')
          .fontSize(12)
          .fontColor('#4C8DFF')
          .padding({ left: 10, right: 2, top: 4, bottom: 4 })
          .onClick(() => {
            this.openNew();
          })
      }
      .width('100%')
      .padding({ bottom: 6 })

      if (this.newOpen) {
        this.newPieceForm()
      }

      if (this.pieces.length === 0) {
        Text('未找到内置演示数据（rawfile/mock/pieces.json）')
          .fontSize(12)
          .fontColor('#8A8F99')
          .padding(10)
      } else {
        ForEach(this.pieces, (piece: PieceInfo) => {
          Row({ space: 10 }) {
            Text(piece.id)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor('#4C8DFF')
              .width(46)
            Column({ space: 2 }) {
              Text(piece.name)
                .fontSize(13)
                .fontColor('#1B1F26')
              Text(piece.custom === true ? '自定义 · 演示数据 ' + (piece.demo === undefined ? '' : piece.demo) :
                piece.candidates + ' 个候选')
                .fontSize(11)
                .fontColor('#8A8F99')
            }
            .alignItems(HorizontalAlign.Start)
            Blank()
            Text('›')
              .fontSize(20)
              .fontColor('#B9BEC7')
          }
          .width('100%')
          .padding({ top: 10, bottom: 10 })
          .onClick(() => {
            this.openPiece(piece);
          })
          Divider().color('#F0F1F4')
        }, (piece: PieceInfo) => piece.id)
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  recentCard() {
    Column({ space: 8 }) {
      Row() {
        Text('最近处理')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        Text(this.stats.total + ' 条记录')
          .fontSize(11)
          .fontColor('#8A8F99')
      }
      .width('100%')

      if (this.recent.length === 0) {
        Text('还没有处理记录。进入候选页接受或否决一条试试。')
          .fontSize(12)
          .fontColor('#8A8F99')
      } else {
        ForEach(this.recent, (r: DecisionRecord) => {
          Row({ space: 8 }) {
            Text(r.piece_id + ' × ' + r.candidate_id)
              .fontSize(12)
              .fontColor('#1B1F26')
            Blank()
            Text(r.action === 'ACCEPT' ? '接受' : '否决')
              .fontSize(11)
              .fontColor(r.action === 'ACCEPT' ? '#2E9E6B' : '#C0392B')
            Text(r.time.substring(11, 16))
              .fontSize(11)
              .fontColor('#B9BEC7')
          }
          .width('100%')
        }, (r: DecisionRecord) => r.time + r.candidate_id)
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }
}
