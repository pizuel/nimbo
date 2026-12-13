import Foundation

/// Backoff and error-classification rules for the transfer engine.
enum RetryPolicy {
    /// `base * 2^attempt` plus a jitter of 0...20 % of that value.
    /// `jitter` is a unit fraction in 0...1 (injectable so tests are deterministic).
    static func delay(base: Duration, attempt: Int, jitter: Double = Double.random(in: 0...1)) -> Duration {
        let exponent = min(max(attempt, 0), 16)
        let scaled = base * Double(1 << exponent)
        let clamped = min(max(jitter, 0), 1)
        return scaled + scaled * (0.2 * clamped)
    }

    /// Whether a failed attempt should be retried automatically.
    static func shouldRetry(_ error: RemoteError, attempt: Int, maxRetries: Int) -> Bool {
        error.isTransient && attempt < maxRetries
    }

    /// Errors after which the connection that produced them can safely be reused.
    static func connectionSurvives(_ error: RemoteError) -> Bool {
        switch error {
        case .notFound, .permissionDenied, .alreadyExists, .notEmpty, .localIO, .unsupported: true
        default: false
        }
    }
}

/// Maps any thrown error to a `RemoteError`.
func remoteError(from error: any Error) -> RemoteError {
    if let e = error as? RemoteError { return e }
    if error is CancellationError { return .cancelled }
    return .localIO(error.localizedDescription)
}
