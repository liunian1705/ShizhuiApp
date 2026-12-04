/**
 * 结果页 —— 冲刺期唯一必做页面（指南附录 E.1：「1 个结果页（3 候选 + 分数条）」）
 *
 * 组成：
 *   ① 3D 碎片（Component3D 自动场景模式：传 glb 路径 → 自带相机/光照/旋转缩放手势）
 *   ② Top-3 候选列表（三根分项条 + RMSE + 接触面积）
 *   ③ 低置信度提示（score < 0.5）
 *   ④ 否决 + 必选理由（数据源即导出 CSV 的行）
 *   ⑤ 数据源切换：内置 mock（rawfile）↔ 板端 /match，失败自动回落
 *
 * ⚠️ 官方明确：DevEco 预览器不支持 Component3D，必须真机或模拟器运行。
 * ⚠️ SceneOptions 在控件创建后不支持动态修改，换片号请用 if/else 渲染不同组件。
 */
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import {
  CandidateItem,
  MatchResult,
  VETO_REASONS,
  LOW_CONFIDENCE,
  formatScore,
  formatRmse,
  formatSub
} from '../model/Candidate';
import { ScoreBar } from '../components/ScoreBar';
import { MatchApi, DEFAULT_BOARD_URL } from '../common/MatchApi';

@Entry
@Component
struct ResultPage {
  // ==================== 3D ====================
  // 传 ResourceStr(glb) = 自动场景模式；手势不用写，框架内置
  private scene: SceneOptions = {
    scene: $rawfile('models/piece.glb'),
    modelType: ModelType.SURFACE
  };

  // ==================== 数据 ====================
  @State pieceId: string = 'P03';
  @State result: MatchResult = {
    piece_id: 'P03',
    generated_at: '',
    elapsed_ms: 0,
    candidates: []
  };
  @State loading: boolean = true;
  @State source: string = 'MOCK';                 // MOCK | BOARD
  @State boardUrl: string = DEFAULT_BOARD_URL;
  @State hint: string = '';

  // ==================== 人在回路 ====================
  @State vetoOpenRank: number = -1;               // 当前展开理由的候选 rank
  @State vetoLog: string[] = [];                  // 每行："P07,断口不符,87.1%"

  aboutToAppear(): void {
    this.loadSavedUrl();
    this.loadMock();
  }

