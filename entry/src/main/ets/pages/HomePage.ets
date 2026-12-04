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

interface ResultParams {
  pieceId: string;
  source: string;
  baseUrl: string;
}

@Entry
@Component
struct HomePage {
  @State boardUrl: string = DEFAULT_BOARD_URL;
  @State testing: boolean = false;
  @State connected: boolean = false;
  @State useBoard: boolean = false;
  @State pieces: PieceInfo[] = [];
  @State stats: RecordStats = { total: 0, accept: 0, veto: 0, today: 0 };
  @State recent: DecisionRecord[] = [];

  aboutToAppear(): void {
    this.loadUrl();
    this.loadPieces();
    this.refresh();
  }

  onPageShow(): void {
    this.refresh();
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
        this.boardUrl = v;
      }
    } catch (e) {
    }
  }

  private saveUrl(): void {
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
    try {
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync('mock/pieces.json');
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const data: PiecesFile = JSON.parse(text) as PiecesFile;
      this.pieces = data.pieces;
    } catch (e) {
      this.pieces = [];
    }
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
    this.testing = true;
    this.saveUrl();
    const ok: boolean = await MatchApi.ping(this.boardUrl);
    this.connected = ok;
    this.testing = false;
    promptAction.showToast({ message: ok ? '板端已连通' : '连不上板端，已保持演示数据', duration: 2000 });
  }

  private openPiece(piece: PieceInfo): void {
    this.saveUrl();
    const params: ResultParams = {
      pieceId: piece.id,
      source: this.useBoard ? 'BOARD' : 'MOCK',
      baseUrl: this.boardUrl
    };
    router.pushUrl({ url: 'pages/ResultPage', params: params });
  }

  build() {
    Column() {
      this.headerView()
      Scroll() {
        Column({ space: 12 }) {
          this.connectionCard()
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
        .padding({ left: 12, right: 12 })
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
          Text(this.connected ? '已连通' : '未连接')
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
      }
      .width('100%')
      .padding({ bottom: 6 })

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
              Text(piece.candidates + ' 个候选')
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
