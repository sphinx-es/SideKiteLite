use std::ffi::{CStr, CString, c_char, c_void};
use std::fs;
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use isideload::anisette::remote_v3::{DEFAULT_ANISETTE_V3_URL, RemoteV3AnisetteProvider};
use isideload::auth::apple_account::{
    AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse,
};
use isideload::dev::app_ids::AppIdsApi;
use isideload::dev::developer_session::{DeveloperSession, TeamsApi};
use isideload::sideload::TeamSelection;
use isideload::sideload::builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior};
use isideload::sideload::cert_identity::CertificateIdentity;
use isideload::sideload::sideloader::Sideloader;
use isideload::util::storage::SideloadingStorage;
use idevice::{Idevice, IdeviceError, IdeviceService, RsdService};
use idevice::core_device_proxy::CoreDeviceProxy;
use idevice::debug_proxy::{DebugProxyClient, DebugserverCommand};
use idevice::dvt::process_control::ProcessControlClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::heartbeat::HeartbeatClient;
use idevice::installation_proxy::InstallationProxyClient;
use idevice::lockdown::LockdownClient;
use idevice::mobile_image_mounter::ImageMounter;
use idevice::pairing_file::PairingFile;
use idevice::provider::{IdeviceProvider, TcpProvider};
use idevice::remote_pairing::{
    PairableHost, PairableHostInfo, RemotePairingClient, RpPairingFile, RpPairingSocket,
    connect_tls_psk_tunnel_native,
};
use idevice::rsd::RsdHandshake;
use idevice::tcp;
use isideload::sideload::install::install_app_rsd;
use rootcause::prelude::*;

pub type TwoFactorFn = extern "C" fn(ctx: *mut c_void) -> *const c_char;
pub type RenewalProgressFn = extern "C" fn(ctx: *mut c_void, current: usize, total: usize, bundle_id: *const c_char);
pub type PairingReadyFn = extern "C" fn(ctx: *mut c_void, port: u16, service_id: *const c_char, txt_json: *const c_char);
pub type PairingPinFn = extern "C" fn(ctx: *mut c_void, pin: *const c_char);

#[derive(Debug)]
struct LdprobeProvider {
    local_ip: std::net::Ipv4Addr,
    pairing_file: PairingFile,
    label: String,
}

impl IdeviceProvider for LdprobeProvider {
    fn connect(
        &self,
        port: u16,
    ) -> Pin<Box<dyn Future<Output = Result<Idevice, IdeviceError>> + Send>> {
        let local_ip = self.local_ip;
        let label = self.label.clone();
        Box::pin(async move {
            let stream = connect_ldprobe_socket(local_ip, port).await?;
            Ok(Idevice::new(Box::new(stream), label))
        })
    }

    fn label(&self) -> &str {
        &self.label
    }

    fn get_pairing_file(
        &self,
    ) -> Pin<Box<dyn Future<Output = Result<PairingFile, IdeviceError>> + Send>> {
        let pairing_file = self.pairing_file.clone();
        Box::pin(async move { Ok(pairing_file) })
    }
}

#[cfg(any(target_os = "ios", target_os = "macos"))]
fn enumerate_ldprobe_ipv4s() -> Vec<(String, std::net::Ipv4Addr)> {
    use std::collections::HashSet;
    let mut out: Vec<(u8, String, std::net::Ipv4Addr)> = Vec::new();
    let mut seen: HashSet<std::net::Ipv4Addr> = HashSet::new();
    unsafe {
        let mut addrs: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut addrs) != 0 || addrs.is_null() {
            return Vec::new();
        }
        let mut cur = addrs;
        while !cur.is_null() {
            let ifa = &*cur;
            cur = ifa.ifa_next;
            if ifa.ifa_addr.is_null() || ifa.ifa_name.is_null() {
                continue;
            }
            if (*ifa.ifa_addr).sa_family as i32 != libc::AF_INET {
                continue;
            }
            let flags = ifa.ifa_flags;
            let up = (flags & libc::IFF_UP as u32) != 0;
            let running = (flags & libc::IFF_RUNNING as u32) != 0;
            let loopback = (flags & libc::IFF_LOOPBACK as u32) != 0;
            let p2p = (flags & libc::IFF_POINTOPOINT as u32) != 0;
            if !up || !running || loopback || p2p {
                continue;
            }
            let name = CStr::from_ptr(ifa.ifa_name).to_string_lossy().into_owned();
            if name.starts_with("pdp")
                || name.starts_with("utun")
                || name.starts_with("ipsec")
                || name.starts_with("awdl")
                || name.starts_with("llw")
            {
                continue;
            }
            let sin = &*(ifa.ifa_addr as *const libc::sockaddr_in);
            let ip = std::net::Ipv4Addr::from(u32::from_be(sin.sin_addr.s_addr));
            if ip.is_loopback() || ip.is_unspecified() || !seen.insert(ip) {
                continue;
            }
            let prio = if name == "en0" {
                0
            } else if name.starts_with("bridge") {
                1
            } else if name.starts_with("en") {
                2
            } else {
                3
            };
            out.push((prio, name, ip));
        }
        libc::freeifaddrs(addrs);
    }
    out.sort_by_key(|(prio, name, _)| (*prio, name.clone()));
    out.into_iter().map(|(_, name, ip)| (name, ip)).collect()
}

#[cfg(not(any(target_os = "ios", target_os = "macos")))]
fn enumerate_ldprobe_ipv4s() -> Vec<(String, std::net::Ipv4Addr)> {
    Vec::new()
}

