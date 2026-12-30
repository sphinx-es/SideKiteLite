use std::fs;
use std::io::{self, Write};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::SystemTime;

use isideload::anisette::remote_v3::{DEFAULT_ANISETTE_V3_URL, RemoteV3AnisetteProvider};
use isideload::auth::apple_account::{
    AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse,
};
use isideload::dev::app_ids::{AppId, AppIdsApi};
use isideload::dev::developer_session::{DeveloperSession, TeamsApi};
use isideload::util::storage::SideloadingStorage;
use rootcause::prelude::*;

struct LocalFileStorage {
    dir: PathBuf,
    lock: Mutex<()>,
}

impl LocalFileStorage {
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
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '_' || c == '-' {
                    c
                } else {
                    '_'
                }
            })
            .collect();
        self.dir.join(format!("{safe}.txt"))
    }
}

impl SideloadingStorage for LocalFileStorage {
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

fn read_line_prompt(prompt: &str) -> String {
    print!("{prompt}");
    let _ = io::stdout().flush();
    let mut input = String::new();
    let _ = io::stdin().read_line(&mut input);
    input.trim().to_string()
}

fn format_remaining(exp: SystemTime, now: SystemTime) -> (u64, String) {
    match exp.duration_since(now) {
        Ok(dur) => {
            let total_secs = dur.as_secs();
            let days = total_secs / 86400;
            let hours = (total_secs % 86400) / 3600;
            let mins = (total_secs % 3600) / 60;
            let text = if days > 0 {
                format!("{days} 天 {hours} 小时 {mins} 分钟")
            } else if hours > 0 {
                format!("{hours} 小时 {mins} 分钟")
            } else {
                format!("{mins} 分钟")
            };
            (total_secs, text)
        }
        Err(_) => (0, "已过期（应已释放）".to_string()),
    }
}

fn pause_exit() {
    println!("\n按回车键退出...");
    let mut dummy = String::new();
    let _ = io::stdin().read_line(&mut dummy);
}

fn main() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let _ = isideload::init();

    println!("==========================================");
    println!("   Apple ID 7天 App ID 名额与倒计时查询");
    println!("==========================================\n");

    let email = read_line_prompt("请输入 Apple ID 邮箱: ");
    if email.is_empty() {
        println!("邮箱不能为空。");
        pause_exit();
        return;
    }

    let password = read_line_prompt("请输入 Apple ID 密码: ");
    if password.is_empty() {
        println!("密码不能为空。");
        pause_exit();
        return;
    }

    println!("\n正在连接 Apple 服务器并获取 Anisette 验证...");

    let rt = match tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => {
            println!("初始化异步运行时失败: {e}");
            pause_exit();
            return;
        }
    };

    let res = rt.block_on(async move {
        let cache_dir = std::env::temp_dir().join("signkit_win_appid_check");
        let storage = Box::new(LocalFileStorage::new(cache_dir));
        let provider = RemoteV3AnisetteProvider::new(
            DEFAULT_ANISETTE_V3_URL,
            storage,
            "000000000000".to_string(),
        )
        .map_err(|e| format!("初始化 Anisette 失败: {e}"))?;

        let mut account = AppleAccount::builder(&email)
            .anisette_provider(provider)
            .login(&password, |_params: TwoFactorCallbackParams| async move {
                let code = read_line_prompt("\n需要双重认证，请输入手机收到的 6 位验证码: ");
                if code.is_empty() {
                    Ok(TwoFactorCallbackResponse::Abort)
                } else {
                    Ok(TwoFactorCallbackResponse::SubmitCode(code))
                }
            })
            .await
            .map_err(|e| format!("登录失败: {e}"))?;

        println!("登录成功，正在查询开发者团队与 App ID 列表...\n");

        let mut dev = DeveloperSession::from_account(&mut account)
            .await
            .map_err(|e| format!("创建开发者会话失败: {e}"))?;

        let teams = dev
            .list_teams()
            .await
            .map_err(|e| format!("获取 Team 失败: {e}"))?;

        let team = teams
            .first()
            .ok_or_else(|| "当前账号下未找到可用的开发者 Team".to_string())?;

        let resp = dev
            .list_app_ids(team, None)
            .await
            .map_err(|e| format!("查询 App ID 列表失败: {e}"))?;

        let now = SystemTime::now();

        println!(
            "Team: {} ({})",
            team.name.as_deref().unwrap_or("Personal Team"),
            team.team_id
        );
        println!(
            "7天最大注册上限: {} | 当前剩余可用名额: {} | 当前已占用条数: {}\n",
            resp.max_quantity
                .map(|v| v.to_string())
                .unwrap_or_else(|| "未知".to_string()),
            resp.available_quantity
                .map(|v| v.to_string())
                .unwrap_or_else(|| "未知".to_string()),
            resp.app_ids.len()
        );

        let mut items: Vec<(u64, String, AppId)> = resp
            .app_ids
            .into_iter()
            .map(|app| {
                let (secs, text) = match app.expiration_date {
                    Some(d) => format_remaining(SystemTime::from(d), now),
                    None => (u64::MAX, "无到期时间".to_string()),
                };
                (secs, text, app)
            })
            .collect();

        items.sort_by_key(|(secs, _, _)| *secs);

        if items.is_empty() {
            println!("当前没有任何已占用的 App ID。");
        } else {
            if let Some((_, first_text, first_app)) = items.first() {
                println!(
                    ">>> 最早释放名额: [{}] 剩余 {} <<<\n",
                    first_app.identifier, first_text
                );
            }

            for (idx, (_, rem_text, app)) in items.iter().enumerate() {
                let exp_str = app
                    .expiration_date
                    .map(|d| d.to_xml_format())
                    .unwrap_or_else(|| "-".to_string());
                println!(
                    "{:>2}. 剩余: {:<18} | Bundle ID: {} ({}) | 到期(UTC): {}",
                    idx + 1,
                    rem_text,
                    app.identifier,
                    app.name,
                    exp_str
                );
            }
        }

        Ok::<(), String>(())
    });

    if let Err(e) = res {
        println!("\n查询出错: {e}");
    }

    pause_exit();
}
