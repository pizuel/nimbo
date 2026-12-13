# Nimbo: plan de implementación (cliente FTP/FTPS/SFTP nativo para macOS arm64)

Plan elaborado por Opus. Nombre de trabajo **Nimbo**, bundle id `app.nimbo.client`, datos en `~/Library/Application Support/Nimbo/`.
Entorno verificado: macOS arm64, Swift 6.4, SOLO Command Line Tools (sin Xcode, sin xcodebuild/actool/xcstringstool). Ruta del proyecto con ESPACIO: entrecomillar siempre.

## 1. Transporte
- **FTP/FTPS**: libcurl del sistema (8.7.1; soporta ftp/ftps, NO sftp) vía target C `CCurlShim` (wrappers tipados de `curl_easy_setopt`, que es variádica). Cabeceras en el SDK, `usr/lib/libcurl.tbd`.
- **SFTP**: libssh2 1.11.1 + OpenSSL libcrypto/libssl, enlazadas ESTÁTICAMENTE desde `Vendor/lib/` (copiadas de `/opt/homebrew/lib` con `cp -L`; `libcrypto.a` es symlink; NO usar `/usr/local/lib`, es x86_64). Cabeceras libssh2 a `Sources/CLibSSH2/include/`. `Scripts/vendor-libs.sh` hace la copia. Las libs tienen minos 27.0 => deployment target macOS 27.
- Fallback SFTP: `SFTPCLIFileSystem` sobre `/usr/bin/sftp` (solo si el vendoring falla).
- Hilos: cada conexión es un `actor` con executor propio `DispatchSerialQueue` (`nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }`). Cancelación con `withTaskCancellationHandler` + `CancellationFlag` (`Atomic<Bool>`, módulo Synchronization): curl devuelve 1 en el progress callback; libssh2 comprueba entre bloques. Una conexión por transferencia concurrente.
- TLS curl: SecureTransport por defecto; opcional `curl_global_sslset(CURLSSLBACKEND_OPENSSL)` antes de `curl_global_init` (LibreSSL, TLS1.3) tras default oculto `NimboTLSBackend=libressl`.

## 2. Layout SwiftPM
```
Package.swift  CLAUDE.md  .gitignore  VERSION  PLAN.md
Vendor/lib/{libssh2.a,libcrypto.a,libssl.a}   (solo .a)
Sources/
  CCurlShim/  include/CCurlShim.h, shim.c
  CLibSSH2/   include/{libssh2.h,libssh2_sftp.h,libssh2_publickey.h,CLibSSH2.h}, shim.c
  NimboCore/  Contracts/{Models,RemoteFileSystem,Errors,Transfers,Security,Logging,CancellationFlag}.swift
              RemoteFileSystemFactory.swift  Mock/MockRemoteFileSystem.swift
              FTP/{FTPFileSystem,CurlHandle,FTPListingParser,FTPErrorMapping}.swift
              SFTP/{SFTPFileSystem,SSHSession,SocketConnector,SFTPErrorMapping}.swift
              Transfers/{TransferQueue,ConnectionPool,TransferJob,DirectoryExpander,RetryPolicy}.swift
              Storage/{SiteStore,SecretBox,KnownHostsStore}.swift  Local/LocalFileSystem.swift
              Resources/{es,en}.lproj/CoreErrors.strings
  NimboApp/   App/ Window/ Sidebar/ Sites/ Settings/ Security/ DesignSystem/   (W5)
              Browser/ Queue/                                                  (W6)
              Contracts/AppContracts.swift                                     (W0)
              Resources/{es,en}.lproj/{App,Sites,Settings,Browser,Queue}.strings
Tests/NimboCoreTests/{FTP,SFTP,Transfers,Storage,Local,Integration}/
Packaging/ Info.plist, AppIcon.icns, Licenses/
Scripts/ vendor-libs.sh, bundle.sh, make-icon.swift, test-servers/{start.sh,stop.sh,ftp_server.py,sftp_server.py}
```
```swift
// swift-tools-version: 6.2
import PackageDescription
let vendorLib = Context.packageDirectory + "/Vendor/lib"   // contiene espacio: UN solo elemento de array
let package = Package(
  name: "Nimbo", defaultLocalization: "es",
  platforms: [.macOS("27.0")],
  products: [.executable(name: "Nimbo", targets: ["NimboApp"])],
  targets: [
    .target(name: "CCurlShim", linkerSettings: [.linkedLibrary("curl")]),
    .target(name: "CLibSSH2", linkerSettings: [.unsafeFlags(["-L", vendorLib]),
            .linkedLibrary("ssh2"), .linkedLibrary("ssl"), .linkedLibrary("crypto"), .linkedLibrary("z")]),
    .target(name: "NimboCore", dependencies: ["CCurlShim", "CLibSSH2"],
            resources: [.process("Resources")]),          // W0 añade esto (CoreErrors.strings)
    .executableTarget(name: "NimboApp", dependencies: ["NimboCore"],
      resources: [.process("Resources")],
      swiftSettings: [.defaultIsolation(MainActor.self),
                      .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                      .enableUpcomingFeature("InferIsolatedConformances")]),
    .testTarget(name: "NimboCoreTests", dependencies: ["NimboCore"]),
  ])
```
Swift 6 language mode, strict concurrency. NimboCore nonisolated por defecto; NimboApp MainActor por defecto. Tests: solo Swift Testing (`import Testing`), no hay XCTest.