#[cfg(any(target_os = "ios", target_os = "macos"))]
async fn connect_ldprobe_socket(
    local_ip: std::net::Ipv4Addr,
    port: u16,
) -> std::io::Result<tokio::net::TcpStream> {
    use std::os::unix::io::FromRawFd;

    struct FdGuard(libc::c_int);
    impl Drop for FdGuard {
        fn drop(&mut self) {
            if self.0 >= 0 {
                unsafe { libc::close(self.0); }
            }
        }
    }

    const DARWIN_IPV6_BOUND_IF: libc::c_int = 125;

    let fd = unsafe { libc::socket(libc::AF_INET6, libc::SOCK_STREAM, 0) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    let guard = FdGuard(fd);

    unsafe {
        let one: libc::c_int = 1;
        libc::setsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_NOSIGPIPE,
            &one as *const _ as *const c_void,
            std::mem::size_of::<libc::c_int>() as libc::socklen_t,
        );

        let zero: libc::c_int = 0;
        libc::setsockopt(
            fd,
            libc::IPPROTO_IPV6,
            libc::IPV6_V6ONLY,
            &zero as *const _ as *const c_void,
            std::mem::size_of::<libc::c_int>() as libc::socklen_t,
        );

        let lo0 = CString::new("lo0").unwrap();
        let lo_idx = libc::if_nametoindex(lo0.as_ptr());
        if lo_idx != 0 {
            libc::setsockopt(
                fd,
                libc::IPPROTO_IPV6,
                DARWIN_IPV6_BOUND_IF,
                &lo_idx as *const _ as *const c_void,
                std::mem::size_of::<u32>() as libc::socklen_t,
            );
        }

        let octets = local_ip.octets();
        let mut mapped_bytes = [0u8; 16];
        mapped_bytes[10] = 0xff;
        mapped_bytes[11] = 0xff;
        mapped_bytes[12..16].copy_from_slice(&octets);

        let fl = libc::fcntl(fd, libc::F_GETFL, 0);
        if fl < 0 || libc::fcntl(fd, libc::F_SETFL, fl | libc::O_NONBLOCK) != 0 {
            return Err(std::io::Error::last_os_error());
        }

        let mut dst_addr: libc::sockaddr_in6 = std::mem::zeroed();
        dst_addr.sin6_len = std::mem::size_of::<libc::sockaddr_in6>() as u8;
        dst_addr.sin6_family = libc::AF_INET6 as libc::sa_family_t;
        dst_addr.sin6_port = port.to_be();
        dst_addr.sin6_addr.s6_addr = mapped_bytes;

        let rc = libc::connect(
            fd,
            &dst_addr as *const libc::sockaddr_in6 as *const libc::sockaddr,
            std::mem::size_of::<libc::sockaddr_in6>() as libc::socklen_t,
        );
        if rc != 0 {
            let err = std::io::Error::last_os_error();
            let raw = err.raw_os_error().unwrap_or(0);
            if raw != libc::EINPROGRESS && raw != libc::EWOULDBLOCK {
                return Err(err);
            }
            let mut pfd = libc::pollfd {
                fd,
                events: libc::POLLOUT,
                revents: 0,
            };
            let polled = libc::poll(&mut pfd, 1, 2000);
            if polled == 0 {
                return Err(std::io::Error::new(std::io::ErrorKind::TimedOut, "ldprobe connect timeout"));
            }
            if polled < 0 {
                return Err(std::io::Error::last_os_error());
            }
            let mut so_err: libc::c_int = 0;
            let mut so_len = std::mem::size_of::<libc::c_int>() as libc::socklen_t;
            libc::getsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_ERROR,
                &mut so_err as *mut _ as *mut c_void,
                &mut so_len,
            );
            if so_err != 0 {
                return Err(std::io::Error::from_raw_os_error(so_err));
            }
        }
    }

    let std_stream = unsafe { std::net::TcpStream::from_raw_fd(fd) };
    std::mem::forget(guard);
    tokio::net::TcpStream::from_std(std_stream)
}

