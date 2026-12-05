use std::io::SeekFrom;
use std::path::Path;
use std::time::Duration;

use axum::body::Body;
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use librqbit::api::TorrentIdOrHash;
use librqbit::Api;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncSeek, AsyncSeekExt};
use tokio_util::io::ReaderStream;
use tracing::debug;

use crate::models::{EngineTorrentFile, ErrorBody};

pub fn is_video_candidate(path: &str, length: u64) -> bool {
    let lower = path.to_ascii_lowercase();
    let is_video_ext = [
        ".mkv", ".mp4", ".mov", ".avi", ".ts", ".m2ts", ".webm", ".wmv", ".flv",
    ]
    .iter()
    .any(|ext| lower.ends_with(ext));
    is_video_ext && !lower.contains("sample") && !lower.contains("trailer") && length >= 10_000_000
}

pub fn is_subtitle_file(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    [".srt", ".ass", ".ssa", ".vtt"]
        .iter()
        .any(|ext| lower.ends_with(ext))
}

pub fn select_primary_video_file(files: &[EngineTorrentFile]) -> Option<usize> {
    files
        .iter()
        .filter(|f| f.is_video)
        .max_by_key(|f| f.length)
        .or_else(|| files.iter().max_by_key(|f| f.length))
        .map(|f| f.index)
}

pub fn coalesce_bitfield_ranges(pieces: &[bool]) -> Vec<[f64; 2]> {
    let total = pieces.len();
    if total == 0 {
        return Vec::new();
    }
    let mut ranges = Vec::new();
    let mut run_start: Option<usize> = None;
    for (idx, &have) in pieces.iter().enumerate() {
        match (run_start, have) {
            (None, true) => run_start = Some(idx),
            (Some(start), false) => {
                ranges.push([start as f64 / total as f64, idx as f64 / total as f64]);
                run_start = None;
            }
            _ => {}
        }
    }
    if let Some(start) = run_start {
        ranges.push([start as f64 / total as f64, 1.0]);
    }
    ranges
}

pub fn parse_byte_range(header: &str, total_len: u64) -> Option<(u64, u64)> {
    if total_len == 0 {
        return None;
    }
    let spec = header.strip_prefix("bytes=")?;
    let first_range = spec.split(',').next()?.trim();
    let (start_str, end_str) = first_range.split_once('-')?;

    if start_str.is_empty() {
        let suffix = end_str.parse::<u64>().ok()?;
        if suffix == 0 {
            return None;
        }
        let start = total_len.saturating_sub(suffix);
        return Some((start, total_len - 1));
    }

    let start = start_str.parse::<u64>().ok()?;
    if start >= total_len {
        return None;
    }
    let end = if end_str.is_empty() {
        total_len - 1
    } else {
        end_str.parse::<u64>().ok()?.min(total_len - 1)
    };
    if start <= end {
        Some((start, end))
    } else {
        None
    }
}

#[cfg(test)]
pub fn extract_btih(magnet: &str) -> Option<String> {
    let lower = magnet.to_ascii_lowercase();
    let marker = "xt=urn:btih:";
    let idx = lower.find(marker)?;
    let rest = &lower[idx + marker.len()..];
    let hash: String = rest
        .chars()
        .take_while(|c| c.is_ascii_alphanumeric())
        .collect();
    if hash.len() == 40 || hash.len() == 32 {
        Some(hash)
    } else {
        None
    }
}

pub fn guess_mime_from_path(path: &Path) -> &'static str {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .as_deref()
    {
        Some("mp4") | Some("m4v") => "video/mp4",
        Some("mkv") => "video/x-matroska",
        Some("mov") => "video/quicktime",
        Some("webm") => "video/webm",
        Some("avi") => "video/x-msvideo",
        Some("ts") | Some("m2ts") => "video/mp2t",
        Some("wmv") => "video/x-ms-wmv",
        Some("flv") => "video/x-flv",
        _ => "application/octet-stream",
    }
}

