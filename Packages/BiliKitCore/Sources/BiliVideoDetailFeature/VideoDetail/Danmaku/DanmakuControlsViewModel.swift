import BiliApplication
import Observation

/// 只保存用户可见的弹幕开关，并把视频 lifecycle 交给 presentation port。
///
/// 它不拥有 protobuf、分段缓存、时间线或 renderer；`reset` 必须停止整条会话而非只隐藏画面。
@MainActor
@Observable
public final class DanmakuControlsViewModel: AccountRevalidationParticipant {
    public private(set) var isEnabled = true
    public private(set) var showsScrolling = true
    public private(set) var showsTop = true
    public private(set) var showsBottom = true
    public private(set) var speedLevel: DanmakuSpeedLevel
    public private(set) var opacity: DanmakuOpacity
    public private(set) var displayArea: DanmakuDisplayArea
    public private(set) var density: DanmakuDensity
    public private(set) var mergesDuplicates: Bool
    public private(set) var tintsCountBadges: Bool
    public private(set) var authenticationRevalidationGeneration = 0

    public var canAdjustDensity: Bool {
        displayArea == .full
    }

    @ObservationIgnored
    private let presentation: any DanmakuSessionControlling
    @ObservationIgnored
    private let saveSpeedLevel: @MainActor (DanmakuSpeedLevel) -> Void
    @ObservationIgnored
    private let saveOpacity: @MainActor (DanmakuOpacity) -> Void
    @ObservationIgnored
    private let saveDisplayArea: @MainActor (DanmakuDisplayArea) -> Void
    @ObservationIgnored
    private let saveDensity: @MainActor (DanmakuDensity) -> Void
    @ObservationIgnored
    private let saveMergesDuplicates: @MainActor (Bool) -> Void
    @ObservationIgnored
    private let saveTintsCountBadges: @MainActor (Bool) -> Void

    public init(
        presentation: any DanmakuSessionControlling,
        initialSpeedLevel: DanmakuSpeedLevel = .default,
        initialOpacity: DanmakuOpacity = .fullyOpaque,
        initialDisplayArea: DanmakuDisplayArea = .default,
        initialDensity: DanmakuDensity = .default,
        initialMergesDuplicates: Bool = DanmakuDuplicateMerging.defaultIsEnabled,
        initialTintsCountBadges: Bool = DanmakuDuplicateMerging.defaultTintsCountBadges,
        saveSpeedLevel: @escaping @MainActor (DanmakuSpeedLevel) -> Void = { _ in },
        saveOpacity: @escaping @MainActor (DanmakuOpacity) -> Void = { _ in },
        saveDisplayArea: @escaping @MainActor (DanmakuDisplayArea) -> Void = { _ in },
        saveDensity: @escaping @MainActor (DanmakuDensity) -> Void = { _ in },
        saveMergesDuplicates: @escaping @MainActor (Bool) -> Void = { _ in },
        saveTintsCountBadges: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.presentation = presentation
        self.speedLevel = initialSpeedLevel
        self.opacity = initialOpacity
        self.displayArea = initialDisplayArea
        self.density = initialDensity
        self.mergesDuplicates = initialMergesDuplicates
        self.tintsCountBadges = initialTintsCountBadges
        self.saveSpeedLevel = saveSpeedLevel
        self.saveOpacity = saveOpacity
        self.saveDisplayArea = saveDisplayArea
        self.saveDensity = saveDensity
        self.saveMergesDuplicates = saveMergesDuplicates
        self.saveTintsCountBadges = saveTintsCountBadges
        presentation.setSpeedLevel(initialSpeedLevel)
        presentation.setOpacity(initialOpacity)
        presentation.setDisplayArea(initialDisplayArea)
        presentation.setDensity(initialDensity)
        presentation.setMergesDuplicates(initialMergesDuplicates)
        presentation.setTintsCountBadges(initialTintsCountBadges)
        presentation.setAuthenticationInvalidationHandler { [weak self] in
            self?.authenticationRevalidationGeneration &+= 1
        }
    }

    public func selectVideo(_ identity: PlaybackItemIdentity) {
        presentation.start(for: identity)
    }

    public func reset() {
        presentation.stop()
    }

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        presentation.setEnabled(enabled)
    }

    @discardableResult
    public func toggleEnabled() -> Bool {
        setEnabled(!isEnabled)
        return isEnabled
    }

    public func setShowsScrolling(_ shows: Bool) {
        guard showsScrolling != shows else { return }
        showsScrolling = shows
        applyModeVisibility()
    }

    public func setShowsTop(_ shows: Bool) {
        guard showsTop != shows else { return }
        showsTop = shows
        applyModeVisibility()
    }

    public func setShowsBottom(_ shows: Bool) {
        guard showsBottom != shows else { return }
        showsBottom = shows
        applyModeVisibility()
    }

    public func setSpeedLevel(_ speedLevel: DanmakuSpeedLevel) {
        guard self.speedLevel != speedLevel else { return }
        self.speedLevel = speedLevel
        presentation.setSpeedLevel(speedLevel)
        saveSpeedLevel(speedLevel)
    }

    public func setOpacity(_ value: Double) {
        guard let opacity = DanmakuOpacity(value), self.opacity != opacity else {
            return
        }
        self.opacity = opacity
        presentation.setOpacity(opacity)
        saveOpacity(opacity)
    }

    public func setDisplayArea(_ displayArea: DanmakuDisplayArea) {
        guard self.displayArea != displayArea else { return }
        self.displayArea = displayArea
        presentation.setDisplayArea(displayArea)
        saveDisplayArea(displayArea)
    }

    public func setDensity(_ density: DanmakuDensity) {
        guard canAdjustDensity, self.density != density else { return }
        self.density = density
        presentation.setDensity(density)
        saveDensity(density)
    }

    public func setMergesDuplicates(_ merges: Bool) {
        guard mergesDuplicates != merges else { return }
        mergesDuplicates = merges
        presentation.setMergesDuplicates(merges)
        saveMergesDuplicates(merges)
    }

    /// 计数胶囊是否按条数着色；合并关闭时设置里不可改，这里照样记下并交给会话（会话里没有胶囊，不影响画面）。
    public func setTintsCountBadges(_ tints: Bool) {
        guard tintsCountBadges != tints else { return }
        tintsCountBadges = tints
        presentation.setTintsCountBadges(tints)
        saveTintsCountBadges(tints)
    }

    private func applyModeVisibility() {
        presentation.setModeVisibility(
            scrolling: showsScrolling,
            top: showsTop,
            bottom: showsBottom
        )
    }
}
