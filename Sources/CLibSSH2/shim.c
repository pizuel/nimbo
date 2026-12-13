#include "CLibSSH2.h"
#include <stdlib.h>
#include <string.h>

/* Keyboard-interactive callback: answers every prompt with the password stashed in the session abstract. */
static void nimbo_kbdint_callback(const char *name, int name_len, const char *instruction, int instruction_len,
                                  int num_prompts, const LIBSSH2_USERAUTH_KBDINT_PROMPT *prompts,
                                  LIBSSH2_USERAUTH_KBDINT_RESPONSE *responses, void **abstract) {
    (void)name; (void)name_len; (void)instruction; (void)instruction_len; (void)prompts;
    const char *password = (abstract && *abstract) ? (const char *)*abstract : "";
    for (int i = 0; i < num_prompts; i++) {
        responses[i].text = strdup(password);   /* libssh2 frees with the default allocator (free) */
        responses[i].length = (unsigned int)strlen(password);
    }
}

int nimbo_userauth_kbdint_password(LIBSSH2_SESSION *s, const char *user, const char *password) {
    void **abstract = libssh2_session_abstract(s);
    void *previous = *abstract;
    *abstract = (void *)password;
    int rc = libssh2_userauth_keyboard_interactive_ex(s, user, (unsigned int)strlen(user), nimbo_kbdint_callback);
    *abstract = previous;
    return rc;
}