#[cfg(not(any(target_os = "ios", target_os = "macos")))]
async fn connect_ldprobe_socket(
    _local_ip: std::net::Ipv4Addr,
    _port: u16,
) -> std::io::Result<tokio::net::TcpStream> {
    Err(std::io::Error::new(std::io::ErrorKind::Unsupported, "ldprobe requires iOS/macOS"))
}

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
    custom_bundle_id: *const c_char,
    custom_display_name: *const c_char,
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
    let custom_bid = if custom_bundle_id.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(custom_bundle_id) }.to_string_lossy().trim().to_string();
        if s.is_empty() { None } else { Some(s) }
    };
    let custom_name = if custom_display_name.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(custom_display_name) }.to_string_lossy().trim().to_string();
        if s.is_empty() { None } else { Some(s) }
    };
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
                        "已使用 Apple ID 完成签名（{}），但未发现本机 _remotepairing._tcp 服务；请确认已开启本地网络权限并完成配对后重试。",
                        signed_path.display()
                    ));
                }

                let mut rp_ldprobe_ip: Option<std::net::Ipv4Addr> = None;
                let mut rp_stream_opt: Option<tokio::net::TcpStream> = None;
                let mut rp_errs = Vec::new();

                let mut rp_ip_candidates: Vec<std::net::Ipv4Addr> = Vec::new();
                if let Ok(ip) = rp_host_str.parse::<std::net::Ipv4Addr>() {
                    rp_ip_candidates.push(ip);
                }
                for (_, ip) in enumerate_ldprobe_ipv4s() {
                    if !rp_ip_candidates.contains(&ip) {
                        rp_ip_candidates.push(ip);
                    }
                }

                for ip in &rp_ip_candidates {
                    match connect_ldprobe_socket(*ip, rp_port).await {
                        Ok(s) => {
                            rp_ldprobe_ip = Some(*ip);
                            rp_stream_opt = Some(s);
                            break;
                        }
                        Err(e) => rp_errs.push(format!("ldprobe({ip}:{rp_port}): {e}")),
                    }
                }

                let addr = format!("{rp_host_str}:{rp_port}");
                let stream = match rp_stream_opt {
                    Some(s) => s,
                    None => tokio::net::TcpStream::connect(&addr)
                        .await
                        .map_err(|e| format!("连接 RemotePairing ({addr}) 失败: {e}（{}）", rp_errs.join("; ")))?,
                };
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
                if let Some(ip) = rp_ldprobe_ip {
                    match connect_ldprobe_socket(ip, tunnel_port).await {
                        Ok(s) => tunnel_stream_opt = Some(s),
                        Err(e) => tunnel_errs.push(format!("ldprobe({ip}:{tunnel_port}): {e}")),
                    }
                }
                if tunnel_stream_opt.is_none() {
                    for host_ip in [rp_host_str.as_str(), "127.0.0.1"] {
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

            let ldprobe_ips = enumerate_ldprobe_ipv4s();
            let mut chosen_ldprobe_ip: Option<std::net::Ipv4Addr> = None;
            let mut probe_errs = Vec::new();
            for (iface, ip) in &ldprobe_ips {
                match connect_ldprobe_socket(*ip, 62078).await {
                    Ok(_) => {
                        chosen_ldprobe_ip = Some(*ip);
                        break;
                    }
                    Err(e) => {
                        probe_errs.push(format!("ldprobe({iface}:{ip}:62078): {e}"));
                    }
                }
            }

            if let Some(ip) = chosen_ldprobe_ip {
                let ldprobe_provider = LdprobeProvider {
                    local_ip: ip,
                    pairing_file,
                    label: "SideKiteLite".to_string(),
                };

                let initial_hb = HeartbeatClient::connect(&ldprobe_provider).await.ok();
                let hb_task = {
                    let hb_ip = ip;
                    let hb_pf = ldprobe_provider.pairing_file.clone();
                    Some(tokio::spawn(async move {
                        let hb_provider = LdprobeProvider {
                            local_ip: hb_ip,
                            pairing_file: hb_pf,
                            label: "SideKiteLite-HB".to_string(),
                        };
                        let mut current_hb = initial_hb;
                        loop {
                            if current_hb.is_none() {
                                current_hb = HeartbeatClient::connect(&hb_provider).await.ok();
                            }
                            if let Some(ref mut hb) = current_hb {
                                let mut interval = 30u64;
                                loop {
                                    match hb.get_marco(interval).await {
                                        Ok(next) => {
                                            interval = next.saturating_add(15).max(30);
                                            if hb.send_polo().await.is_err() {
                                                break;
                                            }
                                        }
                                        Err(_) => break,
                                    }
                                }
                                current_hb = None;
                            }
                            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                        }
                    }))
                };

                let effective_app_path = if custom_bid.is_some() || custom_name.is_some() {
                    isideload::sideload::sign::patch_app_metadata(
                        PathBuf::from(&ipa_str),
                        custom_bid.as_deref(),
                        custom_name.as_deref(),
                    )
                    .map_err(|e| format!("修改应用参数失败: {e}"))?
                } else {
                    PathBuf::from(&ipa_str)
                };

                let install_res = sideloader
                    .install_app(
                        &ldprobe_provider,
                        effective_app_path,
                        None::<fn(f32) -> std::future::Ready<()>>,
                        Some(&pairing_bytes),
                    )
                    .await;

                if let Some(handle) = hb_task {
                    handle.abort();
                }

                if let Err(e) = install_res {
                    return Err(format!("免 VPN 直连安装失败: {e}"));
                }
                return Ok(());
            }

            let candidates = [
                std::net::IpAddr::V4(std::net::Ipv4Addr::new(127, 0, 0, 1)),
            ];
            let mut chosen_ip = candidates[0];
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
                return Err(format!(
                    "无法连接本机 lockdownd 端口 62078（{}）。请开启 Wi-Fi 或个人热点（允许他人加入）后重试。",
                    probe_errs.join("; ")
                ));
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
                .map_err(|e| format!("安装失败: {e}"))?;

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
pub extern "C" fn sidekite_iloader_export_cert_and_profile(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    storage_dir: *const c_char,
    out_p12_path: *const c_char,
    p12_password: *const c_char,
    out_profile_path: *const c_char,
    bundle_id: *const c_char,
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
    let p12_path_str = unsafe { CStr::from_ptr(out_p12_path) }.to_string_lossy().into_owned();
    let p12_pass_str = if p12_password.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(p12_password) }.to_string_lossy().into_owned()
    };
    let profile_path_str = if out_profile_path.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(out_profile_path) }.to_string_lossy().trim().to_string()
    };
    let bundle_opt = if bundle_id.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(bundle_id) }.to_string_lossy().trim().to_string();
        if s.is_empty() { None } else { Some(s) }
    };
    let ctx_addr = two_factor_ctx as usize;

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<(), String> {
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
                .map_err(|e| format!("Apple ID 登录失败: {e}"))?;

            let mut dev_session = DeveloperSession::from_account(&mut account)
                .await
                .map_err(|e| format!("创建开发者会话失败: {e}"))?;

            let teams = dev_session
                .list_teams()
                .await
                .map_err(|e| format!("获取开发者团队失败: {e}"))?;
            let team = teams
                .into_iter()
                .next()
                .ok_or_else(|| "当前 Apple ID 下未找到可用团队".to_string())?;

            let storage_side = IosFileStorage::new(PathBuf::from(&dir_str));
            let max_certs = MaxCertsBehavior::<fn(_) -> std::future::Ready<_>>::Revoke;
            let cert_identity = CertificateIdentity::retrieve(
                "SideKiteLite",
                &account.email,
                &mut dev_session,
                &team,
                &storage_side,
                &max_certs,
            )
            .await
            .map_err(|e| format!("获取或申请开发证书失败: {e}"))?;

            let p12_bytes = cert_identity
                .as_p12(&p12_pass_str)
                .await
                .map_err(|e| format!("导出 .p12 失败: {e}"))?;
            fs::write(&p12_path_str, &p12_bytes)
                .map_err(|e| format!("写入 .p12 文件失败: {e}"))?;

            if profile_path_str.is_empty() {
                return Ok(());
            }

            let app_ids_resp = dev_session
                .list_app_ids(&team, None)
                .await
                .map_err(|e| format!("查询 App ID 列表失败: {e}"))?;

            let target_app_id = if let Some(wanted) = &bundle_opt {
                if let Some(found) = app_ids_resp.app_ids.iter().find(|a| a.identifier.contains(wanted)) {
                    found.clone()
                } else {
                    let full_id = if wanted.ends_with(&team.team_id) {
                        wanted.clone()
                    } else {
                        format!("{wanted}.{}", team.team_id)
                    };
                    dev_session
                        .add_app_id(&team, "SideKiteLite", &full_id, None)
                        .await
                        .map_err(|e| format!("注册 App ID ({full_id}) 失败: {e}"))?
                }
            } else if let Some(first) = app_ids_resp.app_ids.into_iter().next() {
                first
            } else {
                let default_id = format!("com.zhosix.sidekitelite.{}", team.team_id);
                dev_session
                    .add_app_id(&team, "SideKiteLite", &default_id, None)
                    .await
                    .map_err(|e| format!("创建默认 App ID 失败: {e}"))?
            };

            let profile = dev_session
                .download_team_provisioning_profile(&team, &target_app_id, None)
                .await
                .map_err(|e| format!("下载描述文件失败: {e}"))?;

            fs::write(&profile_path_str, profile.encoded_profile.as_ref())
                .map_err(|e| format!("写入 .mobileprovision 文件失败: {e}"))?;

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
                unsafe { *out_error = to_cstring_ptr("Rust 拉取证书与描述文件发生内部异常"); }
            }
            false
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_p12_sign_and_install_ipa(
    ipa_path: *const c_char,
    p12_path: *const c_char,
    p12_password: *const c_char,
    profile_path: *const c_char,
    pairing_path: *const c_char,
    custom_bundle_id: *const c_char,
    custom_display_name: *const c_char,
    out_error: *mut *mut c_char,
) -> bool {
    let ipa_str = unsafe { CStr::from_ptr(ipa_path) }.to_string_lossy().into_owned();
    let p12_str = unsafe { CStr::from_ptr(p12_path) }.to_string_lossy().into_owned();
    let p12_pass = if p12_password.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(p12_password) }.to_string_lossy().into_owned()
    };
    let prof_str = unsafe { CStr::from_ptr(profile_path) }.to_string_lossy().into_owned();
    let pair_str = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let custom_bid = if custom_bundle_id.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(custom_bundle_id) }.to_string_lossy().trim().to_string();
        if s.is_empty() { None } else { Some(s) }
    };
    let custom_name = if custom_display_name.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(custom_display_name) }.to_string_lossy().trim().to_string();
        if s.is_empty() { None } else { Some(s) }
    };

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<(), String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();

        let p12_bytes = fs::read(&p12_str).map_err(|e| format!("读取 .p12 文件失败: {e}"))?;
        let pkcs12 = openssl::pkcs12::Pkcs12::from_der(&p12_bytes)
            .map_err(|e| format!("解析 .p12 格式失败: {e}"))?;
        let parsed = pkcs12
            .parse2(&p12_pass)
            .map_err(|e| format!("解析 .p12 密码或密钥失败: {e}"))?;
        let cert = parsed
            .cert
            .ok_or_else(|| ".p12 文件中缺少签名证书".to_string())?;
        let pkey = parsed
            .pkey
            .ok_or_else(|| ".p12 文件中缺少私钥".to_string())?;
        let cert_der = cert.to_der().map_err(|e| format!("导出证书 DER 失败: {e}"))?;
        let key_pkcs8_der = pkey
            .private_key_to_pkcs8()
            .map_err(|e| format!("导出 PKCS8 私钥失败: {e}"))?;

        let profile_bytes = fs::read(&prof_str).map_err(|e| format!("读取描述文件失败: {e}"))?;
        let pairing_bytes = fs::read(&pair_str).map_err(|e| format!("读取配对文件失败: {e}"))?;
        let pairing_file = PairingFile::from_bytes(&pairing_bytes)
            .map_err(|e| format!("仅支持经典配对文件 (.plist / .mobiledevicepairing) 免 VPN 直连安装: {e}"))?;

        let signed_dir = isideload::sideload::sign::sign_with_raw_cert(
            PathBuf::from(&ipa_str),
            &cert_der,
            &key_pkcs8_der,
            &profile_bytes,
            custom_bid.as_deref(),
            custom_name.as_deref(),
        )
        .map_err(|e| format!("P12 代码签名失败: {e}"))?;

        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("Tokio init failed: {e}"))?;

        rt.block_on(async move {
            let ldprobe_ips = enumerate_ldprobe_ipv4s();
            let mut chosen_ldprobe_ip: Option<std::net::Ipv4Addr> = None;
            let mut probe_errs = Vec::new();
            for (iface, ip) in &ldprobe_ips {
                match connect_ldprobe_socket(*ip, 62078).await {
                    Ok(_) => {
                        chosen_ldprobe_ip = Some(*ip);
                        break;
                    }
                    Err(e) => probe_errs.push(format!("ldprobe({iface}:{ip}:62078): {e}")),
                }
            }

            let ip = chosen_ldprobe_ip.ok_or_else(|| {
                format!(
                    "无法直连本机 lockdownd 端口 62078（{}）。请开启 Wi-Fi 或个人热点。",
                    probe_errs.join("; ")
                )
            })?;

            let ldprobe_provider = LdprobeProvider {
                local_ip: ip,
                pairing_file,
                label: "SideKiteLite".to_string(),
            };

            use idevice::heartbeat::HeartbeatClient;
            let initial_hb = HeartbeatClient::connect(&ldprobe_provider).await.ok();
            let hb_task = {
                let hb_ip = ip;
                let hb_pf = ldprobe_provider.pairing_file.clone();
                Some(tokio::spawn(async move {
                    let hb_provider = LdprobeProvider {
                        local_ip: hb_ip,
                        pairing_file: hb_pf,
                        label: "SideKiteLite-HB".to_string(),
                    };
                    let mut current_hb = initial_hb;
                    loop {
                        if current_hb.is_none() {
                            current_hb = HeartbeatClient::connect(&hb_provider).await.ok();
                        }
                        if let Some(ref mut hb) = current_hb {
                            let mut interval = 30u64;
                            loop {
                                match hb.get_marco(interval).await {
                                    Ok(next) => {
                                        interval = next.saturating_add(15).max(30);
                                        if hb.send_polo().await.is_err() {
                                            break;
                                        }
                                    }
                                    Err(_) => break,
                                }
                            }
                            current_hb = None;
                        }
                        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                    }
                }))
            };

            let res = isideload::sideload::install::install_app(&ldprobe_provider, &signed_dir, |_| {}).await;
            if let Some(handle) = hb_task {
                handle.abort();
            }
            res.map_err(|e| format!("免 VPN 直连安装失败: {e}"))?;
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
                unsafe { *out_error = to_cstring_ptr("Rust P12 签名安装发生内部异常"); }
            }
            false
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_batch_renew_profiles(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    storage_dir: *const c_char,
    pairing_path: *const c_char,
    bundle_ids_json: *const c_char,
    progress_cb: Option<RenewalProgressFn>,
    progress_ctx: *mut c_void,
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
    let pair_str = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let bids_json_str = unsafe { CStr::from_ptr(bundle_ids_json) }.to_string_lossy().into_owned();
    let prog_ctx_addr = progress_ctx as usize;
    let ctx_addr = two_factor_ctx as usize;

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<String, String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();

        let bundle_ids: Vec<String> = serde_json::from_str(&bids_json_str)
            .map_err(|e| format!("解析 bundle_ids JSON 失败: {e}"))?;
        if bundle_ids.is_empty() {
            return Ok("0".to_string());
        }

        let pairing_bytes = fs::read(&pair_str).map_err(|e| format!("读取配对文件失败: {e}"))?;
        let pairing_file = PairingFile::from_bytes(&pairing_bytes)
            .map_err(|e| format!("仅支持经典配对文件 (.plist / .mobiledevicepairing): {e}"))?;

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
                .map_err(|e| format!("Apple ID 登录失败: {e}"))?;

            let mut dev_session = DeveloperSession::from_account(&mut account)
                .await
                .map_err(|e| format!("创建开发者会话失败: {e}"))?;

            let teams = dev_session
                .list_teams()
                .await
                .map_err(|e| format!("获取团队失败: {e}"))?;
            let team = teams
                .into_iter()
                .next()
                .ok_or_else(|| "未找到可用开发团队".to_string())?;

            let team_suffix = format!(".{}", team.team_id);
            let app_ids_resp = dev_session
                .list_app_ids(&team, None)
                .await
                .map_err(|e| format!("查询 App ID 失败: {e}"))?;

            let mut profiles_to_install: Vec<(String, Vec<u8>)> = Vec::new();
            let total_targets = bundle_ids.len();
            for (idx, raw_bid) in bundle_ids.iter().enumerate() {
                let bid = raw_bid.trim();
                if bid.is_empty() { continue; }
                if let Some(cb) = progress_cb {
                    let c_bid = CString::new(bid).unwrap_or_default();
                    cb(prog_ctx_addr as *mut c_void, idx + 1, total_targets, c_bid.as_ptr());
                }
                let target_id_str = if bid.ends_with(&team_suffix) {
                    bid.to_string()
                } else {
                    format!("{bid}{team_suffix}")
                };

                let target_app_id = if let Some(found) = app_ids_resp.app_ids.iter().find(|a| a.identifier == target_id_str) {
                    found.clone()
                } else {
                    dev_session
                        .add_app_id(&team, "SideKiteLite", &target_id_str, None)
                        .await
                        .map_err(|e| format!("注册 App ID ({target_id_str}) 失败: {e}"))?
                };

                let profile = dev_session
                    .download_team_provisioning_profile(&team, &target_app_id, None)
                    .await
                    .map_err(|e| format!("下载 {target_id_str} 描述文件失败: {e}"))?;
                profiles_to_install.push((bid.to_string(), profile.encoded_profile.as_ref().to_vec()));
            }

            let ldprobe_ips = enumerate_ldprobe_ipv4s();
            let mut chosen_ldprobe_ip: Option<std::net::Ipv4Addr> = None;
            let mut probe_errs = Vec::new();
            for (iface, ip) in &ldprobe_ips {
                match connect_ldprobe_socket(*ip, 62078).await {
                    Ok(_) => {
                        chosen_ldprobe_ip = Some(*ip);
                        break;
                    }
                    Err(e) => probe_errs.push(format!("ldprobe({iface}:{ip}:62078): {e}")),
                }
            }

            let ip = chosen_ldprobe_ip.ok_or_else(|| {
                format!(
                    "无法直连本机 lockdownd 端口 62078（{}）。请开启 Wi-Fi 或个人热点。",
                    probe_errs.join("; ")
                )
            })?;

            let ldprobe_provider = LdprobeProvider {
                local_ip: ip,
                pairing_file,
                label: "SideKiteLite".to_string(),
            };

            let initial_hb = HeartbeatClient::connect(&ldprobe_provider).await.ok();
            let hb_task = {
                let hb_ip = ip;
                let hb_pf = ldprobe_provider.pairing_file.clone();
                Some(tokio::spawn(async move {
                    let hb_provider = LdprobeProvider {
                        local_ip: hb_ip,
                        pairing_file: hb_pf,
                        label: "SideKiteLite-HB".to_string(),
                    };
                    let mut current_hb = initial_hb;
                    loop {
                        if current_hb.is_none() {
                            current_hb = HeartbeatClient::connect(&hb_provider).await.ok();
                        }
                        if let Some(ref mut hb) = current_hb {
                            let mut interval = 30u64;
                            loop {
                                match hb.get_marco(interval).await {
                                    Ok(next) => {
                                        interval = next.saturating_add(15).max(30);
                                        if hb.send_polo().await.is_err() {
                                            break;
                                        }
                                    }
                                    Err(_) => break,
                                }
                            }
                            current_hb = None;
                        }
                        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                    }
                }))
            };

            let mut misagent = idevice::misagent::MisagentClient::connect(&ldprobe_provider)
                .await
                .map_err(|e| format!("连接 misagent 失败: {e}"))?;

            let mut installed_count = 0usize;
            let total_install = profiles_to_install.len();
            for (idx, (bid, prof_bytes)) in profiles_to_install.into_iter().enumerate() {
                if let Some(cb) = progress_cb {
                    let c_bid = CString::new(bid.as_str()).unwrap_or_default();
                    cb(prog_ctx_addr as *mut c_void, idx + 1, total_install, c_bid.as_ptr());
                }
                misagent
                    .install(prof_bytes)
                    .await
                    .map_err(|e| format!("安装描述文件失败: {e}"))?;
                installed_count += 1;
            }

            if let Some(handle) = hb_task {
                handle.abort();
            }

            Ok(installed_count.to_string())
        })
    }));

    match guarded {
        Ok(Ok(count_str)) => to_cstring_ptr(&count_str),
        Ok(Err(err_str)) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            std::ptr::null_mut()
        }
        Err(_) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr("Rust 批量续签发生内部异常"); }
            }
            std::ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_renew_self_profile(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    storage_dir: *const c_char,
    pairing_path: *const c_char,
    bundle_id: *const c_char,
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
    let pair_str = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let bundle_str = unsafe { CStr::from_ptr(bundle_id) }.to_string_lossy().trim().to_string();
    let ctx_addr = two_factor_ctx as usize;

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<(), String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();

        let pairing_bytes = fs::read(&pair_str).map_err(|e| format!("读取配对文件失败: {e}"))?;
        let pairing_file = PairingFile::from_bytes(&pairing_bytes)
            .map_err(|e| format!("仅支持经典配对文件 (.plist / .mobiledevicepairing): {e}"))?;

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
                .map_err(|e| format!("Apple ID 登录失败: {e}"))?;

            let mut dev_session = DeveloperSession::from_account(&mut account)
                .await
                .map_err(|e| format!("创建开发者会话失败: {e}"))?;

            let teams = dev_session
                .list_teams()
                .await
                .map_err(|e| format!("获取团队失败: {e}"))?;
            let team = teams
                .into_iter()
                .next()
                .ok_or_else(|| "未找到可用开发团队".to_string())?;

            let team_suffix = format!(".{}", team.team_id);
            let target_id_str = if bundle_str.ends_with(&team_suffix) {
                bundle_str.clone()
            } else {
                format!("{bundle_str}{team_suffix}")
            };

            let app_ids_resp = dev_session
                .list_app_ids(&team, None)
                .await
                .map_err(|e| format!("查询 App ID 失败: {e}"))?;
            let target_app_id = if let Some(found) = app_ids_resp.app_ids.into_iter().find(|a| a.identifier == target_id_str) {
                found
            } else {
                dev_session
                    .add_app_id(&team, "SideKiteLite", &target_id_str, None)
                    .await
                    .map_err(|e| format!("注册自身 App ID ({target_id_str}) 失败: {e}"))?
            };

            let profile = dev_session
                .download_team_provisioning_profile(&team, &target_app_id, None)
                .await
                .map_err(|e| format!("下载最新描述文件失败: {e}"))?;

            let ldprobe_ips = enumerate_ldprobe_ipv4s();
            let mut chosen_ldprobe_ip: Option<std::net::Ipv4Addr> = None;
            let mut probe_errs = Vec::new();
            for (iface, ip) in &ldprobe_ips {
                match connect_ldprobe_socket(*ip, 62078).await {
                    Ok(_) => {
                        chosen_ldprobe_ip = Some(*ip);
                        break;
                    }
                    Err(e) => probe_errs.push(format!("ldprobe({iface}:{ip}:62078): {e}")),
                }
            }

            let ip = chosen_ldprobe_ip.ok_or_else(|| {
                format!(
                    "无法直连本机 lockdownd 端口 62078（{}）。请开启 Wi-Fi 或个人热点。",
                    probe_errs.join("; ")
                )
            })?;

            let ldprobe_provider = LdprobeProvider {
                local_ip: ip,
                pairing_file,
                label: "SideKiteLite".to_string(),
            };

            let initial_hb = HeartbeatClient::connect(&ldprobe_provider).await.ok();
            let hb_task = {
                let hb_ip = ip;
                let hb_pf = ldprobe_provider.pairing_file.clone();
                Some(tokio::spawn(async move {
                    let hb_provider = LdprobeProvider {
                        local_ip: hb_ip,
                        pairing_file: hb_pf,
                        label: "SideKiteLite-HB".to_string(),
                    };
                    let mut current_hb = initial_hb;
                    loop {
                        if current_hb.is_none() {
                            current_hb = HeartbeatClient::connect(&hb_provider).await.ok();
                        }
                        if let Some(ref mut hb) = current_hb {
                            let mut interval = 30u64;
                            loop {
                                match hb.get_marco(interval).await {
                                    Ok(next) => {
                                        interval = next.saturating_add(15).max(30);
                                        if hb.send_polo().await.is_err() {
                                            break;
                                        }
                                    }
                                    Err(_) => break,
                                }
                            }
                            current_hb = None;
                        }
                        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                    }
                }))
            };

            let mut misagent = idevice::misagent::MisagentClient::connect(&ldprobe_provider)
                .await
                .map_err(|e| format!("连接 misagent 失败: {e}"))?;
            let install_res = misagent
                .install(profile.encoded_profile.as_ref().to_vec())
                .await;

            if let Some(handle) = hb_task {
                handle.abort();
            }

            install_res.map_err(|e| format!("安装续期描述文件失败: {e}"))?;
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
                unsafe { *out_error = to_cstring_ptr("Rust 自身续签发生内部异常"); }
            }
            false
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

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_check_ddi_mounted(
    pairing_path: *const c_char,
    out_error: *mut *mut c_char,
) -> bool {
    let pair_str = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<bool, String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let pairing_bytes = fs::read(&pair_str).map_err(|e| format!("读取配对文件失败: {e}"))?;
        let pairing_file = PairingFile::from_bytes(&pairing_bytes)
            .map_err(|e| format!("仅支持经典配对文件 (.plist / .mobiledevicepairing): {e}"))?;

        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("Tokio init failed: {e}"))?;

        rt.block_on(async move {
            let ldprobe_ips = enumerate_ldprobe_ipv4s();
            let mut chosen_ip = None;
            let mut probe_errs = Vec::new();
            for (iface, ip) in &ldprobe_ips {
                match connect_ldprobe_socket(*ip, 62078).await {
                    Ok(_) => {
                        chosen_ip = Some(*ip);
                        break;
                    }
                    Err(e) => probe_errs.push(format!("ldprobe({iface}:{ip}:62078): {e}")),
                }
            }
            let ip = chosen_ip.ok_or_else(|| {
                format!(
                    "无法直连本机 lockdownd 端口 62078（{}）。请开启 Wi-Fi 或个人热点。",
                    probe_errs.join("; ")
                )
            })?;

            let provider = LdprobeProvider {
                local_ip: ip,
                pairing_file: pairing_file.clone(),
                label: "SideKiteLite-DDI".to_string(),
            };

            let initial_hb = HeartbeatClient::connect(&provider).await.ok();
            let hb_task = {
                let hb_ip = ip;
                let hb_pf = pairing_file;
                tokio::spawn(async move {
                    let hb_provider = LdprobeProvider {
                        local_ip: hb_ip,
                        pairing_file: hb_pf,
                        label: "SideKiteLite-DDI-HB".to_string(),
                    };
                    let mut current_hb = initial_hb;
                    loop {
                        if current_hb.is_none() {
                            current_hb = HeartbeatClient::connect(&hb_provider).await.ok();
                        }
                        if let Some(ref mut hb) = current_hb {
                            let mut interval = 30u64;
                            loop {
                                match hb.get_marco(interval).await {
                                    Ok(next) => {
                                        interval = next.saturating_add(15).max(30);
                                        if hb.send_polo().await.is_err() {
                                            break;
                                        }
                                    }
                                    Err(_) => break,
                                }
                            }
                            current_hb = None;
                        }
                        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                    }
                })
            };

            let mut mounter = ImageMounter::connect(&provider)
                .await
                .map_err(|e| format!("连接 mobile_image_mounter 失败: {e}"))?;
            let mounted = match mounter.lookup_image("Personalized").await {
                Ok(sig) => !sig.is_empty(),
                Err(IdeviceError::NotFound) => false,
                Err(_) => mounter
                    .copy_devices()
                    .await
                    .map(|d| !d.is_empty())
                    .map_err(|e| format!("查询已挂载 DDI 镜像失败: {e}"))?,
            };
            hb_task.abort();
            Ok(mounted)
        })
    }));

    match guarded {
        Ok(Ok(mounted)) => mounted,
        Ok(Err(err_str)) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            false
        }
        Err(_) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr("检查 DDI 挂载状态时发生内部异常"); }
            }
            false
        }
    }
}