**Localización** (sin xcstrings): `.lproj/<Tabla>.strings`, una tabla por workstream. Siempre con valor por defecto en español:
`String(localized: "browser.column.name", defaultValue: "Nombre", table: "Browser", bundle: .nimboResources)`.
`Bundle.nimboResources`: primero `Bundle.main.resourceURL/Nimbo_NimboApp.bundle`, si no `Bundle.module` (este crashea si falta, por eso va de fallback). Igual `Bundle.nimboCoreResources` para Core (`Nimbo_NimboCore.bundle`). Cada workstream con su `enum XStrings`.

## 3. Contrato compartido (W0 lo escribe PRIMERO, tal cual)
```swift
// Contracts/Models.swift
public enum TransferProtocol: String, Codable, Sendable, CaseIterable { case ftp, ftps, sftp
  public var defaultPort: Int { switch self { case .ftp: 21; case .ftps: 21; case .sftp: 22 } } }
public enum FTPSMode: String, Codable, Sendable { case explicit, implicit }        // implícito: puerto 990
public enum SSHAuthMethod: String, Codable, Sendable { case password, privateKey }
public enum SiteColor: String, Codable, Sendable, CaseIterable { case gray, blue, green, orange, red, purple, pink, teal }

public struct StoredSecret: Codable, Sendable, Hashable {
  public enum Scheme: String, Codable, Sendable { case plain, obf1 }   // obf1 = AES-GCM, clave en fichero local
  public var scheme: Scheme; public var value: String                  // texto plano o base64(sealed box)
}
public struct Site: Identifiable, Codable, Sendable, Hashable {
  public var id: UUID; public var name: String; public var kind: TransferProtocol
  public var host: String; public var port: Int; public var username: String
  public var password: StoredSecret?            // nil = preguntar al conectar
  public var ftpsMode: FTPSMode; public var passiveMode: Bool; public var allowInvalidCertificates: Bool
  public var sshAuth: SSHAuthMethod; public var privateKeyPath: String?; public var privateKeyPassphrase: StoredSecret?
  public var initialRemotePath: String?; public var initialLocalPath: String?
  public var folder: String?; public var color: SiteColor?; public var isFavorite: Bool; public var notes: String
  public var createdAt: Date; public var lastConnectedAt: Date?
  public init(id: UUID = UUID(), name: String = "", kind: TransferProtocol = .sftp, host: String = "")
}
public struct SitesDocument: Codable, Sendable { public var version: Int = 1; public var sites: [Site] }

/// Config resuelta, en claro, lista para el transporte. Nunca se persiste.
public struct ConnectionConfig: Sendable, Hashable {
  public var kind: TransferProtocol; public var host: String; public var port: Int; public var username: String
  public var password: String?; public var ftpsMode: FTPSMode; public var passiveMode: Bool
  public var allowInvalidCertificates: Bool; public var sshAuth: SSHAuthMethod
  public var privateKeyURL: URL?; public var privateKeyPassphrase: String?
  public var connectTimeout: Duration = .seconds(20)
  public var poolKey: String { "\(kind.rawValue)://\(username)@\(host):\(port)" }
}
public struct RemotePath: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
  public let string: String                       // absoluta, normalizada, sin barra final salvo "/"
  public init(_ raw: String); public static let root: RemotePath
  public var name: String; public var parent: RemotePath; public var isRoot: Bool
  public func appending(_ component: String) -> RemotePath
}
public enum FileKind: String, Sendable, Codable { case file, directory, symlink, other }
public struct FileEntry: Identifiable, Hashable, Sendable {
  public var id: String { path }
  public var path: String; public var name: String; public var kind: FileKind
  public var size: Int64?; public var modified: Date?; public var permissions: UInt16?
  public var owner: String?; public var group: String?; public var symlinkTarget: String?
  public var isHidden: Bool { name.hasPrefix(".") }
}
public struct RemoteCapabilities: OptionSet, Sendable { public let rawValue: Int
  public static let chmod, resumeDownload, resumeUpload, atomicRename, symlinks: RemoteCapabilities }

// Contracts/Errors.swift
public enum RemoteError: Error, Sendable, Equatable, LocalizedError {
  case notConnected, connectionFailed(String), authenticationFailed, tlsFailure(String)
  case hostKeyRejected, hostKeyMismatch(expected: String, actual: String)
  case notFound(String), permissionDenied(String), alreadyExists(String), notEmpty(String)
  case timeout, cancelled, protocolError(code: Int, message: String), localIO(String), unsupported(String)
  public var isTransient: Bool          // connectionFailed, timeout, protocolError 421/425/426/450/451
  public var errorDescription: String?  // español, tabla "CoreErrors" de NimboCore (String(localized:defaultValue:table:bundle:.nimboCoreResources))
}

// Contracts/RemoteFileSystem.swift
public typealias ProgressHandler = @Sendable (_ totalBytesTransferred: Int64) -> Void
public protocol RemoteFileSystem: Actor {
  nonisolated var config: ConnectionConfig { get }
  var isConnected: Bool { get }
  var capabilities: RemoteCapabilities { get }
  func connect() async throws
  func disconnect() async
  func homeDirectory() async throws -> RemotePath
  func list(_ path: RemotePath) async throws -> [FileEntry]   // sin "." ni ".."
  func stat(_ path: RemotePath) async throws -> FileEntry?    // nil si no existe
  func createDirectory(_ path: RemotePath) async throws
  func removeFile(_ path: RemotePath) async throws
  func removeDirectory(_ path: RemotePath) async throws       // solo vacío; la recursión vive en TransferQueue/BrowserModel
  func rename(_ from: RemotePath, to: RemotePath) async throws
  func setPermissions(_ path: RemotePath, mode: UInt16) async throws
  /// Escribe bytes remotos [offset...] en localURL, truncando localURL a `offset` antes.
  func download(_ remote: RemotePath, to localURL: URL, offset: Int64, progress: ProgressHandler) async throws
  /// Envía bytes locales [offset...]; offset > 0 hace append (APPE / open sin truncar + seek).
  func upload(_ localURL: URL, to remote: RemotePath, offset: Int64, progress: ProgressHandler) async throws
}

// Contracts/Security.swift
public struct HostKeyInfo: Sendable, Hashable { public var host: String; public var port: Int
  public var keyType: String; public var fingerprintSHA256: String }   // "SHA256:base64" estilo OpenSSH
public enum HostKeyDecision: Sendable { case trustOnce, trustAndRemember, reject }
public protocol HostKeyVerifier: Sendable {
  func verify(_ key: HostKeyInfo, known: String?) async -> HostKeyDecision }   // known = huella guardada para host:port

// Contracts/Logging.swift
public struct LogEntry: Sendable, Identifiable { public enum Kind: Sendable { case command, reply, info, error }
  public let id: UUID; public let date: Date; public let connection: String; public let kind: Kind; public let text: String }
public protocol ProtocolLogger: Sendable { func log(_ entry: LogEntry) }   // barato y no bloqueante; los transportes REDACTAN "PASS ..." y nunca loguean secretos

// RemoteFileSystemFactory.swift
public enum RemoteFileSystemFactory {
  public static func make(_ config: ConnectionConfig, hostKeys: any HostKeyVerifier,
                          knownHosts: KnownHostsStore, logger: any ProtocolLogger) -> any RemoteFileSystem
  // .ftp/.ftps -> FTPFileSystem; .sftp -> SFTPFileSystem; DEBUG && host == "mock" -> MockRemoteFileSystem
}
```