/// Immediately nudges librqbit's piece scheduler to prioritize head (container header / EBML)
/// and tail (MP4 `moov` / MKV `Cues` seek index) for instant start and scrubbable seeking.
pub fn spawn_head_tail_prefetch(api: Api, target: TorrentIdOrHash, file_id: usize) {
    tokio::spawn(async move {
        let work = async {
            let Ok(mut stream) = api.api_stream(target, file_id).await else {
                return;
            };
            let total_len = stream.len();
            if total_len == 0 {
                return;
            }
            let chunk = 65_536usize.min(total_len as usize);
            let mut buf = vec![0u8; chunk];
            let _ = stream.read(&mut buf).await;

            if total_len > 131_072 {
                let tail_offset = total_len.saturating_sub(65_536);
                if stream.seek(SeekFrom::Start(tail_offset)).await.is_ok() {
                    let _ = stream.read(&mut buf).await;
                }
            }
            debug!("Completed head+tail prefetch for file {} ({} bytes)", file_id, total_len);
        };
        let _ = tokio::time::timeout(Duration::from_secs(20), work).await;
    });
}

async fn serve_seekable_stream<R>(
    mut stream: R,
    total_len: u64,
    mime: &str,
    method: Method,
    headers: &HeaderMap,
) -> Result<Response, (StatusCode, Json<ErrorBody>)>
where
    R: AsyncRead + AsyncSeek + Unpin + Send + 'static,
{
    let mut out_headers = HeaderMap::new();
    out_headers.insert(http::header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
    out_headers.insert("transferMode.dlna.org", HeaderValue::from_static("Streaming"));
    out_headers.insert(
        http::header::CONTENT_TYPE,
        HeaderValue::from_str(mime)
            .unwrap_or_else(|_| HeaderValue::from_static("application/octet-stream")),
    );

    let range_header = headers
        .get(http::header::RANGE)
        .and_then(|v| v.to_str().ok());

    if let Some(raw_range) = range_header {
        let Some((start, end)) = parse_byte_range(raw_range, total_len) else {
            out_headers.insert(
                http::header::CONTENT_RANGE,
                HeaderValue::from_str(&format!("bytes */{}", total_len)).unwrap(),
            );
            return Ok((StatusCode::RANGE_NOT_SATISFIABLE, out_headers, Body::empty()).into_response());
        };

        let content_len = end - start + 1;
        out_headers.insert(
            http::header::CONTENT_LENGTH,
            HeaderValue::from_str(&content_len.to_string()).unwrap(),
        );
        out_headers.insert(
            http::header::CONTENT_RANGE,
            HeaderValue::from_str(&format!("bytes {}-{}/{}", start, end, total_len)).unwrap(),
        );

        if method == Method::HEAD {
            return Ok((StatusCode::PARTIAL_CONTENT, out_headers, Body::empty()).into_response());
        }

        stream.seek(SeekFrom::Start(start)).await.map_err(|e| {
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(ErrorBody {
                    error: format!("seek failed: {}", e),
                }),
            )
        })?;

        let limited: Box<dyn AsyncRead + Send + Unpin> = Box::new(stream.take(content_len));
        let reader_stream = ReaderStream::with_capacity(limited, 65536);
        Ok((StatusCode::PARTIAL_CONTENT, out_headers, Body::from_stream(reader_stream)).into_response())
    } else {
        out_headers.insert(
            http::header::CONTENT_LENGTH,
            HeaderValue::from_str(&total_len.to_string()).unwrap(),
        );
        if method == Method::HEAD {
            return Ok((StatusCode::OK, out_headers, Body::empty()).into_response());
        }
        let reader_stream = ReaderStream::with_capacity(stream, 65536);
        Ok((StatusCode::OK, out_headers, Body::from_stream(reader_stream)).into_response())
    }
}

pub async fn serve_local_file_stream(
    path: &Path,
    method: Method,
    headers: &HeaderMap,
) -> Result<Response, (StatusCode, Json<ErrorBody>)> {
    let file = tokio::fs::File::open(path).await.map_err(|e| {
        (
            StatusCode::NOT_FOUND,
            Json(ErrorBody {
                error: format!("local file unavailable: {}", e),
            }),
        )
    })?;
    let meta = file.metadata().await.map_err(|e| {
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(ErrorBody {
                error: format!("metadata read failed: {}", e),
            }),
        )
    })?;
    let mime = guess_mime_from_path(path);
    serve_seekable_stream(file, meta.len(), mime, method, headers).await
}