  /** 把上次填的板端地址读回来（换网络不用重打一遍） */
  private loadSavedUrl(): void {
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const store = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
      const v: string = store.getSync('board_url', DEFAULT_BOARD_URL) as string;
      if (v !== undefined && v.length > 0) {
        this.boardUrl = v;
      }
    } catch (e) {
      // 配置读不到就走默认值，不影响页面
    }
  }

  private saveUrl(): void {
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      return;
    }
    try {
      const store = preferences.getPreferencesSync(ctx, { name: 'shizhui_cfg' });
      store.putSync('board_url', this.boardUrl);
      store.flush().then(() => {
      }).catch(() => {
      });
    } catch (e) {
      // 存不下也无所谓，下次重填
    }
  }

  // ==================== 数据加载 ====================

  /** 读 rawfile 内置 mock —— 断网、板端没跑通时的保命通道 */
  private loadMock(): void {
    try {
      const ctx: common.Context | undefined = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        throw new Error('拿不到 Context');
      }
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync('mock/candidates_P03.json');
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      this.result = JSON.parse(text) as MatchResult;
      this.source = 'MOCK';
      this.hint = '';
    } catch (e) {
      this.hint = '内置数据读取失败，检查 rawfile/mock/candidates_P03.json 是否存在';
    }
    this.loading = false;
  }

  /** 走板端；任何异常一律回落 mock，绝不白屏 */
  private async loadFromBoard(): Promise<void> {
    this.loading = true;
    this.hint = '';
    this.saveUrl();
    try {
      const r: MatchResult = await MatchApi.match(this.boardUrl, this.pieceId, 3);
      this.result = r;
      this.source = 'BOARD';
    } catch (e) {
      this.loadMock();
      this.hint = `板端未连接（${(e as Error).message}），已切换到演示模式`;
    }
    this.loading = false;
  }

  // ==================== 逻辑 ====================

  private topScore(): number {
    if (this.result.candidates.length === 0) {
      return 1;
    }
    return this.result.candidates[0].score;
  }

  private needReview(): boolean {
    return this.result.candidates.length > 0 && this.topScore() < LOW_CONFIDENCE;
  }

  private isVetoed(item: CandidateItem): boolean {
    const prefix: string = item.piece_id + ',';
    for (let i = 0; i < this.vetoLog.length; i++) {
      if (this.vetoLog[i].startsWith(prefix)) {
        return true;
      }
    }
    return false;
  }

  private vetoReasonOf(item: CandidateItem): string {
    const prefix: string = item.piece_id + ',';
    for (let i = 0; i < this.vetoLog.length; i++) {
      if (this.vetoLog[i].startsWith(prefix)) {
        return this.vetoLog[i].split(',')[1];
      }
    }
    return '';
  }

  private addVeto(item: CandidateItem, reason: string): void {
    this.vetoLog = this.vetoLog.concat([`${item.piece_id},${reason},${formatScore(item.score)}`]);
    this.vetoOpenRank = -1;
  }

  private fmtGeneratedAt(): string {
    const t: string = this.result.generated_at;
    if (t === undefined || t === null || t.length < 19) {
      return '';
    }
    return '生成于 ' + t.substring(11, 19);
  }

  // ==================== UI ====================

  build() {
    Column() {
      this.headerView()
      if (this.needReview()) {
        this.reviewBanner()
      }
      this.viewer3d()
      if (this.hint.length > 0) {
        this.hintBar()
      }
      if (this.result.candidates.length === 0) {
        this.emptyView()
      } else {
        this.candidateList()
      }
      this.bottomBar()
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor('#F5F6F8')
  }

  @Builder
  headerView() {
    Row() {
      Text('拾缀')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
      Text(' · ' + this.pieceId)
        .fontSize(18)
        .fontColor('#1B1F26')
      Text('  缀合候选')
        .fontSize(13)
        .fontColor('#8A8F99')
      Blank()
      Text(this.source === 'BOARD' ? `板端 ${this.result.elapsed_ms}ms` : '演示模式')
        .fontSize(12)
        .fontColor(this.source === 'BOARD' ? '#2E9E6B' : '#C98A00')
    }
    .width('100%')
    .height(40)
  }

  @Builder
  reviewBanner() {
    Row({ space: 6 }) {
      Text('⚠')
        .fontSize(13)
        .fontColor('#8A5A00')
      Text(`置信度偏低（${formatScore(this.topScore())}），建议人工复核`)
        .fontSize(12)
        .fontColor('#8A5A00')
    }
    .width('100%')
    .padding(8)
    .borderRadius(8)
    .backgroundColor('#FFF4D6')
    .margin({ bottom: 6 })
  }

  @Builder
  viewer3d() {
    Stack({ alignContent: Alignment.Bottom }) {
      Component3D(this.scene)
        .width('100%')
        .height('100%')
      Text('拖动旋转 · 双指缩放')
        .fontSize(11)
        .fontColor('#FFFFFF')
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .borderRadius(10)
        .backgroundColor('#66000000')
        .margin({ bottom: 8 })
    }
    .width('100%')
    .height('38%')
    .borderRadius(12)
    .clip(true)
    .backgroundColor('#E9ECF2')
    .margin({ bottom: 8 })
  }

  @Builder
  hintBar() {
    Row() {
      Text(this.hint)
        .fontSize(11)
        .fontColor('#8A5A00')
    }
    .width('100%')
    .padding(8)
    .borderRadius(8)
    .backgroundColor('#FFF9E6')
    .margin({ bottom: 6 })
  }

  @Builder
  emptyView() {
    Column({ space: 8 }) {
      Text('暂无候选')
        .fontSize(14)
        .fontColor('#8A8F99')
      Button('重新请求板端')
        .fontSize(12)
        .height(32)
        .backgroundColor('#4C8DFF')
        .fontColor('#FFFFFF')
        .onClick(() => {
          this.loadFromBoard();
        })
    }
    .layoutWeight(1)
    .width('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  candidateList() {
    List({ space: 8 }) {
      ForEach(this.result.candidates, (item: CandidateItem) => {
        ListItem() {
          Column() {
            this.cardTop(item)
            ScoreBar({ label: '形', value: item.shape, barColor: '#4C8DFF' })
            ScoreBar({ label: '纹', value: item.pattern === null ? 0 : item.pattern,
              barColor: '#34C08A', display: formatSub(item.pattern) })
            ScoreBar({ label: '文', value: item.text === null ? 0 : item.text,
              barColor: '#B07CF5', display: formatSub(item.text) })
            if (this.vetoOpenRank === item.rank) {
              this.vetoReasons(item)
            }
            this.cardBottom(item)
          }
          .width('100%')
          .padding(12)
          .borderRadius(12)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(this.isVetoed(item) ? '#F0F1F4' : '#FFFFFF')
          .opacity(this.isVetoed(item) ? 0.65 : 1)
        }
      }, (item: CandidateItem) => item.piece_id)
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
  }

  @Builder
  cardTop(item: CandidateItem) {
    Row({ space: 8 }) {
      Text(`${item.rank}`)
        .fontSize(12)
        .fontColor('#FFFFFF')
        .width(18)
        .height(18)
        .textAlign(TextAlign.Center)
        .borderRadius(9)
        .backgroundColor(item.rank === 1 ? '#4C8DFF' : '#B9BEC7')
      Text(item.piece_id)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#1B1F26')
      if (this.isVetoed(item)) {
        Text(`已否决·${this.vetoReasonOf(item)}`)
          .fontSize(11)
          .fontColor('#C0392B')
      }
      Blank()
      Text(formatScore(item.score))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
    }
    .width('100%')
    .margin({ bottom: 4 })
  }

  @Builder
  vetoReasons(item: CandidateItem) {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(VETO_REASONS, (r: string) => {
        Text(r)
          .fontSize(12)
          .fontColor('#2C62C4')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .margin({ right: 6, top: 6 })
          .borderRadius(12)
          .backgroundColor('#EEF3FF')
          .onClick(() => {
            this.addVeto(item, r);
          })
      }, (r: string) => r)
    }
    .width('100%')
  }

  @Builder
  cardBottom(item: CandidateItem) {
    Row({ space: 10 }) {
      Text(`RMSE ${formatRmse(item.rmse_mm)}`)
        .fontSize(11)
        .fontColor('#6B7280')
      Text(`接触 ${item.contact_ratio.toFixed(2)}`)
        .fontSize(11)
        .fontColor('#6B7280')
      Blank()
      Button(this.vetoOpenRank === item.rank ? '收起' : '否决')
        .fontSize(12)
        .height(28)
        .padding({ left: 12, right: 12 })
        .backgroundColor('#F0F1F4')
        .fontColor('#5B6270')
        .onClick(() => {
          this.vetoOpenRank = this.vetoOpenRank === item.rank ? -1 : item.rank;
        })
    }
    .width('100%')
    .margin({ top: 8 })
  }

  @Builder
  bottomBar() {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        TextInput({ text: this.boardUrl, placeholder: 'http://192.168.1.100:8080' })
          .fontSize(12)
          .height(32)
          .layoutWeight(1)
          .backgroundColor('#FFFFFF')
          .borderRadius(8)
          .onChange((v: string) => {
            this.boardUrl = v;
          })
        Button(this.loading ? '请求中…' : (this.source === 'BOARD' ? '重新请求' : '切到板端'))
          .fontSize(12)
          .height(32)
          .padding({ left: 12, right: 12 })
          .backgroundColor(this.source === 'BOARD' ? '#34C08A' : '#FFB84D')
          .fontColor('#FFFFFF')
          .enabled(!this.loading)
          .onClick(() => {
            this.loadFromBoard();
          })
      }
      .width('100%')

      Row() {
        Text(`已否决 ${this.vetoLog.length} 条`)
          .fontSize(11)
          .fontColor('#8A8F99')
        Blank()
        Text(this.fmtGeneratedAt())
          .fontSize(11)
          .fontColor('#8A8F99')
      }
      .width('100%')
      .height(16)
    }
    .width('100%')
    .padding({ top: 4 })
  }
}
