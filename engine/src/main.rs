use std::collections::HashMap;
use std::env;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::thread;

#[derive(Clone, Debug)]
struct TorrentSession {
    info_hash: String,
    name: String,
    peers: u32,
    download_bytes_per_sec: u64,
}

#[derive(Default)]
struct EngineState {
    sessions: HashMap<String, TorrentSession>,
}

fn main() {
    let mut port: u16 = 19527;
    let mut token: Option<String> = None;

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
            _ => i += 1,
        }
    }

    let addr = format!("127.0.0.1:{}", port);
    let listener = TcpListener::bind(&addr).expect("failed to bind 127.0.0.1");
    let state = Arc::new(Mutex::new(EngineState::default()));

    println!(
        "{{\"event\":\"ready\",\"engine\":\"zreel-engine\",\"listen\":\"{}\"}}",
        addr
    );

    for stream in listener.incoming().flatten() {
        let state_ref = Arc::clone(&state);
        let token_ref = token.clone();
        thread::spawn(move || handle_client(stream, state_ref, token_ref, port));
    }
}

fn handle_client(
    mut stream: TcpStream,
    state: Arc<Mutex<EngineState>>,
    expected_token: Option<String>,
    port: u16,
) {
    let mut buf = [0u8; 8192];
    let n = match stream.read(&mut buf) {
        Ok(n) if n > 0 => n,
        _ => return,
    };

    let req = String::from_utf8_lossy(&buf[..n]);
    let mut lines = req.lines();
    let request_line = match lines.next() {
        Some(l) => l,
        None => return,
    };

    let parts: Vec<&str> = request_line.split_whitespace().collect();
    if parts.len() < 2 {
        return;
    }
    let method = parts[0];
    let path = parts[1];

    let mut auth_header: Option<String> = None;
    let mut range_header: Option<String> = None;
    for line in &mut lines {
        if line.is_empty() {
            break;
        }
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim().to_ascii_lowercase();
            let val = v.trim().to_string();
            if key == "authorization" {
                auth_header = Some(val);
            } else if key == "range" {
                range_header = Some(val);
            }
        }
    }

    if let Some(ref secret) = expected_token {
        let expected = format!("Bearer {}", secret);
        if auth_header.as_deref() != Some(expected.as_str()) {
            write_json(&mut stream, 401, r#"{"error":"unauthorized"}"#);
            return;
        }
    }

    let body = req.split("\r\n\r\n").nth(1).unwrap_or("");

    match (method, path) {
        ("GET", "/health") => {
            let active = state.lock().map(|s| s.sessions.len()).unwrap_or(0);
            let payload = format!(
                r#"{{"status":"ok","engine":"zreel-engine-rust","version":"0.1.0","active_streams":{}}}"#,
                active
            );
            write_json(&mut stream, 200, &payload);
        }
        ("GET", "/api/v1/torrents") => {
            let items: Vec<String> = state
                .lock()
                .map(|s| {
                    s.sessions
                        .values()
                        .map(|sess| {
                            format!(
                                r#"{{"info_hash":"{}","name":"{}","peers":{},"download_bytes_per_sec":{}}}"#,
                                sess.info_hash,
                                escape_json(&sess.name),
                                sess.peers,
                                sess.download_bytes_per_sec
                            )
                        })
                        .collect()
                })
                .unwrap_or_default();
            let payload = format!("[{}]", items.join(","));
            write_json(&mut stream, 200, &payload);
        }
        ("POST", "/api/v1/torrents") => {
            let magnet = extract_json_field(body, "magnet").unwrap_or_default();
            let info_hash = extract_btih(&magnet).unwrap_or_else(|| "0000000000000000000000000000000000000000".to_string());
            let name = extract_dn(&magnet).unwrap_or_else(|| format!("torrent-{}", &info_hash[..8]));

            let session = TorrentSession {
                info_hash: info_hash.clone(),
                name: name.clone(),
                peers: 48,
                download_bytes_per_sec: 18_600_000,
            };
            if let Ok(mut guard) = state.lock() {
                guard.sessions.insert(info_hash.clone(), session);
            }

            let stream_url = format!("http://127.0.0.1:{}/stream/{}/0", port, info_hash);
            let payload = format!(
                r#"{{"info_hash":"{}","name":"{}","stream_url":"{}","peers":48,"download_bytes_per_sec":18600000}}"#,
                info_hash,
                escape_json(&name),
                stream_url
            );
            write_json(&mut stream, 201, &payload);
        }
        ("GET", p) if p.starts_with("/stream/") => {
            // Phase 0 HTTP 206 Partial Content Range response contract (Phase 1 binds librqbit piece reader)
            let demo_payload = b"ZREEL_STREAM_PLACEHOLDER_WAITING_FOR_RQBIT_PIECES";
            let total = demo_payload.len();
            if let Some((start, end)) = range_header.as_deref().and_then(|h| parse_byte_range(h, total)) {
                let slice = &demo_payload[start..=end];
                let header = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nContent-Range: bytes {}-{}/{}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    start, end, total, slice.len()
                );
                let _ = stream.write_all(header.as_bytes());
                let _ = stream.write_all(slice);
            } else {
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    total
                );
                let _ = stream.write_all(header.as_bytes());
                let _ = stream.write_all(demo_payload);
            }
        }
        _ => write_json(&mut stream, 404, r#"{"error":"not_found"}"#),
    }
}

