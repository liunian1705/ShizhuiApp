/**
 * 分项分数条：一行 = 标签 + 背景条 + 前景条 + 数值
 * 用途：候选卡片里并排展示 形 / 纹 / 文 三根条（指南 7.5 要求三根分项分数条 + RMSE + 接触面积）
 */
@Component
export struct ScoreBar {
  @Prop label: string = '';
  @Prop value: number = 0;            // 0..1
  @Prop barColor: string = '#4C8DFF';
  /** 数值文字覆盖：某一"证"缺失时传 '—'，避免把 null 显示成 0.00 骗人 */
  @Prop display: string = '';

  build() {
    Row({ space: 8 }) {
      Text(this.label)
        .fontSize(12)
        .fontColor('#8A8F99')
        .width(16)

      Stack({ alignContent: Alignment.Start }) {
        // 背景轨道
        Row()
          .width('100%')
          .height(8)
          .borderRadius(4)
          .backgroundColor('#E9ECF2')
        // 前景（宽度按百分比；超出 [0,1] 已截断，避免 JSON 脏数据撑破布局）
        Row()
          .width(`${this.clamp(this.value) * 100}%`)
          .height(8)
          .borderRadius(4)
          .backgroundColor(this.barColor)
      }
      .layoutWeight(1)
      .height(8)

      Text(this.display.length > 0 ? this.display : this.value.toFixed(2))
        .fontSize(12)
        .fontColor('#333333')
        .width(34)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .margin({ top: 4 })
  }

  private clamp(v: number): number {
    if (v < 0) {
      return 0;
    }
    if (v > 1) {
      return 1;
    }
    return v;
  }
}