**Motor de transferencias** (`Contracts/Transfers.swift` + stub `Transfers/TransferQueue.swift`):
```swift
public enum TransferDirection: String, Sendable, Codable { case upload, download }
public enum TransferState: Sendable, Equatable { case queued, preparing, running, paused, completed, failed(RemoteError), cancelled, skipped }
public enum ConflictPolicy: String, Sendable, Codable, CaseIterable { case ask, overwrite, resume, skip, rename, overwriteIfNewer }
public struct TransferConflict: Sendable { public var transferID: UUID; public var batchID: UUID
  public var destinationName: String; public var existing: FileEntry; public var incomingSize: Int64?; public var incomingModified: Date? }
public struct ConflictDecision: Sendable { public var policy: ConflictPolicy; public var applyToBatch: Bool }   // policy != .ask
public protocol ConflictResolver: Sendable { func resolve(_ c: TransferConflict) async -> ConflictDecision }

public struct TransferRequest: Sendable { public var siteID: UUID; public var siteName: String; public var config: ConnectionConfig
  public var direction: TransferDirection; public var localURL: URL; public var remotePath: RemotePath; public var isDirectory: Bool }
public struct TransferSnapshot: Identifiable, Sendable, Equatable {
  public var id: UUID; public var batchID: UUID; public var parentID: UUID?   // parentID = grupo de carpeta
  public var siteID: UUID; public var siteName: String; public var direction: TransferDirection
  public var localURL: URL; public var remotePath: RemotePath; public var displayName: String; public var isDirectory: Bool
  public var totalBytes: Int64?; public var transferredBytes: Int64; public var bytesPerSecond: Double
  public var state: TransferState; public var attempt: Int; public var createdAt: Date; public var finishedAt: Date? }
public enum TransferEvent: Sendable { case snapshot([TransferSnapshot]), upserted([TransferSnapshot]), removed([UUID]) }
public struct TransferSettings: Sendable { public var maxConcurrent = 3; public var maxRetries = 3
  public var retryBaseDelay: Duration = .seconds(2); public var defaultConflictPolicy: ConflictPolicy = .ask
  public var preserveModificationDates = true }

public actor TransferQueue {
  public init(settings: TransferSettings, resolver: any ConflictResolver,
              makeConnection: @escaping @Sendable (ConnectionConfig) -> any RemoteFileSystem)
  public func events() -> AsyncStream<TransferEvent>     // primer elemento = .snapshot(todo); progreso <=10 Hz/job
  @discardableResult public func enqueue(_ requests: [TransferRequest]) async -> UUID   // devuelve batchID
  public func pause(_ ids: [UUID]); public func resume(_ ids: [UUID]); public func cancel(_ ids: [UUID])
  public func retry(_ ids: [UUID]); public func pauseAll(); public func resumeAll()
  public func clearFinished(); public func updateSettings(_ s: TransferSettings)
}
```
Comportamiento del motor (W3):
- `schedule()` arranca jobs en cola (más antiguo primero) mientras `running < maxConcurrent`; cada job es un `Task` hijo guardado por ID.
- `ConnectionPool` (actor, clave `config.poolKey`, hasta `maxConcurrent` conexiones por clave): `lease()` da una libre o crea+conecta; si se alcanza el límite espera en cola de continuaciones; `release(_:healthy:)` devuelve o descarta; cierra las ociosas >60 s. Las conexiones de transferencia son siempre distintas de la del panel de navegación.
- Carpetas: una petición de carpeta = snapshot de grupo + jobs hijos. Subida: recorre árbol local con `FileManager.enumerator`. Descarga: lista el árbol remoto en anchura con una conexión prestada. Se crean los directorios destino antes de liberar los ficheros. Progreso del grupo = suma de hijos.
- Conflictos: antes de cada fichero, `stat` del destino. Si existe: decisión recordada del lote, o política por defecto, o si es `.ask` llama a `resolver.resolve` (la UI ofrece "Aplicar a todos").
- Descargas escriben `nombre.nimbopart`; reanudar usa su tamaño como offset; al éxito, renombrado atómico y se aplica la fecha de modificación remota. Reanudar subida: offset = tamaño remoto vía `stat`, solo si el servidor lo soporta.
- Pausa = flag de intención + cancelar la task, queda `paused` conservando el parcial. Cancelar = `cancelled` y borra el parcial. Reanudar = vuelve a `queued` desde el offset existente.
- Reintentos automáticos si `isTransient`, hasta `maxRetries`, backoff `base * 2^attempt` + 0–20 % jitter; la conexión fallida se descarta. El botón Reintentar reinicia el contador.
- Velocidad: media móvil exponencial (α=0.3, muestreo cada 500 ms).
- Persistencia de la cola en `queue.json`: fuera de v1.

