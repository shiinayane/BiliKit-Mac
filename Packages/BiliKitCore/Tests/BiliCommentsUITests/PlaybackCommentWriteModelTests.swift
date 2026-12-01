import BiliApplication
import BiliModels
import Foundation
import Testing

@testable import BiliCommentsUI

/// 评论输入的写入契约：回复楼中楼里的回复时正文前加「回复 @昵称 : 」并带上被回复者的 @ 提及，直接回复根评论不加；
/// 发出成功后插进列表、清空草稿并要求收起，发送期间改过的草稿不清；失败保留草稿并说明；换了评论区（换视频、换一条
/// 动态）后草稿与回复对象作废，不会发到另一个评论区，同一评论区的侧栏重新挂上时草稿保留。
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct PlaybackCommentWriteModelTests {
    @Test
    func replyToASubReplyCarriesPrefixMentionAndUploader() async throws {
        let fixture = try await Fixture()

        fixture.model.beginReply(to: fixture.subReply)
        fixture.model.draft = "好"
        fixture.model.send()
        let toSubReply = try #require(fixture.sent.last)
        fixture.complete(.cancelled)
        fixture.model.beginReply(to: fixture.root)
        fixture.model.send()
        let toRoot = try #require(fixture.sent.last)

        #expect(toSubReply.message == "回复 @回复者 : 好")
        #expect(toSubReply.mentions == ["回复者": 8])
        #expect(toSubReply.replyTarget?.rootID == CommentID(rawValue: 1))
        #expect(toSubReply.replyTarget?.parentID == CommentID(rawValue: 2))
        #expect(toSubReply.uploaderID == 42)
        #expect(toRoot.message == "好")
        #expect(toRoot.mentions.isEmpty)
        #expect(toRoot.replyTarget?.parentID == CommentID(rawValue: 1))
    }

    @Test
    func successInsertsClearsAndCollapsesButKeepsTextTypedWhileSending() async throws {
        let fixture = try await Fixture()
        fixture.model.expand()
        fixture.model.draft = "第一条"
        fixture.model.send()
        fixture.complete(.posted(fixture.posted(id: 90)))

        #expect(fixture.model.draft.isEmpty)
        #expect(fixture.model.collapseRequestID == 1)
        #expect(fixture.comments.threads.first?.id == CommentID(rawValue: 90))

        fixture.model.draft = "第二条"
        fixture.model.send()
        fixture.model.draft = "第二条，还在写"
        fixture.complete(.posted(fixture.posted(id: 91)))

        #expect(fixture.model.draft == "第二条，还在写")
        #expect(fixture.model.collapseRequestID == 1)

        fixture.model.send()
        fixture.complete(.failed(.restricted))
        #expect(fixture.model.draft == "第二条，还在写")
        guard case .failed(.write(let report)) = fixture.model.phase else {
            Issue.record("失败应停在说明上")
            return
        }
        #expect(report.failure == .restricted)
    }

    /// 窗口里另一条评论（可能在另一个评论区）还在途时协调者不放行：已登录时说明的是这个原因，不是「需要登录」。
    @Test
    func aPostRefusedWhileAnotherIsInFlightSaysSo() async throws {
        let fixture = try await Fixture()
        fixture.refusePosts()
        fixture.model.draft = "好"

        fixture.model.send()

        #expect(fixture.model.phase == .failed(.anotherPostInFlight))
        #expect(fixture.model.draft == "好")
    }

    /// 发出后离开那一条动态（侧栏拆除、评论区清空），结果在离开后才到：草稿仍属于那个评论区，照样清空并收起；否则
    /// 回到那一条时已发出的文字还在，回车会再发一次。
    @Test
    func aPostThatLandsAfterLeavingDoesNotLeaveTheSentTextBehind() async throws {
        let fixture = try await Fixture()
        fixture.model.subjectDidChange()
        fixture.model.expand()
        fixture.model.draft = "已经发出的那句"
        fixture.model.send()

        fixture.comments.reset()
        fixture.complete(.posted(fixture.posted(id: 9)))
        fixture.comments.activate(subject: .video(aid: 700_001))
        fixture.model.subjectDidChange()

        #expect(fixture.model.draft.isEmpty)
        #expect(!fixture.model.isExpanded)
    }

    /// 动态详情的侧栏离开时整块拆除：换到另一条动态期间没有变化回调，下一次挂上时才核对，草稿不能留给新的评论区；
    /// 同一评论区再挂上（被播放页盖住后回来）草稿还在。
    @Test
    func changingTheSubjectDropsTheDraftButARemountOnTheSameSubjectKeepsIt() async throws {
        let fixture = try await Fixture()
        fixture.model.subjectDidChange()
        fixture.model.beginReply(to: fixture.subReply)
        fixture.model.draft = "给这一条的回复"

        fixture.model.subjectDidChange()
        #expect(fixture.model.draft == "给这一条的回复")
        #expect(fixture.model.activeReplyContext != nil)

        fixture.comments.activate(subject: CommentSubjectIdentity(type: 17, oid: 1_276_810_867))
        fixture.model.subjectDidChange()

        #expect(fixture.model.draft.isEmpty)
        #expect(fixture.model.activeReplyContext == nil)
        #expect(!fixture.model.isExpanded)
    }

    /// 记下交给协调者的请求与它的结局回调。
    @MainActor
    private final class PostRecorder {
        var sent: [CommentPostRequest] = []
        var pending: (@MainActor (CommentPostOutcome) -> Void)?
        /// 协调者是否放行；false 模拟窗口里另一条评论还在途。
        var acceptsPosts = true
    }

    /// 一个视频评论区（根评论 1 与它的回复 2）、记录请求的写入模型与手动给出的结局。
    @MainActor
    private final class Fixture {
        let comments: PlaybackCommentsViewModel
        let model: PlaybackCommentWriteModel
        let root: BiliModels.Comment
        let subReply: BiliModels.Comment
        private let recorder = PostRecorder()
        var sent: [CommentPostRequest] { recorder.sent }

        init() async throws {
            root = Self.comment(1, rootID: nil, mid: "7", name: "楼主")
            subReply = Self.comment(2, rootID: 1, mid: "8", name: "回复者")
            let page = CommentRootPage(
                threads: [CommentThread(root: root, replyPreview: [subReply])],
                totalCount: 1,
                continuation: nil,
                isEnd: true,
                inputPolicy: .open
            )
            let comments = PlaybackCommentsViewModel(
                useCase: CommentUseCase(repository: CommentRepositoryStub(rootPages: [page]))
            )
            comments.activate(subject: .video(aid: 700_001))
            await comments.waitForCurrentRootTask()
            self.comments = comments
            model = PlaybackCommentWriteModel(
                comments: comments,
                canWrite: { true },
                uploaderID: { _ in 42 },
                post: { [recorder] request, completion in
                    guard recorder.acceptsPosts else { return false }
                    recorder.sent.append(request)
                    recorder.pending = completion
                    return true
                },
                react: { _, _ in false }
            )
        }

        func refusePosts() {
            recorder.acceptsPosts = false
        }

        func complete(_ outcome: CommentPostOutcome) {
            let pending = recorder.pending
            recorder.pending = nil
            pending?(outcome)
        }

        func posted(id: Int64) -> BiliModels.Comment {
            Self.comment(id, rootID: nil, mid: "42", name: "我")
        }

        private static func comment(
            _ id: Int64,
            rootID: Int64?,
            mid: String,
            name: String
        ) -> BiliModels.Comment {
            BiliModels.Comment(
                id: CommentID(rawValue: id),
                rootID: rootID.map(CommentID.init(rawValue:)),
                parentID: rootID.map(CommentID.init(rawValue:)),
                payload: .available(
                    CommentDetails(
                        author: CommentAuthor(id: CommentAuthorID(rawValue: mid), name: name),
                        content: CommentContent(message: "正文"),
                        createdAt: Date(timeIntervalSince1970: 0),
                        likeCount: 0,
                        replyCount: rootID == nil ? 1 : 0
                    )
                )
            )
        }
    }
}
