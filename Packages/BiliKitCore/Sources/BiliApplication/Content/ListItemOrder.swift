/// 为连续分页列表和收藏夹页保存条目的稳定顺序，条目本身与内容代次由调用方持有。
///
/// 调用方整体换页时重建，增删时与条目数组同步，只交回同一代尚未恢复的序号。连续移除后下标会重叠，
/// 按并入序号插到首个更大的序号之前，任意失败顺序都能恢复原有的相对位置。
package struct ListItemOrder: Equatable, Sendable {
    private var ordinals: [UInt64] = []
    private var nextOrdinal: UInt64 = 0

    package init(count: Int = 0) {
        append(count: count)
    }

    package mutating func append(count: Int) {
        let end = nextOrdinal + UInt64(count)
        ordinals.append(contentsOf: nextOrdinal..<end)
        nextOrdinal = end
    }

    package mutating func remove(at index: Int) -> UInt64 {
        ordinals.remove(at: index)
    }

    package mutating func restore(_ ordinal: UInt64) -> Int {
        let index = ordinals.firstIndex { $0 > ordinal } ?? ordinals.count
        ordinals.insert(ordinal, at: index)
        return index
    }
}
