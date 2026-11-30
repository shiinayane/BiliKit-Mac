import Foundation

/// 写请求 JSON 正文的唯一编码：扁平的 JSON 对象，值只有字符串与整数，键按字典序、无多余空白。
///
/// BiliAPI 的写管线用它编出正文，BiliAuth 的账户写授权器把收到的正文解出字段后再用它编一遍、逐字节比较：同一组字段只有一种
/// 写法，重复键、多余空白、布尔或小数冒充整数都过不了授权（见 SECURITY-MODEL §3）。无状态。
public enum HTTPJSONBody {
    /// 正文里的一个值。
    public enum Value: Sendable, Equatable {
        case string(String)
        case integer(Int64)
    }

    public static func data(_ fields: [String: Value]) throws -> Data {
        let object = fields.mapValues { value -> Any in
            switch value {
            case .string(let string): string
            case .integer(let integer): NSNumber(value: integer)
            }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