pub async fn serve_torrent_stream(
    api: &Api,
    method: Method,
    id_or_hash: &str,
    file_id: usize,
    headers: &HeaderMap,
) -> Result<Response, (StatusCode, Json<ErrorBody>)> {
    let target = TorrentIdOrHash::parse(id_or_hash).map_err(|e| {
        (
            StatusCode::BAD_REQUEST,
            Json(ErrorBody {
                error: format!("invalid torrent id/hash: {}", e),
            }),
        )
    })?;

    let file_stream = api.api_stream(target, file_id).await.map_err(|e| {
        (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(ErrorBody {
                error: format!("stream unavailable: {}", e),
            }),
        )
    })?;

    let total_len = file_stream.len();
    let mime = api
        .torrent_file_mime_type(target, file_id)
        .unwrap_or("application/octet-stream");
    serve_seekable_stream(file_stream, total_len, mime, method, headers).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_parse_byte_range_valid_open_and_suffix() {
        assert_eq!(parse_byte_range("bytes=0-9", 100), Some((0, 9)));
        assert_eq!(parse_byte_range("bytes=50-", 100), Some((50, 99)));
        assert_eq!(parse_byte_range("bytes=90-500", 100), Some((90, 99)));
        assert_eq!(parse_byte_range("bytes=-20", 100), Some((80, 99)));
        assert_eq!(parse_byte_range("bytes=120-130", 100), None);
        assert_eq!(parse_byte_range("bytes=0-1", 0), None);
    }

    #[test]
    fn test_extract_btih() {
        let m = "magnet:?xt=urn:btih:8A7F2C91E34A8A7F2C91E34A8A7F2C91E34A0001&dn=Dune.2024";
        assert_eq!(
            extract_btih(m).as_deref(),
            Some("8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001")
        );
    }

    #[test]
    fn test_select_primary_video_file_skips_sample() {
        let files = vec![
            EngineTorrentFile {
                index: 0,
                name: "Sample/movie-sample.mkv".into(),
                length: 50_000_000,
                is_video: is_video_candidate("Sample/movie-sample.mkv", 50_000_000),
                is_subtitle: is_subtitle_file("Sample/movie-sample.mkv"),
            },
            EngineTorrentFile {
                index: 1,
                name: "Dune.Part.Two.2024.2160p.mkv".into(),
                length: 19_000_000_000,
                is_video: is_video_candidate("Dune.Part.Two.2024.2160p.mkv", 19_000_000_000),
                is_subtitle: is_subtitle_file("Dune.Part.Two.2024.2160p.mkv"),
            },
            EngineTorrentFile {
                index: 2,
                name: "Dune.Part.Two.2024.chs.srt".into(),
                length: 120_000,
                is_video: is_video_candidate("Dune.Part.Two.2024.chs.srt", 120_000),
                is_subtitle: is_subtitle_file("Dune.Part.Two.2024.chs.srt"),
            },
        ];
        assert!(!files[0].is_video);
        assert!(files[1].is_video);
        assert!(!files[2].is_video);
        assert!(files[2].is_subtitle);
        assert_eq!(select_primary_video_file(&files), Some(1));
    }

    #[test]
    fn test_coalesce_bitfield_ranges() {
        let bits = vec![true, true, false, false, true, false, true, true, true, true];
        let ranges = coalesce_bitfield_ranges(&bits);
        assert_eq!(ranges, vec![[0.0, 0.2], [0.4, 0.5], [0.6, 1.0]]);
    }

    #[test]
    fn test_guess_mime_from_path() {
        assert_eq!(guess_mime_from_path(Path::new("/tmp/movie.mp4")), "video/mp4");
        assert_eq!(guess_mime_from_path(Path::new("/tmp/movie.MKV")), "video/x-matroska");
        assert_eq!(guess_mime_from_path(Path::new("/tmp/movie.mov")), "video/quicktime");
        assert_eq!(guess_mime_from_path(Path::new("/tmp/unknown.bin")), "application/octet-stream");
    }
}