static ACTIVE_JIT_CANCEL: Mutex<Option<Arc<AtomicBool>>> = Mutex::new(None);

fn parse_gdb_field<'a>(resp: &'a str, prefix: &str) -> Option<&'a str> {
    let idx = resp.find(prefix)?;
    let rest = &resp[idx + prefix.len()..];
    let end = rest.find(';').unwrap_or(rest.len());
    Some(&rest[..end])
}

fn le_hex_to_u64(hex_str: &str) -> Option<u64> {
    if hex_str.len() < 16 {
        return None;
    }
    let mut val = 0u64;
    for i in (0..16).step_by(2).rev() {
        let byte = u8::from_str_radix(&hex_str[i..i + 2], 16).ok()?;
        val = (val << 8) | (byte as u64);
    }
    // ARM64 user-space PAC/top-byte mask (40-bit virtual address like StikDebug)
    Some(val & 0x0000_00FF_FFFF_FFFF)
}

fn le_hex_to_u32(hex_str: &str) -> Option<u32> {
    if hex_str.len() < 8 {
        return None;
    }
    let mut val = 0u32;
    for i in (0..8).step_by(2).rev() {
        let byte = u8::from_str_radix(&hex_str[i..i + 2], 16).ok()?;
        val = (val << 8) | (byte as u32);
    }
    Some(val)
}

