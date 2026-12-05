mod auth;
mod cache;
mod cast;
mod models;
mod routes;
mod streaming;

use std::env;
use std::net::SocketAddr;
use std::num::NonZeroU32;
use std::path::PathBuf;
use std::sync::Arc;

use librqbit::limits::LimitsConfig;
use librqbit::{Api, ConnectionOptions, DhtSessionConfig, Session, SessionOptions};
use tokio::net::TcpListener;
use tokio::sync::Mutex;
use tracing::{info, warn};

use crate::routes::{build_router, AppState, ENGINE_VERSION};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "zreel_engine=info,librqbit=warn".into()),
        )
        .with_writer(std::io::stderr)
        .init();

    let mut port: u16 = 19527;
    let mut token: Option<String> = None;
    let mut cache_dir: Option<PathBuf> = None;
    let mut disable_dht = false;
    let mut anonymous_mode = false;
    let mut socks_proxy: Option<String> = None;
    let mut bind_device: Option<String> = None;
    let mut download_limit: Option<u32> = None;
    let mut upload_limit: Option<u32> = None;

    let args: Vec<String> = env::args().collect();
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--port" if i + 1 < args.len() => {
                if let Ok(p) = args[i + 1].parse::<u16>() {
                    port = p;
                }
                i += 2;
            }
            "--token" if i + 1 < args.len() => {
                token = Some(args[i + 1].clone());
                i += 2;
            }
            "--cache-dir" if i + 1 < args.len() => {
                cache_dir = Some(PathBuf::from(&args[i + 1]));
                i += 2;
            }
            "--socks-proxy" if i + 1 < args.len() => {
                let val = args[i + 1].trim().to_string();
                if !val.is_empty() {
                    socks_proxy = Some(val);
                }
                i += 2;
            }
            "--bind-device" if i + 1 < args.len() => {
                let val = args[i + 1].trim().to_string();
                if !val.is_empty() {
                    bind_device = Some(val);
                }
                i += 2;
            }
            "--disable-dht" => {
                disable_dht = true;
                i += 1;
            }
            "--anonymous" => {
                anonymous_mode = true;
                i += 1;
            }
            "--download-limit" if i + 1 < args.len() => {
                if let Ok(v) = args[i + 1].parse::<u32>() {
                    if v > 0 {
                        download_limit = Some(v);
                    }
                }
                i += 2;
            }
            "--upload-limit" if i + 1 < args.len() => {
                if let Ok(v) = args[i + 1].parse::<u32>() {
                    if v > 0 {
                        upload_limit = Some(v);
                    }
                }
                i += 2;
            }
            _ => i += 1,
        }
    }

    let resolved_cache = cache_dir.unwrap_or_else(default_cache_dir);
    std::fs::create_dir_all(&resolved_cache)?;

    let build_opts = |ephemeral_dht: bool, no_dht: bool, no_listen: bool| {
        let mut opts = SessionOptions::default();
        if no_dht || anonymous_mode {
            opts.dht = None;
        } else if ephemeral_dht {
            opts.dht = Some(DhtSessionConfig {
                port: Some(0),
                persistence: None,
                bootstrap_addrs: None,
            });
        }
        if no_listen {
            opts.listen = None;
        }
        if anonymous_mode {
            opts.disable_local_service_discovery = true;
        }
        if let Some(ref proxy_url) = socks_proxy {
            opts.connect = Some(ConnectionOptions {
                proxy_url: Some(proxy_url.clone()),
                ..Default::default()
            });
        }
        if let Some(ref iface) = bind_device {
            opts.bind_device_name = Some(iface.clone());
        }
        opts.ratelimits = LimitsConfig {
            download_bps: download_limit.and_then(NonZeroU32::new),
            upload_bps: upload_limit.and_then(NonZeroU32::new),
        };
        // Prefer IPv4 on macOS so Fake-IP / TUN VPNs (e.g. Clash 198.18.x.x) & IPv4 UDP trackers/DHT connect reliably.
        opts.ipv4_only = true;
        opts.fastresume = true;
        opts
    };

    let session = match Session::new_with_opts(
        resolved_cache.clone(),
        build_opts(false, disable_dht, false),
    )
    .await
    {
        Ok(s) => s,
        Err(first_err) if !disable_dht && !anonymous_mode => {
            warn!(
                "Primary persistent DHT port busy ({}), retrying with ephemeral UDP DHT port...",
                first_err
            );
            match Session::new_with_opts(
                resolved_cache.clone(),
                build_opts(true, false, true),
            )
            .await
            {
                Ok(s) => s,
                Err(second_err) => {
                    warn!(
                        "Ephemeral DHT bind failed ({}), falling back to tracker-only session...",
                        second_err
                    );
                    Session::new_with_opts(
                        resolved_cache.clone(),
                        build_opts(false, true, true),
                    )
                    .await?
                }
            }
        }
        Err(err) => return Err(err),
    };
    let api = Api::new(session, None);

    let bind_addr = format!("127.0.0.1:{}", port);
    let listener = TcpListener::bind(&bind_addr).await?;
    let actual_addr: SocketAddr = listener.local_addr()?;
    let actual_port = actual_addr.port();

    let state = AppState {
        api: Some(api),
        token,
        port: actual_port,
        cache_dir: resolved_cache.clone(),
        lan_cast: Arc::new(Mutex::new(None)),
    };

    let app = build_router(state);

    println!(
        "{{\"event\":\"ready\",\"engine\":\"zreel-engine\",\"version\":\"{}\",\"librqbit\":\"{}\",\"listen\":\"{}\",\"port\":{},\"cache_dir\":\"{}\"}}",
        ENGINE_VERSION,
        librqbit::version(),
        actual_addr,
        actual_port,
        escape_json(&resolved_cache.to_string_lossy())
    );

    info!("zreel-engine listening on http://{}", actual_addr);
    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await?;

    Ok(())
}

fn default_cache_dir() -> PathBuf {
    if let Ok(home) = env::var("HOME") {
        let mac_cache = PathBuf::from(&home).join("Library/Caches/ZReel/torrents");
        if cfg!(target_os = "macos") {
            return mac_cache;
        }
        return PathBuf::from(home).join(".cache/zreel/torrents");
    }
    env::temp_dir().join("zreel-torrents")
}

async fn shutdown_signal() {
    let _ = tokio::signal::ctrl_c().await;
    warn!("Received Ctrl+C, shutting down zreel-engine cleanly...");
}

fn escape_json(s: &str) -> String {
    s.replace('\\', "\\\\").replace('"', "\\\"")
}