**Almacenamiento (W4):**
- `public actor SiteStore`: `init(directory: URL = .nimboAppSupport)`, `load() throws -> [Site]`, `save(_ sites:) throws` (escritura atómica; fichero 0600, directorio 0700; versión previa en `sites.json.bak`), `seal(_ plaintext: String, obfuscate: Bool) throws -> StoredSecret`, `reveal(_ s: StoredSecret) throws -> String`, `resolve(_ site: Site, password: String?) throws -> ConnectionConfig`, `export(to:)`, `import(from:)`.
- `SecretBox`: esquema `obf1` = CryptoKit AES-GCM, clave aleatoria de 256 bits en `master.key` (0600) junto a `sites.json`. Ofuscación activada por defecto (Ajustes → Seguridad → "Ofuscar contraseñas en sites.json").
- Compromiso a mostrar en UI y README: las contraseñas quedan en disco FUERA del Llavero (decisión del usuario). La protección es el modo 0600; la ofuscación solo evita lectura casual o compartir el JSON por accidente; quien lea ambos ficheros las recupera. Contraseña vacía = se pide en cada conexión.
- `public actor KnownHostsStore`: `known_hosts.json` mapa `"host:port"` -> `{keyType, fingerprint, addedAt}`; `fingerprint(host:port:) -> String?`, `remember(_ key: HostKeyInfo)`, `forget(host:port:)`.
- `public enum LocalFileSystem`: `list(_ url:) throws -> [FileEntry]`, `createDirectory`, `moveToTrash` (`FileManager.trashItem`; el borrado local nunca es permanente), `rename`, `homeURL`.
- Ajustes de app en `UserDefaults`/`@AppStorage` (W5), mapeados a `TransferSettings`.

