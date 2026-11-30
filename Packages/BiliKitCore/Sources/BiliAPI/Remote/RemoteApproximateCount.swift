import Foundation

/// 接口按中文排好的近似计数文字：「25.4万」「1.2亿」「13」解析回整数。
///
/// App 端推荐卡片的角标与动态里内嵌视频的播放、弹幕数共用这一份；认不出（「-」「--」、空串、负数、超出范围）一律为 nil，
/// 调用方按缺失处理，不猜。无状态。
enum RemoteApproximateCount {
    static func value(_ text: String) -> Int64? {
        var number = text.trimmingCharacters(in: .whitespaces)
        var multiplier: Double = 1
        if number.hasSuffix("万") {
            multiplier = 10_000
            number.removeLast()
        } else if number.hasSuffix("亿") {
            multiplier = 100_000_000
            number.removeLast()
        }
        // `Int64(exactly:)` 而不是 `Int64(_:)`：后者遇到超出范围的值（如「99999999999999999999」）会让进程崩溃。
        guard !number.isEmpty,
            number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
            let value = Double(number),
            value >= 0,
            let count = Int64(exactly: (value * multiplier).rounded())
        else {
            return nil
        }
        return count
    }
}
