use serde::{Deserialize, Serialize};

#[derive(Serialize)]
pub struct HealthResponse {
    pub status: String,
    pub engine: String,
    pub version: String,
    pub librqbit_version: String,
    pub active_streams: usize,
    pub total_download_bytes_per_sec: u64,
    pub cache_dir: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct EngineTorrentFile {
    pub index: usize,
    pub name: String,
    pub length: u64,
    pub is_video: bool,
    #[serde(default)]
    pub is_subtitle: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct EngineTorrentResponse {
    pub id: Option<usize>,
    pub info_hash: String,
    pub name: String,
    pub state: String,
    pub stream_url: String,
    pub primary_file_index: usize,
    pub peers: u32,
    pub seeders: u32,
    pub download_bytes_per_sec: u64,
    pub upload_bytes_per_sec: u64,
    pub progress_bytes: u64,
    pub total_bytes: u64,
    pub finished: bool,
    pub buffered_ranges: Vec<[f64; 2]>,
    pub files: Vec<EngineTorrentFile>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status_message: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error_message: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trackers_count: Option<usize>,
}

#[derive(Deserialize)]
pub struct AddTorrentRequest {
    pub magnet: Option<String>,
    pub torrent_base64: Option<String>,
    pub trackers: Option<Vec<String>>,
    #[serde(default)]
    pub async_init: bool,
}

#[derive(Deserialize)]
pub struct ProbeTorrentRequest {
    pub magnet: Option<String>,
    pub torrent_base64: Option<String>,
    pub trackers: Option<Vec<String>>,
    pub timeout_secs: Option<u64>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ProbeTorrentResponse {
    pub info_hash: String,
    pub name: String,
    pub total_bytes: u64,
    pub primary_file_index: usize,
    pub primary_file_name: Option<String>,
    pub files: Vec<EngineTorrentFile>,
}

#[derive(Deserialize, Default)]
pub struct DeleteQuery {
    #[serde(default)]
    pub delete_files: bool,
}

#[derive(Serialize)]
pub struct ErrorBody {
    pub error: String,
}

#[derive(Serialize, Deserialize, Debug)]
pub struct CacheStatsResponse {
    pub cache_dir: String,
    pub used_bytes: u64,
    pub file_count: usize,
    pub torrent_count: usize,
}

#[derive(Deserialize)]
pub struct CachePruneRequest {
    pub max_bytes: u64,
}

#[derive(Serialize, Deserialize, Debug, PartialEq)]
pub struct CachePruneResponse {
    pub freed_bytes: u64,
    pub remaining_bytes: u64,
    pub removed_files: usize,
}

#[derive(Deserialize)]
pub struct SaveTorrentFileRequest {
    pub file_index: usize,
    pub destination_dir: String,
}

#[derive(Serialize, Deserialize, Debug, PartialEq)]
pub struct SaveTorrentFileResponse {
    pub saved_path: String,
    pub size_bytes: u64,
    pub link_mode: String,
}

#[derive(Deserialize)]
pub struct CastGrantRequest {
    pub info_hash: String,
    pub file_index: usize,
}

#[derive(Deserialize)]
pub struct CastFileGrantRequest {
    pub file_path: String,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct CastGrantResponse {
    pub cast_token: String,
    pub lan_port: u16,
    pub stream_path: String,
    pub info_hash: String,
    pub file_index: usize,
}