**Contratos de la app** (`Sources/NimboApp/Contracts/AppContracts.swift`, compartido por W5 y W6):
```swift
@MainActor @Observable final class ConnectionSession {               // lo implementa W6
  enum Status: Equatable { case disconnected, connecting, connected, failed(String) }
  let site: Site; private(set) var status: Status
  init(site: Site, services: AppServices); func connect(password: String?) async; func disconnect() async }
struct ConnectedWorkspaceView: View { let session: ConnectionSession }   // W6: paneles local+remoto+cola; W5 lo incrusta
struct QueuePanelView: View { let model: TransferQueueModel }             // W6
@MainActor @Observable final class AppServices {                          // lo implementa W5
  let siteStore: SiteStore; let knownHosts: KnownHostsStore; let transferQueue: TransferQueue
  let logStore: ProtocolLogStore; let hostKeyVerifier: any HostKeyVerifier; var conflictResolver: any ConflictResolver
  private(set) var sites: [Site]; var transferSettings: TransferSettings
  func saveSite(_ s: Site) async throws; func deleteSite(_ id: UUID) async throws
  func connectionConfig(for s: Site, password: String?) async throws -> ConnectionConfig
  func makeFileSystem(_ c: ConnectionConfig) -> any RemoteFileSystem }
```

## 4. Diseño de UI
- `WindowGroup(id: "main")` con pestañas nativas (⌘T). Escena `Settings` con pestañas General, Transferencias, Seguridad. `Commands` de menú. `AppServices` único (`@MainActor @Observable`) con siteStore, knownHosts, transferQueue, sites cacheados y `logStore` (buffer circular de 5000 entradas).
- `NavigationSplitView`. **Sidebar (W5):** secciones Favoritos, Sitios (agrupados por `folder`), Recientes. Fila: punto de color, nombre, host en secundario, cápsula de protocolo (FTP gris; FTPS verde con candado; SFTP teal con llave); punto verde si está conectado. Menú contextual Conectar/Editar/Duplicar/Eliminar; doble clic conecta. Barra inferior con "+" (Nuevo sitio) y conexión rápida.
- **Detalle:** sin conexión => `ContentUnavailableView` ("Sin conexión") con "Conexión rápida" (⌘K) y "Nuevo sitio" (⌘N). Conectado => `VSplitView`: arriba `HSplitView` con panel local ("Este Mac") a la izquierda y remoto a la derecha; abajo panel de cola plegable con altura guardada.
- **Panel de ficheros (W6, un componente para ambos lados):** cabecera con título, ruta migas clicables (+ menú de segmentos previos) y campo de filtro; `Table` ordenable con Nombre (icono), Tamaño (`ByteCountFormatter`), Modificado (fecha relativa), Permisos (`rwxr-xr-x`, solo remoto); línea de estado (nº de elementos, tamaño de la selección, conmutador "Mostrar ocultos"); errores en banner "glass" con "Reintentar". Teclado: Return abre carpeta, ⌘↑ carpeta superior, ⌘R refresca, ⇧⌘N nueva carpeta, ⌫ borra con confirmación (remoto avisa "no se puede deshacer"), F2/menú renombra. Menú contextual: Descargar/Subir, Permisos…, Copiar ruta, Mostrar en Finder.
- **Arrastrar y soltar (W6):** filas locales `.draggable(URL)`. Panel remoto y filas de carpeta remotas aceptan `.dropDestination(for: URL.self)` (Finder y panel local) => encola subida. Filas remotas se arrastran como `RemoteDragItem: Transferable` con `CodableRepresentation(contentType: .nimboRemoteItem)` (UTType exportado en Info.plist; al soltar en panel local encola descarga) y `FileRepresentation(exportedContentType: .data)` (al soltar en Finder descarga vía `DragExportCoordinator` a carpeta temporal y devuelve `SentTransferredFile`). Fallback si es poco fiable: `NSFilePromiseProvider` vía `NSViewRepresentable`.
- **Panel de cola (W6):** pestañas Cola, Completadas, Fallidas, Registro. Fila: icono de dirección (↑ azul, ↓ verde), nombre, subtítulo "origen → destino", barra de progreso, línea "12,3 MB de 40 MB · 3,2 MB/s · quedan 9 s"; botones pausa/reanudar/cancelar/reintentar al pasar el ratón; carpetas en `DisclosureGroup`. Cabecera: totales, Pausar todo/Reanudar todo, stepper de concurrencia (1–8), "Limpiar completadas". Registro: log monoespaciado con filtro por conexión. Badge en el Dock con transferencias activas; notificación local al terminar la cola con ventana no activa.
- **Toolbar (W5 la monta, W6 da las acciones):** Conectar/Desconectar, Conexión rápida (popover), Actualizar, Nueva carpeta, Subir, Descargar, Mostrar/ocultar cola, búsqueda.
- **Editor de sitio (W5):** hoja con `Form(.grouped)`: General (nombre, protocolo segmentado FTP/FTPS/SFTP, host, puerto con autorrelleno, modo FTPS), Autenticación (usuario, contraseña con "Guardar contraseña", clave SSH vía file importer + passphrase), Avanzado (modo pasivo, rutas iniciales, "Aceptar certificados no válidos" con aviso, timeout), Organización (carpeta, color, favorito), Notas, botón "Probar conexión" con resultado inline.
- **Hojas de seguridad (W5):** prompt de clave de host (`HostKeyPromptCoordinator`, implementa `HostKeyVerifier` sobre `KnownHostsStore`) con huella SHA256 y "Confiar siempre / Solo esta vez / Cancelar"; clave cambiada = aviso rojo. Prompt de contraseña si falta o falla.
- **Lenguaje visual:** macOS nativo (Liquid Glass del sistema en toolbar/sidebar); `.buttonStyle(.glass)` solo en controles flotantes. SF Symbols. Acento degradado cian→índigo solo en icono y estados vacíos. Claro/oscuro del sistema, colores semánticos. Zonas de soltado con trazo de acento y overlay glass ("Soltar para subir a /ruta"). Respetar Reduce Motion; etiquetas de accesibilidad en botones de solo icono. `DesignSystem/` con `Theme.swift`, `ProtocolBadge`, `StatusDot`, `ByteFormatting` (W0 crea la mínima, W5 la posee).
- Bajo `swift run`, `AppDelegate` llama `NSApp.setActivationPolicy(.regular)` + `activate()`.

