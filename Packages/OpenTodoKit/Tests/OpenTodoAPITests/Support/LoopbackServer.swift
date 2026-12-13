import Foundation
import Synchronization

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A minimal HTTP/1.1 server on 127.0.0.1 for testing ``URLSessionTransport`` with a real
/// `URLSession`: it records each request head and answers from a canned response per path.
/// One request per connection (`Connection: close`). Tests only.
///
/// ``stop()`` wakes the accept thread through a pipe, waits until that thread has exited and
/// only then closes the listening socket. Closing first would free the descriptor number while
/// the old thread could still call `accept` on it; the next server's socket usually gets the
/// same number, and the old thread then answered the next test's request with stale canned
/// responses (issue #137).
final class LoopbackServer: Sendable {
    struct Canned: Sendable {
        var status: Int
        var headers: [(String, String)]
        var body: String
    }

    let port: UInt16
    private let socket: Int32
    private let responses: Mutex<[String: Canned]>
    private let received = Mutex<[String]>([])
    /// Read and write end of the pipe that tells the accept thread to exit.
    private let wakeRead: Int32
    private let wakeWrite: Int32
    /// Signalled once when the accept thread has exited.
    private let exited = DispatchSemaphore(value: 0)
    private let stopped = Mutex(false)

    init() throws {
        #if canImport(Glibc)
        let fd = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw ServerError.socket }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw ServerError.bind
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        var wake: [Int32] = [-1, -1]
        guard pipe(&wake) == 0 else {
            close(fd)
            throw ServerError.socket
        }
        socket = fd
        wakeRead = wake[0]
        wakeWrite = wake[1]
        port = UInt16(bigEndian: address.sin_port)
        responses = Mutex([:])

        let thread = Thread { [self] in acceptLoop() }
        thread.start()
    }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// Every request head received so far (request line and headers).
    var requests: [String] { received.withLock { $0 } }

    func respond(to path: String, status: Int, headers: [(String, String)] = [], body: String = "") {
        responses.withLock { $0[path] = Canned(status: status, headers: headers, body: body) }
    }

    /// Stops accepting and returns once the accept thread has exited and every descriptor of
    /// this server is closed. Calling it again does nothing.
    func stop() {
        let first = stopped.withLock { wasStopped in
            defer { wasStopped = true }
            return !wasStopped
        }
        guard first else { return }
        var byte: UInt8 = 0
        _ = write(wakeWrite, &byte, 1)
        exited.wait()
        close(socket)
        close(wakeRead)
        close(wakeWrite)
    }

    private func acceptLoop() {
        defer { exited.signal() }
        while waitUntilReadable(socket) {
            let client = accept(socket, nil, nil)
            guard client >= 0 else {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            handle(client)
            close(client)
        }
    }

    /// Blocks until `fd` is readable (`true`) or ``stop()`` was called (`false`).
    private func waitUntilReadable(_ fd: Int32) -> Bool {
        var fds = [
            pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
        ]
        while true {
            let ready = poll(&fds, nfds_t(fds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                return false
            }
            if fds[1].revents != 0 { return false }
            if fds[0].revents != 0 { return true }
        }
    }

    private func handle(_ client: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var data = Data()
        while !data.contains(Data("\r\n\r\n".utf8)) {
            guard waitUntilReadable(client) else { return }
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            data.append(contentsOf: buffer[0..<count])
        }
        let head = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n\r\n").first ?? ""
        received.withLock { $0.append(head) }
        let requestLine = head.components(separatedBy: "\r\n").first ?? ""
        let path = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let canned = responses.withLock { $0[path] } ?? Canned(status: 404, headers: [], body: "")

        var text = "HTTP/1.1 \(canned.status) Canned\r\n"
        for (name, value) in canned.headers { text += "\(name): \(value)\r\n" }
        text += "Content-Length: \(canned.body.utf8.count)\r\nConnection: close\r\n\r\n\(canned.body)"
        let bytes = Array(text.utf8)
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { return }
            sent += count
        }
    }

    enum ServerError: Error {
        case socket
        case bind
    }
}
