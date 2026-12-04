/**
 * 详情页：配准剖面图 + 三项证据 + RMSE/接触面积 + 接受/否决（写入本地记录）
 * 对应《实施指南》7.5 人在回路、9.2 ④ 详情页
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import {
  CandidateItem,
  VETO_REASONS,
  formatScore,
  formatRmse,
  formatSub
} from '../model/Candidate';
import { ScoreBar } from '../components/ScoreBar';
import { ImageLoader } from '../common/ImageLoader';
import { RecordStore } from '../common/RecordStore';

interface DetailParams {
  pieceId?: string;
  candidate?: string;
  source?: string;
  baseUrl?: string;
}

@Entry
@Component
struct DetailPage {
  @State pieceId: string = 'P03';
  @State source: string = 'MOCK';
  @State baseUrl: string = '';
  @State item: CandidateItem = {
    rank: 1,
    piece_id: 'P07',
    score: 0,
    shape: 0,
    pattern: null,
    text: null,
    rmse_mm: 0,
    contact_ratio: 0,
    section_img: ''
  };
  @State sectionImage: image.PixelMap | null = null;
  @State imageLoading: boolean = true;
  @State vetoOpen: boolean = false;
  @State done: boolean = false;

  aboutToAppear(): void {
    const params: DetailParams = router.getParams() as DetailParams;
    if (params !== undefined && params !== null) {
      if (params.pieceId !== undefined && params.pieceId.length > 0) {
        this.pieceId = params.pieceId;
      }
      if (params.source !== undefined && params.source.length > 0) {
        this.source = params.source;
      }
      if (params.baseUrl !== undefined) {
        this.baseUrl = params.baseUrl;
      }
      if (params.candidate !== undefined && params.candidate.length > 0) {
        this.item = JSON.parse(params.candidate) as CandidateItem;
      }
    }
    this.loadSectionImage();
  }

  private async loadSectionImage(): Promise<void> {
    this.imageLoading = true;
    const path: string = this.item.section_img;
    if (path.length === 0) {
      this.imageLoading = false;
      return;
    }
    const name: string = path.substring(path.lastIndexOf('/') + 1);

    if (this.source === 'BOARD' && this.baseUrl.length > 0) {
      const pm: image.PixelMap | undefined = await ImageLoader.fromUrl(this.baseUrl + '/assets/' + path);
      if (pm !== undefined) {
        this.sectionImage = pm;
        this.imageLoading = false;
        return;
      }
    }

    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      const local: image.PixelMap | undefined = await ImageLoader.fromRawfile(ctx, 'mock/sections/' + name);
      if (local !== undefined) {
        this.sectionImage = local;
      }
    }
    this.imageLoading = false;
  }

  private record(action: string, reason: string): void {
    if (this.done) {
      return;
    }
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      promptAction.showToast({ message: '拿不到 Context，记录失败', duration: 2000 });
      return;
    }
    RecordStore.add(ctx, {
      piece_id: this.pieceId,
      candidate_id: this.item.piece_id,
      action: action,
      reason: reason,
      score: this.item.score,
      time: RecordStore.now()
    });
    this.done = true;
    promptAction.showToast({
      message: action === 'ACCEPT' ? '已接受，记录已保存' : `已否决：${reason}`,
      duration: 1500
    });
    setTimeout(() => {
      router.back();
    }, 700);
  }

  build() {
    Column() {
      this.headerView()
      Scroll() {
        Column({ space: 12 }) {
          this.summaryCard()
          this.imageCard()
          if (this.done) {
            this.doneBar()
          } else if (this.vetoOpen) {
            this.vetoPanel()
          } else {
            this.actionBar()
          }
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
      Column({ space: 2 }) {
        Text(`${this.pieceId} × ${this.item.piece_id}`)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1B1F26')
        Text(`候选详情 · 排名 ${this.item.rank}`)
          .fontSize(11)
          .fontColor('#8A8F99')
      }
      .alignItems(HorizontalAlign.Start)
      Blank()
      Text(this.source === 'BOARD' ? '板端' : '演示')
        .fontSize(11)
        .fontColor(this.source === 'BOARD' ? '#2E9E6B' : '#C98A00')
    }
    .width('100%')
    .height(56)
  }

  @Builder
  summaryCard() {
    Column({ space: 10 }) {
      Row() {
        Column({ space: 2 }) {
          Text(formatScore(this.item.score))
            .fontSize(32)
            .fontWeight(FontWeight.Bold)
            .fontColor('#1B1F26')
          Text('综合置信度')
            .fontSize(11)
            .fontColor('#8A8F99')
        }
        .alignItems(HorizontalAlign.Start)
        Blank()
        Column({ space: 4 }) {
          Text(`RMSE ${formatRmse(this.item.rmse_mm)}`)
            .fontSize(12)
            .fontColor('#5B6270')
          Text(`接触 ${this.item.contact_ratio.toFixed(2)}`)
            .fontSize(12)
            .fontColor('#5B6270')
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')

      ScoreBar({ label: '形', value: this.item.shape, barColor: '#4C8DFF' })
      ScoreBar({
        label: '纹',
        value: this.item.pattern === null ? 0 : this.item.pattern,
        barColor: '#34C08A',
        display: formatSub(this.item.pattern)
      })
      ScoreBar({
        label: '文',
        value: this.item.text === null ? 0 : this.item.text,
        barColor: '#B07CF5',
        display: formatSub(this.item.text)
      })
    }
    .width('100%')
    .padding(16)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  imageCard() {
    Column({ space: 8 }) {
      Row() {
        Text('配准剖面')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        Text('沿断口法向切开，看两片贴合')
          .fontSize(10)
          .fontColor('#8A8F99')
      }
      .width('100%')

      Stack({ alignContent: Alignment.Center }) {
        if (this.sectionImage !== null) {
          Image(this.sectionImage)
            .width('100%')
            .height(190)
            .objectFit(ImageFit.Contain)
            .borderRadius(8)
        } else {
          Column({ space: 6 }) {
            Text(this.imageLoading ? '剖面图加载中…' : '剖面图不可用')
              .fontSize(12)
              .fontColor('#8A8F99')
            Text('板端可在 /assets/' + this.item.section_img + ' 提供图片')
              .fontSize(10)
              .fontColor('#B9BEC7')
          }
        }
      }
      .width('100%')
      .height(190)
      .borderRadius(8)
      .backgroundColor('#F5F6F8')
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionBar() {
    Row({ space: 10 }) {
      Button('接受')
        .layoutWeight(1)
        .height(44)
        .fontSize(15)
        .backgroundColor('#2E9E6B')
        .fontColor('#FFFFFF')
        .onClick(() => {
          this.record('ACCEPT', '接受');
        })
      Button('否决')
        .layoutWeight(1)
        .height(44)
        .fontSize(15)
        .backgroundColor('#FFFFFF')
        .fontColor('#C0392B')
        .onClick(() => {
          this.vetoOpen = true;
        })
    }
    .width('100%')
  }

  @Builder
  vetoPanel() {
    Column({ space: 8 }) {
      Row() {
        Text('否决理由（必选）')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1B1F26')
        Blank()
        Text('取消')
          .fontSize(12)
          .fontColor('#8A8F99')
          .onClick(() => {
            this.vetoOpen = false;
          })
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(VETO_REASONS, (reason: string) => {
          Text(reason)
            .fontSize(13)
            .fontColor('#2C62C4')
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .margin({ right: 8, top: 6 })
            .borderRadius(14)
            .backgroundColor('#EEF3FF')
            .onClick(() => {
              this.record('VETO', reason);
            })
        }, (reason: string) => reason)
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
  doneBar() {
    Row({ space: 6 }) {
      Text('✓')
        .fontSize(13)
        .fontColor('#2E9E6B')
      Text('已记录，正在返回…')
        .fontSize(12)
        .fontColor('#2E9E6B')
    }
    .width('100%')
    .padding(12)
    .borderRadius(10)
    .backgroundColor('#E8F6EF')
  }
}
