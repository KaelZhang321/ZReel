use std::path::{Component, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::extract::{Path, State};
use axum::http::{HeaderMap, Method, StatusCode};
use axum::response::IntoResponse;
use axum::routing::get;
use axum::{Json, Router};
use tokio::net::TcpListener;
use tokio::sync::oneshot;

use crate::auth::{constant_time_eq, generate_secure_token_hex};
use crate::models::{CastFileGrantRequest, CastGrantRequest, CastGrantResponse, ErrorBody};
use crate::routes::{err_json, require_api, AppState};
use crate::streaming::{serve_local_file_stream, serve_torrent_stream};

const CAST_GRANT_TTL: Duration = Duration::from_secs(4 * 60 * 60);

pub struct ActiveLanCast {
    pub shutdown_tx: Option<oneshot::Sender<()>>,
}

/// Opt-in LAN read-only DLNA stream gate: binds `0.0.0.0:0` ONLY when explicitly granted,
/// protected by a 256-bit OS CSPRNG token and single-stream whitelist, with automatic 4h TTL expiry.
pub async fn handle_cast_grant(
    State(state): State<Arc<AppState>>,
    Json(req): Json<CastGrantRequest>,
) -> Result<Json<CastGrantResponse>, (StatusCode, Json<ErrorBody>)> {
    let api_for_cast = require_api(&state)?.clone();
    let mut guard = state.lan_cast.lock().await;

    if let Some(mut prev) = guard.take() {
        if let Some(tx) = prev.shutdown_tx.take() {
            let _ = tx.send(());
        }
    }

    let final_token = generate_secure_token_hex()
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    let listener = TcpListener::bind("0.0.0.0:0")
        .await
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, format!("LAN cast bind failed: {}", e)))?;
    let final_port = listener
        .local_addr()
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?
        .port();

    let tok_for_handler = final_token.clone();
    let hash_for_handler = req.info_hash.clone();
    let file_for_handler = req.file_index;
    let expires_at = Instant::now() + CAST_GRANT_TTL;

    let handler = move |method: Method,
                        Path((tok, hash, file_id)): Path<(String, String, usize)>,
                        headers: HeaderMap| {
        let api_ref = api_for_cast.clone();
        let exp_tok = tok_for_handler.clone();
        let exp_hash = hash_for_handler.clone();
        async move {
            if Instant::now() > expires_at
                || !constant_time_eq(tok.as_bytes(), exp_tok.as_bytes())
                || hash != exp_hash
                || file_id != file_for_handler
            {
                return (
                    StatusCode::FORBIDDEN,
                    Json(ErrorBody {
                        error: "cast_forbidden".to_string(),
                    }),
                )
                    .into_response();
            }
            match serve_torrent_stream(&api_ref, method, &hash, file_id, &headers).await {
                Ok(resp) => resp,
                Err(err) => err.into_response(),
            }
        }
    };

    let clean_router = Router::new().route(
        "/cast/{token}/{id_or_hash}/{file_id}",
        get(handler.clone()).head(handler),
    );

    let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
    tokio::spawn(async move {
        let _ = axum::serve(listener, clean_router)
            .with_graceful_shutdown(async {
                tokio::select! {
                    _ = shutdown_rx => {},
                    _ = tokio::time::sleep(CAST_GRANT_TTL) => {},
                }
            })
            .await;
    });

    let grant = CastGrantResponse {
        stream_path: format!("/cast/{}/{}/{}", final_token, req.info_hash, req.file_index),
        cast_token: final_token,
        lan_port: final_port,
        info_hash: req.info_hash,
        file_index: req.file_index,
    };
    *guard = Some(ActiveLanCast {
        shutdown_tx: Some(shutdown_tx),
    });

    Ok(Json(grant))
}