## 5. Empaquetado .app sin Xcode (`Scripts/bundle.sh`, W4)
1. `set -euo pipefail`; `swift build -c release --arch arm64 --product Nimbo`; entrecomillar todo.
2. Crear `dist/Nimbo.app/Contents/{MacOS,Resources}`; copiar binario `Nimbo`, `.build/release/Nimbo_NimboApp.bundle` y `Nimbo_NimboCore.bundle` a `Contents/Resources/`, `Packaging/AppIcon.icns`, `Packaging/Licenses`.
3. Copiar `Packaging/Info.plist` y `plutil -replace` de versión: `CFBundleShortVersionString` desde `VERSION`, `CFBundleVersion` desde `git rev-list --count HEAD` o fecha. Claves: `CFBundleIdentifier=app.nimbo.client`, `CFBundleName`/`CFBundleDisplayName=Nimbo`, `CFBundleExecutable=Nimbo`, `CFBundlePackageType=APPL`, `CFBundleIconFile=AppIcon`, `LSMinimumSystemVersion=27.0`, `NSHighResolutionCapable=true`, `LSApplicationCategoryType=public.app-category.developer-tools`, `NSHumanReadableCopyright`, `CFBundleDevelopmentRegion=es`, `CFBundleLocalizations=[es,en]`, `UTExportedTypeDeclarations` con `app.nimbo.client.remote-item` conforme a `public.data`.
4. Autocontención: `otool -L` del binario no debe mostrar nada en `/opt/homebrew`, `/usr/local` ni `@rpath`; si no, falla.
5. `codesign --force --options runtime --timestamp=none --sign - dist/Nimbo.app` y `codesign --verify --deep --strict --verbose=2`. Sin sandbox ni entitlements.
6. Opcional: `ditto -c -k --keepParent` a `dist/Nimbo-<ver>.zip`. README: app firmada ad-hoc en otro Mac necesita clic derecho → Abrir o `xattr -dr com.apple.quarantine`; distribución real requiere Developer ID y notarización.
- Icono: `Scripts/make-icon.swift` dibuja con AppKit un cuadrado redondeado 1024 con degradado cian→índigo, nube blanca y flechas arriba/abajo; genera tamaños 16–512@2x con `sips` y `iconutil -c icns`; el `.icns` se commitea.

## 6. Pruebas
- Unitarias (`swift test`, Swift Testing, sin red): normalización de `RemotePath`; parsers MLSD y LIST (Unix `ls -l` con año u hora, symlinks `->`, DOS/IIS, nombres con espacios y acentos); mapeo de errores curl y de estados SFTP; `SiteStore` (round-trip, seal/reveal `obf1`, permisos 0600, fichero corrupto cae a `.bak`); `KnownHostsStore`; `TransferQueue` contra `MockRemoteFileSystem` (límite de concurrencia, offsets de pausa/reanudación, limpieza al cancelar, reintento transitorio con backoff, políticas de conflicto, expansión de carpetas).
- `MockRemoteFileSystem` (en NimboCore, lo escribe W0): árbol en memoria con latencia, tope de velocidad e inyección de fallos (`failAfterBytes`, `failNextConnect`, `transientFailures: Int`). Con host `mock` en DEBUG la UI se desarrolla sin servidor.
- Integración (`Tests/NimboCoreTests/Integration`, `.enabled(if: NIMBO_IT == "1")`). `Scripts/test-servers/start.sh`: crea venv `.testenv/` (python3 3.14) e instala `pyftpdlib pyopenssl asyncssh`; genera certificado autofirmado con `/usr/bin/openssl` y clave `ssh-keygen -t ed25519`; fixture `.testenv/root` (carpeta `ñandú/`, fichero de 50 MB, nombre con espacios); arranca en segundo plano con pidfiles para `stop.sh`.

| Servidor | Script | Puerto | Credenciales |
|---|---|---|---|
| FTP | `ftp_server.py` (pyftpdlib) | 2121 | test/test |
| FTPS explícito (TLS obligatorio) | `ftp_server.py` (`TLS_FTPHandler`) | 2122 | test/test |
| FTPS implícito | `ftp_server.py` (subclase que envuelve el socket en TLS al aceptar) | 2990 | test/test |
| SFTP | `sftp_server.py` (asyncssh, raíz `.testenv/root`) | 2222 | test/test y clave de test |

