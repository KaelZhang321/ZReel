use std::collections::{HashMap, HashSet};
use std::convert::Infallible;
use std::path::PathBuf;
use std::sync::{Arc, Mutex as StdMutex};
use std::time::{Duration, Instant};

use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, Method, StatusCode};
use axum::middleware;
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::Response;
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use base64::Engine as _;
use bytes::Bytes;
use librqbit::api::TorrentIdOrHash;
use librqbit::{AddTorrent, AddTorrentOptions, Api, TorrentStatsState};
use tokio::sync::Mutex;
use tokio_stream::wrappers::IntervalStream;
use tokio_stream::{Stream, StreamExt};

use crate::auth::auth_middleware;
use crate::cache::{
    compute_dir_stats, prune_cache_lru, save_file_hardlink_or_copy, validate_safe_destination_dir,
};
use crate::cast::{
    handle_cast_grant, handle_cast_grant_file, handle_cast_revoke, ActiveLanCast,
};
use crate::hls_proxy::handle_hls_proxy;
use crate::models::{
    AddTorrentRequest, CachePruneRequest, CachePruneResponse, CacheStatsResponse, DeleteQuery,
    EngineTorrentFile, EngineTorrentResponse, ErrorBody, HealthResponse, ProbeTorrentRequest,
    ProbeTorrentResponse, SaveTorrentFileRequest, SaveTorrentFileResponse,
};
use crate::streaming::{
    coalesce_bitfield_ranges, extract_btih, is_subtitle_file, is_video_candidate,
    select_primary_video_file, serve_torrent_stream, spawn_head_tail_prefetch,
};

pub const ENGINE_VERSION: &str = env!("CARGO_PKG_VERSION");

const DEFAULT_PUBLIC_TRACKERS: &[&str] = &[
    "udp://tracker.opentrackr.org:1337/announce",
    "http://tracker.opentrackr.org:1337/announce",
    "udp://open.demonii.com:1337/announce",
    "udp://exodus.desync.com:6969/announce",
    "udp://tracker.torrent.eu.org:451/announce",
    "udp://open.stealth.si:80/announce",
    "udp://tracker.openbittorrent.com:6969/announce",
    "udp://explodie.org:6969/announce",
    "udp://tracker.tiny-vps.com:6969/announce",
    "udp://tracker.moeking.me:6969/announce",
    "udp://tracker.dler.org:6969/announce",
    "udp://tracker.bitsearch.to:1337/announce",
    "udp://retracker.lanta.me:2710/announce",
    "udp://tracker.0x7c0.com:6969/announce",
    "udp://p4p.arenabg.com:1337/announce",
    "udp://tracker.filemail.com:6969/announce",
    "udp://tracker-udp.gbitt.info:80/announce",
    "https://tracker.tamersunion.org:443/announce",
    "https://tracker.gbitt.info:443/announce",
    "https://tracker.lilithraws.org:443/announce",
    "http://tracker.bt4g.com:2095/announce",
    "http://tracker.files.fm:6969/announce",
];

fn percent_encode_tracker(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len() + 16);
    for b in raw.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => {
                out.push_str(&format!("%{:02X}", b));
            }
        }
    }
    out
}

/// Inject `&tr=` query parameters directly into `magnet:?` URIs because `librqbit 9.1.0`
/// only consults magnet-embedded `tr=` trackers during initial BEP 9 metadata fetching.
fn enrich_magnet_with_trackers(magnet: &str, trackers: &[String]) -> String {
    let trimmed = magnet.trim();
    if !trimmed.to_ascii_lowercase().starts_with("magnet:?") {
        return trimmed.to_string();
    }
    let existing_lower = trimmed.to_ascii_lowercase();
    let mut enriched = trimmed.to_string();
    let mut seen: HashSet<String> = HashSet::new();

    for raw in trackers {
        let tr = raw.trim();
        if tr.is_empty() {
            continue;
        }
        let lower_raw = tr.to_ascii_lowercase();
        if !seen.insert(lower_raw.clone()) {
            continue;
        }
        let encoded = percent_encode_tracker(tr);
        let lower_enc = encoded.to_ascii_lowercase();
        if existing_lower.contains(&lower_raw) || existing_lower.contains(&lower_enc) {
            continue;
        }
        enriched.push_str("&tr=");
        enriched.push_str(&encoded);
    }
    enriched
}

