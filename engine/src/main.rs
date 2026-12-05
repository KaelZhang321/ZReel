mod auth;
mod cache;
mod cast;
mod dns;
mod hls_proxy;
mod models;
mod routes;
mod streaming;

use std::env;
use std::net::SocketAddr;
use std::num::NonZeroU32;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use librqbit::limits::LimitsConfig;
use librqbit::{
    Api, ConnectionOptions, DhtSessionConfig, ListenerMode, ListenerOptions, PeerConnectionOptions,
    Session, SessionOptions,
};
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

    // Auto-detect Fake-IP TUN proxies (e.g. FlClash / Clash / Mihomo / Surge on macOS) whose
    // upstream nodes drop BitTorrent handshakes, and transparently bind P2P sockets to the
    // physical network interface with direct real-IPv4 DNS resolution.
    if socks_proxy.is_none() && bind_device.is_none() && dns::detect_fake_ip_tun().await {
        if let Some(phys_iface) = dns::detect_primary_physical_interface() {
            info!(
                "Detected Fake-IP TUN proxy (198.18.x.x); auto-binding P2P session to physical interface '{}' with direct IPv4 DNS",
                phys_iface
            );
            bind_device = Some(phys_iface);
        }
    }

    let resolved_dht_bootstrap: Option<Vec<String>> =
        if bind_device.is_some() && !disable_dht && !anonymous_mode {
            let addrs = dns::resolve_dht_bootstrap_addrs(bind_device.as_deref()).await;
            if addrs.is_empty() {
                None
            } else {
                Some(addrs)
            }
        } else {
            None
        };

    let build_opts = |ephemeral_dht: bool, no_dht: bool, no_listen: bool| {
        let mut opts = SessionOptions::default();
        if no_dht || anonymous_mode {
            opts.dht = None;
        } else if ephemeral_dht {
            opts.dht = Some(DhtSessionConfig {
                port: Some(0),
                persistence: None,
                bootstrap_addrs: resolved_dht_bootstrap.clone(),
            });
        } else if let Some(ref bootstrap) = resolved_dht_bootstrap {
            let mut cfg = opts.dht.unwrap_or_default();
            cfg.bootstrap_addrs = Some(bootstrap.clone());
            opts.dht = Some(cfg);
        }
        if no_listen {
            opts.listen = None;
        } else {
            // Enable BOTH TCP and uTP (BEP 29 UDP) listener on an ephemeral IPv4 port so librqbit
            // creates an active UtpSocket for outbound uTP connections (critical for NAT/CN peers!).
            opts.listen = Some(ListenerOptions {
                mode: ListenerMode::TcpAndUtp,
                listen_addr: SocketAddr::from(([0, 0, 0, 0], 0)),
                enable_upnp_port_forwarding: !anonymous_mode,
                ipv4_only: true,
                ..Default::default()
            });
        }
        if anonymous_mode {
            opts.disable_local_service_discovery = true;
        }
        let tuned_peer_opts = PeerConnectionOptions {
            connect_timeout: Some(Duration::from_secs(6)),
            max_request_window: Some(256),
            ..Default::default()
        };
        opts.connect = Some(ConnectionOptions {
            proxy_url: socks_proxy.clone(),
            peer_opts: Some(tuned_peer_opts),
            ..Default::default()
        });
        opts.peer_limit = Some(256);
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
                build_opts(true, false, false),
            )
            .await
            {
                Ok(s) => s,
                Err(second_err) => {
                    warn!(
                        "Ephemeral DHT + uTP bind failed ({}), falling back to tracker-only uTP session...",
                        second_err
                    );
                    match Session::new_with_opts(
                        resolved_cache.clone(),
                        build_opts(false, true, false),
                    )
                    .await
                    {
                        Ok(s) => s,
                        Err(_) => {
                            Session::new_with_opts(
                                resolved_cache.clone(),
                                build_opts(false, true, true),
                            )
                            .await?
                        }
                    }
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
        bind_device: bind_device.clone(),
        lan_cast: Arc::new(Mutex::new(None)),
        pending_inits: Arc::new(std::sync::Mutex::new(std::collections::HashMap::new())),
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
