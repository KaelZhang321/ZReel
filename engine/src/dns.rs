use std::collections::HashMap;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use socket2::{Domain, Protocol, Socket, Type};
use tracing::{debug, info};

const DIRECT_DNS_SERVERS: &[&str] = &["223.5.5.5:53", "119.29.29.29:53", "1.1.1.1:53"];

const DEFAULT_DHT_BOOTSTRAP_HOSTS: &[(&str, u16)] = &[
    ("dht.transmissionbt.com", 6881),
    ("dht.aelitis.com", 6881),
    ("87.98.162.88", 6881),
    ("67.215.246.10", 6881),
];

static DNS_CACHE: OnceLock<Mutex<HashMap<String, Ipv4Addr>>> = OnceLock::new();

fn dns_cache() -> &'static Mutex<HashMap<String, Ipv4Addr>> {
    DNS_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Returns true if `ip` lies in RFC 2544 `198.18.0.0/15`, the standard Fake-IP CIDR
/// used by Clash / FlClash / Mihomo / Surge TUN mode on macOS.
pub fn is_fake_ip(ip: Ipv4Addr) -> bool {
    let octets = ip.octets();
    octets[0] == 198 && (octets[1] == 18 || octets[1] == 19)
}

/// Detects whether system DNS is currently intercepted by a Fake-IP TUN proxy (e.g. FlClash / Clash / Surge).
pub async fn detect_fake_ip_tun() -> bool {
    let lookup = tokio::time::timeout(
        Duration::from_millis(1500),
        tokio::net::lookup_host("tracker.opentrackr.org:1337"),
    )
    .await;
    if let Ok(Ok(addrs)) = lookup {
        for addr in addrs {
            if let SocketAddr::V4(v4) = addr {
                if is_fake_ip(*v4.ip()) {
                    return true;
                }
            }
        }
    }
    false
}

/// Detects the active primary physical IPv4 interface (e.g. `en0`) so P2P sockets can bypass
/// Fake-IP TUN proxies whose upstream nodes reject BitTorrent traffic.
#[cfg(target_os = "macos")]
pub fn detect_primary_physical_interface() -> Option<String> {
    if let Ok(output) = std::process::Command::new("netstat")
        .args(["-rn", "-f", "inet"])
        .output()
    {
        if output.status.success() {
            let stdout = String::from_utf8_lossy(&output.stdout);
            for line in stdout.lines() {
                let cols: Vec<&str> = line.split_whitespace().collect();
                if cols.len() >= 4 && cols[0] == "default" {
                    let iface = cols[3];
                    if !iface.starts_with("utun")
                        && !iface.starts_with("lo")
                        && !iface.starts_with("gif")
                        && !iface.starts_with("stf")
                    {
                        return Some(iface.to_string());
                    }
                }
            }
        }
    }
    for candidate in ["en0", "en1", "en2", "en3"] {
        if if_name_to_index(candidate).is_some() {
            return Some(candidate.to_string());
        }
    }
    None
}

#[cfg(not(target_os = "macos"))]
pub fn detect_primary_physical_interface() -> Option<String> {
    None
}

#[cfg(unix)]
fn if_name_to_index(name: &str) -> Option<std::num::NonZeroU32> {
    let cstr = std::ffi::CString::new(name).ok()?;
    let idx = unsafe { libc::if_nametoindex(cstr.as_ptr()) };
    std::num::NonZeroU32::new(idx)
}

fn build_dns_a_query(domain: &str, txid: u16) -> Option<Vec<u8>> {
    let mut packet = Vec::with_capacity(64);
    packet.extend_from_slice(&txid.to_be_bytes());
    packet.extend_from_slice(&[0x01, 0x00]); // Standard recursive query
    packet.extend_from_slice(&[0x00, 0x01]); // QDCOUNT = 1
    packet.extend_from_slice(&[0x00, 0x00, 0x00, 0x00, 0x00, 0x00]); // AN/NS/AR = 0

    for label in domain.trim_end_matches('.').split('.') {
        if label.is_empty() || label.len() > 63 {
            return None;
        }
        packet.push(label.len() as u8);
        packet.extend_from_slice(label.as_bytes());
    }
    packet.push(0x00);
    packet.extend_from_slice(&[0x00, 0x01]); // QTYPE = A
    packet.extend_from_slice(&[0x00, 0x01]); // QCLASS = IN
    Some(packet)
}

