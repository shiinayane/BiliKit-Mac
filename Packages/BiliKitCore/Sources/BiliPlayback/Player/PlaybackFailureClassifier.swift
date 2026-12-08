@preconcurrency import AVFoundation
import BiliApplication
import BiliNetworking
import Foundation

/// 把播放准备与播放中的失败归为 `PlaybackFailureDiagnostic` 的唯一位置。
///
/// 上游地址在这里就地归成节点类别，host、路径与 query 不进入诊断；系统错误只取固定域缩写与整数码，
/// 不读 `localizedDescription` 或 userInfo 里的文本。见 SECURITY-MODEL §8。
enum PlaybackFailureClassifier {
    typealias Diagnostic = PlaybackFailureDiagnostic

    /// 起播前（bridge 准备、媒体选择）抛出的错误。
    static func preparationDiagnostic(for error: any Error) -> Diagnostic {
        switch error {
        case HTTPRangeClientError.allCandidatesFailed(let attempts):
            Diagnostic(
                stage: .index,
                details: attempts.map {
                    .source(sourceKind(for: $0.url), networkCause(for: $0.failure))
                }
            )
        case is HTTPRangeClientError, is HTTPRangeResponseError:
            Diagnostic(stage: .index)
        case AVPlayerEngineError.itemFailed:
            // 只有已被新 load 取代的迟到失败会走到这里，item 已不可读，只记阶段。
            Diagnostic(stage: .player)
        default:
            bridgeCause(for: error).map {
                Diagnostic(stage: .bridge, details: [.bridge($0)])
            } ?? Diagnostic(stage: .other)
        }
    }

    /// 系统播放器拒绝或中断 item 时的诊断：先是播放器错误及其底层错误，再是错误日志最后一项，最后是本次
    /// loopback 会话记下的上游失败。
    ///
    /// `error` 为 nil 时读 `item.error`；调用方必须在释放 item 与 loopback 会话之前调用。
    @MainActor
    static func playerDiagnostic(
        item: AVPlayerItem?,
        error: (any Error)?,
        upstreamFailures: [Diagnostic.Detail]
    ) -> Diagnostic {
        var details: [Diagnostic.Detail] = []
        var current = (error ?? item?.error).map { $0 as NSError }
        // 播放器错误与一层底层错误：AVFoundation 的 -11800 只说“无法完成”，真正的原因在底层。只取一层，
        // 加上错误日志与上游失败也不超过 `maximumDetailCount`，最近的上游失败不会被截掉。
        for _ in 0..<2 {
            guard let nsError = current else { break }
            details.append(.system(errorDomain(nsError.domain), code: nsError.code))
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if let event = item?.errorLog()?.events.last {
            details.append(.system(errorDomain(event.errorDomain), code: event.errorStatusCode))
        }
        return Diagnostic(stage: .player, details: details + upstreamFailures)
    }

    /// 一次上游请求失败的明细；loopback server 记录时调用，不保留 URL。
    static func sourceFailure(_ error: any Error, from url: URL) -> Diagnostic.Detail {
        .source(sourceKind(for: url), networkCause(for: error))
    }

    static func sourceKind(for url: URL) -> Diagnostic.SourceKind {
        guard let host = url.host?.lowercased() else { return .other }
        if host.hasSuffix(".mcdn.bilivideo.cn") || host.hasSuffix(".mcdn.bilivideo.com")
            || host == "szbdyd.com" || host.hasSuffix(".szbdyd.com")
        {
            return .pcdn
        }
        if PlaybackDispatchOrdering.isDispatch(url) {
            return .dispatch
        }
        switch PlaybackSourceClassifier.category(for: url) {
        case .akamai: return .akamai
        case .bilivideo: return host.hasPrefix("upos-") ? .upos : .edge
        case nil: return .other
        }
    }

    static func networkCause(for error: any Error) -> Diagnostic.NetworkCause {
        switch error {
        case HTTPRangeResponseError.statusCode(let status),
            HTTPRangeResponseError.redirected(let status, location: nil):
            .httpStatus(status)
        case HTTPRangeResponseError.redirected(let status, let location?):
            .redirected(status, to: redirectTarget(location))
        case HTTPRangeResponseError.followedRedirect(let status, let location, let then):
            .followed(status, to: redirectTarget(location), then: networkCause(for: then))
        case HTTPRangeResponseError.disallowedURL:
            .disallowedURL
        case HTTPRangeResponseError.transport(_, let urlErrorCode?):
            urlErrorCause(urlErrorCode)
        case HTTPRangeResponseError.transport:
            .transport
        case is HTTPRangeResponseError:
            .invalidResponse
        case let error as URLError:
            urlErrorCause(error.errorCode)
        default:
            .transport
        }
    }

    /// 重定向目标未经来源策略复核，scheme、IP literal 与端口都可能是任意值，先于节点类别判定。
    private static func redirectTarget(_ url: URL) -> Diagnostic.RedirectTarget {
        let host: Diagnostic.RedirectTarget.Host =
            if url.scheme?.lowercased() != "https" {
                .insecure
            } else if url.host.map(PublicHTTPSURLPolicy.isIPAddress) == true {
                .ipLiteral
            } else {
                .source(sourceKind(for: url))
            }
        return Diagnostic.RedirectTarget(host: host, port: url.port)
    }

    private static func urlErrorCause(_ code: Int) -> Diagnostic.NetworkCause {
        switch URLError.Code(rawValue: code) {
        case .timedOut: .timedOut
        case .cannotFindHost, .dnsLookupFailed: .dnsFailed
        case .cannotConnectToHost: .cannotConnect
        case .networkConnectionLost: .connectionLost
        case .notConnectedToInternet: .offline
        case .secureConnectionFailed, .serverCertificateUntrusted,
            .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
            .serverCertificateNotYetValid, .clientCertificateRejected,
            .clientCertificateRequired:
            .secureConnectionFailed
        default: .urlError(code)
        }
    }

    private static func errorDomain(_ domain: String) -> Diagnostic.ErrorDomain {
        switch domain {
        case AVFoundationErrorDomain: .avFoundation
        case "CoreMediaErrorDomain": .coreMedia
        case NSURLErrorDomain: .url
        case NSPOSIXErrorDomain: .posix
        case NSOSStatusErrorDomain: .osStatus
        default: .other
        }
    }

    private static func bridgeCause(for error: any Error) -> Diagnostic.BridgeCause? {
        switch error {
        case DASHToHLSBridgeError.missingCompleteMediaLength:
            .missingMediaLength
        case DASHToHLSBridgeError.disallowedMediaSource:
            .disallowedSource
        case DASHToHLSBridgeError.subtitleCatalogTimedOut,
            DASHToHLSBridgeError.inconsistentSubtitleTimeline,
            is WebVTTEncoderError, is NativeSubtitleSourceError:
            .subtitle
        case is DASHToHLSBridgeError, is AVPlayerEngineError:
            .invalidTracks
        case is SIDXParserError:
            .invalidSegmentIndex
        case is InitializationSegmentLoaderError, is AudioFormatMetadataParserError,
            is VideoDynamicRangeParserError:
            .invalidInitialization
        case is HLSPlaylistBuilderError:
            .playlist
        case is LoopbackPlaybackServerError, is LoopbackGeneratedResourceError:
            .loopback
        default:
            nil
        }
    }
}
