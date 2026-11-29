import AppKit
import BiliUI

/// 网格 Coordinator 的布局：按排法建布局、把内容顺序与额外高度交给布局，以及测高单列的精测。
extension NativeGridView.Coordinator {
    /// 测高单列的布局；多列网格为 nil。
    var measuredLayout: NativeMeasuredColumnLayout<String>? {
        layout as? NativeMeasuredColumnLayout<String>
    }

    /// 按排法建布局：多列网格用组合布局，测高单列用 `NativeMeasuredColumnLayout`。
    ///
    /// 组合布局的 section provider 按容器宽度重算这一节，宽度一变由系统自己失效重排，卡片尺寸从不落后于视口宽度。
    /// 不用流式布局加 `sizeForItemAt`：流式布局在宽度变化时先按旧卡片尺寸重排，要等网格手动失效才换新尺寸，
    /// 两者之间按旧尺寸排出少一列的错列。provider 另外读 `bottomInset` 与顶部附加视图的高度，它们不属于布局环境，
    /// 变化时由 `layoutInsetsDidChange()` 手动失效。
    ///
    /// 测高单列用 `NativeMeasuredColumnLayout`：卡片高度随内容而变，组合布局要一次重测全部卡片，做不到“先估算、
    /// 再分批精测并在批间恢复锚点”（见 ARCHITECTURE「原生 AppKit 集合视图」）。行高按卡片 ID 取当前展示值测量。
    func makeLayout() -> NSCollectionViewLayout {
        switch Kind.layoutStyle {
        case .cards(let geometry):
            return NSCollectionViewCompositionalLayout { [weak self] _, environment in
                geometry.layoutSection(
                    forWidth: environment.container.effectiveContentSize.width,
                    bottomInset: self?.bottomInset ?? 0,
                    topInset: self?.decorationHost.topInset ?? 0
                )
            }
        case .measuredColumn(let maximumItemWidth):
            let layout = NativeMeasuredColumnLayout<String>()
            layout.maximumItemWidth = maximumItemWidth
            layout.bottomClearance = bottomInset
            layout.topInset = decorationHost.topInset
            layout.heightProvider = { [weak self] entry, width in
                guard let self, let presentation = self.contents[entry.itemID] else { return 1 }
                return Kind.measuredHeight(of: presentation, width: width, context: self.context)
            }
            return layout
        }
    }

    /// 末行下方或首行上方让出的高度变了：多列网格手动失效（provider 自己读），测高单列交给布局（它自己整体重排）。
    func layoutInsetsDidChange() {
        guard let measuredLayout else {
            layout.invalidateLayout()
            return
        }
        measuredLayout.bottomClearance = bottomInset
        measuredLayout.topInset = decorationHost.topInset
    }

    /// 把当前内容的顺序交给测高单列；多列网格不动作。
    ///
    /// `ids` 是内容变了、要重测高度的卡片。
    ///
    /// 由 `applySnapshot` 在交给数据源之前调用，内容原地变化时也调用：布局排版时的条目数必须与快照一致。
    func synchronizeMeasuredEntries(invalidating ids: Set<String> = []) {
        guard let measuredLayout else { return }
        measuredLayout.update(
            entries: contents.orderedIDs.enumerated().map {
                .init(indexPath: IndexPath(item: $0.offset, section: 0), itemID: $0.element)
            },
            invalidating: ids
        )
    }

    /// 重排 document 之后的测高单列精测；多列网格不动作。
    ///
    /// 会被画出来的卡片当场精测，`restoringViewport` 时每轮按视口锚点恢复；其余等宽度稳定后分批精测，批间按当时的
    /// 锚点恢复。
    ///
    /// 锚点只在滚动落定时捕获（`viewportAnchor`），用户在分批期间滚动时它已是新视野的首卡，所以批间恢复不会把视野
    /// 拉回旧位置。已建出视图的卡片不能等到分批：集合视图为视野上下各多建一段卡片，卡片视图不裁剪子视图，按估算
    /// 高度排的卡片会把内容画到相邻卡片上。
    func refineMeasuredColumn(restoringViewport: Bool) {
        guard let measuredLayout else { return }
        refinement.cancel()
        while measuredLayout.refinePendingItems(intersecting: displayedContentRect()) {
            collectionView.layoutSubtreeIfNeeded()
            if restoringViewport { restore(viewportAnchor) }
        }
        guard !measuredLayout.pendingRefinementIndexes.isEmpty else { return }
        refinement.start(after: NativeMeasuredColumnLayout<String>.refinementSettleDelay) {
            [weak self] in
            self?.refineNextMeasuredBatch() ?? false
        }
    }

    /// 精测一批并按批前的锚点恢复；没有可精测的卡片时返回 false。
    ///
    /// 与重排 document 一样置 `isResizingDocument`：精测让内容变矮时 AppKit 会夹取偏移，其间的滚动回调不能从过渡排版
    /// 重新捕获锚点、也不能判断翻页，否则随后的恢复读到的已是夹取后的锚点。恢复之后内容可能已进入近尾范围，补判一次。
    private func refineNextMeasuredBatch() -> Bool {
        guard !isReset, !isDetached, !isResizingDocument, let layout = measuredLayout else {
            return false
        }
        let anchor = viewportAnchor
        isResizingDocument = true
        let refined = layout.refineNextBatch(
            maximumCount: NativeMeasuredColumnLayout<String>.refinementBatchSize,
            prioritizing: anchor?.id
        )
        if refined {
            collectionView.layoutSubtreeIfNeeded()
            restore(anchor)
        }
        isResizingDocument = false
        if refined { viewportDidChange() }
        return refined
    }

    /// 挂回保活的网格时：摘下取消了分批精测，视口没变时重排 document 不会重新安排，在这里补上。
    func resumeMeasuredRefinementIfNeeded() {
        guard let measuredLayout, !measuredLayout.pendingRefinementIndexes.isEmpty else { return }
        refineMeasuredColumn(restoringViewport: true)
    }

    /// 视野与已建出视图的卡片合起来覆盖的范围；单列纵向排列，已建出视图的卡片是连续的一段。
    private func displayedContentRect() -> NSRect {
        collectionView.visibleItems().reduce(collectionView.visibleRect) {
            $0.union($1.view.frame)
        }
    }
}