#[derive(Clone, Debug)]
pub struct PendingTorrentInit {
    pub info_hash: String,
    pub display_name: String,
    pub started_at: Instant,
    pub trackers_count: usize,
    pub status_message: String,
    pub error_message: Option<String>,
}

impl PendingTorrentInit {
    fn to_response(&self, port: u16, token: Option<&str>) -> EngineTorrentResponse {
        let elapsed = self.started_at.elapsed().as_secs();
        let mut stream_url = format!("http://127.0.0.1:{}/stream/{}/0", port, self.info_hash);
        if let Some(tok) = token {
            if !tok.is_empty() {
                stream_url.push_str(&format!("?token={}", tok));
            }
        }
        let state = if self.error_message.is_some() {
            "error".to_string()
        } else {
            "initializing".to_string()
        };
        let status_msg = if self.error_message.is_some() {
            self.status_message.clone()
        } else {
            format!("{}（已用 {}s）", self.status_message, elapsed)
        };
        EngineTorrentResponse {
            id: None,
            info_hash: self.info_hash.clone(),
            name: self.display_name.clone(),
            state,
            stream_url,
            primary_file_index: 0,
            peers: 0,
            seeders: 0,
            download_bytes_per_sec: 0,
            upload_bytes_per_sec: 0,
            progress_bytes: 0,
            total_bytes: 0,
            finished: false,
            buffered_ranges: Vec::new(),
            files: Vec::new(),
            status_message: Some(status_msg),
            error_message: self.error_message.clone(),
            trackers_count: Some(self.trackers_count),
        }
    }
}

#[derive(Clone)]
pub struct AppState {
    pub api: Option<Api>,
    pub token: Option<String>,
    pub port: u16,
    pub cache_dir: PathBuf,
    pub bind_device: Option<String>,
    pub lan_cast: Arc<Mutex<Option<ActiveLanCast>>>,
    pub pending_inits: Arc<StdMutex<HashMap<String, PendingTorrentInit>>>,
}

async fn prepare_effective_trackers(state: &AppState, extra: Option<Vec<String>>) -> Vec<String> {
    let mut trackers: Vec<String> = DEFAULT_PUBLIC_TRACKERS.iter().map(|s| s.to_string()).collect();
    if let Some(list) = extra {
        for tr in list {
            let trimmed = tr.trim().to_string();
            if !trimmed.is_empty() && !trackers.contains(&trimmed) {
                trackers.push(trimmed);
            }
        }
    }
    if state.bind_device.is_some() {
        let rewritten =
            crate::dns::rewrite_trackers_for_direct_interface(&trackers, state.bind_device.as_deref())
                .await;
        if !rewritten.is_empty() {
            return rewritten;
        }
    }
    trackers
}

pub fn build_router(state: AppState) -> Router {
    let shared_state = Arc::new(state);
    Router::new()
        .route("/health", get(handle_health))
        .route("/api/v1/events", get(handle_sse_events))
        .route("/api/v1/torrents", get(handle_list_torrents).post(handle_add_torrent))
        .route("/api/v1/torrents/probe", post(handle_probe_torrent))
        .route(
            "/api/v1/torrents/{id_or_hash}",
            get(handle_get_torrent).delete(handle_delete_torrent),
        )
        .route(
            "/api/v1/torrents/{id_or_hash}/save",
            post(handle_save_torrent_file),
        )
        .route("/api/v1/cache/stats", get(handle_cache_stats))
        .route("/api/v1/cache/prune", post(handle_cache_prune))
        .route("/api/v1/cast/grant", post(handle_cast_grant))
        .route("/api/v1/cast/grant-file", post(handle_cast_grant_file))
        .route("/api/v1/cast/revoke", delete(handle_cast_revoke))
        .route("/api/v1/hls/proxy", get(handle_hls_proxy))
        .route(
            "/stream/{id_or_hash}/{file_id}",
            get(handle_stream_file).head(handle_stream_file),
        )
        .layer(middleware::from_fn_with_state(
            Arc::clone(&shared_state),
            auth_middleware,
        ))
        .with_state(shared_state)
}

