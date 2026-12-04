/**
 * 历史页：接受/否决记录、统计、导出 CSV、清空
 * 对应《实施指南》9.6「否决理由能导出 CSV」
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { DecisionRecord, RecordStats } from '../model/Records';
import { RecordStore } from '../common/RecordStore';
import { CsvExport } from '../common/CsvExport';

@Entry
@Component
struct HistoryPage {
  @State records: DecisionRecord[] = [];
  @State stats: RecordStats = { total: 0, accept: 0, veto: 0, today: 0 };

  aboutToAppear(): void {
    this.load();
  }

  onPageShow(): void {
    this.load();
  }

  private load(): void {
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      return;
    }
    this.records = RecordStore.list(ctx);
    this.stats = RecordStore.stats(ctx);
  }

  private async exportCsv(): Promise<void> {
    const ctx: common.Context | undefined = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      return;
    }
    if (this.records.length === 0) {
      promptAction.showToast({ message: '还没有记录可导出', duration: 2000 });
      return;
    }
    try {
      const fileName: string = `shizhui_records_${RecordStore.dateKey(new Date())}.csv`;
      const uri: string = await CsvExport.save(ctx, CsvExport.build(this.records), fileName);
      if (uri.length === 0) {
        promptAction.showToast({ message: '已取消导出', duration: 1500 });
      } else {
        promptAction.showToast({ message: 'CSV 已保存', duration: 2000 });
      }
    } catch (e) {
      promptAction.showToast({ message: `导出失败：${(e as Error).message}`, duration: 2500 });
    }
  }

  private confirmClear(): void {
    AlertDialog.show({
      title: '清空记录',
      message: `将删除全部 ${this.records.length} 条处理记录，且无法恢复。`,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: '#C0392B',
        action: () => {
          const ctx: common.Context | undefined = this.getUIContext().getHostContext();
          if (ctx !== undefined) {
            RecordStore.clear(ctx);
            this.load();
            promptAction.showToast({ message: '已清空', duration: 1500 });
          }
        }
      }
    });
  }

  build() {
    Column() {
      this.headerView()
      Column({ space: 12 }) {
        this.statsRow()
        this.listCard()
        Row({ space: 10 }) {
          Button('导出 CSV')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .backgroundColor('#4C8DFF')
            .fontColor('#FFFFFF')
            .onClick(() => {
              this.exportCsv();
            })
          Button('清空')
            .width(96)
            .height(42)
            .fontSize(14)
            .backgroundColor('#FFFFFF')
            .fontColor('#C0392B')
            .onClick(() => {
              this.confirmClear();
            })
        }
        .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 8, bottom: 10 })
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
      Text('处理记录')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1B1F26')
      Blank()
      Text(`${this.records.length} 条`)
        .fontSize(12)
        .fontColor('#8A8F99')
    }
    .width('100%')
    .height(52)
  }

  @Builder
  statsRow() {
    Row() {
      this.statCell('今日', this.stats.today.toString(), '#1B1F26')
      this.statCell('接受', this.stats.accept.toString(), '#2E9E6B')
      this.statCell('否决', this.stats.veto.toString(), '#C0392B')
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
  }

  @Builder
  statCell(label: string, value: string, color: string) {
    Column({ space: 3 }) {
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
  listCard() {
    Column() {
      if (this.records.length === 0) {
        Column({ space: 6 }) {
          Text('还没有处理记录')
            .fontSize(13)
            .fontColor('#8A8F99')
          Text('在候选详情页点「接受」或「否决」，记录会出现在这里')
            .fontSize(11)
            .fontColor('#B9BEC7')
        }
        .width('100%')
        .padding(24)
      } else {
        List({ space: 0 }) {
          ForEach(this.records, (r: DecisionRecord) => {
            ListItem() {
              Column({ space: 4 }) {
                Row({ space: 8 }) {
                  Text(r.piece_id + ' × ' + r.candidate_id)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#1B1F26')
                  Text(r.action === 'ACCEPT' ? '接受' : '否决')
                    .fontSize(11)
                    .fontColor(r.action === 'ACCEPT' ? '#2E9E6B' : '#C0392B')
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(6)
                    .backgroundColor(r.action === 'ACCEPT' ? '#E8F6EF' : '#FDEDEB')
                  Blank()
                  Text(r.score.toFixed(3))
                    .fontSize(12)
                    .fontColor('#5B6270')
                }
                .width('100%')
                Row() {
                  Text(r.reason)
                    .fontSize(11)
                    .fontColor('#8A8F99')
                  Blank()
                  Text(r.time)
                    .fontSize(10)
                    .fontColor('#B9BEC7')
                }
                .width('100%')
              }
              .width('100%')
              .padding({ top: 10, bottom: 10, left: 14, right: 14 })
            }
          }, (r: DecisionRecord) => r.time + r.candidate_id)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .layoutWeight(1)
    .width('100%')
    .borderRadius(14)
    .backgroundColor('#FFFFFF')
    .clip(true)
  }
}
