import Foundation
import Darwin

/// Opens a TCP connection with `getaddrinfo` + non-blocking `connect` + `poll`, so the timeout and
/// cancellation are honoured. Returns a connected socket in blocking mode (what libssh2 expects).
enum SocketConnector {
    static func milliseconds(_ d: Duration) -> Int {
        let c = d.components
        return max(0, Int(c.seconds) * 1000 + Int(c.attoseconds / 1_000_000_000_000_000))
    }

    static func connect(host: String, port: Int, timeout: Duration, cancellation: CancellationFlag? = nil) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let gai = getaddrinfo(host, String(port), &hints, &result)
        guard gai == 0, let first = result else {
            throw RemoteError.connectionFailed(String(cString: gai_strerror(gai)))
        }
        defer { freeaddrinfo(result) }

        let deadline = ContinuousClock.now + timeout
        var lastError: RemoteError = .connectionFailed(host)
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cursor {
            cursor = ai.pointee.ai_next
            do {
                return try connectOne(ai.pointee, deadline: deadline, cancellation: cancellation)
            } catch let error as RemoteError {
                if error == .cancelled || error == .timeout { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    private static func connectOne(_ ai: addrinfo, deadline: ContinuousClock.Instant,
                                   cancellation: CancellationFlag?) throws -> Int32 {
        let fd = socket(ai.ai_family, ai.ai_socktype, ai.ai_protocol)
        guard fd >= 0 else { throw RemoteError.connectionFailed(String(cString: strerror(errno))) }
        var ok = false
        defer { if !ok { Darwin.close(fd) } }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        if Darwin.connect(fd, ai.ai_addr, ai.ai_addrlen) != 0 {
            guard errno == EINPROGRESS else { throw RemoteError.connectionFailed(String(cString: strerror(errno))) }
            while true {
                if cancellation?.isCancelled == true || Task.isCancelled { throw RemoteError.cancelled }
                let remaining = milliseconds(deadline - ContinuousClock.now)
                if remaining <= 0 { throw RemoteError.timeout }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let rc = poll(&pfd, 1, Int32(min(remaining, 100)))
                if rc < 0 {
                    if errno == EINTR { continue }
                    throw RemoteError.connectionFailed(String(cString: strerror(errno)))
                }
                if rc > 0 { break }
            }
            var soError: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len)
            if soError != 0 { throw RemoteError.connectionFailed(String(cString: strerror(soError))) }
        }
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        ok = true
        return fd
    }
}
