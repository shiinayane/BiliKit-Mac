import AppKit
import BiliModels
import Foundation
import Observation

@testable import BiliCommentsUI

/// 等待 `@Observable` 状态满足条件：每次被追踪属性变化后才重新判断，超时由测试的 time limit 兜底。
@MainActor
func waitForObservedState(_ condition: @escaping @MainActor () -> Bool) async {
    while !condition() {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = condition()
            } onChange: {
                continuation.resume()
            }
        }
    }
}

/// 由持有者在自己的隔离域内同步使用的计数等待表；计数本身由持有者保存与推进。
struct CountWaiters {
    private var pending: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// `current` 已达到 `target` 时立即恢复，否则登记到 `resume(reaching:)`。
    mutating func add(
        _ continuation: CheckedContinuation<Void, Never>,
        until target: Int,
        current: Int
    ) {
        if current >= target {
            continuation.resume()
        } else {
            pending.append((target, continuation))
        }
    }

    mutating func resume(reaching count: Int) {
        let ready = pending.filter { $0.target <= count }
        pending.removeAll { $0.target <= count }
        for waiter in ready {
            waiter.continuation.resume()
        }
    }
}

/// `VideoDetailImageLoading` 的唯一测试替身：默认全部未命中、加载不返回图；需要图片的测试按用途给出缓存命中
/// 与加载结果。
struct StubVideoDetailImageLoader: VideoDetailImageLoading {
    var lookup: (@Sendable (URL, VideoDetailImagePurpose) -> CGImage?)?
    var cachedImages: [VideoDetailImagePurpose: CGImage] = [:]
    var cachedAnimations: [VideoDetailImagePurpose: NativeAnimatedImage] = [:]
    var loadedImage: VideoDetailImage?

    func cachedImage(for url: URL, purpose: VideoDetailImagePurpose) -> CGImage? {
        lookup?(url, purpose) ?? cachedImages[purpose]
    }

    func cachedAnimation(for url: URL, purpose: VideoDetailImagePurpose) -> NativeAnimatedImage? {
        cachedAnimations[purpose]
    }

    func image(for url: URL, purpose: VideoDetailImagePurpose) async -> VideoDetailImage? {
        loadedImage
    }

    func originalData(for url: URL, purpose: VideoDetailImagePurpose) async -> Data? { nil }
}

/// 视图及其全部子孙视图，按深度优先顺序；只用来找可见控件，不依赖层级位置。
@MainActor
func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
}

/// 评论资源的引用；每次调用指向不同的 `example.invalid` 地址，因此彼此不相等。
func fixtureAssetReference() -> CommentAssetReference {
    CommentAssetReference(remoteURL: fixtureReferenceURL())
}

/// 评论外链或短链的引用；每次调用指向不同的 `example.invalid` 地址。
func fixtureLinkReference() -> CommentExternalLinkReference {
    CommentExternalLinkReference(remoteURL: fixtureReferenceURL())
}

private func fixtureReferenceURL() -> URL {
    guard let url = URL(string: "https://example.invalid/fixture/\(UUID().uuidString)") else {
        preconditionFailure("fixture 地址必须合法")
    }
    return url
}
