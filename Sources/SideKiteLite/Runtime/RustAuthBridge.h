#ifndef RustAuthBridge_h
#define RustAuthBridge_h

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef const char * _Nullable (*SideKiteTwoFactorFn)(void * _Nullable ctx);

char * _Nullable sidekite_iloader_login(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    SideKiteTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool sidekite_iloader_install_ipa(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    const char * _Nonnull ipa_path,
    const char * _Nonnull pairing_path,
    SideKiteTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

void sidekite_free_cstr(char * _Nullable ptr);

#ifdef __cplusplus
}
#endif

#endif