fn parse_dns_a_response(resp: &[u8], expected_txid: u16) -> Option<Ipv4Addr> {
    if resp.len() < 12 {
        return None;
    }
    let txid = u16::from_be_bytes([resp[0], resp[1]]);
    if txid != expected_txid {
        return None;
    }
    let qdcount = u16::from_be_bytes([resp[4], resp[5]]) as usize;
    let ancount = u16::from_be_bytes([resp[6], resp[7]]) as usize;
    if ancount == 0 {
        return None;
    }

    let mut idx = 12usize;
    for _ in 0..qdcount {
        idx = skip_dns_name(resp, idx)?;
        idx = idx.checked_add(4)?;
        if idx > resp.len() {
            return None;
        }
    }

    for _ in 0..ancount {
        idx = skip_dns_name(resp, idx)?;
        if idx + 10 > resp.len() {
            return None;
        }
        let rtype = u16::from_be_bytes([resp[idx], resp[idx + 1]]);
        let rdlen = u16::from_be_bytes([resp[idx + 8], resp[idx + 9]]) as usize;
        idx += 10;
        if idx + rdlen > resp.len() {
            return None;
        }
        if rtype == 1 && rdlen == 4 {
            let ip = Ipv4Addr::new(resp[idx], resp[idx + 1], resp[idx + 2], resp[idx + 3]);
            if !is_fake_ip(ip) && !ip.is_loopback() && !ip.is_unspecified() {
                return Some(ip);
            }
        }
        idx += rdlen;
    }
    None
}

fn skip_dns_name(buf: &[u8], mut idx: usize) -> Option<usize> {
    let mut jumps = 0usize;
    while idx < buf.len() && jumps < 64 {
        let len = buf[idx];
        if len == 0 {
            return Some(idx + 1);
        }
        if len & 0xC0 == 0xC0 {
            return if idx + 2 <= buf.len() {
                Some(idx + 2)
            } else {
                None
            };
        }
        idx = idx.checked_add(1 + len as usize)?;
        jumps += 1;
    }
    None
}

fn resolve_ipv4_direct_blocking(domain: &str, bind_device: Option<&str>) -> Option<Ipv4Addr> {
    if let Ok(ip) = domain.parse::<Ipv4Addr>() {
        return if is_fake_ip(ip) { None } else { Some(ip) };
    }
    let key = domain.to_ascii_lowercase();
    if let Ok(guard) = dns_cache().lock() {
        if let Some(&cached) = guard.get(&key) {
            return Some(cached);
        }
    }

    let mut tx_bytes = [0u8; 2];
    let _ = getrandom::getrandom(&mut tx_bytes);
    let txid = u16::from_be_bytes(tx_bytes);
    let query = build_dns_a_query(domain, txid)?;

    for server_str in DIRECT_DNS_SERVERS {
        let Ok(server_addr) = server_str.parse::<SocketAddrV4>() else {
            continue;
        };
        let Ok(sock) = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP)) else {
            continue;
        };
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        if let Some(iface) = bind_device {
            if let Some(idx) = if_name_to_index(iface) {
                let _ = sock.bind_device_by_index_v4(Some(idx));
            }
        }
        #[cfg(target_os = "linux")]
        if let Some(iface) = bind_device {
            let _ = sock.bind_device(Some(iface.as_bytes()));
        }
        #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "linux")))]
        let _ = bind_device;

        let _ = sock.set_read_timeout(Some(Duration::from_millis(1200)));
        let _ = sock.set_write_timeout(Some(Duration::from_millis(1200)));
        if sock
            .bind(&SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0).into())
            .is_err()
        {
            continue;
        }
        if sock.send_to(&query, &server_addr.into()).is_err() {
            continue;
        }
        let mut buf = [std::mem::MaybeUninit::uninit(); 512];
        if let Ok((n, _)) = sock.recv_from(&mut buf) {
            let bytes: Vec<u8> = buf[..n]
                .iter()
                .map(|b| unsafe { b.assume_init() })
                .collect();
            if let Some(ip) = parse_dns_a_response(&bytes, txid) {
                if let Ok(mut guard) = dns_cache().lock() {
                    guard.insert(key, ip);
                }
                debug!("Direct DNS resolved {} -> {} via {}", domain, ip, server_str);
                return Some(ip);
            }
        }
    }
    None
}

/// Resolves a domain to a real public IPv4 address via direct UDP DNS (bypassing Fake-IP TUN).
pub async fn resolve_ipv4_direct(domain: String, bind_device: Option<String>) -> Option<Ipv4Addr> {
    tokio::task::spawn_blocking(move || {
        resolve_ipv4_direct_blocking(&domain, bind_device.as_deref())
    })
    .await
    .ok()
    .flatten()
}

