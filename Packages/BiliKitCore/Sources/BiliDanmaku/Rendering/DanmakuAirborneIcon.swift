import CoreGraphics

/// 空降弹幕的尾标与正文下划线共用排版结果，点击目标由渲染器维护。
struct DanmakuAirborneIcon {
    let frame: CGRect
    let underline: CGRect

    private static let canvas: CGFloat = 24
    private static let cordWidth: CGFloat = 1.8
    // 固定浅天蓝，和高赞的淡黄色区分。
    private static let skyBlue = CGColor(srgbRed: 128 / 255, green: 216 / 255, blue: 1, alpha: 1)

    /// 栅格化器在文字基线确定后调用，伞面和伞绳一起参与描边。
    func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: frame.minX, y: frame.maxY)
        context.scaleBy(x: frame.width / Self.canvas, y: -frame.height / Self.canvas)
        context.setFillColor(Self.skyBlue)
        context.setStrokeColor(Self.skyBlue)
        context.setLineWidth(Self.cordWidth)
        context.setLineCap(.round)
        for x: CGFloat in [2, 12, 22] {
            context.move(to: CGPoint(x: x, y: 10))
            context.addLine(to: CGPoint(x: 12, y: 21))
        }
        context.strokePath()
        context.fillEllipse(in: CGRect(x: 9, y: 18, width: 6, height: 6))
        context.move(to: CGPoint(x: 0, y: 12))
        context.addArc(
            center: CGPoint(x: 12, y: 12),
            radius: 12,
            startAngle: .pi,
            endAngle: 2 * .pi,
            clockwise: false
        )
        for x: CGFloat in [16, 8, 0] {
            context.addQuadCurve(to: CGPoint(x: x, y: 12), control: CGPoint(x: x + 4, y: 8))
        }
        context.fillPath()
    }
}
