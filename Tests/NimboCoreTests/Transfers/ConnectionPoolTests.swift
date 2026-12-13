import Foundation
import Testing
@testable import NimboCore

@Suite struct ConnectionPoolTests {
    static let config = ConnectionConfig(kind: .sftp, host: "mock", username: "u")

    func makePool(max: Int, server: MockServer = MockServer(seeded: false)) -> ConnectionPool {
        ConnectionPool(maxPerKey: max, idleTimeout: .seconds(60)) { MockRemoteFileSystem(config: $0, server: server) }
    }

    @Test func reusesReleasedConnection() async throws {
        let pool = makePool(max: 2)
        let a = try await pool.lease(Self.config)
        await pool.release(a, healthy: true)
        let b = try await pool.lease(Self.config)
        #expect(a.connection === b.connection as AnyObject)
    }

    @Test func limitMakesLeaseWaitUntilRelease() async throws {
        let pool = makePool(max: 1)
        let a = try await pool.lease(Self.config)
        let waiter = Task { try await pool.lease(Self.config) }
        while await pool.stats(for: Self.config.poolKey).waiters == 0 { await Task.yield() }
        await pool.release(a, healthy: true)
        let b = try await waiter.value
        #expect(a.connection === b.connection as AnyObject)
        #expect(await pool.stats(for: Self.config.poolKey).total == 1)
    }

    @Test func unhealthyReleaseLetsWaiterCreateNewConnection() async throws {
        let pool = makePool(max: 1)
        let a = try await pool.lease(Self.config)
        let waiter = Task { try await pool.lease(Self.config) }
        while await pool.stats(for: Self.config.poolKey).waiters == 0 { await Task.yield() }
        await pool.release(a, healthy: false)
        let b = try await waiter.value
        #expect(a.connection !== b.connection as AnyObject)
        #expect(await a.connection.isConnected == false)
        #expect(await b.connection.isConnected)
    }

    @Test func cancelledWaiterThrows() async throws {
        let pool = makePool(max: 1)
        _ = try await pool.lease(Self.config)
        let waiter = Task { try await pool.lease(Self.config) }
        while await pool.stats(for: Self.config.poolKey).waiters == 0 { await Task.yield() }
        waiter.cancel()
        await #expect(throws: RemoteError.cancelled) { try await waiter.value }
        #expect(await pool.stats(for: Self.config.poolKey).waiters == 0)
    }

    @Test func failedConnectFreesSlot() async throws {
        let server = MockServer(seeded: false)
        let pool = makePool(max: 1, server: server)
        server.setFailNextConnect(true)
        await #expect(throws: RemoteError.self) { try await pool.lease(Self.config) }
        let ok = try await pool.lease(Self.config)
        #expect(await ok.connection.isConnected)
    }

    @Test func idleConnectionsAreClosedAfterTimeout() async throws {
        let pool = makePool(max: 2)
        let a = try await pool.lease(Self.config)
        await pool.release(a, healthy: true)
        await pool.sweep(now: .now + .seconds(30))
        #expect(await a.connection.isConnected)
        await pool.sweep(now: .now + .seconds(61))
        #expect(await a.connection.isConnected == false)
        #expect(await pool.stats(for: Self.config.poolKey) == (0, 0, 0))
    }

    @Test func differentKeysAreIndependent() async throws {
        let pool = makePool(max: 1)
        var other = Self.config
        other.username = "other"
        let a = try await pool.lease(Self.config)
        let b = try await pool.lease(other)
        #expect(a.connection !== b.connection as AnyObject)
    }
}

@Suite struct RetryPolicyTests {
    @Test func backoffDoublesAndJitterIsUpTo20Percent() {
        let base = Duration.seconds(2)
        #expect(RetryPolicy.delay(base: base, attempt: 0, jitter: 0) == .seconds(2))
        #expect(RetryPolicy.delay(base: base, attempt: 1, jitter: 0) == .seconds(4))
        #expect(RetryPolicy.delay(base: base, attempt: 2, jitter: 0) == .seconds(8))
        #expect(RetryPolicy.delay(base: base, attempt: 1, jitter: 1) == .milliseconds(4800))
        for _ in 0..<50 {
            let d = RetryPolicy.delay(base: base, attempt: 2)
            #expect(d >= .seconds(8) && d <= .milliseconds(9600))
        }
    }

    @Test func retryDecision() {
        #expect(RetryPolicy.shouldRetry(.timeout, attempt: 2, maxRetries: 3))
        #expect(!RetryPolicy.shouldRetry(.timeout, attempt: 3, maxRetries: 3))
        #expect(!RetryPolicy.shouldRetry(.authenticationFailed, attempt: 0, maxRetries: 3))
    }

    @Test func conflictRenameNumbering() {
        #expect(TransferNaming.numbered("a.txt", 2) == "a (2).txt")
        #expect(TransferNaming.numbered("archive.tar.gz", 3) == "archive.tar (3).gz")
        #expect(TransferNaming.numbered("noext", 2) == "noext (2)")
    }
}
