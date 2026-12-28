use std::ffi::{CStr, CString, c_char, c_void};
use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;

use isideload::anisette::remote_v3::{DEFAULT_ANISETTE_V3_URL, RemoteV3AnisetteProvider};
use isideload::auth::apple_account::{
    AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse,
};
use isideload::dev::developer_session::{DeveloperSession, TeamsApi};
use isideload::sideload::TeamSelection;
use isideload::sideload::builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior};
use isideload::sideload::sideloader::Sideloader;
use isideload::util::storage::SideloadingStorage;
use idevice::pairing_file::PairingFile;
use idevice::provider::TcpProvider;
use idevice::remote_pairing::{
    PairableHost, PairableHostInfo, RemotePairingClient, RpPairingFile, RpPairingSocket,
    connect_tls_psk_tunnel_native,
};
use idevice::rsd::RsdHandshake;
use idevice::tcp;
use isideload::sideload::install::install_app_rsd;
use rootcause::prelude::*;

pub type TwoFactorFn = extern "C" fn(ctx: *mut c_void) -> *const c_char;
pub type PairingReadyFn = extern "C" fn(ctx: *mut c_void, port: u16, service_id: *const c_char, txt_json: *const c_char);
pub type PairingPinFn = extern "C" fn(ctx: *mut c_void, pin: *const c_char);

struct IosFileStorage {
    dir: PathBuf,
    lock: Mutex<()>,
}

impl IosFileStorage {
    fn new(dir: PathBuf) -> Self {
        let _ = fs::create_dir_all(&dir);
        Self {
            dir,
            lock: Mutex::new(()),
        }
    }

    fn key_path(&self, key: &str) -> PathBuf {
        let safe: String = key
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' })
            .collect();
        self.dir.join(format!("{safe}.txt"))
    }
}

impl SideloadingStorage for IosFileStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        let _guard = self.lock.lock().unwrap();
        let _ = fs::create_dir_all(&self.dir);
        fs::write(self.key_path(key), value).context("Failed to write storage key")?;
        Ok(())
    }

    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        let _guard = self.lock.lock().unwrap();
        let path = self.key_path(key);
        if !path.exists() {
            return Ok(None);
        }
        let s = fs::read_to_string(path).context("Failed to read storage key")?;
        Ok(Some(s))
    }

    fn delete(&self, key: &str) -> Result<bool, Report> {
        let _guard = self.lock.lock().unwrap();
        let path = self.key_path(key);
        if path.exists() {
            fs::remove_file(path).context("Failed to delete storage key")?;
            Ok(true)
        } else {
            Ok(false)
        }
    }
}