fn u64_to_le_hex(mut val: u64) -> String {
    let mut out = String::with_capacity(16);
    for _ in 0..8 {
        out.push_str(&format!("{:02x}", (val & 0xff) as u8));
        val >>= 8;
    }
    out
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_enable_jit(
    pairing_path: *const c_char,
    bundle_id: *const c_char,
    target_pid: u64,
    ddi_dir: *const c_char,
    out_error: *mut *mut c_char,
) -> *mut c_char {
    let pair_str = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
    let bid_str = unsafe { CStr::from_ptr(bundle_id) }.to_string_lossy().trim().to_string();
    let ddi_dir_opt = if ddi_dir.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(ddi_dir) }.to_string_lossy().trim().to_string();
        if s.is_empty() { None } else { Some(PathBuf::from(s)) }
    };

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<String, String> {
        if bid_str.is_empty() && target_pid == 0 {
            return Err("目标 Bundle ID 或 PID 不能为空".to_string());
        }

        if let Ok(mut guard) = ACTIVE_JIT_CANCEL.lock() {
            if let Some(old) = guard.take() {
                old.store(true, Ordering::Relaxed);
            }
        }
        let cancel_flag = Arc::new(AtomicBool::new(false));
        if let Ok(mut guard) = ACTIVE_JIT_CANCEL.lock() {
            *guard = Some(cancel_flag.clone());
        }

        let _ = rustls::crypto::ring::default_provider().install_default();
        let pairing_bytes = fs::read(&pair_str).map_err(|e| format!("读取配对文件失败: {e}"))?;
        let pairing_file = PairingFile::from_bytes(&pairing_bytes)
            .map_err(|e| format!("仅支持经典配对文件 (.plist / .mobiledevicepairing): {e}"))?;

        let (tx, rx) = std::sync::mpsc::channel::<Result<String, String>>();
        let bid_clone = bid_str.clone();

        std::thread::spawn(move || {
            let rt = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
                Ok(r) => r,
                Err(e) => {
                    let _ = tx.send(Err(format!("Tokio init failed: {e}")));
                    return;
                }
            };

            rt.block_on(async move {
                let ldprobe_ips = enumerate_ldprobe_ipv4s();
                let mut chosen_ip = None;
                let mut probe_errs = Vec::new();
                for (iface, ip) in &ldprobe_ips {
                    match connect_ldprobe_socket(*ip, 62078).await {
                        Ok(_) => {
                            chosen_ip = Some(*ip);
                            break;
                        }
                        Err(e) => probe_errs.push(format!("ldprobe({iface}:{ip}:62078): {e}")),
                    }
                }
                let ip = match chosen_ip {
                    Some(ip) => ip,
                    None => {
                        let _ = tx.send(Err(format!(
                            "无法直连本机 lockdownd 端口 62078（{}）。请开启 Wi-Fi 或个人热点。",
                            probe_errs.join("; ")
                        )));
                        return;
                    }
                };

                let provider = LdprobeProvider {
                    local_ip: ip,
                    pairing_file: pairing_file.clone(),
                    label: "SideKiteLite-JIT".to_string(),
                };

                let initial_hb = HeartbeatClient::connect(&provider).await.ok();
                let hb_task = {
                    let hb_ip = ip;
                    let hb_pf = pairing_file.clone();
                    tokio::spawn(async move {
                        let hb_provider = LdprobeProvider {
                            local_ip: hb_ip,
                            pairing_file: hb_pf,
                            label: "SideKiteLite-JIT-HB".to_string(),
                        };
                        let mut current_hb = initial_hb;
                        loop {
                            if current_hb.is_none() {
                                current_hb = HeartbeatClient::connect(&hb_provider).await.ok();
                            }
                            if let Some(ref mut hb) = current_hb {
                                let mut interval = 30u64;
                                loop {
                                    match hb.get_marco(interval).await {
                                        Ok(next) => {
                                            interval = next.saturating_add(15).max(30);
                                            if hb.send_polo().await.is_err() {
                                                break;
                                            }
                                        }
                                        Err(_) => break,
                                    }
                                }
                                current_hb = None;
                            }
                            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                        }
                    })
                };

                let setup_res: Result<(String, _, DebugProxyClient<Box<dyn idevice::ReadWrite>>), String> = async {
                    let mut mounter = ImageMounter::connect(&provider)
                        .await
                        .map_err(|e| format!("连接 mobile_image_mounter 失败: {e}"))?;
                    let mounted = match mounter.lookup_image("Personalized").await {
                        Ok(sig) => !sig.is_empty(),
                        Err(_) => mounter.copy_devices().await.map(|d| !d.is_empty()).unwrap_or(false),
                    };

                    let mut ddi_note = "DDI 已挂载";
                    if !mounted {
                        let dir = ddi_dir_opt.ok_or_else(|| "设备尚未挂载开发者镜像 (DDI)".to_string())?;
                        let dmg_path = dir.join("Image.dmg");
                        let manifest_path = dir.join("BuildManifest.plist");
                        let tc_path = dir.join("Image.dmg.trustcache");
                        if !dmg_path.exists() || !manifest_path.exists() || !tc_path.exists() {
                            return Err("未找到内置 DDI 镜像文件".to_string());
                        }
                        let image = fs::read(&dmg_path).map_err(|e| format!("读取 Image.dmg 失败: {e}"))?;
                        let build_manifest = fs::read(&manifest_path).map_err(|e| format!("读取 BuildManifest.plist 失败: {e}"))?;
                        let trust_cache = fs::read(&tc_path).map_err(|e| format!("读取 Image.dmg.trustcache 失败: {e}"))?;

                        let mut lockdown = LockdownClient::connect(&provider)
                            .await
                            .map_err(|e| format!("连接 lockdown 获取 ChipID 失败: {e}"))?;
                        let chip_val = match lockdown.get_value(Some("UniqueChipID"), None).await {
                            Ok(v) => v,
                            Err(_) => {
                                lockdown.start_session(&pairing_file).await.map_err(|e| format!("Lockdown 握手失败: {e}"))?;
                                lockdown.get_value(Some("UniqueChipID"), None).await.map_err(|e| format!("读取 UniqueChipID 失败: {e}"))?
                            }
                        };
                        let unique_chip_id = chip_val.as_unsigned_integer().ok_or_else(|| "UniqueChipID 无效".to_string())?;

                        mounter
                            .mount_personalized(&provider, image, trust_cache, &build_manifest, None, unique_chip_id)
                            .await
                            .map_err(|e| format!("挂载 Personalized DDI 失败: {e}"))?;
                        ddi_note = "已自动挂载 DDI";
                    }

                    let proxy = CoreDeviceProxy::connect(&provider)
                        .await
                        .map_err(|e| format!("连接 CoreDeviceProxy 失败: {e}"))?;
                    let rsd_port = proxy.tunnel_info().server_rsd_port;
                    let adapter = proxy
                        .create_software_tunnel()
                        .map_err(|e| format!("创建本地软件隧道失败: {e}"))?;
                    let mut adapter = adapter.to_async_handle();
                    let stream = adapter
                        .connect(rsd_port)
                        .await
                        .map_err(|e| format!("连接 RSD 端口 {rsd_port} 失败: {e}"))?;
                    let mut handshake = RsdHandshake::new(stream)
                        .await
                        .map_err(|e| format!("RSD 握手失败: {e}"))?;

                    let (pid, mem_disabled) = if target_pid > 0 {
                        (target_pid, false)
                    } else {
                        let mut rs_client = RemoteServerClient::connect_rsd(&mut adapter, &mut handshake)
                            .await
                            .map_err(|e| format!("连接 RemoteServer 失败: {e}"))?;
                        rs_client.read_message(0).await.map_err(|e| format!("读取 RemoteServer 响应失败: {e}"))?;
                        let mut pc_client = ProcessControlClient::new(&mut rs_client)
                            .await
                            .map_err(|e| format!("初始化 ProcessControl 失败: {e}"))?;

                        let pid = pc_client
                            .launch_app(&bid_clone, None, None, true, true)
                            .await
                            .map_err(|e| format!("启动应用 {bid_clone} 失败: {e}"))?;
                        let mem_disabled = pc_client.disable_memory_limit(pid).await.is_ok();
                        (pid, mem_disabled)
                    };

                    let mut dp = DebugProxyClient::connect_rsd(&mut adapter, &mut handshake)
                        .await
                        .map_err(|e| format!("连接 DebugProxy 失败: {e}"))?;
                    let attach_res = dp
                        .send_command(DebugserverCommand::new(format!("vAttach;{pid:x}"), vec![]))
                        .await
                        .map_err(|e| format!("附加调试器 vAttach 失败: {e}"))?;
                    if let Some(ref s) = attach_res {
                        if s.starts_with('E') {
                            return Err(format!("调试器附加被拒绝: {s}"));
                        }
                    }

                    let mem_note = if mem_disabled { "已解除内存限制" } else { "附加模式" };
                    let target_label = if bid_clone.is_empty() { format!("PID {pid}") } else { bid_clone.clone() };
                    let msg = format!("已为 {target_label} 开启 JIT（PID: {pid}，{ddi_note}，{mem_note}）");
                    Ok((msg, adapter, dp))
                }.await;

                let (_keep_adapter, mut dp) = match setup_res {
                    Ok((msg, adapter, dp)) => {
                        let _ = tx.send(Ok(msg));
                        (adapter, dp)
                    }
                    Err(e) => {
                        hb_task.abort();
                        let _ = tx.send(Err(e));
                        return;
                    }
                };

                // iOS 26 / 27 TXM universal.js 断点响应循环：在后台持续响应 brk #0xf00d / brk #0x69
                while !cancel_flag.load(Ordering::Relaxed) {
                    let brk_resp = match dp.send_command(DebugserverCommand::new("c".to_string(), vec![])).await {
                        Ok(Some(r)) => r,
                        _ => break,
                    };
                    if cancel_flag.load(Ordering::Relaxed) || brk_resp.starts_with('W') || brk_resp.starts_with('X') {
                        break;
                    }
                    let Some(tid) = parse_gdb_field(&brk_resp, "thread:").map(|s| s.to_string()) else {
                        continue;
                    };
                    let Some(pc_hex) = parse_gdb_field(&brk_resp, "20:") else { continue };
                    let Some(x16_hex) = parse_gdb_field(&brk_resp, "10:") else { continue };
                    let (Some(pc), Some(x16)) = (le_hex_to_u64(pc_hex), le_hex_to_u64(x16_hex)) else {
                        continue;
                    };

                    let instr_hex = match dp.send_command(DebugserverCommand::new(format!("m{pc:x},4"), vec![])).await {
                        Ok(Some(r)) => r,
                        _ => break,
                    };
                    let Some(instr_u32) = le_hex_to_u32(&instr_hex) else { continue };

                    if (instr_u32 & 0xFFE0_001F) != 0xD420_0000 {
                        if brk_resp.starts_with('T') && brk_resp.len() >= 3 {
                            let sig = &brk_resp[1..3];
                            let _ = dp.send_command(DebugserverCommand::new(format!("vCont;S{sig}:{tid}"), vec![])).await;
                        }
                        continue;
                    }

                    let brk_imm = (instr_u32 >> 5) & 0xFFFF;
                    if brk_imm == 0xf00d || brk_imm == 0x69 {
                        let pc_plus4 = u64_to_le_hex(pc + 4);
                        let _ = dp.send_command(DebugserverCommand::new(format!("P20={pc_plus4};thread:{tid};"), vec![])).await;

                        if brk_imm == 0x69 {
                            let _ = dp.send_command(DebugserverCommand::new(format!("P0=E0000069;thread:{tid};"), vec![])).await;
                            continue;
                        }

                        match x16 {
                            0 => {
                                // CMD_DETACH
                                let _ = dp.send_command(DebugserverCommand::new("D".to_string(), vec![])).await;
                                break;
                            }
                            1 => {
                                // CMD_PREPARE_REGION: 分配 RX 内存并按 16KB 页写 0x69 激活 TXM JIT 页
                                let x0 = parse_gdb_field(&brk_resp, "00:").and_then(le_hex_to_u64).unwrap_or(0);
                                let x1 = parse_gdb_field(&brk_resp, "01:").and_then(le_hex_to_u64).unwrap_or(0);
                                if x0 == 0 && x1 == 0 {
                                    continue;
                                }
                                let mut jit_addr = x0;
                                if x0 == 0 {
                                    if let Ok(Some(rx_res)) = dp.send_command(DebugserverCommand::new(format!("_M{x1:x},rx"), vec![])).await {
                                        if let Ok(parsed) = u64::from_str_radix(rx_res.trim(), 16) {
                                            jit_addr = parsed;
                                        }
                                    }
                                }
                                if jit_addr != 0 && x1 > 0 {
                                    let page_size: u64 = 16_384;
                                    let mut cur = jit_addr;
                                    let end = jit_addr.saturating_add(x1);
                                    while cur < end {
                                        let _ = dp.send_command(DebugserverCommand::new(format!("M{cur:x},1:69"), vec![])).await;
                                        cur = cur.saturating_add(page_size);
                                    }
                                    let addr_hex = u64_to_le_hex(jit_addr);
                                    let _ = dp.send_command(DebugserverCommand::new(format!("P0={addr_hex};thread:{tid};"), vec![])).await;
                                }
                            }
                            _ => {}
                        }
                    }
                }

                hb_task.abort();
            });
        });

        rx.recv().map_err(|_| "JIT 后台调试线程意外终止".to_string())?
    }));

    match guarded {
        Ok(Ok(msg)) => to_cstring_ptr(&msg),
        Ok(Err(err_str)) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            std::ptr::null_mut()
        }
        Err(_) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr("JIT 调试过程发生内部异常"); }
            }
            std::ptr::null_mut()
        }
    }
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct JitAppEntry {
    name: String,
    bundle_id: String,
}