/// Resolves well-known DHT bootstrap nodes into real IPv4 `ip:port` strings so DHT bootstraps
/// reliably even when bound directly to a physical interface while Fake-IP TUN is running.
pub async fn resolve_dht_bootstrap_addrs(bind_device: Option<&str>) -> Vec<String> {
    let mut handles = Vec::with_capacity(DEFAULT_DHT_BOOTSTRAP_HOSTS.len());
    for &(host, port) in DEFAULT_DHT_BOOTSTRAP_HOSTS {
        let dev = bind_device.map(|s| s.to_string());
        handles.push(tokio::spawn(async move {
            resolve_ipv4_direct(host.to_string(), dev)
                .await
                .map(|ip| format!("{}:{}", ip, port))
        }));
    }

    let mut addrs = Vec::new();
    for handle in handles {
        if let Ok(Some(addr)) = handle.await {
            addrs.push(addr);
        }
    }
    if !addrs.is_empty() {
        info!(
            "Resolved {} real IPv4 DHT bootstrap nodes: {:?}",
            addrs.len(),
            addrs
        );
    }
    addrs
}

/// Parses `udp://host:port/path` into `(host, rest_after_host)`.
fn parse_udp_tracker_host(tracker: &str) -> Option<(&str, &str)> {
    let rest = tracker
        .strip_prefix("udp://")
        .or_else(|| tracker.strip_prefix("UDP://"))?;
    let host_end = rest.find([':', '/'])?;
    let host = &rest[..host_end];
    if host.is_empty() || host.starts_with('[') {
        return None;
    }
    Some((host, &rest[host_end..]))
}

/// Rewrites `udp://domain:port/...` trackers to `udp://<real-ipv4>:port/...` using direct DNS over
/// `bind_device` so `librqbit` never receives `198.18.x.x` Fake-IPs when bypassing TUN.
/// Strictly bounded to 2.5s total so slow/dead tracker domains never stall playback startup.
pub async fn rewrite_trackers_for_direct_interface(
    trackers: &[String],
    bind_device: Option<&str>,
) -> Vec<String> {
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<String>();

    for tr in trackers {
        let trimmed = tr.trim().to_string();
        if let Some((host, tail)) = parse_udp_tracker_host(&trimmed) {
            let host_owned = host.to_string();
            let tail_owned = tail.to_string();
            let dev = bind_device.map(|s| s.to_string());
            let tx_clone = tx.clone();
            tokio::spawn(async move {
                if let Some(ip) = resolve_ipv4_direct(host_owned, dev).await {
                    let _ = tx_clone.send(format!("udp://{}{}", ip, tail_owned));
                }
            });
        } else if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
            let _ = tx.send(trimmed);
        }
    }
    drop(tx);

    let mut out = Vec::new();
    let deadline = tokio::time::Instant::now() + Duration::from_millis(2500);
    while let Ok(Some(rewritten)) = tokio::time::timeout_at(deadline, rx.recv()).await {
        if !out.contains(&rewritten) {
            out.push(rewritten);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_is_fake_ip_cidr() {
        assert!(is_fake_ip(Ipv4Addr::new(198, 18, 0, 1)));
        assert!(is_fake_ip(Ipv4Addr::new(198, 18, 1, 93)));
        assert!(is_fake_ip(Ipv4Addr::new(198, 19, 255, 254)));
        assert!(!is_fake_ip(Ipv4Addr::new(93, 158, 213, 92)));
        assert!(!is_fake_ip(Ipv4Addr::new(198, 20, 0, 1)));
    }

    #[test]
    fn test_dns_query_and_response_parser() {
        let q = build_dns_a_query("tracker.opentrackr.org", 0x1234).unwrap();
        assert_eq!(&q[0..2], &[0x12, 0x34]);

        // Synthetic DNS response with 1 question and 1 A answer -> 93.158.213.92
        let mut resp = q.clone();
        resp[2] = 0x81;
        resp[3] = 0x80;
        resp[6] = 0x00;
        resp[7] = 0x01; // ANCOUNT = 1
        resp.extend_from_slice(&[
            0xC0, 0x0C, // Pointer to QNAME
            0x00, 0x01, // TYPE A
            0x00, 0x01, // CLASS IN
            0x00, 0x00, 0x00, 0x3C, // TTL 60
            0x00, 0x04, // RDLENGTH 4
            93, 158, 213, 92,
        ]);
        assert_eq!(
            parse_dns_a_response(&resp, 0x1234),
            Some(Ipv4Addr::new(93, 158, 213, 92))
        );
        // Fake-IP answers must be rejected
        let mut fake = resp.clone();
        let len = fake.len();
        fake[len - 4..].copy_from_slice(&[198, 18, 1, 73]);
        assert_eq!(parse_dns_a_response(&fake, 0x1234), None);
    }

    #[test]
    fn test_parse_udp_tracker_host() {
        assert_eq!(
            parse_udp_tracker_host("udp://tracker.opentrackr.org:1337/announce"),
            Some(("tracker.opentrackr.org", ":1337/announce"))
        );
        assert_eq!(
            parse_udp_tracker_host("https://tracker.tamersunion.org:443/announce"),
            None
        );
    }
}
