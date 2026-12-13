#include "CCurlShim.h"
#include <pthread.h>
#include <string.h>

const char *nimbo_curl_version(void) {
    return curl_version();
}

static pthread_once_t g_once = PTHREAD_ONCE_INIT;
static int g_init_result = 0;
static char g_backend[32];

static void do_global_init(void) {
    if (g_backend[0] != '\0') {
        /* Only effective if no backend was chosen yet; the system build may not offer it. Ignore failures. */
        (void)curl_global_sslset(CURLSSLBACKEND_NONE, g_backend, NULL);
    }
    g_init_result = (int)curl_global_init(CURL_GLOBAL_DEFAULT);
}

int nimbo_curl_global_init(const char *tls_backend) {
    if (tls_backend != NULL) {
        strncpy(g_backend, tls_backend, sizeof(g_backend) - 1);
        g_backend[sizeof(g_backend) - 1] = '\0';
    }
    pthread_once(&g_once, do_global_init);
    return g_init_result;
}

CURL *nimbo_curl_new(void) { return curl_easy_init(); }
void nimbo_curl_free(CURL *handle) { if (handle) curl_easy_cleanup(handle); }
void nimbo_curl_reset(CURL *handle) { curl_easy_reset(handle); }
int nimbo_curl_perform(CURL *handle) { return (int)curl_easy_perform(handle); }
const char *nimbo_curl_strerror(int code) { return curl_easy_strerror((CURLcode)code); }

long nimbo_curl_response_code(CURL *handle) {
    long v = 0;
    curl_easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &v);
    return v;
}

long nimbo_curl_ssl_verify_result(CURL *handle) {
    long v = 0;
    curl_easy_getinfo(handle, CURLINFO_SSL_VERIFYRESULT, &v);
    return v;
}

struct curl_slist *nimbo_slist_append(struct curl_slist *list, const char *text) {
    return curl_slist_append(list, text);
}
void nimbo_slist_free(struct curl_slist *list) { if (list) curl_slist_free_all(list); }

size_t nimbo_read_abort(void) { return CURL_READFUNC_ABORT; }
size_t nimbo_read_pause(void) { return CURL_READFUNC_PAUSE; }

#define SET(opt, val) do { CURLcode rc_ = curl_easy_setopt(h, (opt), (val)); if (rc_ != CURLE_OK) return (int)rc_; } while (0)

int nimbo_curl_configure(CURL *h, const nimbo_curl_options *o) {
    SET(CURLOPT_NOSIGNAL, 1L);
    SET(CURLOPT_URL, o->url);
    if (o->username) SET(CURLOPT_USERNAME, o->username);
    if (o->password) SET(CURLOPT_PASSWORD, o->password);

    if (o->use_ssl) SET(CURLOPT_USE_SSL, (long)CURLUSESSL_ALL);
    SET(CURLOPT_SSL_VERIFYPEER, o->verify_peer ? 1L : 0L);
    SET(CURLOPT_SSL_VERIFYHOST, o->verify_peer ? 2L : 0L);

    if (o->passive) {
        SET(CURLOPT_FTP_USE_EPSV, 1L);
        SET(CURLOPT_FTP_SKIP_PASV_IP, 1L);   /* use the control connection's address: robust behind NAT */
    } else {
        SET(CURLOPT_FTPPORT, "-");
    }
    SET(CURLOPT_FTP_FILEMETHOD, (long)CURLFTPMETHOD_SINGLECWD);
    SET(CURLOPT_FTP_CREATE_MISSING_DIRS, 0L);
    SET(CURLOPT_TCP_KEEPALIVE, 1L);

    if (o->connect_timeout_ms > 0) SET(CURLOPT_CONNECTTIMEOUT_MS, o->connect_timeout_ms);
    if (o->response_timeout_s > 0) SET(CURLOPT_FTP_RESPONSE_TIMEOUT, o->response_timeout_s);
    if (o->low_speed_time_s > 0) {
        SET(CURLOPT_LOW_SPEED_LIMIT, 1L);
        SET(CURLOPT_LOW_SPEED_TIME, o->low_speed_time_s);
    }

    if (o->nobody) SET(CURLOPT_NOBODY, 1L);
    if (o->custom_request) SET(CURLOPT_CUSTOMREQUEST, o->custom_request);
    if (o->quote) SET(CURLOPT_QUOTE, o->quote);
    if (o->resume_from > 0) SET(CURLOPT_RESUME_FROM_LARGE, o->resume_from);
    if (o->upload) {
        SET(CURLOPT_UPLOAD, 1L);
        if (o->append) SET(CURLOPT_APPEND, 1L);
        if (o->infilesize >= 0) SET(CURLOPT_INFILESIZE_LARGE, o->infilesize);
    }

    if (o->write_cb) { SET(CURLOPT_WRITEFUNCTION, o->write_cb); SET(CURLOPT_WRITEDATA, o->write_data); }
    if (o->read_cb)  { SET(CURLOPT_READFUNCTION, o->read_cb);   SET(CURLOPT_READDATA, o->read_data); }
    if (o->header_cb) { SET(CURLOPT_HEADERFUNCTION, o->header_cb); SET(CURLOPT_HEADERDATA, o->header_data); }
    if (o->debug_cb) {
        SET(CURLOPT_DEBUGFUNCTION, o->debug_cb);
        SET(CURLOPT_DEBUGDATA, o->debug_data);
        SET(CURLOPT_VERBOSE, 1L);
    }
    if (o->xferinfo_cb) {
        SET(CURLOPT_XFERINFOFUNCTION, o->xferinfo_cb);
        SET(CURLOPT_XFERINFODATA, o->xferinfo_data);
        SET(CURLOPT_NOPROGRESS, 0L);
    }
    if (o->error_buffer) SET(CURLOPT_ERRORBUFFER, o->error_buffer);
    return 0;
}