async fn handle_health(State(state): State<Arc<AppState>>) -> Json<HealthResponse> {
    let (active_streams, total_dl) = if let Some(ref api) = state.api {
        let list = api.api_torrent_list_ext(librqbit::api::ApiTorrentListOpts { with_stats: true });
        let dl: u64 = list
            .torrents
            .iter()
            .filter_map(|t| t.stats.as_ref())
            .filter_map(|s| s.live.as_ref())
            .map(|l| l.download_speed.as_bytes())
            .sum();
        (list.torrents.len(), dl)
    } else {
        (0, 0)
    };

    Json(HealthResponse {
        status: "ok".to_string(),
        engine: "zreel-engine-librqbit".to_string(),
        version: ENGINE_VERSION.to_string(),
        librqbit_version: librqbit::version().to_string(),
        active_streams,
        total_download_bytes_per_sec: total_dl,
        cache_dir: state.cache_dir.to_string_lossy().to_string(),
    })
}

fn collect_torrents_snapshot(
    api: &Api,
    port: u16,
    token: Option<&str>,
    pending_inits: &StdMutex<HashMap<String, PendingTorrentInit>>,
) -> Vec<EngineTorrentResponse> {
    let list = api.api_torrent_list_ext(librqbit::api::ApiTorrentListOpts { with_stats: true });
    let mut results = Vec::with_capacity(list.torrents.len());
    let mut live_hashes: HashSet<String> = HashSet::new();
    for item in list.torrents {
        let idx = item
            .id
            .map(TorrentIdOrHash::Id)
            .or_else(|| TorrentIdOrHash::parse(&item.info_hash).ok());
        if let Some(target) = idx {
            if let Ok(resp) = build_torrent_response(api, target, port, token) {
                live_hashes.insert(resp.info_hash.to_ascii_lowercase());
                results.push(resp);
            }
        }
    }
    if let Ok(mut guard) = pending_inits.lock() {
        // Auto-prune resolved entries and stale errored entries older than 90s
        guard.retain(|hash, entry| {
            if live_hashes.contains(&hash.to_ascii_lowercase()) {
                return false;
            }
            if entry.error_message.is_some() && entry.started_at.elapsed() > Duration::from_secs(90) {
                return false;
            }
            true
        });
        for entry in guard.values() {
            results.push(entry.to_response(port, token));
        }
    }
    results
}

/// Real-time Server-Sent Events stream pushing active torrent stats (peers, speed, bitfield ranges, and initializing progress) every 1s.
async fn handle_sse_events(
    State(state): State<Arc<AppState>>,
) -> Sse<impl Stream<Item = Result<Event, Infallible>>> {
    let interval = tokio::time::interval(Duration::from_secs(1));
    let stream = IntervalStream::new(interval).map(move |_| {
        let payload = if let Some(ref api) = state.api {
            let list = collect_torrents_snapshot(
                api,
                state.port,
                state.token.as_deref(),
                &state.pending_inits,
            );
            serde_json::to_string(&list).unwrap_or_else(|_| "[]".to_string())
        } else {
            "[]".to_string()
        };
        Ok(Event::default().event("torrents").data(payload))
    });
    Sse::new(stream).keep_alive(KeepAlive::new().interval(Duration::from_secs(15)).text("keep-alive"))
}

async fn handle_list_torrents(
    State(state): State<Arc<AppState>>,
) -> Result<Json<Vec<EngineTorrentResponse>>, (StatusCode, Json<ErrorBody>)> {
    let api = require_api(&state)?;
    Ok(Json(collect_torrents_snapshot(
        api,
        state.port,
        state.token.as_deref(),
        &state.pending_inits,
    )))
}