#[unsafe(no_mangle)]
pub extern "C" fn sidekite_list_jit_capable_apps(
    pairing_path: *const c_char,
    out_error: *mut *mut c_char,
) -> *mut c_char {
    let pair_str = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();

    let guarded = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || -> Result<String, String> {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let pairing_bytes = fs::read(&pair_str).map_err(|e| format!("读取配对文件失败: {e}"))?;
        let pairing_file = PairingFile::from_bytes(&pairing_bytes)
            .map_err(|e| format!("仅支持经典配对文件 (.plist / .mobiledevicepairing): {e}"))?;

        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("Tokio init failed: {e}"))?;

        rt.block_on(async move {
            let ldprobe_ips = enumerate_ldprobe_ipv4s();
            let mut chosen_ip = None;
            let mut probe_errs = Vec::new();
            for (iface, ip) in &ldprobe_ips {
                match connect_ldprobe_socket(*ip, 62078).await {
                    Ok(_) => {
                        chosen_ip = Some(*ip);
                        break;
                    }
                    Err(e) => probe_errs.push(format!("ldprobe({iface}:{ip}:62078): {e}")),
                }
            }
            let ip = chosen_ip.ok_or_else(|| {
                format!(
                    "无法直连本机 lockdownd 端口 62078（{}）。请开启 Wi-Fi 或个人热点。",
                    probe_errs.join("; ")
                )
            })?;

            let provider = LdprobeProvider {
                local_ip: ip,
                pairing_file: pairing_file.clone(),
                label: "SideKiteLite-InstProxy".to_string(),
            };

            let initial_hb = HeartbeatClient::connect(&provider).await.ok();
            let hb_task = {
                let hb_ip = ip;
                let hb_pf = pairing_file;
                tokio::spawn(async move {
                    let hb_provider = LdprobeProvider {
                        local_ip: hb_ip,
                        pairing_file: hb_pf,
                        label: "SideKiteLite-InstProxy-HB".to_string(),
                    };
                    let mut current_hb = initial_hb;
                    loop {
                        if current_hb.is_none() {
                            current_hb = HeartbeatClient::connect(&hb_provider).await.ok();
                        }
                        if let Some(ref mut hb) = current_hb {
                            let mut interval = 30u64;
                            loop {
                                match hb.get_marco(interval).await {
                                    Ok(next) => {
                                        interval = next.saturating_add(15).max(30);
                                        if hb.send_polo().await.is_err() {
                                            break;
                                        }
                                    }
                                    Err(_) => break,
                                }
                            }
                            current_hb = None;
                        }
                        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                    }
                })
            };

            let mut instproxy = InstallationProxyClient::connect(&provider)
                .await
                .map_err(|e| format!("连接 installation_proxy 失败: {e}"))?;
            let apps = instproxy
                .get_apps(Some("User"), None)
                .await
                .map_err(|e| format!("查询已安装应用失败: {e}"))?;
            hb_task.abort();

            let mut list: Vec<JitAppEntry> = Vec::new();
            for (bundle_id, val) in apps {
                let Some(dict) = val.as_dictionary() else { continue };
                let has_get_task_allow = dict
                    .get("Entitlements")
                    .and_then(|e| e.as_dictionary())
                    .and_then(|e| e.get("get-task-allow"))
                    .and_then(|v| v.as_boolean())
                    .unwrap_or(false);
                let signer = dict
                    .get("SignerIdentity")
                    .and_then(|v| v.as_string())
                    .unwrap_or("");
                let is_dev_signed = signer.contains("Apple Development") || signer.contains("iPhone Developer");
                let is_app_store = dict.contains_key("ItemID")
                    || dict.contains_key("ApplicationDSID")
                    || dict.contains_key("DownloaderDSID");
                if !has_get_task_allow && !is_dev_signed && is_app_store {
                    continue;
                }
                if !has_get_task_allow && !is_dev_signed && signer.contains("Apple iPhone OS Application Signing") {
                    continue;
                }
                let name = dict
                    .get("CFBundleDisplayName")
                    .and_then(|v| v.as_string())
                    .or_else(|| dict.get("CFBundleName").and_then(|v| v.as_string()))
                    .unwrap_or(bundle_id.as_str())
                    .to_string();
                list.push(JitAppEntry {
                    name,
                    bundle_id,
                });
            }
            list.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
            serde_json::to_string(&list).map_err(|e| format!("序列化应用列表失败: {e}"))
        })
    }));

    match guarded {
        Ok(Ok(json_str)) => to_cstring_ptr(&json_str),
        Ok(Err(err_str)) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr(&err_str); }
            }
            std::ptr::null_mut()
        }
        Err(_) => {
            if !out_error.is_null() {
                unsafe { *out_error = to_cstring_ptr("查询支持 JIT 的应用时发生内部异常"); }
            }
            std::ptr::null_mut()
        }
    }
}
