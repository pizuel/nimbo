# Nimbo FTP

Cliente FTP, FTPS y SFTP nativo para macOS, escrito en SwiftUI. Interfaz en español e inglés.

- Panel doble local/remoto con arrastrar y soltar (también desde y hacia Finder)
- Cola de transferencias con pausa, reanudación, reintentos y resolución de conflictos
- Gestor de sitios con carpetas, favoritos e importación desde FileZilla (XML)
- Verificación de claves de host SFTP

## Requisitos

- Mac con Apple Silicon y macOS 27 o superior
- Command Line Tools con Swift 6.4 (no hace falta Xcode)

## Compilar

```bash
swift build
swift test
Scripts/bundle.sh   # genera "dist/Nimbo FTP.app"
```

La app se firma ad-hoc (sin Developer ID ni notarización): la primera vez hay que abrirla con clic derecho → Abrir.

Si el proyecto está en una carpeta sincronizada con iCloud, la firma puede fallar. En ese caso, enlaza `.build` fuera de ella:

```bash
mkdir -p ~/Library/Caches/Nimbo-build && ln -s ~/Library/Caches/Nimbo-build .build
```

## Contraseñas

Nimbo **no usa el Llavero de macOS**. Los sitios se guardan en `~/Library/Application Support/Nimbo/sites.json` (permisos 0600) y las contraseñas van ofuscadas por defecto. Es ofuscación, no cifrado real: quien pueda leer `sites.json` y `master.key` puede recuperarlas. Si dejas la contraseña vacía, se pide al conectar.

## Estado

Versión 0.1.0. SFTP se ha usado contra servidores reales; FTP y FTPS solo se han probado contra servidores locales de prueba. Sin probar: claves RSA o con passphrase, IPv6, FTP en modo activo y servidores FTP de Windows.

## Licencia

MIT (ver `LICENSE`). Incluye libssh2 (BSD-3-Clause) y OpenSSL (Apache-2.0); sus licencias están en `Packaging/Licenses`.
