use std::collections::HashSet;
use std::path::{Component, Path as FsPath, PathBuf};
use std::time::SystemTime;

use crate::models::{CachePruneResponse, SaveTorrentFileResponse};

pub fn collect_files_recursive(dir: &FsPath, out: &mut Vec<(PathBuf, u64, SystemTime)>) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            collect_files_recursive(&path, out);
        } else if let Ok(meta) = entry.metadata() {
            if meta.is_file() {
                let mtime = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
                out.push((path, meta.len(), mtime));
            }
        }
    }
}

pub fn compute_dir_stats(dir: &FsPath) -> (u64, usize) {
    let mut files = Vec::new();
    collect_files_recursive(dir, &mut files);
    let total: u64 = files.iter().map(|(_, len, _)| *len).sum();
    (total, files.len())
}

pub fn prune_cache_lru(
    cache_dir: &FsPath,
    max_bytes: u64,
    protected_prefixes: &HashSet<PathBuf>,
) -> std::io::Result<CachePruneResponse> {
    let mut files = Vec::new();
    collect_files_recursive(cache_dir, &mut files);
    let mut total_bytes: u64 = files.iter().map(|(_, len, _)| *len).sum();
    if total_bytes <= max_bytes {
        return Ok(CachePruneResponse {
            freed_bytes: 0,
            remaining_bytes: total_bytes,
            removed_files: 0,
        });
    }

    // Oldest modified files evicted first (LRU)
    files.sort_by_key(|(_, _, mtime)| *mtime);

    let mut freed_bytes: u64 = 0;
    let mut removed_files: usize = 0;
    for (path, len, _) in files {
        if total_bytes <= max_bytes {
            break;
        }
        if protected_prefixes.iter().any(|p| path.starts_with(p)) {
            continue;
        }
        if std::fs::remove_file(&path).is_ok() {
            total_bytes = total_bytes.saturating_sub(len);
            freed_bytes = freed_bytes.saturating_add(len);
            removed_files += 1;
        }
    }

    Ok(CachePruneResponse {
        freed_bytes,
        remaining_bytes: total_bytes,
        removed_files,
    })
}

/// Validates destination directory against empty or path-traversal (`..`) components.
pub fn validate_safe_destination_dir(raw: &str) -> std::io::Result<PathBuf> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "destination_dir cannot be empty",
        ));
    }
    let path = PathBuf::from(trimmed);
    if !path.is_absolute() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "destination_dir must be an absolute path",
        ));
    }
    if path.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "destination_dir must not contain '..'",
        ));
    }
    Ok(path)
}

pub fn save_file_hardlink_or_copy(
    source_path: &FsPath,
    dest_dir: &FsPath,
) -> std::io::Result<SaveTorrentFileResponse> {
    std::fs::create_dir_all(dest_dir)?;
    let filename = source_path.file_name().ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::InvalidInput, "missing filename")
    })?;
    let mut dest_path = dest_dir.join(filename);
    if dest_path.exists() {
        let stem = source_path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("saved");
        let ext = source_path
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| format!(".{}", e))
            .unwrap_or_default();
        dest_path = dest_dir.join(format!("{}_zreel{}", stem, ext));
    }

    let link_mode = if std::fs::hard_link(source_path, &dest_path).is_ok() {
        "hardlink".to_string()
    } else {
        std::fs::copy(source_path, &dest_path)?;
        "copy".to_string()
    };

    let size_bytes = std::fs::metadata(&dest_path)?.len();
    Ok(SaveTorrentFileResponse {
        saved_path: dest_path.to_string_lossy().to_string(),
        size_bytes,
        link_mode,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::env;

    #[test]
    fn test_lru_cache_prune_evicts_oldest_first() {
        let dir = env::temp_dir().join(format!("zreel-lru-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let old_file = dir.join("old.mkv");
        std::fs::write(&old_file, vec![1u8; 4096]).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(50));
        let new_file = dir.join("new.mkv");
        std::fs::write(&new_file, vec![2u8; 4096]).unwrap();

        let (used, count) = compute_dir_stats(&dir);
        assert_eq!(used, 8192);
        assert_eq!(count, 2);

        let report = prune_cache_lru(&dir, 5000, &HashSet::new()).unwrap();
        assert_eq!(report.removed_files, 1);
        assert_eq!(report.freed_bytes, 4096);
        assert_eq!(report.remaining_bytes, 4096);
        assert!(!old_file.exists());
        assert!(new_file.exists());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_save_file_hardlink_or_copy_and_path_validation() {
        assert!(validate_safe_destination_dir("../etc").is_err());
        assert!(validate_safe_destination_dir("/tmp/../etc").is_err());
        assert!(validate_safe_destination_dir("").is_err());

        let base = env::temp_dir().join(format!("zreel-save-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let src_dir = base.join("cache");
        let dst_dir = base.join("library");
        std::fs::create_dir_all(&src_dir).unwrap();

        let src_file = src_dir.join("Dune.2024.2160p.mkv");
        std::fs::write(&src_file, b"ZREEL_VIDEO_PAYLOAD").unwrap();

        let validated_dst = validate_safe_destination_dir(&dst_dir.to_string_lossy()).unwrap();
        let resp = save_file_hardlink_or_copy(&src_file, &validated_dst).unwrap();
        assert_eq!(resp.size_bytes, 19);
        assert!(PathBuf::from(&resp.saved_path).exists());
        assert!(resp.link_mode == "hardlink" || resp.link_mode == "copy");

        let _ = std::fs::remove_dir_all(&base);
    }
}
