import BiliModels

/// 按动态 ID 读一篇专栏正文的结果：新版正文，或只能在浏览器里读的旧格式。
///
/// 旧格式是接口只回 `fallback`（旧版专栏，正文是网页 HTML）：这不是失败，重试也不会变，阅读栏给出在浏览器中打开。
public enum DynamicArticleReading: Sendable, Equatable {
    case article(DynamicArticle)
    case legacyFormat
}

/// 专栏正文的读取 port；只按账户读取，本地无凭据时失败、不匿名回退（专栏只从登录后的动态页打开）。
///
/// 实现是 BiliAPI 的 `BiliDynamicArticleRepository`；失败抛出 `ContentApplicationError`，取消原样传播。
public protocol DynamicArticleRepository: Sendable {
    func article(id: DynamicID) async throws -> DynamicArticleReading
}

/// 专栏正文的读取入口。
public struct DynamicArticleUseCase: Sendable {
    private let repository: any DynamicArticleRepository

    public init(repository: any DynamicArticleRepository) {
        self.repository = repository
    }

    public func article(id: DynamicID) async throws -> DynamicArticleReading {
        try await repository.article(id: id)
    }
}
