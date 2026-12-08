import Foundation

/// 所有 Range client 共用的失败分类；不保留响应正文或底层 Error 文本。
public enum HTTPRangeResponseError: Error, Sendable, Equatable {
    case disallowedURL
    case invalidRangeHeader
    case statusCode(Int)
    /// 上游回了 3xx；`location` 是 URLSession 解析出的目标，未经任何来源策略复核，只供诊断归类，
    /// 不得拿来发请求。没有可解析的 `Location` 时 URLSession 不报告重定向，按 `.statusCode` 失败。
    case redirected(statusCode: Int, location: URL?)
    case missingContentRange
    case invalidContentRange
    case mismatchedContentRange(expected: HTTPByteRange, actual: HTTPContentRange)
    case missingCompleteLength
    case mismatchedCompleteLength(expected: Int64, actual: Int64)
    case missingContentLength
    case invalidContentLength
    case mismatchedContentLength(expected: UInt64, actual: UInt64)
    case missingContentType
    case unsupportedContentType(String)
    case bodyLengthMismatch(expected: UInt64, actual: UInt64)
    case rejectedBody
    /// 上游传输失败：只留错误类型名与 `NSURLErrorDomain` 的错误码（其余域为 nil），不留错误文本或 URL。
    case transport(errorType: String, urlErrorCode: Int? = nil)

    /// 把 URLSession 等上游报告的错误归为 `.transport`；所有 Range client 都经这里，错误码的取法只有一处。
    static func transportFailure(_ error: any Error) -> HTTPRangeResponseError {
        let nsError = error as NSError
        return .transport(
            errorType: String(reflecting: type(of: error)),
            urlErrorCode: nsError.domain == NSURLErrorDomain ? nsError.code : nil
        )
    }
}

/// Range 响应头的唯一验证：精确 `206` 与 `Content-Range` 起止，按用途再要求完整长度、
/// `Content-Length` 与 `Content-Type`。
struct HTTPRangeResponseValidator: Sendable {
    let expectedRange: HTTPByteRange
    /// nil 表示不要求 `Content-Range` 的完整长度。
    var expectedCompleteLength: Int64?
    var requiresContentLength = false
    /// nil 表示不限制 `Content-Type`。
    var allowedContentTypes: Set<String>?

    func validate(_ response: URLResponse) throws -> HTTPRangeStreamResponse {
        guard let response = response as? HTTPURLResponse else {
            throw HTTPRangeResponseError.transport(
                errorType: String(reflecting: HTTPClientError.nonHTTPResponse)
            )
        }
        return try validate(statusCode: response.statusCode) {
            response.value(forHTTPHeaderField: $0)
        }
    }

    func validate(
        statusCode: Int,
        headerValue: (String) -> String?
    ) throws -> HTTPRangeStreamResponse {
        guard statusCode == 206 else {
            throw HTTPRangeResponseError.statusCode(statusCode)
        }
        guard let rawRange = headerValue("Content-Range") else {
            throw HTTPRangeResponseError.missingContentRange
        }
        let contentRange: HTTPContentRange
        do {
            contentRange = try HTTPContentRange.parse(rawRange)
        } catch {
            throw HTTPRangeResponseError.invalidContentRange
        }
        guard contentRange.start == expectedRange.start,
            contentRange.endInclusive == expectedRange.endInclusive
        else {
            throw HTTPRangeResponseError.mismatchedContentRange(
                expected: expectedRange,
                actual: contentRange
            )
        }
        if let expectedCompleteLength {
            guard let completeLength = contentRange.completeLength else {
                throw HTTPRangeResponseError.missingCompleteLength
            }
            guard completeLength == expectedCompleteLength else {
                throw HTTPRangeResponseError.mismatchedCompleteLength(
                    expected: expectedCompleteLength,
                    actual: completeLength
                )
            }
        }
        if requiresContentLength {
            guard let rawLength = headerValue("Content-Length") else {
                throw HTTPRangeResponseError.missingContentLength
            }
            guard let contentLength = UInt64(rawLength) else {
                throw HTTPRangeResponseError.invalidContentLength
            }
            guard contentLength == expectedRange.length else {
                throw HTTPRangeResponseError.mismatchedContentLength(
                    expected: expectedRange.length,
                    actual: contentLength
                )
            }
        }
        let contentType = headerValue("Content-Type").map {
            $0.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        }
        if let allowedContentTypes {
            guard let contentType else {
                throw HTTPRangeResponseError.missingContentType
            }
            guard allowedContentTypes.contains(contentType) else {
                throw HTTPRangeResponseError.unsupportedContentType(contentType)
            }
        }
        return HTTPRangeStreamResponse(
            contentRange: contentRange,
            contentLength: expectedRange.length,
            contentType: contentType
        )
    }
}

extension Dictionary where Key == String, Value == String {
    /// 去掉不能随媒体 Range 请求离开进程的 `Cookie`、`Authorization`，以及由 client 自己设置的 `Range`。
    package func removingCredentialAndRangeHeaders() -> [String: String] {
        filter { name, _ in
            ["Cookie", "Authorization", "Range"].allSatisfy {
                name.caseInsensitiveCompare($0) != .orderedSame
            }
        }
    }
}

extension URLRequest {
    /// 以过滤后的调用方 header 与单一 Range 头构造 GET 请求。
    static func rangeGET(
        _ url: URL,
        rangeHeader: String,
        headers: [String: String]
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (name, value) in headers.removingCredentialAndRangeHeaders() {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(rangeHeader, forHTTPHeaderField: "Range")
        return request
    }
}
