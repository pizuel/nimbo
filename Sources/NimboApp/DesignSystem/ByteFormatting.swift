import Foundation

enum ByteFormatting {
    static func string(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        Int64(bytesPerSecond).formatted(.byteCount(style: .file)) + "/s"
    }
}
