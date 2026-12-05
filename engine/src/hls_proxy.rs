use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;

use axum::body::Body;
use axum::extract::{Query, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde::Deserialize;
use tracing::debug;
use url::Url;

use crate::models::ErrorBody;
use crate::routes::{err_json, AppState};

#[derive(Deserialize)]
pub struct HlsProxyQuery {
    pub url: String,
    #[serde(default = "default_ad_filter")]
    pub ad_filter: bool,
    pub referer: Option<String>,
    pub ua: Option<String>,
}

fn default_ad_filter() -> bool {
    true
}

/// Validates that an upstream URL is safe to fetch (HTTP/HTTPS only, blocking private/loopback/link-local hosts).
pub fn validate_proxy_url(raw: &str) -> Result<Url, String> {
    let parsed = Url::parse(raw.trim()).map_err(|e| format!("invalid url: {}", e))?;
    match parsed.scheme() {
        "http" | "https" => {}
        other => return Err(format!("unsupported scheme: {}", other)),
    }
    let host = parsed
        .host_str()
        .ok_or_else(|| "missing host".to_string())?
        .to_ascii_lowercase();
    if host == "localhost"
        || host.ends_with(".local")
        || host.ends_with(".internal")
        || host == "0.0.0.0"
    {
        return Err("blocked local hostname".to_string());
    }
    if let Ok(ip) = host.trim_matches(['[', ']']).parse::<IpAddr>() {
        if is_private_ip(ip) {
            return Err("blocked private ip address".to_string());
        }
    }
    Ok(parsed)
}

fn is_private_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            v4.is_loopback()
                || v4.is_private()
                || v4.is_link_local()
                || v4.is_unspecified()
                || v4.is_broadcast()
                || (v4.octets()[0] == 100 && (v4.octets()[1] & 0b1100_0000) == 64) // CGNAT
        }
        IpAddr::V6(v6) => {
            v6.is_loopback()
                || v6.is_unspecified()
                || (v6.segments()[0] & 0xfe00) == 0xfc00 // ULA
                || (v6.segments()[0] & 0xffc0) == 0xfe80 // link-local
        }
    }
}

fn percent_encode_param(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len() + 16);
    for b in raw.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

fn build_proxy_url(
    port: u16,
    token: Option<&str>,
    target: &str,
    ad_filter: bool,
    referer: Option<&str>,
    ua: Option<&str>,
) -> String {
    let mut out = format!(
        "http://127.0.0.1:{}/api/v1/hls/proxy?url={}&ad_filter={}",
        port,
        percent_encode_param(target),
        if ad_filter { "true" } else { "false" }
    );
    if let Some(r) = referer.filter(|s| !s.is_empty()) {
        out.push_str("&referer=");
        out.push_str(&percent_encode_param(r));
    }
    if let Some(u) = ua.filter(|s| !s.is_empty()) {
        out.push_str("&ua=");
        out.push_str(&percent_encode_param(u));
    }
    if let Some(tok) = token.filter(|s| !s.is_empty()) {
        out.push_str("&token=");
        out.push_str(&percent_encode_param(tok));
    }
    out
}

#[derive(Clone, Debug)]
struct PlaylistSegment {
    prefix_lines: Vec<String>,
    duration: f64,
    resolved_url: String,
}

#[derive(Clone, Debug)]
struct DiscontinuityBlock {
    preceded_by_discontinuity: bool,
    segments: Vec<PlaylistSegment>,
}

impl DiscontinuityBlock {
    fn total_duration(&self) -> f64 {
        self.segments.iter().map(|s| s.duration).sum()
    }

    fn contains_ad_pattern(&self) -> bool {
        const AD_MARKERS: &[&str] = &[
            "/ad/", "/ads/", "advert", "guanggao", "promo", "macao", "casino", "betting",
        ];
        self.segments.iter().any(|seg| {
            let lower = seg.resolved_url.to_ascii_lowercase();
            AD_MARKERS.iter().any(|m| lower.contains(m))
        })
    }

    fn dominant_host(&self) -> Option<String> {
        let mut counts: HashMap<String, usize> = HashMap::new();
        for seg in &self.segments {
            if let Ok(u) = Url::parse(&seg.resolved_url) {
                if let Some(h) = u.host_str() {
                    *counts.entry(h.to_ascii_lowercase()).or_insert(0) += 1;
                }
            }
        }
        counts.into_iter().max_by_key(|(_, c)| *c).map(|(h, _)| h)
    }
}