async fn handle_add_torrent(
    State(state): State<Arc<AppState>>,
    Json(req): Json<AddTorrentRequest>,
) -> Result<(StatusCode, Json<EngineTorrentResponse>), (StatusCode, Json<ErrorBody>)> {
    let api = require_api(&state)?;

    // Non-blocking background initialization path for magnets: returns 202 immediately so the UI
    // enters live progress state without stalling on a 45s blocking HTTP request, and pushes
    // live initializing -> live transitions over SSE `/api/v1/events`.
    if req.async_init {
        if let Some(ref magnet) = req.magnet {
            let trimmed = magnet.trim().to_string();
            if trimmed.is_empty() {
                return Err(err_json(StatusCode::BAD_REQUEST, "magnet or torrent_base64 required"));
            }
            if let Some(hash) = extract_btih(&trimmed) {
                if let Ok(existing_target) = TorrentIdOrHash::parse(&hash) {
                    if let Ok(existing_resp) =
                        build_torrent_response(api, existing_target, state.port, state.token.as_deref())
                    {
                        spawn_head_tail_prefetch(
                            api.clone(),
                            existing_target,
                            existing_resp.primary_file_index,
                        );
                        return Ok((StatusCode::CREATED, Json(existing_resp)));
                    }
                }

                let short: String = hash.chars().take(8).collect();
                let init_entry = PendingTorrentInit {
                    info_hash: hash.clone(),
                    display_name: format!("磁力任务 {}", short),
                    started_at: Instant::now(),
                    trackers_count: DEFAULT_PUBLIC_TRACKERS.len(),
                    status_message: "正在解析真实 IPv4 Tracker 与 DHT 引导节点".to_string(),
                    error_message: None,
                };
                let immediate_resp = init_entry.to_response(state.port, state.token.as_deref());
                if let Ok(mut guard) = state.pending_inits.lock() {
                    guard.insert(hash.clone(), init_entry);
                }

                let bg_state = Arc::clone(&state);
                let bg_api = api.clone();
                let extra_trackers = req.trackers;
                let bg_hash = hash.clone();
                tokio::spawn(async move {
                    let trackers = prepare_effective_trackers(&bg_state, extra_trackers).await;
                    let tracker_count = trackers.len();
                    let iface_hint = bg_state
                        .bind_device
                        .as_deref()
                        .map(|d| format!("直连 {} · ", d))
                        .unwrap_or_default();
                    if let Ok(mut guard) = bg_state.pending_inits.lock() {
                        if let Some(entry) = guard.get_mut(&bg_hash) {
                            entry.trackers_count = tracker_count;
                            entry.status_message = format!(
                                "{}已注入 {} 个公网 Tracker，正在 TCP + uTP 握手拉取种子元数据",
                                iface_hint, tracker_count
                            );
                        } else {
                            // Cancelled before tracker prep finished
                            return;
                        }
                    }

                    let add = AddTorrent::from_url(enrich_magnet_with_trackers(&trimmed, &trackers));
                    let opts = AddTorrentOptions {
                        overwrite: true,
                        trackers: Some(trackers),
                        force_tracker_interval: Some(Duration::from_secs(60)),
                        peer_limit: Some(256),
                        ..Default::default()
                    };

                    match tokio::time::timeout(
                        Duration::from_secs(60),
                        bg_api.api_add_torrent(add, Some(opts)),
                    )
                    .await
                    {
                        Ok(Ok(added)) => {
                            if let Ok(mut guard) = bg_state.pending_inits.lock() {
                                guard.remove(&bg_hash);
                            }
                            if let Some(target) = added
                                .id
                                .map(TorrentIdOrHash::Id)
                                .or_else(|| TorrentIdOrHash::parse(&added.details.info_hash).ok())
                            {
                                if let Ok(resp) = build_torrent_response(
                                    &bg_api,
                                    target,
                                    bg_state.port,
                                    bg_state.token.as_deref(),
                                ) {
                                    spawn_head_tail_prefetch(
                                        bg_api.clone(),
                                        target,
                                        resp.primary_file_index,
                                    );
                                }
                            }
                        }
                        Ok(Err(e)) => {
                            if let Ok(mut guard) = bg_state.pending_inits.lock() {
                                if let Some(entry) = guard.get_mut(&bg_hash) {
                                    entry.status_message = "磁力解析失败".to_string();
                                    entry.error_message = Some(format!("failed to add torrent: {}", e));
                                }
                            }
                        }
                        Err(_) => {
                            if let Ok(mut guard) = bg_state.pending_inits.lock() {
                                if let Some(entry) = guard.get_mut(&bg_hash) {
                                    entry.status_message = "连接超时".to_string();
                                    entry.error_message = Some(
                                        "metadata_timeout: 60秒内未从 DHT/Tracker 连接到有效做种节点"
                                            .to_string(),
                                    );
                                }
                            }
                        }
                    }
                });

                return Ok((StatusCode::ACCEPTED, Json(immediate_resp)));
            }
        }
    }

    let trackers = prepare_effective_trackers(&state, req.trackers).await;

    let add = if let Some(ref b64) = req.torrent_base64 {
        let raw = base64::engine::general_purpose::STANDARD
            .decode(b64.trim())
            .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("invalid torrent_base64: {}", e)))?;
        AddTorrent::from_bytes(Bytes::from(raw))
    } else if let Some(ref magnet) = req.magnet {
        let trimmed = magnet.trim();
        if trimmed.is_empty() {
            return Err(err_json(StatusCode::BAD_REQUEST, "magnet or torrent_base64 required"));
        }
        AddTorrent::from_url(enrich_magnet_with_trackers(trimmed, &trackers))
    } else {
        return Err(err_json(StatusCode::BAD_REQUEST, "magnet or torrent_base64 required"));
    };

    let opts = AddTorrentOptions {
        overwrite: true,
        trackers: Some(trackers),
        force_tracker_interval: Some(Duration::from_secs(60)),
        peer_limit: Some(256),
        ..Default::default()
    };

    let added = tokio::time::timeout(
        Duration::from_secs(45),
        api.api_add_torrent(add, Some(opts)),
    )
    .await
    .map_err(|_| {
        err_json(
            StatusCode::REQUEST_TIMEOUT,
            "metadata_timeout: 45秒内未从 DHT/Tracker 连接到做种节点",
        )
    })?
    .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("failed to add torrent: {}", e)))?;

    let target = added
        .id
        .map(TorrentIdOrHash::Id)
        .or_else(|| TorrentIdOrHash::parse(&added.details.info_hash).ok())
        .ok_or_else(|| err_json(StatusCode::INTERNAL_SERVER_ERROR, "torrent added without id"))?;

    let resp = build_torrent_response(api, target, state.port, state.token.as_deref())
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, e))?;

    spawn_head_tail_prefetch(api.clone(), target, resp.primary_file_index);

    Ok((StatusCode::CREATED, Json(resp)))
}

