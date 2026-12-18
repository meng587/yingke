/**
 * 统一返回箭头：两条细线段组成的几何居中 chevron。
 * 文字字形「‹」在不同字体下会偏斜，全应用的返回键统一用这个组件绘制。
 */
@Component
export struct NavChevron {
  @Prop colorStr: string = '#1C2B24';
  @Prop sz: number = 1;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(11 * this.sz)
        .height(2.4 * this.sz)
        .borderRadius(1.2 * this.sz)
        .backgroundColor(this.colorStr)
        .rotate({ angle: -45 })
        .translate({ x: 0, y: -3.4 * this.sz })
      Row()
        .width(11 * this.sz)
        .height(2.4 * this.sz)
        .borderRadius(1.2 * this.sz)
        .backgroundColor(this.colorStr)
        .rotate({ angle: 45 })
        .translate({ x: 0, y: 3.4 * this.sz })
    }
    .width(24 * this.sz)
    .height(24 * this.sz)
  }
}