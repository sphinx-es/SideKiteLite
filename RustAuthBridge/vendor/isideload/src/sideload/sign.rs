use std::{collections::BTreeMap, path::PathBuf};

use apple_codesign_quick::{
    Bundle, BundleInputs, BundleSigner, ProvisioningProfile, RustCryptoCmsSigner, SigningIdentity,
};

use rootcause::prelude::*;

use crate::{
    dev::app_ids::Profile,
    sideload::{application::Application, cert_identity::CertificateIdentity},
};

pub async fn sign<F, Fut>(
    app: &mut Application,
    cert_identity: &CertificateIdentity,
    main_provisioning_profile: &Profile,
    all_profiles: BTreeMap<PathBuf, BundleInputs>,
    progress_callback: Option<F>,
) -> Result<(), Report>
where
    F: Fn(f32) -> Fut,
    Fut: Future<Output = ()>,
{
    let profile = ProvisioningProfile::parse(main_provisioning_profile.encoded_profile.as_ref())?;
    let certificate_chain = cert_identity.profile_to_certificate_chain(&profile)?;

    let signer = RustCryptoCmsSigner::new(
        cert_identity.private_key.clone(),
        cert_identity.certificate.clone(),
        certificate_chain,
    );
    let identity = SigningIdentity::certificate(&signer)?;

    let mut bundle = Bundle::open(&app.bundle.bundle_dir)?;

    if let Some(callback) = &progress_callback {
        callback(0.4).await;
    }

    let signer = BundleSigner {
        identity,
        bundles: all_profiles,
    };

    if let Some(callback) = &progress_callback {
        callback(0.5).await;
    }

    Ok(signer.sign(&mut bundle)?)
}

pub fn patch_app_metadata(
    ipa_or_app_path: PathBuf,
    custom_bundle_id: Option<&str>,
    custom_display_name: Option<&str>,
) -> Result<PathBuf, Report> {
    let mut app = Application::new(ipa_or_app_path)?;

    if let Some(new_id) = custom_bundle_id {
        let trimmed = new_id.trim();
        if !trimmed.is_empty() {
            let orig_id = app.main_bundle_id()?;
            if orig_id != trimmed {
                app.update_bundle_id(&orig_id, trimmed)?;
            }
        }
    }

    if let Some(new_name) = custom_display_name {
        let trimmed = new_name.trim();
        if !trimmed.is_empty() {
            app.bundle.app_info.insert(
                "CFBundleDisplayName".to_string(),
                plist::Value::String(trimmed.to_string()),
            );
            app.bundle.app_info.insert(
                "CFBundleName".to_string(),
                plist::Value::String(trimmed.to_string()),
            );
        }
    }

    plist::to_file_xml(app.bundle.bundle_dir.join("Info.plist"), &app.bundle.app_info)?;
    for ext in app.bundle.app_extensions() {
        let ext_plist = ext.bundle_dir.join("Info.plist");
        if ext_plist.exists() {
            plist::to_file_xml(ext_plist, &ext.app_info)?;
        }
    }

    Ok(app.bundle.bundle_dir)
}

pub fn sign_with_raw_cert(
    ipa_path: PathBuf,
    cert_der: &[u8],
    key_pkcs8_der: &[u8],
    profile_bytes: &[u8],
    custom_bundle_id: Option<&str>,
    custom_display_name: Option<&str>,
) -> Result<PathBuf, Report> {
    let cert_identity = CertificateIdentity::from_raw_der(cert_der, key_pkcs8_der)?;
    let patched_dir = patch_app_metadata(ipa_path, custom_bundle_id, custom_display_name)?;
    let app = Application::new(patched_dir)?;

    let profile = ProvisioningProfile::parse(profile_bytes)?;
    let certificate_chain = cert_identity.profile_to_certificate_chain(&profile)?;

    let signer = RustCryptoCmsSigner::new(
        cert_identity.private_key.clone(),
        cert_identity.certificate.clone(),
        certificate_chain,
    );
    let identity = SigningIdentity::certificate(&signer)?;

    let entitlements = profile.entitlements().clone();
    let mut all_profiles: BTreeMap<PathBuf, BundleInputs> = BTreeMap::new();
    for ext in app.bundle.app_extensions() {
        if let Ok(rel) = ext.bundle_dir.strip_prefix(&app.bundle.bundle_dir) {
            all_profiles.insert(
                rel.to_path_buf(),
                BundleInputs {
                    entitlements: entitlements.clone(),
                    profile: Some(profile_bytes.to_vec()),
                },
            );
        }
    }
    all_profiles.insert(
        PathBuf::new(),
        BundleInputs {
            entitlements,
            profile: Some(profile_bytes.to_vec()),
        },
    );

    let mut bundle = Bundle::open(&app.bundle.bundle_dir)?;
    let bundle_signer = BundleSigner {
        identity,
        bundles: all_profiles,
    };
    bundle_signer.sign(&mut bundle)?;

    Ok(app.bundle.bundle_dir)
}