/// Pure BEP 9 metadata probe (`list_only: true`) with bounded timeout:
/// resolves torrent name, file tree, and sizes over DHT + UDP/HTTP/HTTPS trackers without writing any video bytes to disk.
async fn handle_probe_torrent(
    State(state): State<Arc<AppState>>,
    Json(req): Json<ProbeTorrentRequest>,
) -> Result<Json<ProbeTorrentResponse>, (StatusCode, Json<ErrorBody>)> {
    let api = require_api(&state)?;
    let trackers = prepare_effective_trackers(&state, req.trackers).await;

    let add = if let Some(ref b64) = req.torrent_base64 {
        let raw = base64::engine::general_purpose::STANDARD
            .decode(b64.trim())
            .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("invalid torrent_base64: {}", e)))?;
        AddTorrent::from_bytes(Bytes::from(raw))
    } else if let Some(ref magnet) = req.magnet {
        let trimmed = magnet.trim();
        if trimmed.is_empty() {
            return Err(err_json(StatusCode::BAD_REQUEST, "magnet or torrent_base64 required"));
        }
        AddTorrent::from_url(enrich_magnet_with_trackers(trimmed, &trackers))
    } else {
        return Err(err_json(StatusCode::BAD_REQUEST, "magnet or torrent_base64 required"));
    };

    let opts = AddTorrentOptions {
        list_only: true,
        overwrite: true,
        trackers: Some(trackers),
        ..Default::default()
    };

    let timeout_secs = req.timeout_secs.unwrap_or(18).clamp(5, 45);
    let added = tokio::time::timeout(
        Duration::from_secs(timeout_secs),
        api.api_add_torrent(add, Some(opts)),
    )
    .await
    .map_err(|_| {
        err_json(
            StatusCode::REQUEST_TIMEOUT,
            format!(
                "metadata_timeout: {}秒内未在 DHT/Tracker 中找到可用做种节点",
                timeout_secs
            ),
        )
    })?
    .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("probe failed: {}", e)))?;

    let details = added.details;
    let files: Vec<EngineTorrentFile> = details
        .files
        .unwrap_or_default()
        .into_iter()
        .enumerate()
        .map(|(index, f)| EngineTorrentFile {
            index,
            is_video: is_video_candidate(&f.name, f.length),
            is_subtitle: is_subtitle_file(&f.name),
            name: f.name,
            length: f.length,
        })
        .collect();
    let total_bytes: u64 = files.iter().map(|f| f.length).sum();
    let primary_file_index = select_primary_video_file(&files).unwrap_or(0);
    let primary_file_name = files.get(primary_file_index).map(|f| f.name.clone());
    let short_hash: String = details.info_hash.chars().take(8).collect();
    let name = details
        .name
        .unwrap_or_else(|| primary_file_name.clone().unwrap_or_else(|| format!("torrent-{}", short_hash)));

    Ok(Json(ProbeTorrentResponse {
        info_hash: details.info_hash,
        name,
        total_bytes,
        primary_file_index,
        primary_file_name,
        files,
    }))
}