Tests de integración usan `allowInvalidCertificates` en FTPS y un verifier que devuelve `trustOnce`. Contraste manual: `lftp` (x86_64, solo como cliente de prueba), `/usr/bin/sftp`, y opcionalmente `/usr/sbin/sshd -D -p 2223 -f .testenv/sshd_config` a nivel de usuario.

## 7. Workstreams y propiedad de ficheros
**Orden:** W0 solo, termina con `swift build` en verde. Luego W1–W6 en paralelo. Al final, pasada de integración del lead.

**W0 (contratos y esqueleto).** Posee `Package.swift`, `CLAUDE.md`, `.gitignore`, `VERSION`, `Sources/NimboCore/Contracts/**`, `Mock/**`, `RemoteFileSystemFactory.swift`, `Sources/NimboApp/Contracts/AppContracts.swift`, `Scripts/vendor-libs.sh` (lo ejecuta una vez para tener `Vendor/` y cabeceras libssh2), y los bundles `Bundle.nimboResources` / `Bundle.nimboCoreResources`. Crea **stubs que compilan** con las firmas finales, que luego pasan a su dueño: `FTP/FTPFileSystem.swift`→W1; `SFTP/SFTPFileSystem.swift`→W2; `Transfers/TransferQueue.swift`→W3 (el stub solo emite eventos); `Storage/SiteStore.swift`, `Storage/KnownHostsStore.swift`, `Local/LocalFileSystem.swift`→W4; `App/NimboApp.swift`, `App/AppServices.swift`, `DesignSystem/Theme.swift`→W5; `Browser/ConnectionSession.swift`, `Browser/FilePaneView.swift`, `Queue/QueuePanelView.swift`, `Queue/TransferQueueModel.swift`→W6; `CCurlShim` mínimo→W1 y `CLibSSH2` mínimo→W2 (cabecera + `shim.c` que compilan).

**W1 (FTP/FTPS con libcurl).** Posee `Sources/CCurlShim/**`, `Sources/NimboCore/FTP/**`, `Tests/NimboCoreTests/FTP/**`, `Scripts/test-servers/ftp_server.py`, y entradas `ftp.`-prefijadas en `Resources/*/CoreErrors.strings`. Trampas:
1. Rutas absolutas: codificar la barra inicial como `%2F` (`ftp://h/%2Fvar/www/`) y percent-encode por segmento; si no, curl lo toma relativo al directorio de login.
2. Listado: `CURLOPT_CUSTOMREQUEST "MLSD"` sobre la URL del directorio (con barra final); si el servidor contesta 500/502, cachear y caer a `LIST -a` con parsers Unix/DOS.
3. Comandos (`DELE`, `RMD`, `MKD`, `RNFR`+`RNTO`, `SITE CHMOD`, `PWD`) por `CURLOPT_QUOTE` con `NOBODY=1`; respuestas capturadas con `HEADERFUNCTION` (así se lee el 257 de `PWD`).
4. Al conectar: `OPTS UTF8 ON` con prefijo `*` (el fallo se ignora).
5. Pasivo: EPSV con fallback PASV; activo: `CURLOPT_FTPPORT "-"`. Con `allowInvalidCertificates`, `VERIFYPEER`/`VERIFYHOST` a 0.
6. Reanudar: descargas con `RESUME_FROM_LARGE`; subidas con `CURLOPT_APPEND` tras hacer seek del fichero local.
7. Log: `DEBUGFUNCTION` alimenta el ProtocolLogger con `PASS` redactado.
8. `curl_global_init` una sola vez (static perezoso) con el hook de `sslset`.

**W2 (SFTP con libssh2).** Posee `Sources/CLibSSH2/**`, `Vendor/**` (tras W0), `Sources/NimboCore/SFTP/**`, `Tests/NimboCoreTests/SFTP/**`, `Scripts/test-servers/sftp_server.py`. Conexión con `getaddrinfo` + connect no bloqueante + `poll` para el timeout. Handshake y hash de clave de host con `LIBSSH2_HOSTKEY_HASH_SHA256`; comparar con `KnownHostsStore` y llamar a `HostKeyVerifier`; discrepancia => `hostKeyMismatch`. Auth: contraseña, luego keyboard-interactive, luego clave pública de fichero (formato OpenSSH, ed25519 o RSA, con passphrase). Sesión en modo bloqueante, `set_timeout`, `keepalive_config`. Home con `realpath(".")`; `readdir_ex` usa la entrada larga para owner/group. Transferencias con buffers de 256 KB; reanudar con `seek64` y apertura sin truncar. Rename con OVERWRITE|ATOMIC|NATIVE y fallback a borrar+renombrar. `libssh2_init` una vez.