fn rewrite_uri_attribute(line: &str, base: &Url, proxy_fn: &dyn Fn(&str, bool) -> String) -> String {
    let Some(start_key) = line.find("URI=\"") else {
        return line.to_string();
    };
    let uri_start = start_key + 5;
    let Some(rel_end) = line[uri_start..].find('"') else {
        return line.to_string();
    };
    let raw_uri = &line[uri_start..uri_start + rel_end];
    let resolved = base
        .join(raw_uri)
        .map(|u| u.to_string())
        .unwrap_or_else(|_| raw_uri.to_string());
    let is_playlist = resolved.to_ascii_lowercase().contains(".m3u8");
    let final_uri = proxy_fn(&resolved, is_playlist);
    format!(
        "{}{}{}",
        &line[..uri_start],
        final_uri,
        &line[uri_start + rel_end..]
    )
}

/// Rewrites relative URIs in an M3U8 playlist and strips injected `#EXT-X-DISCONTINUITY`
/// ad-segment blocks (LibreTV-inspired ad filter) while preserving main video playback.
pub fn filter_and_rewrite_m3u8(
    raw_playlist: &str,
    base_url: &Url,
    port: u16,
    token: Option<&str>,
    ad_filter: bool,
    referer: Option<&str>,
    ua: Option<&str>,
) -> (String, usize) {
    let force_segment_proxy = referer.is_some() || ua.is_some();
    let proxy_or_direct = |resolved: &str, is_playlist: bool| -> String {
        if is_playlist || force_segment_proxy {
            build_proxy_url(port, token, resolved, ad_filter, referer, ua)
        } else {
            resolved.to_string()
        }
    };

    // Master playlist detection (`#EXT-X-STREAM-INF`): rewrite variant URLs back through proxy
    if raw_playlist.contains("#EXT-X-STREAM-INF") {
        let mut out = Vec::new();
        let mut next_is_variant = false;
        for raw_line in raw_playlist.lines() {
            let line = raw_line.trim();
            if line.is_empty() {
                continue;
            }
            if line.starts_with("#EXT-X-STREAM-INF") {
                next_is_variant = true;
                out.push(line.to_string());
            } else if line.starts_with("#EXT-X-MEDIA") || line.starts_with("#EXT-X-KEY") {
                out.push(rewrite_uri_attribute(line, base_url, &proxy_or_direct));
            } else if !line.starts_with('#') && next_is_variant {
                next_is_variant = false;
                let resolved = base_url
                    .join(line)
                    .map(|u| u.to_string())
                    .unwrap_or_else(|_| line.to_string());
                out.push(proxy_or_direct(&resolved, true));
            } else {
                out.push(line.to_string());
            }
        }
        return (out.join("\n") + "\n", 0);
    }

    // Media playlist: parse header, discontinuity blocks, and footer
    let mut header_lines: Vec<String> = Vec::new();
    let mut footer_lines: Vec<String> = Vec::new();
    let mut blocks: Vec<DiscontinuityBlock> = Vec::new();
    let mut current_block = DiscontinuityBlock {
        preceded_by_discontinuity: false,
        segments: Vec::new(),
    };
    let mut pending_seg_tags: Vec<String> = Vec::new();
    let mut pending_duration: f64 = 0.0;
    let mut seen_first_segment_tag = false;

    for raw_line in raw_playlist.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        if line == "#EXT-X-ENDLIST" {
            footer_lines.push(line.to_string());
            continue;
        }
        if line == "#EXT-X-DISCONTINUITY" {
            seen_first_segment_tag = true;
            if !current_block.segments.is_empty() {
                blocks.push(current_block);
            }
            current_block = DiscontinuityBlock {
                preceded_by_discontinuity: true,
                segments: Vec::new(),
            };
            continue;
        }

        if line.starts_with("#EXTINF:") {
            seen_first_segment_tag = true;
            let dur_str = line
                .trim_start_matches("#EXTINF:")
                .split(',')
                .next()
                .unwrap_or("0")
                .trim();
            pending_duration = dur_str.parse::<f64>().unwrap_or(0.0);
            pending_seg_tags.push(line.to_string());
        } else if line.starts_with("#EXT-X-KEY") || line.starts_with("#EXT-X-MAP") {
            let rewritten = rewrite_uri_attribute(line, base_url, &proxy_or_direct);
            if seen_first_segment_tag {
                pending_seg_tags.push(rewritten);
            } else {
                header_lines.push(rewritten);
            }
        } else if line.starts_with('#') {
            if seen_first_segment_tag {
                pending_seg_tags.push(line.to_string());
            } else {
                header_lines.push(line.to_string());
            }
        } else {
            seen_first_segment_tag = true;
            let resolved = base_url
                .join(line)
                .map(|u| u.to_string())
                .unwrap_or_else(|_| line.to_string());
            current_block.segments.push(PlaylistSegment {
                prefix_lines: std::mem::take(&mut pending_seg_tags),
                duration: pending_duration,
                resolved_url: resolved,
            });
            pending_duration = 0.0;
        }
    }
    if !current_block.segments.is_empty() {
        blocks.push(current_block);
    }

    let total_segments: usize = blocks.iter().map(|b| b.segments.len()).sum();
    let mut host_counts: HashMap<String, usize> = HashMap::new();
    for b in &blocks {
        for seg in &b.segments {
            if let Ok(u) = Url::parse(&seg.resolved_url) {
                if let Some(h) = u.host_str() {
                    *host_counts.entry(h.to_ascii_lowercase()).or_insert(0) += 1;
                }
            }
        }
    }
    let main_host = host_counts
        .into_iter()
        .max_by_key(|(_, c)| *c)
        .map(|(h, _)| h);

    let mut stripped_segments = 0usize;
    let mut kept_blocks: Vec<&DiscontinuityBlock> = Vec::with_capacity(blocks.len());
    if ad_filter && blocks.len() > 1 {
        for (idx, block) in blocks.iter().enumerate() {
            let dur = block.total_duration();
            let foreign_host = match (&main_host, block.dominant_host()) {
                (Some(main), Some(bh)) => main != &bh,
                _ => false,
            };
            let is_sandwiched_midroll = idx > 0
                && idx + 1 < blocks.len()
                && block.preceded_by_discontinuity
                && dur <= 35.0
                && block.segments.len() <= 8;
            let is_injected_ad = block.contains_ad_pattern()
                || is_sandwiched_midroll
                || (idx > 0 && foreign_host && dur <= 60.0);

            if is_injected_ad {
                stripped_segments += block.segments.len();
            } else {
                kept_blocks.push(block);
            }
        }
        // Safety valve: never drop > 50% of the playlist
        if total_segments > 0 && stripped_segments * 2 > total_segments {
            kept_blocks = blocks.iter().collect();
            stripped_segments = 0;
        }
    } else {
        kept_blocks = blocks.iter().collect();
    }

    let mut out = header_lines;
    for (idx, block) in kept_blocks.iter().enumerate() {
        if idx > 0 && block.preceded_by_discontinuity {
            out.push("#EXT-X-DISCONTINUITY".to_string());
        }
        for seg in &block.segments {
            out.extend(seg.prefix_lines.iter().cloned());
            let is_playlist = seg.resolved_url.to_ascii_lowercase().contains(".m3u8");
            out.push(proxy_or_direct(&seg.resolved_url, is_playlist));
        }
    }
    out.extend(footer_lines);
    (out.join("\n") + "\n", stripped_segments)
}