pub fn validate_cast_file_path(raw: &str) -> Result<PathBuf, &'static str> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("file_path must not be empty");
    }
    let path = PathBuf::from(trimmed);
    if !path.is_absolute() {
        return Err("file_path must be an absolute path");
    }
    if path.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err("file_path must not contain '..'");
    }
    let meta = std::fs::metadata(&path).map_err(|_| "file_path does not exist")?;
    if !meta.is_file() {
        return Err("file_path must point to a regular file");
    }
    Ok(path)
}

/// Opt-in LAN read-only DLNA gate for a single local video file (256-bit CSPRNG token + 4h TTL).
pub async fn handle_cast_grant_file(
    State(state): State<Arc<AppState>>,
    Json(req): Json<CastFileGrantRequest>,
) -> Result<Json<CastGrantResponse>, (StatusCode, Json<ErrorBody>)> {
    let file_path = validate_cast_file_path(&req.file_path)
        .map_err(|e| err_json(StatusCode::BAD_REQUEST, e))?;

    let mut guard = state.lan_cast.lock().await;
    if let Some(mut prev) = guard.take() {
        if let Some(tx) = prev.shutdown_tx.take() {
            let _ = tx.send(());
        }
    }

    let final_token = generate_secure_token_hex()
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    let listener = TcpListener::bind("0.0.0.0:0")
        .await
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, format!("LAN cast bind failed: {}", e)))?;
    let final_port = listener
        .local_addr()
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?
        .port();

    let tok_for_handler = final_token.clone();
    let path_for_handler = Arc::new(file_path);
    let expires_at = Instant::now() + CAST_GRANT_TTL;

    let handler = move |method: Method, Path(tok): Path<String>, headers: HeaderMap| {
        let exp_tok = tok_for_handler.clone();
        let file_ref = Arc::clone(&path_for_handler);
        async move {
            if Instant::now() > expires_at || !constant_time_eq(tok.as_bytes(), exp_tok.as_bytes())
            {
                return (
                    StatusCode::FORBIDDEN,
                    Json(ErrorBody {
                        error: "cast_forbidden".to_string(),
                    }),
                )
                    .into_response();
            }
            match serve_local_file_stream(&file_ref, method, &headers).await {
                Ok(resp) => resp,
                Err(err) => err.into_response(),
            }
        }
    };

    let clean_router = Router::new().route("/cast/file/{token}", get(handler.clone()).head(handler));

    let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
    tokio::spawn(async move {
        let _ = axum::serve(listener, clean_router)
            .with_graceful_shutdown(async {
                tokio::select! {
                    _ = shutdown_rx => {},
                    _ = tokio::time::sleep(CAST_GRANT_TTL) => {},
                }
            })
            .await;
    });

    let grant = CastGrantResponse {
        stream_path: format!("/cast/file/{}", final_token),
        cast_token: final_token,
        lan_port: final_port,
        info_hash: "local-file".to_string(),
        file_index: 0,
    };
    *guard = Some(ActiveLanCast {
        shutdown_tx: Some(shutdown_tx),
    });

    Ok(Json(grant))
}

pub async fn handle_cast_revoke(State(state): State<Arc<AppState>>) -> StatusCode {
    let mut guard = state.lan_cast.lock().await;
    if let Some(mut active) = guard.take() {
        if let Some(tx) = active.shutdown_tx.take() {
            let _ = tx.send(());
        }
    }
    StatusCode::NO_CONTENT
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_validate_cast_file_path_rejects_traversal_and_dirs() {
        assert!(validate_cast_file_path("").is_err());
        assert!(validate_cast_file_path("relative/video.mp4").is_err());
        assert!(validate_cast_file_path("/tmp/../etc/passwd").is_err());
        assert!(validate_cast_file_path("/tmp").is_err());

        let tmp = std::env::temp_dir().join(format!("zreel-cast-test-{}.mp4", std::process::id()));
        std::fs::write(&tmp, b"ftypisom").unwrap();
        assert!(validate_cast_file_path(tmp.to_str().unwrap()).is_ok());
        let _ = std::fs::remove_file(&tmp);
    }
}
