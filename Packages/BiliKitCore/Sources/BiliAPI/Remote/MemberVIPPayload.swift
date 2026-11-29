/// 用户对象里的大会员状态；评论作者、关注列表、UP 主名片与动态作者共用同一判定。
///
/// 评论、关注与名片的字段叫 `vipStatus`，动态作者（`module_author.vip`）的叫 `status`，含义相同（1 是有效的大会员）；
/// 没有 `vipStatus` 时读 `status`。
struct MemberVIPPayload: Decodable, Sendable {
    let status: Int?

    var isActive: Bool { status == 1 }

    private enum CodingKeys: String, CodingKey {
        case vipStatus
        case status
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status =
            container.decodeLossyIfPresent(Int.self, forKey: .vipStatus)
            ?? container.decodeLossyIfPresent(Int.self, forKey: .status)
    }
}
