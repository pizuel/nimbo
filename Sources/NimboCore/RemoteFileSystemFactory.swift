import Foundation

public enum RemoteFileSystemFactory {
    /// .ftp/.ftps -> FTPFileSystem; .sftp -> SFTPFileSystem; DEBUG && host == "mock" -> MockRemoteFileSystem
    public static func make(_ config: ConnectionConfig, hostKeys: any HostKeyVerifier,
                            knownHosts: KnownHostsStore, logger: any ProtocolLogger) -> any RemoteFileSystem {
        #if DEBUG
        if config.host == "mock" {
            return MockRemoteFileSystem(config: config, logger: logger)
        }
        #endif
        switch config.kind {
        case .ftp, .ftps:
            return FTPFileSystem(config: config, logger: logger)
        case .sftp:
            return SFTPFileSystem(config: config, hostKeys: hostKeys, knownHosts: knownHosts, logger: logger)
        }
    }
}
