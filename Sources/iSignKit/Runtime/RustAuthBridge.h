#ifndef RustAuthBridge_h
#define RustAuthBridge_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef const char * _Nullable (*iSignKitTwoFactorFn)(void * _Nullable ctx);
typedef void (*iSignKitRenewalProgressFn)(void * _Nullable ctx, size_t current, size_t total, const char * _Nonnull bundle_id);
typedef void (*iSignKitPairingReadyFn)(void * _Nullable ctx, uint16_t port, const char * _Nonnull service_id, const char * _Nonnull txt_json);
typedef void (*iSignKitPairingPinFn)(void * _Nullable ctx, const char * _Nonnull pin);

char * _Nullable signkit_iloader_login(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    iSignKitTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool signkit_iloader_install_ipa(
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
    iSignKitTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool signkit_iloader_export_cert_and_profile(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    const char * _Nonnull out_p12_path,
    const char * _Nullable p12_password,
    const char * _Nonnull out_profile_path,
    const char * _Nullable bundle_id,
    iSignKitTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool signkit_p12_sign_and_install_ipa(
    const char * _Nonnull ipa_path,
    const char * _Nonnull p12_path,
    const char * _Nullable p12_password,
    const char * _Nonnull profile_path,
    const char * _Nonnull pairing_path,
    const char * _Nullable custom_bundle_id,
    const char * _Nullable custom_display_name,
    char * _Nullable * _Nullable out_error
);

char * _Nullable signkit_batch_renew_profiles(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    const char * _Nonnull pairing_path,
    const char * _Nonnull bundle_ids_json,
    iSignKitRenewalProgressFn _Nullable progress_cb,
    void * _Nullable progress_ctx,
    iSignKitTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool signkit_renew_self_profile(
    const char * _Nonnull email,
    const char * _Nonnull password,
    const char * _Nullable anisette_url,
    const char * _Nonnull storage_dir,
    const char * _Nonnull pairing_path,
    const char * _Nonnull bundle_id,
    iSignKitTwoFactorFn _Nonnull two_factor_cb,
    void * _Nullable two_factor_ctx,
    char * _Nullable * _Nullable out_error
);

bool signkit_start_self_pairing(
    const char * _Nullable host_name,
    const char * _Nonnull out_pairing_path,
    iSignKitPairingReadyFn _Nonnull on_ready_cb,
    iSignKitPairingPinFn _Nonnull on_pin_cb,
    void * _Nullable ctx,
    char * _Nullable * _Nullable out_error
);

bool signkit_check_ddi_mounted(
    const char * _Nonnull pairing_path,
    char * _Nullable * _Nullable out_error
);

char * _Nullable signkit_list_jit_capable_apps(
    const char * _Nonnull pairing_path,
    char * _Nullable * _Nullable out_error
);

char * _Nullable signkit_enable_jit(
    const char * _Nonnull pairing_path,
    const char * _Nonnull bundle_id,
    uint64_t target_pid,
    const char * _Nullable ddi_dir,
    char * _Nullable * _Nullable out_error
);

void signkit_free_cstr(char * _Nullable ptr);

#ifdef __cplusplus
}
#endif

#endif
