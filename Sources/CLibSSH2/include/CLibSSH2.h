#ifndef CLIBSSH2_H
#define CLIBSSH2_H
#include <string.h>
#include "libssh2.h"
#include "libssh2_sftp.h"
#include "libssh2_publickey.h"

/*
 * Swift cannot import function-like C macros, so every libssh2 macro Nimbo needs is wrapped here as a
 * static inline function (or a real function in shim.c when it needs a callback). Paths are NUL-terminated
 * UTF-8 strings. Names carry the nimbo_ prefix.
 */

static inline LIBSSH2_SESSION *nimbo_session_init(void) { return libssh2_session_init(); }

static inline int nimbo_session_disconnect(LIBSSH2_SESSION *s, const char *description) {
    return libssh2_session_disconnect(s, description);
}

static inline int nimbo_userauth_password(LIBSSH2_SESSION *s, const char *user, const char *password) {
    return libssh2_userauth_password(s, user, password);
}

/* Public-key auth from a private key file only (OpenSSH format ok); the public key is derived from it. */
static inline int nimbo_userauth_publickey_file(LIBSSH2_SESSION *s, const char *user,
                                                const char *privateKeyPath, const char *passphrase) {
    return libssh2_userauth_publickey_fromfile(s, user, NULL, privateKeyPath, passphrase);
}

/* Keyboard-interactive answering every prompt with `password` (shim.c). */
int nimbo_userauth_kbdint_password(LIBSSH2_SESSION *s, const char *user, const char *password);

static inline char *nimbo_userauth_list(LIBSSH2_SESSION *s, const char *user) {
    return libssh2_userauth_list(s, user, (unsigned int)strlen(user));
}

static inline LIBSSH2_SFTP_HANDLE *nimbo_sftp_open(LIBSSH2_SFTP *sftp, const char *path,
                                                   unsigned long flags, long mode) {
    return libssh2_sftp_open_ex(sftp, path, (unsigned int)strlen(path), flags, mode, LIBSSH2_SFTP_OPENFILE);
}

static inline LIBSSH2_SFTP_HANDLE *nimbo_sftp_opendir(LIBSSH2_SFTP *sftp, const char *path) {
    return libssh2_sftp_open_ex(sftp, path, (unsigned int)strlen(path), 0, 0, LIBSSH2_SFTP_OPENDIR);
}

static inline int nimbo_sftp_mkdir(LIBSSH2_SFTP *sftp, const char *path, long mode) {
    return libssh2_sftp_mkdir_ex(sftp, path, (unsigned int)strlen(path), mode);
}

static inline int nimbo_sftp_rmdir(LIBSSH2_SFTP *sftp, const char *path) {
    return libssh2_sftp_rmdir_ex(sftp, path, (unsigned int)strlen(path));
}

static inline int nimbo_sftp_unlink(LIBSSH2_SFTP *sftp, const char *path) {
    return libssh2_sftp_unlink_ex(sftp, path, (unsigned int)strlen(path));
}

static inline int nimbo_sftp_stat(LIBSSH2_SFTP *sftp, const char *path, LIBSSH2_SFTP_ATTRIBUTES *attrs) {
    return libssh2_sftp_stat_ex(sftp, path, (unsigned int)strlen(path), LIBSSH2_SFTP_STAT, attrs);
}

static inline int nimbo_sftp_lstat(LIBSSH2_SFTP *sftp, const char *path, LIBSSH2_SFTP_ATTRIBUTES *attrs) {
    return libssh2_sftp_stat_ex(sftp, path, (unsigned int)strlen(path), LIBSSH2_SFTP_LSTAT, attrs);
}

static inline int nimbo_sftp_setstat(LIBSSH2_SFTP *sftp, const char *path, LIBSSH2_SFTP_ATTRIBUTES *attrs) {
    return libssh2_sftp_stat_ex(sftp, path, (unsigned int)strlen(path), LIBSSH2_SFTP_SETSTAT, attrs);
}

/* Rename with OVERWRITE|ATOMIC|NATIVE when `overwrite` != 0, else with ATOMIC|NATIVE only. */
static inline int nimbo_sftp_rename(LIBSSH2_SFTP *sftp, const char *from, const char *to, int overwrite) {
    long flags = LIBSSH2_SFTP_RENAME_ATOMIC | LIBSSH2_SFTP_RENAME_NATIVE;
    if (overwrite) flags |= LIBSSH2_SFTP_RENAME_OVERWRITE;
    return libssh2_sftp_rename_ex(sftp, from, (unsigned int)strlen(from), to, (unsigned int)strlen(to), flags);
}

static inline int nimbo_sftp_posix_rename(LIBSSH2_SFTP *sftp, const char *from, const char *to) {
    return libssh2_sftp_posix_rename_ex(sftp, from, strlen(from), to, strlen(to));
}

/* Returns the length written to `out` (without NUL) or a negative libssh2 error. */
static inline int nimbo_sftp_realpath(LIBSSH2_SFTP *sftp, const char *path, char *out, unsigned int outLen) {
    return libssh2_sftp_symlink_ex(sftp, path, (unsigned int)strlen(path), out, outLen, LIBSSH2_SFTP_REALPATH);
}

static inline int nimbo_sftp_readlink(LIBSSH2_SFTP *sftp, const char *path, char *out, unsigned int outLen) {
    return libssh2_sftp_symlink_ex(sftp, path, (unsigned int)strlen(path), out, outLen, LIBSSH2_SFTP_READLINK);
}

static inline int nimbo_sftp_close(LIBSSH2_SFTP_HANDLE *h) { return libssh2_sftp_close_handle(h); }

#endif
