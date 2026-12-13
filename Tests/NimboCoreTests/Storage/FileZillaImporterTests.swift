import Testing
import Foundation
@testable import NimboCore

@Suite struct FileZillaImporterTests {
    static let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <FileZilla3 version="3.66.5" platform="mac">
      <Servers>
        <Folder expanded="1">Clientes
          <Folder expanded="0">Web
            <Server>
              <Host>ftp.ejemplo.es</Host><Port>21</Port><Protocol>4</Protocol><Type>0</Type>
              <User>maria</User><Pass encoding="base64">c2VjcmV0bw==</Pass><Logontype>1</Logontype>
              <PasvMode>MODE_ACTIVE</PasvMode><Name>Ejemplo web</Name><Comments>nota</Comments>
              <LocalDir>/Users/p/Desktop</LocalDir><RemoteDir>1 0 6 public 10 mi carpeta</RemoteDir>
            </Server>
          </Folder>
          <Server>
            <Host>sftp.ejemplo.es</Host><Port>2222</Port><Protocol>1</Protocol><User>root</User>
            <Logontype>5</Logontype><Keyfile>/Users/p/.ssh/id_ed25519</Keyfile>
          </Server>
        </Folder>
        <Server><Host>implicito.es</Host><Protocol>3</Protocol><User>u</User><Pass>plano</Pass><Logontype>1</Logontype></Server>
        <Server><Host>s3.amazonaws.com</Host><Protocol>7</Protocol><User>k</User></Server>
        <Server><Host>cifrado.es</Host><Protocol>0</Protocol><User>u</User><Pass encoding="crypt">abc</Pass><Logontype>1</Logontype></Server>
        <Server><Host>anon.es</Host><Protocol>0</Protocol><Logontype>0</Logontype></Server>
      </Servers>
    </FileZilla3>
    """

    @Test func parsesProtocolsFoldersAndFields() throws {
        let r = try FileZillaImporter.parse(Data(Self.xml.utf8))
        #expect(r.sites.count == 5)
        #expect(r.unsupported == 1)
        #expect(r.passwordsSkipped == 1)

        let web = r.sites[0]
        #expect(web.site.kind == .ftps && web.site.ftpsMode == .explicit && web.site.port == 21)
        #expect(web.site.name == "Ejemplo web" && web.site.username == "maria" && web.plainPassword == "secreto")
        #expect(web.site.folder == "Clientes / Web" && web.site.passiveMode == false && web.site.notes == "nota")
        #expect(web.site.initialRemotePath == "/public/mi carpeta" && web.site.initialLocalPath == "/Users/p/Desktop")

        let sftp = r.sites[1]
        #expect(sftp.site.kind == .sftp && sftp.site.port == 2222 && sftp.site.folder == "Clientes")
        #expect(sftp.site.sshAuth == .privateKey && sftp.site.privateKeyPath == "/Users/p/.ssh/id_ed25519")
        #expect(sftp.site.name == "root@sftp.ejemplo.es" && sftp.plainPassword == nil)

        let implicit = r.sites[2]
        #expect(implicit.site.kind == .ftps && implicit.site.ftpsMode == .implicit && implicit.site.port == 990)
        #expect(implicit.plainPassword == "plano" && implicit.site.folder == nil)

        #expect(r.sites[3].site.host == "cifrado.es" && r.sites[3].plainPassword == nil)
        #expect(r.sites[4].site.username == "anonymous" && r.sites[4].plainPassword != nil)
    }

    @Test func rejectsOtherXML() {
        #expect(throws: RemoteError.self) { try FileZillaImporter.parse(Data("<plist></plist>".utf8)) }
        #expect(throws: RemoteError.self) { try FileZillaImporter.parse(Data("not xml".utf8)) }
    }
}