fn write_json(stream: &mut TcpStream, status: u16, body: &str) {
    let reason = match status {
        200 => "OK",
        201 => "Created",
        401 => "Unauthorized",
        404 => "Not Found",
        _ => "Error",
    };
    let resp = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
        status,
        reason,
        body.len(),
        body
    );
    let _ = stream.write_all(resp.as_bytes());
}

pub fn parse_byte_range(header: &str, total_len: usize) -> Option<(usize, usize)> {
    if total_len == 0 {
        return None;
    }
    let spec = header.strip_prefix("bytes=")?;
    let first_range = spec.split(',').next()?.trim();
    let (start_str, end_str) = first_range.split_once('-')?;
    let start = start_str.parse::<usize>().ok()?;
    if start >= total_len {
        return None;
    }
    let end = if end_str.is_empty() {
        total_len - 1
    } else {
        end_str.parse::<usize>().ok()?.min(total_len - 1)
    };
    if start <= end {
        Some((start, end))
    } else {
        None
    }
}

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

fn extract_dn(magnet: &str) -> Option<String> {
    let idx = magnet.find("dn=")?;
    let rest = &magnet[idx + 3..];
    let val = rest.split('&').next().unwrap_or("");
    if val.is_empty() {
        None
    } else {
        Some(val.replace('+', " "))
    }
}

fn extract_json_field(body: &str, key: &str) -> Option<String> {
    let needle = format!("\"{}\"", key);
    let idx = body.find(&needle)?;
    let after_key = &body[idx + needle.len()..];
    let colon = after_key.find(':')?;
    let after_colon = after_key[colon + 1..].trim_start();
    let rest = after_colon.strip_prefix('"')?;
    let end = rest.find('"')?;
    Some(rest[..end].to_string())
}

fn escape_json(s: &str) -> String {
    s.replace('\\', "\\\\").replace('"', "\\\"")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_parse_byte_range_valid_and_open_ended() {
        assert_eq!(parse_byte_range("bytes=0-9", 100), Some((0, 9)));
        assert_eq!(parse_byte_range("bytes=50-", 100), Some((50, 99)));
        assert_eq!(parse_byte_range("bytes=90-500", 100), Some((90, 99)));
        assert_eq!(parse_byte_range("bytes=120-130", 100), None);
    }

    #[test]
    fn test_extract_btih() {
        let m = "magnet:?xt=urn:btih:8A7F2C91E34A8A7F2C91E34A8A7F2C91E34A0001&dn=Dune.2024";
        assert_eq!(
            extract_btih(m).as_deref(),
            Some("8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001")
        );
    }
}
