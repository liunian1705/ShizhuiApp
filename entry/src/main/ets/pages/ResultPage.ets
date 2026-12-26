/**
 * 候选页：3D 碎片 + Top-3 候选（形/纹/文分数条、RMSE、接触面积）
 * 数据源：板端 POST /match（板端链路失败不会回落到演示数据）；只有显式 source=MOCK 才读取 rawfile 示例
 * 对应《实施指南》9.2 ③ 候选页
 */
import { router, display } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import {
  CandidateItem,
  MatchResult,
  LOW_CONFIDENCE,
  formatScore,
  formatRmse,
  formatSub
} from '../model/Candidate';
import { ScoreBar } from '../components/ScoreBar';
import { PairViewer } from '../components/PairViewer';
import { MatchApi, DEFAULT_BOARD_URL } from '../common/MatchApi';
import { normalizeBoardUrl } from '../common/BoardUrl';

interface ResultParams {
  pieceId?: string;
  source?: string;
  baseUrl?: string;
  demo?: string;
  mode?: string;
  candidateId?: string;
  libraryId?: string;
}

interface DetailParams {
  pieceId: string;
  candidate: string;
  source: string;
  baseUrl: string;
}

@Entry
@Component
struct ResultPage {
  @State pieceId: string = 'P03';
  @State source: string = 'MOCK';
  @State baseUrl: string = DEFAULT_BOARD_URL;
  @State demo: string = '';
  @State queryMode: string = '';
  @State queryCandidateId: string = '';
  @State queryLibraryId: string = '';
  @State result: MatchResult = {
    piece_id: 'P03',
    generated_at: '',
    elapsed_ms: 0,
    candidates: []
  };
  @State loading: boolean = true;
  @State hint: string = '';
  @State isWide: boolean = false;
  /** 当前在 3D 视图里预览的候选（点击卡片切换） */
  @State selectedId: string = '';
  /** 递增触发重播吸附动画 */
  @State replayTick: number = 0;

  aboutToAppear(): void {
    const params: ResultParams = router.getParams() as ResultParams;
    if (params !== undefined && params !== null) {
      if (params.pieceId !== undefined && params.pieceId.length > 0) {
        this.pieceId = params.pieceId;
      }
      if (params.source !== undefined && params.source.length > 0) {
        this.source = params.source;
      }
      if (params.baseUrl !== undefined && params.baseUrl.length > 0) {
        this.baseUrl = normalizeBoardUrl(params.baseUrl);
      }
      if (params.demo !== undefined && params.demo.length > 0) {
        this.demo = params.demo;
      }
      if (params.mode !== undefined) {
        this.queryMode = params.mode;
      }
      if (params.candidateId !== undefined) {
        this.queryCandidateId = params.candidateId;
      }
      if (params.libraryId !== undefined) {
        this.queryLibraryId = params.libraryId;
      }
    }
    this.isWide = this.computeWide();
    this.load();
  }

