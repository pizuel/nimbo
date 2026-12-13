#ifndef CCURLSHIM_H
#define CCURLSHIM_H
#include <curl/curl.h>
#include <stddef.h>

/// Typed C shim over the system libcurl (FTP/FTPS only). `curl_easy_setopt` / `curl_easy_getinfo` are variadic and
/// cannot be called from Swift, so every option goes through `nimbo_curl_configure`, which takes a plain struct.

/// Version string of the system libcurl.
const char *nimbo_curl_version(void);

/// Initialises libcurl exactly once per process (thread safe, idempotent). `tls_backend` may be NULL; when it is
/// "openssl" (libcurl's name for its LibreSSL build) `curl_global_sslset` is attempted first and a failure is ignored.
/// Returns the CURLcode of `curl_global_init`.
int nimbo_curl_global_init(const char *tls_backend);

typedef size_t (*nimbo_data_cb)(char *ptr, size_t size, size_t nmemb, void *userdata);
typedef int (*nimbo_debug_cb)(CURL *handle, curl_infotype type, char *data, size_t size, void *userdata);
typedef int (*nimbo_xferinfo_cb)(void *userdata, curl_off_t dltotal, curl_off_t dlnow,
                                 curl_off_t ultotal, curl_off_t ulnow);

/// Everything that varies per request. Zero-initialise, fill in, pass to `nimbo_curl_configure`.
/// String pointers only need to stay valid during the configure call (libcurl copies them).
typedef struct {
    const char *url;
    const char *username;          /* may be NULL */
    const char *password;          /* may be NULL */
    int use_ssl;                   /* 1 = explicit FTPS (AUTH TLS required, CURLUSESSL_ALL) */
    int verify_peer;               /* 1 = verify certificate chain and host name */
    int passive;                   /* 1 = EPSV/PASV, 0 = active mode (PORT "-") */
    long connect_timeout_ms;
    long response_timeout_s;       /* wait for a server reply */
    long low_speed_time_s;         /* abort transfers stalled for this long (0 = off) */
    int nobody;                    /* 1 = control connection only (QUOTE commands) */
    int upload;                    /* 1 = STOR/APPE */
    int append;                    /* 1 = APPE instead of STOR */
    const char *custom_request;    /* e.g. "MLSD" or "LIST -a"; NULL = default */
    struct curl_slist *quote;      /* sent after login (list owned by caller) */
    curl_off_t resume_from;        /* REST offset for downloads */
    curl_off_t infilesize;         /* bytes that will be uploaded, -1 = unknown */
    nimbo_data_cb write_cb;   void *write_data;
    nimbo_data_cb read_cb;    void *read_data;
    nimbo_data_cb header_cb;  void *header_data;
    nimbo_debug_cb debug_cb;  void *debug_data;
    nimbo_xferinfo_cb xferinfo_cb; void *xferinfo_data;
    char *error_buffer;            /* CURL_ERROR_SIZE bytes or NULL */
} nimbo_curl_options;

CURL *nimbo_curl_new(void);
void nimbo_curl_free(CURL *handle);
/// Resets options but keeps live connections and caches, so the FTP control connection is reused.
void nimbo_curl_reset(CURL *handle);
/// Applies `opts`; returns the first non-zero CURLcode or 0.
int nimbo_curl_configure(CURL *handle, const nimbo_curl_options *opts);
int nimbo_curl_perform(CURL *handle);
const char *nimbo_curl_strerror(int code);

long nimbo_curl_response_code(CURL *handle);
long nimbo_curl_ssl_verify_result(CURL *handle);

struct curl_slist *nimbo_slist_append(struct curl_slist *list, const char *text);
void nimbo_slist_free(struct curl_slist *list);

/// Value returned by a read callback to abort the transfer.
size_t nimbo_read_abort(void);
/// Value returned by a read callback to pause (unused, here for completeness).
size_t nimbo_read_pause(void);

#endif
