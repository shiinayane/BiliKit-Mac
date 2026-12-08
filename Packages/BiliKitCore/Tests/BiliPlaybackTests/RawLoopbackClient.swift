import BiliNetworking
import Foundation
@preconcurrency import Network

/// 直连 loopback 端口的进程内 TCP 客户端，用来观察 server 主动关闭连接的时机。
final class RawLoopbackClient: Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "BiliPlaybackTests.raw-loopback-client")

    init(port: Int) throws {
        guard let port = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw PlaybackFixtureError.missingPort
        }
        // 显式要求 127.0.0.1 的任意本地端口。默认参数下，若 listener 的 `.any` 端口恰好落在本进程
        // 早先某条 NWConnection 用过的临时端口上，Network.framework 会给连向它的新连接沿用那条旧连接的
        // 对端端口作本地端口，四元组撞上旧连接的 TIME_WAIT 或已有连接，connect 经 `.waiting` 报
        // EADDRINUSE；显式指定后新连接拿到的是新的临时端口。URLSession 与独立进程的客户端不受影响。
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        connection = NWConnection(host: "127.0.0.1", port: port, using: parameters)
    }

    /// 等到本端 TCP 握手完成；server 尚未处理该连接也会返回。
    func connect() async throws {
        let ready = OneShotResult<Void>()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                ready.resolve(.success(()))
            case .failed(let error), .waiting(let error):
                ready.resolve(.failure(error))
            case .cancelled:
                ready.resolve(.failure(CancellationError()))
            default:
                break
            }
        }
        connection.start(queue: queue)
        try await ready.value()
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            )
        }
    }

    /// 读到 server 关闭（EOF 或连接错误）为止，返回期间收到的全部字节。
    func receiveUntilClosed() async -> Data {
        var received = Data()
        while true {
            let chunk = await withCheckedContinuation {
                (continuation: CheckedContinuation<(Data?, Bool), Never>) in
                connection.receive(
                    minimumIncompleteLength: 1,
                    maximumLength: 64 * 1_024
                ) { data, _, isComplete, error in
                    continuation.resume(returning: (data, isComplete || error != nil))
                }
            }
            if let data = chunk.0 {
                received.append(data)
            }
            if chunk.1 {
                return received
            }
        }
    }

    func cancel() {
        connection.cancel()
    }
}