pub async fn handle_hls_proxy(
    State(state): State<Arc<AppState>>,
    Query(query): Query<HlsProxyQuery>,
) -> Result<Response, (StatusCode, Json<ErrorBody>)> {
    let upstream_url = validate_proxy_url(&query.url)
        .map_err(|e| err_json(StatusCode::BAD_REQUEST, format!("invalid proxy url: {}", e)))?;

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .redirect(reqwest::redirect::Policy::limited(5))
        .build()
        .map_err(|e| err_json(StatusCode::INTERNAL_SERVER_ERROR, format!("http client error: {}", e)))?;

    let ua = query.ua.as_deref().unwrap_or(
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
    );
    let mut req = client.get(upstream_url.clone()).header("User-Agent", ua);
    if let Some(ref referer) = query.referer {
        if !referer.trim().is_empty() {
            req = req.header("Referer", referer.trim());
        }
    }

    let resp = req
        .send()
        .await
        .map_err(|e| err_json(StatusCode::BAD_GATEWAY, format!("upstream hls fetch failed: {}", e)))?;
    let status = resp.status();
    if !status.is_success() {
        return Err(err_json(
            StatusCode::BAD_GATEWAY,
            format!("upstream returned HTTP {}", status.as_u16()),
        ));
    }

    let final_url = resp.url().clone();
    let content_type = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("application/octet-stream")
        .to_string();

    let body_bytes = resp
        .bytes()
        .await
        .map_err(|e| err_json(StatusCode::BAD_GATEWAY, format!("upstream read failed: {}", e)))?;

    let is_m3u8 = content_type.to_ascii_lowercase().contains("mpegurl")
        || final_url.path().to_ascii_lowercase().ends_with(".m3u8")
        || body_bytes.starts_with(b"#EXTM3U");

    if is_m3u8 {
        let raw_text = String::from_utf8_lossy(&body_bytes);
        let (rewritten, stripped) = filter_and_rewrite_m3u8(
            &raw_text,
            &final_url,
            state.port,
            state.token.as_deref(),
            query.ad_filter,
            query.referer.as_deref(),
            query.ua.as_deref(),
        );
        if stripped > 0 {
            debug!("HLS ad-filter stripped {} injected ad segments from {}", stripped, final_url);
        }
        let mut headers = HeaderMap::new();
        headers.insert(
            http::header::CONTENT_TYPE,
            HeaderValue::from_static("application/vnd.apple.mpegurl; charset=utf-8"),
        );
        headers.insert(http::header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
        headers.insert(
            "X-ZReel-Ads-Stripped",
            HeaderValue::from_str(&stripped.to_string()).unwrap_or_else(|_| HeaderValue::from_static("0")),
        );
        return Ok((StatusCode::OK, headers, Body::from(rewritten)).into_response());
    }

    let mut headers = HeaderMap::new();
    headers.insert(
        http::header::CONTENT_TYPE,
        HeaderValue::from_str(&content_type)
            .unwrap_or_else(|_| HeaderValue::from_static("application/octet-stream")),
    );
    Ok((StatusCode::OK, headers, Body::from(body_bytes)).into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_validate_proxy_url_blocks_ssrf() {
        assert!(validate_proxy_url("https://cdn.example.com/hls/index.m3u8").is_ok());
        assert!(validate_proxy_url("http://127.0.0.1:19527/health").is_err());
        assert!(validate_proxy_url("http://192.168.1.1/admin").is_err());
        assert!(validate_proxy_url("http://10.0.0.5/internal").is_err());
        assert!(validate_proxy_url("http://localhost/secret").is_err());
        assert!(validate_proxy_url("file:///etc/passwd").is_err());
    }

    #[test]
    fn test_m3u8_ad_filter_strips_short_discontinuity_ad_block() {
        let playlist = "\
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXTINF:10.0,
seg001.ts
#EXTINF:10.0,
seg002.ts
#EXTINF:10.0,
seg003.ts
#EXT-X-DISCONTINUITY
#EXTINF:5.0,
https://ads.promo-cdn.net/ad/clip1.ts
#EXTINF:5.0,
https://ads.promo-cdn.net/ad/clip2.ts
#EXT-X-DISCONTINUITY
#EXTINF:10.0,
seg004.ts
#EXTINF:10.0,
seg005.ts
#EXTINF:10.0,
seg006.ts
#EXT-X-ENDLIST
";
        let base = Url::parse("https://vod.example.com/2026/movie/index.m3u8").unwrap();
        let (out, stripped) = filter_and_rewrite_m3u8(playlist, &base, 19527, Some("tok"), true, None, None);
        assert_eq!(stripped, 2);
        assert!(out.contains("https://vod.example.com/2026/movie/seg001.ts"));
        assert!(out.contains("https://vod.example.com/2026/movie/seg006.ts"));
        assert!(!out.contains("ads.promo-cdn.net"));
    }

    #[test]
    fn test_m3u8_master_playlist_rewrites_variants_through_proxy() {
        let master = "\
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080
1080p/index.m3u8
";
        let base = Url::parse("https://vod.example.com/master.m3u8").unwrap();
        let (out, stripped) = filter_and_rewrite_m3u8(master, &base, 19527, Some("secret"), true, None, None);
        assert_eq!(stripped, 0);
        assert!(out.contains("http://127.0.0.1:19527/api/v1/hls/proxy?url=https%3A%2F%2Fvod.example.com%2F1080p%2Findex.m3u8"));
        assert!(out.contains("token=secret"));
    }
}