fn to_cstring_ptr(s: &str) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new("unknown error").unwrap())
        .into_raw()
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_free_cstr(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_iloader_login(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    storage_dir: *const c_char,
    two_factor_cb: TwoFactorFn,
    two_factor_ctx: *mut c_void,
    out_error: *mut *mut c_char,
) -> *mut c_char {
    let email_str = unsafe { CStr::from_ptr(email) }.to_string_lossy().into_owned();
    let password_str = unsafe { CStr::from_ptr(password) }.to_string_lossy().into_owned();
    let ani_str = if anisette_url.is_null() {
        DEFAULT_ANISETTE_V3_URL.to_string()
    } else {
        let s = unsafe { CStr::from_ptr(anisette_url) }.to_string_lossy().into_owned();
        if s.trim().is_empty() { DEFAULT_ANISETTE_V3_URL.to_string() } else { s }
    };
    let dir_str = unsafe { CStr::from_ptr(storage_dir) }.to_string_lossy().into_owned();
    let ctx_addr = two_factor_ctx as usize;

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<String, String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();

        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("Tokio init failed: {e}"))?;

        rt.block_on(async move {
            let storage = Box::new(IosFileStorage::new(PathBuf::from(dir_str)));
            let provider = RemoteV3AnisetteProvider::new(&ani_str, storage, "000000000000".to_string())
                .map_err(|e| format!("{e}"))?;

            let mut account = AppleAccount::builder(&email_str)
                .anisette_provider(provider)
                .login(&password_str, move |_params: TwoFactorCallbackParams| async move {
                    let code_ptr = two_factor_cb(ctx_addr as *mut c_void);
                    if code_ptr.is_null() {
                        return Ok(TwoFactorCallbackResponse::Abort);
                    }
                    let code = unsafe { CStr::from_ptr(code_ptr) }.to_string_lossy().trim().to_string();
                    if code.is_empty() {
                        Ok(TwoFactorCallbackResponse::Abort)
                    } else {
                        Ok(TwoFactorCallbackResponse::SubmitCode(code))
                    }
                })
                .await
                .map_err(|e| format!("{e}"))?;

            let mut team_id = "PERSONAL".to_string();
            let mut team_name = "Personal Team".to_string();

            if let Ok(mut dev) = DeveloperSession::from_account(&mut account).await {
                if let Ok(teams) = dev.list_teams().await {
                    if let Some(first) = teams.first() {
                        team_id = first.team_id.clone();
                        team_name = first.name.clone().unwrap_or_else(|| "Personal Team".to_string());
                    }
                }
            }

            let out = serde_json::json!({
                "email": account.email,
                "team_id": team_id,
                "team_name": team_name
            });
            Ok(out.to_string())
        })
    }));

    let res: Result<String, String> = match guarded {
        Ok(inner) => inner,
        Err(panic_payload) => {
            let msg = if let Some(s) = panic_payload.downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = panic_payload.downcast_ref::<String>() {
                s.clone()
            } else {
                "Rust panic occurred".to_string()
            };
            Err(format!("内部异常: {msg}"))
        }
    };

    match res {
        Ok(json_str) => to_cstring_ptr(&json_str),
        Err(err_str) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            std::ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_iloader_install_ipa(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    storage_dir: *const c_char,
    ipa_path: *const c_char,
    pairing_path: *const c_char,
    rp_host: *const c_char,
    rp_port: u16,
    two_factor_cb: TwoFactorFn,
    two_factor_ctx: *mut c_void,
    out_error: *mut *mut c_char,
) -> bool {
    let email_str = unsafe { CStr::from_ptr(email) }.to_string_lossy().into_owned();
    let password_str = unsafe { CStr::from_ptr(password) }.to_string_lossy().into_owned();
    let ani_str = if anisette_url.is_null() {
        DEFAULT_ANISETTE_V3_URL.to_string()
    } else {
        let s = unsafe { CStr::from_ptr(anisette_url) }.to_string_lossy().into_owned();
        if s.trim().is_empty() { DEFAULT_ANISETTE_V3_URL.to_string() } else { s }
    };
    let dir_str = unsafe { CStr::from_ptr(storage_dir) }.to_string_lossy().into_owned();
    let ipa_str = unsafe { CStr::from_ptr(ipa_path) }.to_string_lossy().into_owned();
    let pair_str = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let rp_host_str = if rp_host.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(rp_host) }.to_string_lossy().into_owned()
    };
    let ctx_addr = two_factor_ctx as usize;

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<(), String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();

        let pairing_bytes = fs::read(&pair_str).map_err(|e| format!("读取配对文件失败: {e}"))?;
        let legacy_pairing = PairingFile::from_bytes(&pairing_bytes).ok();
        let rp_pairing = if legacy_pairing.is_none() {
            RpPairingFile::from_bytes(&pairing_bytes).ok()
        } else {
            None
        };
        if legacy_pairing.is_none() && rp_pairing.is_none() {
            return Err("无法识别配对文件格式（既非 lockdownd PairingFile 也非 iOS 27 RpPairingFile）".to_string());
        }

        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("Tokio init failed: {e}"))?;

        rt.block_on(async move {
            let storage_auth = Box::new(IosFileStorage::new(PathBuf::from(&dir_str)));
            let provider = RemoteV3AnisetteProvider::new(&ani_str, storage_auth, "000000000000".to_string())
                .map_err(|e| format!("{e}"))?;

            let mut account = AppleAccount::builder(&email_str)
                .anisette_provider(provider)
                .login(&password_str, move |_params: TwoFactorCallbackParams| async move {
                    let code_ptr = two_factor_cb(ctx_addr as *mut c_void);
                    if code_ptr.is_null() {
                        return Ok(TwoFactorCallbackResponse::Abort);
                    }
                    let code = unsafe { CStr::from_ptr(code_ptr) }.to_string_lossy().trim().to_string();
                    if code.is_empty() {
                        Ok(TwoFactorCallbackResponse::Abort)
                    } else {
                        Ok(TwoFactorCallbackResponse::SubmitCode(code))
                    }
                })
                .await
                .map_err(|e| format!("{e}"))?;

            let dev_session = DeveloperSession::from_account(&mut account)
                .await
                .map_err(|e| format!("创建开发者会话失败: {e}"))?;

            let storage_side = Box::new(IosFileStorage::new(PathBuf::from(&dir_str)));
            let mut sideloader = Sideloader::new(
                dev_session,
                account.email.clone(),
                TeamSelection::First,
                MaxCertsBehavior::<fn(_) -> std::future::Ready<_>>::Revoke,
                "SideKiteLite".to_string(),
                storage_side,
                ExtensionsBehaviorSelection::<fn(&[_]) -> std::future::Ready<_>>::Fixed(ExtensionsBehavior::ReuseMain),
                true,
            );

            let Some(pairing_file) = legacy_pairing else {
                let mut rpf = rp_pairing.expect("rp_pairing checked above");
                let udid_path = PathBuf::from(&pair_str).with_extension("udid");
                let udid = fs::read_to_string(&udid_path).ok().map(|s| s.trim().to_string());
                let (signed_path, _) = sideloader
                    .sign_app(
                        PathBuf::from(&ipa_str),
                        None,
                        None::<fn(f32) -> std::future::Ready<_>>,
                        None,
                        udid.as_deref(),
                    )
                    .await
                    .map_err(|e| format!("Apple ID 签名失败: {e}"))?;

                if rp_host_str.is_empty() || rp_port == 0 {
                    return Err(format!(
                        "已使用 Apple ID 完成签名（{}），但未发现本机 _remotepairing._tcp 服务；请确认已开启 LocalDevVPN 与本地网络权限后重试。",
                        signed_path.display()
                    ));
                }

                let mut addr = format!("{rp_host_str}:{rp_port}");
                let loopback_sock = std::net::SocketAddr::new(
                    std::net::IpAddr::V4(std::net::Ipv4Addr::new(10, 7, 0, 1)),
                    rp_port,
                );
                if std::net::TcpStream::connect_timeout(&loopback_sock, std::time::Duration::from_secs(1)).is_ok() {
                    addr = loopback_sock.to_string();
                }

                let stream = tokio::net::TcpStream::connect(&addr)
                    .await
                    .map_err(|e| format!("连接 RemotePairing ({addr}) 失败: {e}"))?;
                let conn = RpPairingSocket::new(stream);
                let mut rpc = RemotePairingClient::new(conn, "SideKiteLite");
                rpc.connect(&mut rpf, async || "000000".to_string())
                    .await
                    .map_err(|e| format!("RemotePairing 验证失败 ({addr}): {e:?}"))?;

                let tunnel_port = rpc
                    .create_tcp_listener()
                    .await
                    .map_err(|e| format!("创建远程隧道端口失败: {e}"))?;

                let mut tunnel_stream_opt = None;
                let mut tunnel_errs = Vec::new();
                for host_ip in ["10.7.0.1", rp_host_str.as_str(), "127.0.0.1"] {
                    if host_ip.is_empty() { continue; }
                    let t_addr = format!("{host_ip}:{tunnel_port}");
                    match tokio::net::TcpStream::connect(&t_addr).await {
                        Ok(s) => {
                            tunnel_stream_opt = Some(s);
                            break;
                        }
                        Err(e) => tunnel_errs.push(format!("{t_addr}: {e}")),
                    }
                }
                let tunnel_stream = tunnel_stream_opt
                    .ok_or_else(|| format!("连接隧道端口失败 ({})", tunnel_errs.join("; ")))?;

                let tunnel = connect_tls_psk_tunnel_native(tunnel_stream, rpc.encryption_key())
                    .await
                    .map_err(|e| format!("TLS-PSK 隧道握手失败: {e}"))?;

                let client_ip: std::net::IpAddr = tunnel.info.client_address.parse().map_err(|e| format!("{e}"))?;
                let server_ip: std::net::IpAddr = tunnel.info.server_address.parse().map_err(|e| format!("{e}"))?;
                let rsd_port = tunnel.info.server_rsd_port;

                let adapter = tcp::adapter::Adapter::new(Box::new(tunnel.into_inner()), client_ip, server_ip);
                let mut handle = adapter.to_async_handle();
                let rsd_stream = handle
                    .connect(rsd_port)
                    .await
                    .map_err(|e| format!("连接 RSD 端口失败: {e}"))?;
                let mut handshake = RsdHandshake::new(rsd_stream)
                    .await
                    .map_err(|e| format!("RSD 握手失败: {e}"))?;

                install_app_rsd(&mut handle, &mut handshake, &signed_path, |_| {})
                    .await
                    .map_err(|e| format!("RSD 安装失败: {e}"))?;

                return Ok(());
            };

            let candidates = [
                std::net::IpAddr::V4(std::net::Ipv4Addr::new(10, 7, 0, 1)),
                std::net::IpAddr::V4(std::net::Ipv4Addr::new(127, 0, 0, 1)),
            ];
            let mut chosen_ip = candidates[0];
            let mut probe_errs = Vec::new();
            let mut found = false;
            for ip in candidates {
                let sock = std::net::SocketAddr::new(ip, 62078);
                match std::net::TcpStream::connect_timeout(&sock, std::time::Duration::from_secs(2)) {
                    Ok(_) => {
                        chosen_ip = ip;
                        found = true;
                        break;
                    }
                    Err(e) => {
                        probe_errs.push(format!("{sock}: {e}"));
                    }
                }
            }
            if !found {
                return Err(format!("无法连接本机 lockdownd 端口 62078（{}）。请确认 LocalDevVPN 已真正连接。", probe_errs.join("; ")));
            }

            let tcp_provider = TcpProvider {
                addr: chosen_ip,
                scope_id: None,
                pairing_file,
                label: "SideKiteLite".to_string(),
            };

            sideloader
                .install_app(
                    &tcp_provider,
                    PathBuf::from(&ipa_str),
                    None::<fn(f32) -> std::future::Ready<()>>,
                    Some(&pairing_bytes),
                )
                .await
                .map_err(|e| format!("安装失败（请确认已开启 LocalDevVPN）: {e}"))?;

            Ok(())
        })
    }));

    match guarded {
        Ok(Ok(())) => true,
        Ok(Err(err_str)) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            false
        }
        Err(_) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr("Rust 安装过程发生内部异常"); }
            }
            false
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_iloader_sign_container_app(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    storage_dir: *const c_char,
    app_bundle_path: *const c_char,
    udid: *const c_char,
    two_factor_cb: TwoFactorFn,
    two_factor_ctx: *mut c_void,
    out_error: *mut *mut c_char,
) -> *mut c_char {
    let email_str = unsafe { CStr::from_ptr(email) }.to_string_lossy().into_owned();
    let password_str = unsafe { CStr::from_ptr(password) }.to_string_lossy().into_owned();
    let ani_str = if anisette_url.is_null() {
        DEFAULT_ANISETTE_V3_URL.to_string()
    } else {
        let s = unsafe { CStr::from_ptr(anisette_url) }.to_string_lossy().into_owned();
        if s.trim().is_empty() { DEFAULT_ANISETTE_V3_URL.to_string() } else { s }
    };
    let dir_str = unsafe { CStr::from_ptr(storage_dir) }.to_string_lossy().into_owned();
    let app_str = unsafe { CStr::from_ptr(app_bundle_path) }.to_string_lossy().into_owned();
    let udid_str = if udid.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(udid) }.to_string_lossy().trim().to_string();
        if s.is_empty() { None } else { Some(s) }
    };
    let ctx_addr = two_factor_ctx as usize;

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<String, String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();

        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("Tokio init failed: {e}"))?;

        rt.block_on(async move {
            let storage_auth = Box::new(IosFileStorage::new(PathBuf::from(&dir_str)));
            let provider = RemoteV3AnisetteProvider::new(&ani_str, storage_auth, "000000000000".to_string())
                .map_err(|e| format!("{e}"))?;

            let mut account = AppleAccount::builder(&email_str)
                .anisette_provider(provider)
                .login(&password_str, move |_params: TwoFactorCallbackParams| async move {
                    let code_ptr = two_factor_cb(ctx_addr as *mut c_void);
                    if code_ptr.is_null() {
                        return Ok(TwoFactorCallbackResponse::Abort);
                    }
                    let code = unsafe { CStr::from_ptr(code_ptr) }.to_string_lossy().trim().to_string();
                    if code.is_empty() {
                        Ok(TwoFactorCallbackResponse::Abort)
                    } else {
                        Ok(TwoFactorCallbackResponse::SubmitCode(code))
                    }
                })
                .await
                .map_err(|e| format!("{e}"))?;

            let dev_session = DeveloperSession::from_account(&mut account)
                .await
                .map_err(|e| format!("创建开发者会话失败: {e}"))?;

            let storage_side = Box::new(IosFileStorage::new(PathBuf::from(&dir_str)));
            let mut sideloader = Sideloader::new(
                dev_session,
                account.email.clone(),
                TeamSelection::First,
                MaxCertsBehavior::<fn(_) -> std::future::Ready<_>>::Revoke,
                "SideKiteLite".to_string(),
                storage_side,
                ExtensionsBehaviorSelection::<fn(&[_]) -> std::future::Ready<_>>::Fixed(ExtensionsBehavior::ReuseMain),
                false,
            );

            let (signed_path, _) = sideloader
                .sign_app(
                    PathBuf::from(&app_str),
                    None,
                    None::<fn(f32) -> std::future::Ready<_>>,
                    None,
                    udid_str.as_deref(),
                )
                .await
                .map_err(|e| format!("容器补签失败: {e}"))?;

            Ok(signed_path.to_string_lossy().into_owned())
        })
    }));

    match guarded {
        Ok(Ok(path_str)) => to_cstring_ptr(&path_str),
        Ok(Err(err_str)) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            std::ptr::null_mut()
        }
        Err(_) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr("Rust 容器补签发生内部异常"); }
            }
            std::ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_start_self_pairing(
    host_name: *const c_char,
    out_pairing_path: *const c_char,
    on_ready_cb: PairingReadyFn,
    on_pin_cb: PairingPinFn,
    ctx: *mut c_void,
    out_error: *mut *mut c_char,
) -> bool {
    let name_str = if host_name.is_null() {
        "SideKiteLite".to_string()
    } else {
        unsafe { CStr::from_ptr(host_name) }.to_string_lossy().into_owned()
    };
    let out_path_str = unsafe { CStr::from_ptr(out_pairing_path) }.to_string_lossy().into_owned();
    let ctx_addr = ctx as usize;

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<(), String> {
        let _ = rustls::crypto::ring::default_provider().install_default();

        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("Tokio init failed: {e}"))?;

        rt.block_on(async move {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
                .await
                .map_err(|e| format!("绑定本地配对端口失败: {e}"))?;
            let port = listener
                .local_addr()
                .map_err(|e| format!("读取端口失败: {e}"))?
                .port();

            let mut pairing_file = RpPairingFile::generate(&name_str);
            let host_info = PairableHostInfo::generate(&name_str, "Mac17,7");
            let service_id = pairing_file.identifier.clone();
            let txt_map: std::collections::BTreeMap<String, String> =
                host_info.mdns_txt_records(&service_id).into_iter().collect();
            let txt_json = serde_json::to_string(&txt_map).unwrap_or_else(|_| "{}".to_string());

            let sid_c = CString::new(service_id).unwrap();
            let txt_c = CString::new(txt_json).unwrap();
            on_ready_cb(ctx_addr as *mut c_void, port, sid_c.as_ptr(), txt_c.as_ptr());

            let (stream, _peer_addr) = listener
                .accept()
                .await
                .map_err(|e| format!("等待系统配对连接失败: {e}"))?;

            let socket = RpPairingSocket::new_device(stream);
            let mut host = PairableHost::new(socket, host_info);

            let peer = host.accept(&mut pairing_file, move |pin| async move {
                if let Ok(pin_c) = CString::new(pin) {
                    on_pin_cb(ctx_addr as *mut c_void, pin_c.as_ptr());
                }
            })
            .await
            .map_err(|e| format!("RemotePairing 握手失败: {e}"))?;

            let udid_path = PathBuf::from(&out_path_str).with_extension("udid");
            let _ = fs::write(&udid_path, &peer.remotepairing_udid);

            pairing_file
                .write_to_file(&out_path_str)
                .await
                .map_err(|e| format!("写入配对文件失败: {e}"))?;

            Ok(())
        })
    }));

    match guarded {
        Ok(Ok(())) => true,
        Ok(Err(err_str)) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            false
        }
        Err(_) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr("Rust 自配对过程发生内部异常"); }
            }
            false
        }
    }
}
