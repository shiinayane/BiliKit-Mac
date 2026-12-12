/// 接口里 `"MM:SS"` 或 `"H:MM:SS"` 形式的时长文本（搜索结果、UP 主空间投稿）。
enum RemoteClockDuration {
    /// 只接受 2 或 3 段非负整数；空段（如 `"1::30"`）、负数或其他形状都返回 nil。
    static func seconds(_ value: String) -> Int? {
        let components = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(components.count) else { return nil }
        return seconds(components: components)
    }

    /// 评论时间戳与视频时长各自识别分隔符，换算时任一段或累积值溢出都按缺失处理。
    static func seconds(components: [Substring]) -> Int? {
        var seconds = 0
        for component in components {
            guard let number = Int(component), number >= 0 else { return nil }
            let (shifted, shiftOverflow) = seconds.multipliedReportingOverflow(by: 60)
            let (sum, sumOverflow) = shifted.addingReportingOverflow(number)
            guard !shiftOverflow, !sumOverflow else { return nil }
            seconds = sum
        }
        return seconds
    }
}
