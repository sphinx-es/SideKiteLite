#ifndef RustAuthBridge_h
#define RustAuthBridge_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef const char * _Nullable (*SideKiteTwoFactorFn)(void * _Nullable ctx);
typedef void (*SideKiteRenewalProgressFn)(void * _Nullable ctx, size_t current, size_t total, const char * _Nonnull bundle_id);
typedef void (*SideKitePairingReadyFn)(void * _Nullable ctx, uint16_t port, const char * _Nonnull service_id, const char * _Nonnull txt_json);
typedef void (*SideKitePairingPinFn)(void * _Nullable ctx, const char * _Nonnull pin);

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
    const char * _Nullable rp_host,
    uint16_t rp_port,
    const char * _Nullable custom_bundle_id,
    const char * _Nullable custom_display_name,
    SideKiteTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool sidekite_iloader_export_cert_and_profile(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    const char * _Nonnull out_p12_path,
    const char * _Nullable p12_password,
    const char * _Nonnull out_profile_path,
    const char * _Nullable bundle_id,
    SideKiteTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool sidekite_p12_sign_and_install_ipa(
    const char * _Nonnull ipa_path,
    const char * _Nonnull p12_path,
    const char * _Nullable p12_password,
    const char * _Nonnull profile_path,
    const char * _Nonnull pairing_path,
    const char * _Nullable custom_bundle_id,
    const char * _Nullable custom_display_name,
    char * _Nullable * _Nullable out_error
);

char * _Nullable sidekite_batch_renew_profiles(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    const char * _Nonnull pairing_path,
    const char * _Nonnull bundle_ids_json,
    SideKiteRenewalProgressFn _Nullable progress_cb,
    void * _Nullable progress_ctx,
    SideKiteTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool sidekite_renew_self_profile(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    const char * _Nonnull pairing_path,
    const char * _Nonnull bundle_id,
    SideKiteTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool sidekite_start_self_pairing(
    const char * _Nullable host_name,
    const char * _Nonnull out_pairing_path,
    SideKitePairingReadyFn _Nonnull on_ready_cb,
    SideKitePairingPinFn _Nonnull on_pin_cb,
    void * _Nullable ctx,
    char * _Nullable * _Nullable out_error
);

bool sidekite_check_ddi_mounted(
    const char * _Nonnull pairing_path,
    char * _Nullable * _Nullable out_error
);

char * _Nullable sidekite_list_jit_capable_apps(
    const char * _Nonnull pairing_path,
    char * _Nullable * _Nullable out_error
);

char * _Nullable sidekite_enable_jit(
    const char * _Nonnull pairing_path,
    const char * _Nonnull bundle_id,
    uint64_t target_pid,
    const char * _Nullable ddi_dir,
    char * _Nullable * _Nullable out_error
);

void sidekite_free_cstr(char * _Nullable ptr);

#ifdef __cplusplus
}
#endif

#endif
