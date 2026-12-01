import AppKit
import BiliModels
import Testing

@testable import BiliCommentsUI

/// 评论正文（也是动态与专栏正文）的换行：按词换行，行首不出现闭合标点、英文单词不从中间拆开；行首的开括号保留整个字宽，
/// 不与下一个字叠在一起。
@Suite(.timeLimit(.minutes(1)))
struct CommentTextLineLayoutTests: PlaybackSidebarFixtures {
    /// 行首的开括号保留整个字宽，不被系统裁掉半宽后盖住下一个字（「《上」叠在一起）；依赖的系统行为见
    /// `NativePlaybackSidebarTextLayout.keepOpeningBracketsWhole`。
    @Test
    @MainActor
    func anOpeningBracketAtTheStartOfALineKeepsItsFullWidth() throws {
        let message = "《上古》据韩媒MTN报道，由于《上古世纪编年史》销量远低于预期，开发商陷入经营困境"
        let rendered = makeCommentTextRenderer(resolveURL: { _, _ in nil }).render(
            CommentContent(message: message),
            scope: NativePlaybackCommentTextScope(
                subject: .video(aid: 1),
                rootID: CommentID(rawValue: 14),
                revision: 1
            )
        )
        let source = message as NSString
        let midLine = source.range(of: "《").location
        let lineStart = source.range(of: "《", options: .backwards).location
        let layout = TextKit2Lines(rendered.attributedString)
        // 找一个让第二个「《」正好落在行首的宽度。
        let width = try #require(
            stride(from: 100.0, through: 300.0, by: 0.5).first { width in
                layout.lines(width: width).contains { $0.start == lineStart }
            }
        )
        let lines = layout.lines(width: width)
        func advance(at character: Int) -> CGFloat {
            guard let line = lines.last(where: { $0.start <= character }) else { return 0 }
            let local = character - line.paragraphStart
            return line.fragment.locationForCharacter(at: local + 1).x
                - line.fragment.locationForCharacter(at: local).x
        }

        #expect(abs(advance(at: lineStart) - advance(at: midLine)) < 0.5)
    }

    /// 正文按词换行：在任何宽度下，行首都不是「，。？」这类闭合标点，英文单词也不从中间拆开；中文照常逐字换行。
    @Test
    @MainActor
    func bodyWrapsByWordSoNoLineStartsWithClosingPunctuationOrSplitsAWord() {
        let message = "这一期真的很用心？后面的文字，还有explanations与“引号”。结束了！再写几个字凑满一行。"
        let rendered = makeCommentTextRenderer().render(
            CommentContent(message: message),
            scope: NativePlaybackCommentTextScope(
                subject: .video(aid: 1),
                rootID: CommentID(rawValue: 16),
                revision: 1
            )
        ).attributedString
        let text = rendered.string as NSString
        let word = text.range(of: "explanations")
        let closing = Set("，。？！、」”".utf16)
        let layout = TextKit2Lines(rendered)

        var violations: [String] = []
        for width in stride(from: 100.0, through: 300.0, by: 1.0) {
            for line in layout.lines(width: width) {
                let first = line.start
                if first > 0, closing.contains(text.character(at: first)) {
                    violations.append(
                        "\(width)：行首「\(text.substring(with: NSRange(location: first, length: 1)))」"
                    )
                }
                if first > word.location, first < NSMaxRange(word) {
                    violations.append("\(width)：拆开了单词")
                }
            }
        }

        #expect(violations.isEmpty, "\(violations.prefix(5))")
    }
}

/// 与正文文本视图同一套 TextKit 2 排版：给定宽度排出各行，行首的字符偏移与所在段落的起点。
@MainActor
private struct TextKit2Lines {
    struct Line {
        let start: Int
        let paragraphStart: Int
        let fragment: NSTextLineFragment
    }

    private let container = NativeTextKit.makeContainer()

    init(_ text: NSAttributedString) {
        let storage = (container.textLayoutManager?.textContentManager as? NSTextContentStorage)?
            .textStorage
        storage?.setAttributedString(text)
    }

    func lines(width: CGFloat) -> [Line] {
        guard let layoutManager = container.textLayoutManager else { return [] }
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        var lines: [Line] = []
        layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.location,
            options: [.ensuresLayout]
        ) { fragment in
            let paragraphStart =
                NativeTextKit.offset(of: fragment.rangeInElement.location, in: layoutManager) ?? 0
            for line in fragment.textLineFragments {
                lines.append(
                    Line(
                        start: paragraphStart + line.characterRange.location,
                        paragraphStart: paragraphStart,
                        fragment: line
                    )
                )
            }
            return true
        }
        return lines
    }
}