async fn handle_get_torrent(
    State(state): State<Arc<AppState>>,
    Path(id_or_hash): Path<String>,
) -> Result<Json<EngineTorrentResponse>, (StatusCode, Json<ErrorBody>)> {
    let api = require_api(&state)?;
    let target = TorrentIdOrHash::parse(&id_or_hash)
        .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("invalid torrent id/hash: {}", e)))?;
    if let Ok(resp) = build_torrent_response(api, target, state.port, state.token.as_deref()) {
        return Ok(Json(resp));
    }
    if let Ok(guard) = state.pending_inits.lock() {
        let lower = id_or_hash.to_ascii_lowercase();
        if let Some(entry) = guard.get(&lower) {
            return Ok(Json(entry.to_response(state.port, state.token.as_deref())));
        }
    }
    Err(err_json(StatusCode::NOT_FOUND, "torrent not found"))
}

async fn handle_delete_torrent(
    State(state): State<Arc<AppState>>,
    Path(id_or_hash): Path<String>,
    Query(query): Query<DeleteQuery>,
) -> Result<StatusCode, (StatusCode, Json<ErrorBody>)> {
    let removed_pending = if let Ok(mut guard) = state.pending_inits.lock() {
        guard.remove(&id_or_hash.to_ascii_lowercase()).is_some()
    } else {
        false
    };
    let api = require_api(&state)?;
    let target = TorrentIdOrHash::parse(&id_or_hash)
        .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("invalid torrent id/hash: {}", e)))?;
    let res = if query.delete_files {
        api.api_torrent_action_delete(target).await
    } else {
        api.api_torrent_action_forget(target).await
    };
    if res.is_err() && !removed_pending {
        return Err(err_json(StatusCode::NOT_FOUND, "torrent not found"));
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn handle_stream_file(
    State(state): State<Arc<AppState>>,
    method: Method,
    Path((id_or_hash, file_id)): Path<(String, usize)>,
    headers: HeaderMap,
) -> Result<Response, (StatusCode, Json<ErrorBody>)> {
    let api = require_api(&state)?;
    serve_torrent_stream(api, method, &id_or_hash, file_id, &headers).await
}

/// Uses `spawn_blocking` so recursive disk walking never blocks Tokio's HTTP 206 streaming threads.
async fn handle_cache_stats(State(state): State<Arc<AppState>>) -> Json<CacheStatsResponse> {
    let cache_dir = state.cache_dir.clone();
    let (used_bytes, file_count) = tokio::task::spawn_blocking(move || compute_dir_stats(&cache_dir))
        .await
        .unwrap_or((0, 0));
    let torrent_count = state
        .api
        .as_ref()
        .map(|api| api.api_torrent_list().torrents.len())
        .unwrap_or(0);
    Json(CacheStatsResponse {
        cache_dir: state.cache_dir.to_string_lossy().to_string(),
        used_bytes,
        file_count,
        torrent_count,
    })
}

/// Runs LRU file eviction on a blocking thread pool to keep active streams stutter-free.
async fn handle_cache_prune(
    State(state): State<Arc<AppState>>,
    Json(req): Json<CachePruneRequest>,
) -> Result<Json<CachePruneResponse>, (StatusCode, Json<ErrorBody>)> {
    let mut protected = HashSet::new();
    if let Some(ref api) = state.api {
        let list = api.api_torrent_list_ext(librqbit::api::ApiTorrentListOpts { with_stats: true });
        for t in list.torrents {
            let is_live = matches!(
                t.stats.as_ref().map(|s| &s.state),
                Some(TorrentStatsState::Live)
            );
            if is_live {
                protected.insert(PathBuf::from(t.output_folder));
            }
        }
    }

    let cache_dir = state.cache_dir.clone();
    let max_bytes = req.max_bytes;
    let report = tokio::task::spawn_blocking(move || prune_cache_lru(&cache_dir, max_bytes, &protected))
        .await
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, format!("task join failed: {}", e)))?
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, format!("cache prune failed: {}", e)))?;
    Ok(Json(report))
}