  private computeWide(): boolean {
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      return px2vp(d.width) >= 720;
    } catch (e) {
      return false;
    }
  }

  private topScore(): number {
    if (this.result.candidates.length === 0) {
      return 1;
    }
    return this.result.candidates[0].score;
  }

  private needReview(): boolean {
    return this.result.candidates.length > 0 && this.topScore() < LOW_CONFIDENCE;
  }

  /** 顶部候选的匹配强度（未按方向歧义折半） */
  private topStrength(): number {
    if (this.result.candidates.length === 0) {
      return 1;
    }
    const c: CandidateItem = this.result.candidates[0];
    return c.score_raw === undefined ? c.score : c.score_raw;
  }

  /** 顶部候选的方向是否唯一（圆断口会不唯一） */
  private topAmbiguous(): boolean {
    return this.result.candidates.length > 0 && this.result.candidates[0].ambiguous === true;
  }

  private selected(): CandidateItem | undefined {
    for (let i = 0; i < this.result.candidates.length; i++) {
      if (this.result.candidates[i].piece_id === this.selectedId) {
        return this.result.candidates[i];
      }
    }
    return undefined;
  }

  private pairAsset(): string {
    const c: CandidateItem | undefined = this.selected();
    if (c === undefined) {
      return '';
    }
    if (this.source === 'BOARD') {
      const raw: string = c.pair_glb === undefined ? '' : c.pair_glb.trim();
      if (raw.length > 0) {
        if (/^https?:\/\//i.test(raw)) {
          return raw;
        }
        return normalizeBoardUrl(this.baseUrl) + '/' + raw.replace(/^\/+/, '');
      }
      // 板端没有返回拼合 GLB 时，退回本次真实重建的单片模型
      return normalizeBoardUrl(this.baseUrl) + '/assets/20_mesh/' + encodeURIComponent(this.pieceId) + '.glb';
    }
    // 只有显式演示数据才允许读取 rawfile 演示资产
    if (c.pair_glb !== undefined && c.pair_glb.length > 0) {
      return c.pair_glb;
    }
    return 'models/piece.glb';
  }

  private modelTag(): string {
    return this.source === 'BOARD' ? '板端真实模型' : '内置演示模型';
  }

  private snapAnim(): string {
    const c: CandidateItem | undefined = this.selected();
    if (c === undefined || c.snap_anim === undefined) {
      return 'snap';
    }
    return c.snap_anim;
  }

  private matchNodeName(): string {
    const c: CandidateItem | undefined = this.selected();
    if (c === undefined || c.match_node === undefined) {
      return 'match_lines';
    }
    return c.match_node;
  }

  private contactNodeName(): string {
    const c: CandidateItem | undefined = this.selected();
    if (c === undefined || c.contact_node === undefined) {
      return 'contact_patch';
    }
    return c.contact_node;
  }

  /** 结果加载后默认预览排名第一的候选 */
  private autoSelect(): void {
    if (this.result.candidates.length > 0) {
      this.selectedId = this.result.candidates[0].piece_id;
    } else {
      this.selectedId = '';
    }
  }

  /** 点候选卡片：切到该候选的拼合预览；再点同一张卡片重播吸附动画 */
  private selectCandidate(item: CandidateItem): void {
    if (this.selectedId === item.piece_id) {
      this.replayTick++;
      return;
    }
    this.selectedId = item.piece_id;
  }

  private async load(): Promise<void> {
    this.loading = true;
    this.hint = '';
    this.selectedId = '';
    if (this.source === 'BOARD') {
      try {
        const r: MatchResult = await MatchApi.match(this.baseUrl, this.pieceId, 3,
          this.queryMode, this.queryLibraryId, this.queryCandidateId);
        this.result = r;
        // 板端把「贴得多好」和「方向是否唯一」分开返回了：
        // score 是折半后的综合分（用于排序/门禁），score_raw 才是匹配强度。
        // 只显示 46.9% 会让人以为「没配上」，其实配得很准、只是方向有多个等价解。
        if (r.candidates.length > 0) {
          const top: CandidateItem = r.candidates[0];
          const raw: number = top.score_raw === undefined ? top.score : top.score_raw;
          if (top.ambiguous === true) {
            this.hint = `匹配强度 ${formatScore(raw)}，但断口近似旋转对称，`
              + `面内存在多个等价姿态（方向唯一性低），建议结合纹饰/壁厚人工定向`;
          } else if (raw > top.score + 0.01) {
            this.hint = `匹配强度 ${formatScore(raw)}，方向唯一性高`;
          }
        }
      } catch (e) {
        // 板端链路必须展示真实结果：失败时保持 BOARD 来源并清空候选，绝不回落到演示数据
        this.result = { piece_id: this.pieceId, generated_at: '', elapsed_ms: 0, candidates: [] };
        this.hint = `板端匹配失败：${(e as Error).message}（未加载演示数据）`;
      }
      this.autoSelect();
      this.loading = false;
      return;
    }
    this.loadMock();
    this.autoSelect();
    this.loading = false;
  }

  private loadMock(): void {
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      this.hint = '拿不到 Context，无法读取演示数据';
      return;
    }
    try {
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(`mock/candidates_${this.pieceId}.json`);
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      this.result = JSON.parse(text) as MatchResult;
      return;
    } catch (e) {
    }
    // 自定义碎片：没有自己的数据文件，用创建时选择的演示数据组
    if (this.demo.length > 0) {
      try {
        const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(`mock/candidates_${this.demo}.json`);
        const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
        this.result = JSON.parse(text) as MatchResult;
        this.hint = `自定义碎片 ${this.pieceId} · 使用 ${this.demo} 的演示数据`;
        return;
      } catch (e) {
        this.hint = `没有 ${this.demo} 的演示数据，检查 rawfile/mock/candidates_${this.demo}.json`;
        return;
      }
    }
    // 内置碎片但文件缺失：回落到 P03
    try {
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync('mock/candidates_P03.json');
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      this.result = JSON.parse(text) as MatchResult;
      this.hint = `没有 ${this.pieceId} 的演示数据，已回落到 P03`;
    } catch (e) {
      this.hint = '内置演示数据读取失败，检查 rawfile/mock/candidates_P03.json';
    }
  }

  private openDetail(item: CandidateItem): void {
    const params: DetailParams = {
      pieceId: this.pieceId,
      candidate: JSON.stringify(item),
      source: this.source,
      baseUrl: this.baseUrl
    };
    router.pushUrl({ url: 'pages/DetailPage', params: params });
  }

  build() {
    Column() {
      this.headerView()
      if (this.needReview()) {
        this.reviewBanner()
      }
      if (this.hint.length > 0) {
        this.hintBar()
      }
      if (this.isWide) {
        Row({ space: 10 }) {
          this.viewer3dWide()
          this.listPanel()
        }
        .layoutWeight(1)
        .width('100%')
        .alignItems(VerticalAlign.Top)
      } else {
        this.viewer3d()
        this.listPanel()
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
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
      Text('拾缀')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
      Text(' · ' + this.pieceId)
        .fontSize(17)
        .fontColor('#1B1F26')
      Text('缀合候选')
        .fontSize(12)
        .fontColor('#8A8F99')
      Blank()
      Text('建议书')
        .fontSize(12)
        .fontColor('#4C8DFF')
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .onClick(() => {
          router.pushUrl({
            url: 'pages/ReportPage',
            params: { pieceId: this.pieceId, baseUrl: this.baseUrl }
          });
        })
      Text(this.source === 'BOARD' ? `板端 ${this.result.elapsed_ms}ms` : '演示模式')
        .fontSize(11)
        .fontColor(this.source === 'BOARD' ? '#2E9E6B' : '#C98A00')
    }
    .width('100%')
    .height(38)
  }

  @Builder
  reviewBanner() {
    Row({ space: 6 }) {
      Text('⚠')
        .fontSize(13)
        .fontColor('#8A5A00')
      Text(this.topAmbiguous()
        ? `综合分 ${formatScore(this.topScore())}（已含方向歧义折半）· 匹配强度 ${formatScore(this.topStrength())} · 方向唯一性低`
        : `置信度偏低（${formatScore(this.topScore())}），建议人工复核`)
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
  viewer3d() {
    Stack() {
      PairViewer({
        asset: this.pairAsset(),
        snapAnim: this.snapAnim(),
        matchNodeName: this.matchNodeName(),
        contactNodeName: this.contactNodeName(),
        replayTick: this.replayTick,
        modelTag: this.modelTag()
      })
        .width('100%')
        .height('100%')
    }
    .width('100%')
    .height('34%')
    .borderRadius(12)
    .clip(true)
    .backgroundColor('#E9ECF2')
    .margin({ bottom: 8 })
  }

  @Builder
  viewer3dWide() {
    Stack() {
      PairViewer({
        asset: this.pairAsset(),
        snapAnim: this.snapAnim(),
        matchNodeName: this.matchNodeName(),
        contactNodeName: this.contactNodeName(),
        replayTick: this.replayTick,
        modelTag: this.modelTag()
      })
        .width('100%')
        .height('100%')
    }
    .layoutWeight(3)
    .height('100%')
    .borderRadius(12)
    .clip(true)
    .backgroundColor('#E9ECF2')
  }

  @Builder
  listPanel() {
    Column() {
      if (this.result.candidates.length === 0) {
        this.emptyView()
      } else {
        this.candidateList()
      }
    }
    .layoutWeight(this.isWide ? 2 : 1)
    .width('100%')
    .height(this.isWide ? '100%' : undefined)
  }

  @Builder
  emptyView() {
    Column({ space: 8 }) {
      Text(this.loading ? '请求中…' : '暂无候选')
        .fontSize(14)
        .fontColor('#8A8F99')
      Button('重新加载')
        .fontSize(12)
        .height(32)
        .backgroundColor('#4C8DFF')
        .fontColor('#FFFFFF')
        .onClick(() => {
          this.load();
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
            ScoreBar({
              label: '纹',
              value: item.pattern === null ? 0 : item.pattern,
              barColor: '#34C08A',
              display: formatSub(item.pattern)
            })
            ScoreBar({
              label: '文',
              value: item.text === null ? 0 : item.text,
              barColor: '#B07CF5',
              display: formatSub(item.text)
            })
            this.cardBottom(item)
          }
          .width('100%')
          .padding(12)
          .borderRadius(12)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(item.piece_id === this.selectedId ? '#F0F6FF' : '#FFFFFF')
          .border({
            width: item.piece_id === this.selectedId ? 1.5 : 0,
            color: '#4C8DFF'
          })
          .onClick(() => {
            this.selectCandidate(item);
          })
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
      Blank()
      Text(formatScore(item.score))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
      Text('›')
        .fontSize(18)
        .fontColor('#B9BEC7')
    }
    .width('100%')
    .margin({ bottom: 4 })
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
      Text('查看详情')
        .fontSize(11)
        .fontColor('#4C8DFF')
        .padding({ left: 8, right: 2, top: 4, bottom: 4 })
        .onClick(() => {
          this.openDetail(item);
        })
    }
    .width('100%')
    .margin({ top: 8 })
  }
}