**W3 (motor de transferencias).** Posee `Sources/NimboCore/Transfers/**` y `Tests/NimboCoreTests/Transfers/**`. Implementa todo "Comportamiento del motor" de la sección 3, probado solo contra el mock.

**W4 (almacenamiento, FS local, empaquetado, arnés de test).** Posee `Sources/NimboCore/Storage/**`, `Sources/NimboCore/Local/**` y sus tests, `Packaging/**`, `Scripts/bundle.sh`, `Scripts/make-icon.swift`, `Scripts/test-servers/start.sh` y `stop.sh` (llaman a los scripts de W1/W2 por nombre y puerto fijos).

**W5 (shell de la app, sitios, ajustes, UI de seguridad).** Posee `Sources/NimboApp/{App,Window,Sidebar,Sites,Settings,Security,DesignSystem}/**` y `Resources/{es,en}.lproj/{App,Sites,Settings}.strings`. Incluye `App`, `AppDelegate`, `Commands` (⌘N, ⌘K, ⌘T, ⌘R, ⌘⌥Q para la cola), toolbar, sidebar, editor de sitio, conexión rápida, pestañas de Ajustes, `HostKeyPromptCoordinator`, prompt de contraseña, badge del Dock.

**W6 (navegadores y UI de cola).** Posee `Sources/NimboApp/{Browser,Queue}/**` y `Resources/{es,en}.lproj/{Browser,Queue}.strings`. Incluye `ConnectionSession`, `RemoteBrowserModel`, `LocalBrowserModel`, `FilePaneView` (Table), `PathBar`, Transferables de drag/drop, `DragExportCoordinator`, diálogos de renombrar/nueva carpeta/borrar/permisos, `TransferQueueModel` (suscrito a `events()`, calcula ETA), `QueuePanelView`, hoja de conflictos (implementa `ConflictResolver`), `LogView`.

**Reglas para todos:** no editar ficheros ajenos (si un contrato debe cambiar, avisar al lead); cada workstream termina con `swift build` sin warnings propios y `swift test` en verde en su ámbito; W5 y W6 usan el host `mock` hasta que aterricen W1 y W2.

**Pasada de integración del lead:** conectar el `HostKeyVerifier` y `ConflictResolver` reales; E2E contra `start.sh` con `NIMBO_IT=1`; `bundle.sh` y lanzar `dist/Nimbo.app`; comprobar `otool`; QA visual en claro y oscuro.

## 8. Contenido que debe tener CLAUDE.md
1. Propósito: cliente FTP/FTPS/SFTP nativo macOS arm64 (mínimo macOS 27) en SwiftUI; UI en español primero, inglés segundo.
2. Comandos (solo CLT; nunca `xcodebuild` ni proyectos Xcode): `swift build`, `swift run Nimbo`, `swift test`; integración `Scripts/test-servers/start.sh && NIMBO_IT=1 swift test --filter Integration; Scripts/test-servers/stop.sh`; empaquetar `Scripts/bundle.sh` => `dist/Nimbo.app`; entrecomillar rutas (el proyecto está en "FTP Client").
3. Mapa de arquitectura (árbol de targets, decisión de transporte, tabla de propiedad por workstream).
4. Reglas de concurrencia: Swift 6 estricto, app MainActor por defecto; C bloqueante solo dentro de actores de conexión con `DispatchSerialQueue` propio; una conexión por transferencia concurrente, nunca compartir handle curl/sesión SSH entre hilos; cancelación vía `CancellationFlag`; nada de `@unchecked Sendable` sin comentario.
5. Reglas de interop C: curl solo por los wrappers de `CCurlShim`; macros libssh2 por shims inline de `CLibSSH2`; rutas FTP absolutas con `%2F`; redactar `PASS` y passphrases en logs.
6. Política de seguridad y almacenamiento: sitios en `~/Library/Application Support/Nimbo/sites.json` (0600); **nunca Llavero** (decisión del usuario); ofuscación `obf1` por defecto, que es ofuscación y no cifrado en reposo real; claves de host en `known_hosts.json` con confianza en el primer uso mediante aviso; el borrado remoto siempre pide confirmación; el local va a la Papelera.
7. Localización: `String(localized: "<tabla>.<clave>", defaultValue: "<español>", table: "<Tabla>", bundle: .nimboResources)`; una tabla `.strings` por área en `es.lproj` y `en.lproj`; sin cadenas hardcodeadas ni String Catalogs.
8. Librerías vendorizadas: refrescar con `Scripts/vendor-libs.sh` (bottles arm64 con `cp -L`); restricción minos 27.0 (`--from-source` para soportar macOS 26); licencias en `Packaging/Licenses`.
9. Tests: solo Swift Testing; `MockRemoteFileSystem` y host `mock` para UI; puertos y credenciales de los servidores de test; `.testenv/` en .gitignore.
10. Definición de hecho: sin warnings propios, `swift test` verde, integración verde si toca transportes, `bundle.sh` y su chequeo `otool` ok, UI revisada en claro y oscuro, cadenas nuevas en es y en.
