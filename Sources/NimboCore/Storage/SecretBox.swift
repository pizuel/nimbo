import Foundation
import CryptoKit

/// `obf1` scheme: AES-GCM with a random 256-bit key stored in `master.key` (0600) next to `sites.json`.
/// This is obfuscation, not protection at rest: whoever reads both files recovers the secrets.
struct SecretBox: Sendable {
    let keyURL: URL

    init(directory: URL) { keyURL = directory.appending(path: "master.key") }

    private func loadOrCreateKey() throws -> SymmetricKey {
        if let data = try? Data(contentsOf: keyURL), data.count == 32 {
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        try SecureFile.write(key.withUnsafeBytes { Data($0) }, to: keyURL)
        return key
    }

    func seal(_ plaintext: String) throws -> String {
        let box = try AES.GCM.seal(Data(plaintext.utf8), using: try loadOrCreateKey())
        guard let combined = box.combined else { throw RemoteError.localIO("No se pudo cifrar el secreto") }
        return combined.base64EncodedString()
    }

    func open(_ value: String) throws -> String {
        guard FileManager.default.fileExists(atPath: keyURL.path) else {
            throw RemoteError.localIO("Falta master.key: no se puede descifrar la contraseña")
        }
        guard let data = Data(base64Encoded: value) else { throw RemoteError.localIO("Secreto corrupto") }
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            let plain = try AES.GCM.open(box, using: try loadOrCreateKey())
            guard let s = String(data: plain, encoding: .utf8) else { throw RemoteError.localIO("Secreto corrupto") }
            return s
        } catch let e as RemoteError {
            throw e
        } catch {
            throw RemoteError.localIO("No se pudo descifrar el secreto")
        }
    }
}
