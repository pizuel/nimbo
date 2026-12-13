import Foundation
import CCurlShim

/// What one libcurl call needs besides the connection settings.
struct CurlRequest {
    var url: String
    var customRequest: String?
    var quote: [String] = []
    var noBody = false
    var upload = false
    var append = false
    var resumeFrom: Int64 = 0
    var inFileSize: Int64 = -1
    var isTransfer = false
}

/// Per-call callback state. Created and used only on the owning connection's queue (libcurl invokes the callbacks
/// synchronously on the thread that runs `perform`); the only cross-thread member is the Sendable `cancel` flag.
final class CurlOp {
    let cancel: CancellationFlag
    let logger: any ProtocolLogger
    let label: String

    var onWrite: ((UnsafeRawBufferPointer) -> Bool)?
    var onRead: ((UnsafeMutableRawBufferPointer) -> Int)?       // bytes read, 0 = EOF, -1 = error
    var onProgress: ((Int64) -> Void)?                          // absolute position
    var progressBase: Int64 = 0

    var transferred: Int64 = 0
    var replyLines: [String] = []
    var localError: String?
    private var lastReported: Int64 = -1
    private var lastReportTime: UInt64 = 0

    init(cancel: CancellationFlag, logger: any ProtocolLogger, label: String) {
        self.cancel = cancel
        self.logger = logger
        self.label = label
    }

    func log(_ kind: LogEntry.Kind, _ text: String) {
        logger.log(LogEntry(connection: label, kind: kind, text: text))
    }

    func reportProgress(force: Bool) {
        guard let onProgress else { return }
        let value = progressBase + transferred
        guard value != lastReported else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if !force && now &- lastReportTime < 50_000_000 { return }
        lastReported = value
        lastReportTime = now
        onProgress(value)
    }
}

struct CurlOutcome {
    var code: Int32
    var message: String
    var reply: FTPReply?
    var replyLines: [String]
    var localError: String? = nil
}

/// Redacts credentials in protocol log lines.
enum FTPLogRedaction {
    static func redact(_ line: String) -> String {
        let upper = line.uppercased()
        if upper.hasPrefix("PASS ") || upper == "PASS" { return "PASS ********" }
        if upper.hasPrefix("ACCT ") { return "ACCT ********" }
        return line
    }
}

private let curlWriteCallback: nimbo_data_cb = { ptr, size, nmemb, user in
    guard let ptr, let user else { return 0 }
    let n = size * nmemb
    if n == 0 { return 0 }
    let op = Unmanaged<CurlOp>.fromOpaque(user).takeUnretainedValue()
    if op.cancel.isCancelled { return 0 }
    let ok = op.onWrite?(UnsafeRawBufferPointer(start: ptr, count: n)) ?? true
    if !ok { return 0 }
    op.transferred += Int64(n)
    return n
}

private let curlReadCallback: nimbo_data_cb = { ptr, size, nmemb, user in
    guard let ptr, let user else { return nimbo_read_abort() }
    let op = Unmanaged<CurlOp>.fromOpaque(user).takeUnretainedValue()
    if op.cancel.isCancelled { return nimbo_read_abort() }
    let cap = size * nmemb
    guard let onRead = op.onRead else { return 0 }
    let n = onRead(UnsafeMutableRawBufferPointer(start: ptr, count: cap))
    if n < 0 { return nimbo_read_abort() }
    op.transferred += Int64(n)
    return n
}

private let curlHeaderCallback: nimbo_data_cb = { ptr, size, nmemb, user in
    guard let ptr, let user else { return 0 }
    let n = size * nmemb
    let op = Unmanaged<CurlOp>.fromOpaque(user).takeUnretainedValue()
    let text = String(decoding: UnsafeRawBufferPointer(start: ptr, count: n), as: UTF8.self)
    for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) { op.replyLines.append(String(line)) }
    return n
}

private let curlDebugCallback: nimbo_debug_cb = { _, type, data, size, user in
    guard let data, let user, size > 0 else { return 0 }
    let op = Unmanaged<CurlOp>.fromOpaque(user).takeUnretainedValue()
    let kind: LogEntry.Kind
    switch type {
    case CURLINFO_TEXT: kind = .info
    case CURLINFO_HEADER_IN: kind = .reply
    case CURLINFO_HEADER_OUT: kind = .command
    default: return 0
    }
    let text = String(decoding: UnsafeRawBufferPointer(start: data, count: size), as: UTF8.self)
    for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
        let s = String(line)
        op.log(kind, kind == .command ? FTPLogRedaction.redact(s) : s)
    }
    return 0
}

