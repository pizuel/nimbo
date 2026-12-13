import CoreServices
import Foundation

/// Marks downloaded items like a browser does, so Gatekeeper checks anything executable before it first runs.
public enum Quarantine {
    public static func mark(_ url: URL) {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "Nimbo FTP",
        ]
        var target = url
        try? target.setResourceValues(values)   // volumes without extended attributes (SMB, FAT) just skip it
    }
}