/// Runs hardlink or multi-GB fallback copy on a blocking thread pool so live HTTP streams remain responsive.
async fn handle_save_torrent_file(
    State(state): State<Arc<AppState>>,
    Path(id_or_hash): Path<String>,
    Json(req): Json<SaveTorrentFileRequest>,
) -> Result<Json<SaveTorrentFileResponse>, (StatusCode, Json<ErrorBody>)> {
    let api = require_api(&state)?;
    let dest_dir = validate_safe_destination_dir(&req.destination_dir)
        .map_err(|e| err_json(StatusCode::BAD_REQUEST, e.to_string()))?;

    let target = TorrentIdOrHash::parse(&id_or_hash)
        .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("invalid torrent id/hash: {}", e)))?;
    let details = api
        .api_torrent_details(target)
        .map_err(|e| err_json(StatusCode::NOT_FOUND, format!("torrent not found: {}", e)))?;
    let files = details.files.unwrap_or_default();
    let file = files
        .get(req.file_index)
        .ok_or_else(|| err_json(StatusCode::BAD_REQUEST, "file_index out of range"))?;

    let mut source_path = PathBuf::from(&details.output_folder);
    for comp in &file.components {
        source_path.push(comp);
    }
    let fallback = PathBuf::from(&details.output_folder).join(&file.name);

    let resp = tokio::task::spawn_blocking(move || {
        let resolved = if source_path.exists() {
            source_path
        } else if fallback.exists() {
            fallback
        } else {
            return Err(std::io::Error::new(
                std::io::ErrorKind::NotFound,
                "cached torrent file does not exist on disk yet",
            ));
        };
        save_file_hardlink_or_copy(&resolved, &dest_dir)
    })
    .await
    .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, format!("task join failed: {}", e)))?
    .map_err(|e| {
        let status = if e.kind() == std::io::ErrorKind::NotFound {
            StatusCode::CONFLICT
        } else {
            StatusCode::INTERNAL_SERVER_ERROR
        };
        err_json(status, format!("save failed: {}", e))
    })?;

    Ok(Json(resp))
}

fn build_torrent_response(
    api: &Api,
    target: TorrentIdOrHash,
    port: u16,
    token: Option<&str>,
) -> Result<EngineTorrentResponse, String> {
    let details = api
        .api_torrent_details(target)
        .map_err(|e| format!("torrent details error: {}", e))?;
    let stats = api
        .api_stats_v1(target)
        .map_err(|e| format!("torrent stats error: {}", e))?;

    let files: Vec<EngineTorrentFile> = details
        .files
        .unwrap_or_default()
        .into_iter()
        .enumerate()
        .map(|(index, f)| EngineTorrentFile {
            index,
            is_video: is_video_candidate(&f.name, f.length),
            is_subtitle: is_subtitle_file(&f.name),
            name: f.name,
            length: f.length,
        })
        .collect();

    let primary_file_index = select_primary_video_file(&files).unwrap_or(0);

    let (peers, seeders, dl_bps, ul_bps) = if let Some(ref live) = stats.live {
        (
            live.snapshot.peer_stats.live,
            live.snapshot.peer_stats.live_seeders,
            live.download_speed.as_bytes(),
            live.upload_speed.as_bytes(),
        )
    } else {
        (0, 0, 0, 0)
    };

    let state_label = match stats.state {
        TorrentStatsState::Initializing { .. } => "initializing",
        TorrentStatsState::Live => "live",
        TorrentStatsState::Paused => "paused",
        TorrentStatsState::Error => "error",
    }
    .to_string();

    let buffered_ranges = match api.api_dump_haves(target) {
        Ok((bf, total_pieces)) => {
            let bits: Vec<bool> = (0..total_pieces as usize)
                .map(|idx| bf.get(idx).map(|b| *b).unwrap_or(false))
                .collect();
            coalesce_bitfield_ranges(&bits)
        }
        Err(_) => Vec::new(),
    };

    let mut stream_url = format!(
        "http://127.0.0.1:{}/stream/{}/{}",
        port, details.info_hash, primary_file_index
    );
    if let Some(tok) = token {
        if !tok.is_empty() {
            stream_url.push_str(&format!("?token={}", tok));
        }
    }

    let short_hash: String = details.info_hash.chars().take(8).collect();
    let name = details
        .name
        .unwrap_or_else(|| format!("torrent-{}", short_hash));

    Ok(EngineTorrentResponse {
        id: details.id,
        info_hash: details.info_hash,
        name,
        state: state_label,
        stream_url,
        primary_file_index,
        peers,
        seeders,
        download_bytes_per_sec: dl_bps,
        upload_bytes_per_sec: ul_bps,
        progress_bytes: stats.progress_bytes,
        total_bytes: stats.total_bytes,
        finished: stats.finished,
        buffered_ranges,
        files,
        status_message: None,
        error_message: None,
        trackers_count: None,
    })
}