private let curlProgressCallback: nimbo_xferinfo_cb = { user, _, _, _, _ in
    guard let user else { return 1 }
    let op = Unmanaged<CurlOp>.fromOpaque(user).takeUnretainedValue()
    if op.cancel.isCancelled { return 1 }
    op.reportProgress(force: false)
    return 0
}

/// Owns one libcurl easy handle. Not thread safe: only the owning connection actor touches it.
final class CurlHandle {
    private static let errorSize = 256

    /// Global libcurl init exactly once; honours the hidden default `NimboTLSBackend=libressl`.
    static let globalInit: Int32 = {
        let wantsLibreSSL = UserDefaults.standard.string(forKey: "NimboTLSBackend") == "libressl"
        return nimbo_curl_global_init(wantsLibreSSL ? "openssl" : nil)
    }()

    private var handle: UnsafeMutableRawPointer?
    private let errorBuffer: UnsafeMutablePointer<CChar>

    init?() {
        guard Self.globalInit == 0, let h = nimbo_curl_new() else { return nil }
        handle = h
        errorBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: Self.errorSize)
        errorBuffer.initialize(repeating: 0, count: Self.errorSize)
    }

    deinit {
        nimbo_curl_free(handle)   // closes the control connection (QUIT)
        errorBuffer.deallocate()
    }

    private static func withOptionalCString<R>(_ s: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        if let s { return s.withCString { body($0) } }
        return body(nil)
    }

    /// Blocking. Must run on the connection's queue.
    func perform(_ req: CurlRequest, config: ConnectionConfig, op: CurlOp) -> CurlOutcome {
        guard let handle else { return CurlOutcome(code: CurlCode.couldntConnect, message: "closed", reply: nil, replyLines: []) }
        nimbo_curl_reset(handle)
        errorBuffer.pointee = 0
        op.replyLines.removeAll()

        var slist: UnsafeMutablePointer<curl_slist>?
        for q in req.quote { slist = nimbo_slist_append(slist, q) }
        defer { nimbo_slist_free(slist) }

        var o = nimbo_curl_options()
        let opaque = Unmanaged.passUnretained(op).toOpaque()
        o.use_ssl = (config.kind == .ftps && config.ftpsMode == .explicit) ? 1 : 0
        o.verify_peer = config.allowInvalidCertificates ? 0 : 1
        o.passive = config.passiveMode ? 1 : 0
        let comps = config.connectTimeout.components
        o.connect_timeout_ms = max(1000, Int(comps.seconds) * 1000 + Int(comps.attoseconds / 1_000_000_000_000_000))
        o.response_timeout_s = 60
        o.low_speed_time_s = req.isTransfer ? 60 : 0
        o.nobody = req.noBody ? 1 : 0
        o.upload = req.upload ? 1 : 0
        o.append = req.append ? 1 : 0
        o.quote = slist
        o.resume_from = Int(req.resumeFrom)
        o.infilesize = Int(req.inFileSize)
        if req.upload {
            o.read_cb = curlReadCallback; o.read_data = opaque
        } else {
            o.write_cb = curlWriteCallback; o.write_data = opaque
        }
        o.header_cb = curlHeaderCallback; o.header_data = opaque
        o.debug_cb = curlDebugCallback; o.debug_data = opaque
        o.xferinfo_cb = curlProgressCallback; o.xferinfo_data = opaque
        o.error_buffer = errorBuffer

        let username = config.username.isEmpty ? "anonymous" : config.username
        let password = config.password ?? (config.username.isEmpty ? "anonymous@" : "")

        let setupCode: Int32 = req.url.withCString { urlPtr in
            username.withCString { userPtr in
                password.withCString { passPtr in
                    Self.withOptionalCString(req.customRequest) { customPtr in
                        o.url = urlPtr; o.username = userPtr; o.password = passPtr; o.custom_request = customPtr
                        return nimbo_curl_configure(handle, &o)
                    }
                }
            }
        }
        if setupCode != 0 {
            return CurlOutcome(code: setupCode, message: String(cString: nimbo_curl_strerror(setupCode)), reply: nil, replyLines: [])
        }
        let code = nimbo_curl_perform(handle)
        op.reportProgress(force: true)
        var message = String(cString: errorBuffer)
        if message.isEmpty { message = String(cString: nimbo_curl_strerror(code)) }
        let lines = op.replyLines
        return CurlOutcome(code: code, message: message, reply: FTPErrorMapping.lastReply(in: lines), replyLines: lines, localError: op.localError)
    }
}