pub fn require_api(state: &AppState) -> Result<&Api, (StatusCode, Json<ErrorBody>)> {
    state
        .api
        .as_ref()
        .ok_or_else(|| err_json(StatusCode::SERVICE_UNAVAILABLE, "librqbit session not initialized"))
}

pub fn err_json(status: StatusCode, msg: impl Into<String>) -> (StatusCode, Json<ErrorBody>) {
    (status, Json(ErrorBody { error: msg.into() }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::Request;
    use tower::ServiceExt;

    #[tokio::test]
    async fn test_auth_middleware_and_health_route() {
        let state = AppState {
            api: None,
            token: Some("zreel-secret-token".to_string()),
            port: 19527,
            cache_dir: PathBuf::from("/tmp/zreel-test"),
            bind_device: None,
            lan_cast: Arc::new(Mutex::new(None)),
            pending_inits: Arc::new(StdMutex::new(HashMap::new())),
        };
        let app = build_router(state);

        let unauth = app
            .clone()
            .oneshot(Request::builder().uri("/health").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(unauth.status(), StatusCode::UNAUTHORIZED);

        let auth = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/health")
                    .header("Authorization", "Bearer zreel-secret-token")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(auth.status(), StatusCode::OK);

        let query_auth = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/health?token=zreel-secret-token")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(query_auth.status(), StatusCode::OK);

        let sse_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/events?token=zreel-secret-token")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(sse_resp.status(), StatusCode::OK);
        assert_eq!(
            sse_resp
                .headers()
                .get(http::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok()),
            Some("text/event-stream")
        );

        let bad_file_cast = app
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/cast/grant-file")
                    .header("Authorization", "Bearer zreel-secret-token")
                    .header("Content-Type", "application/json")
                    .body(Body::from(r#"{"file_path":"../etc/passwd"}"#))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(bad_file_cast.status(), StatusCode::BAD_REQUEST);
    }

    #[test]
    fn test_enrich_magnet_with_trackers_appends_and_deduplicates() {
        let bare = "magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10";
        let trackers = vec![
            "udp://tracker.opentrackr.org:1337/announce".to_string(),
            "udp://tracker.opentrackr.org:1337/announce".to_string(),
            "https://tracker.tamersunion.org:443/announce".to_string(),
        ];
        let enriched = enrich_magnet_with_trackers(bare, &trackers);
        assert!(enriched.starts_with(bare));
        assert!(enriched.contains("&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce"));
        assert!(enriched.contains("&tr=https%3A%2F%2Ftracker.tamersunion.org%3A443%2Fannounce"));
        assert_eq!(enriched.matches("&tr=").count(), 2);

        // Re-enriching should not duplicate existing trackers
        let enriched_again = enrich_magnet_with_trackers(&enriched, &trackers);
        assert_eq!(enriched_again.matches("&tr=").count(), 2);

        // Non-magnet URLs are returned untouched
        let http_url = "https://example.com/movie.torrent";
        assert_eq!(enrich_magnet_with_trackers(http_url, &trackers), http_url);
    }
}
