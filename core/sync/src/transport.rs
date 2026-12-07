use std::collections::{BTreeMap, HashMap};
use std::io::Read;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use rand::Rng;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::SyncError;

/// Metadata for a file stored inside Google Drive `spaces=appDataFolder`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DriveFileMeta {
    pub id: String,
    pub name: String,
    pub etag: String,
    pub size: Option<u64>,
    pub modified_time: Option<String>,
}

/// Single change entry returned by Drive API v3 `changes.list`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DriveChange {
    pub file_id: String,
    pub removed: bool,
    pub file: Option<DriveFileMeta>,
}

/// Paginated response from Drive API v3 `changes.list`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChangesPage {
    pub changes: Vec<DriveChange>,
    pub next_page_token: Option<String>,
    pub new_start_page_token: Option<String>,
}

/// Downloaded file payload paired with its server ETag/version tag.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DownloadedFile {
    pub etag: String,
    pub bytes: Vec<u8>,
}

/// Transport abstraction allowing unit tests to exercise full multi-device sync against
/// an in-memory simulator while production uses `HttpDriveTransport`.
pub trait DriveTransport {
    fn list_app_data_files(&self, access_token: &str) -> Result<Vec<DriveFileMeta>, SyncError>;
    fn download_file(&self, access_token: &str, file_id: &str)
        -> Result<DownloadedFile, SyncError>;
    fn create_app_data_file(
        &self,
        access_token: &str,
        name: &str,
        mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError>;
    fn update_file_if_match(
        &self,
        access_token: &str,
        file_id: &str,
        expected_etag: &str,
        mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError>;
    fn delete_file(&self, access_token: &str, file_id: &str) -> Result<(), SyncError>;
    fn get_start_page_token(&self, access_token: &str) -> Result<String, SyncError>;
    fn list_changes(&self, access_token: &str, page_token: &str) -> Result<ChangesPage, SyncError>;
    fn revoke_oauth_token(&self, token: &str) -> Result<(), SyncError>;
}

/// Production Google Drive API v3 REST transport built on `ureq` with jittered backoff.
pub struct HttpDriveTransport {
    agent: ureq::Agent,
    max_retries: usize,
}

impl Default for HttpDriveTransport {
    fn default() -> Self {
        Self::new()
    }
}

impl HttpDriveTransport {
    pub fn new() -> Self {
        let agent = ureq::AgentBuilder::new()
            .timeout_connect(Duration::from_secs(10))
            .timeout_read(Duration::from_secs(30))
            .timeout_write(Duration::from_secs(30))
            .build();
        Self {
            agent,
            max_retries: 3,
        }
    }

    fn execute_with_backoff<F>(&self, mut op: F) -> Result<ureq::Response, SyncError>
    where
        F: FnMut() -> Result<ureq::Response, Box<ureq::Error>>,
    {
        for attempt in 0..=self.max_retries {
            match op() {
                Ok(resp) => return Ok(resp),
                Err(boxed_err) => match *boxed_err {
                    ureq::Error::Status(401, _) => return Err(SyncError::Unauthorized),
                    ureq::Error::Status(404, _) => return Err(SyncError::NotFound),
                    ureq::Error::Status(412, _) => return Err(SyncError::PreconditionFailed),
                    ureq::Error::Status(code, resp)
                        if (code == 429 || code >= 500) && attempt < self.max_retries =>
                    {
                        let _ = resp.into_string();
                        sleep_backoff(attempt);
                    }
                    ureq::Error::Status(code, resp) => {
                        let body = resp.into_string().unwrap_or_default();
                        return Err(SyncError::Transport(format!(
                            "Google Drive HTTP {code}: {body}"
                        )));
                    }
                    ureq::Error::Transport(err) if attempt < self.max_retries => {
                        let _ = err;
                        sleep_backoff(attempt);
                    }
                    ureq::Error::Transport(err) => {
                        return Err(SyncError::Transport(format!(
                            "network transport error: {err}"
                        )));
                    }
                },
            }
        }
        Err(SyncError::Transport(
            "exhausted retry attempts against Google Drive API".to_string(),
        ))
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DriveFilesListResponse {
    next_page_token: Option<String>,
    #[serde(default)]
    files: Vec<DriveApiFile>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DriveApiFile {
    id: String,
    name: Option<String>,
    version: Option<String>,
    modified_time: Option<String>,
    size: Option<String>,
    #[serde(default)]
    trashed: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct StartPageTokenResponse {
    start_page_token: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DriveChangesListResponse {
    next_page_token: Option<String>,
    new_start_page_token: Option<String>,
    #[serde(default)]
    changes: Vec<DriveApiChange>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct DriveApiChange {
    file_id: String,
    #[serde(default)]
    removed: bool,
    file: Option<DriveApiFile>,
}

impl DriveTransport for HttpDriveTransport {
    fn list_app_data_files(&self, access_token: &str) -> Result<Vec<DriveFileMeta>, SyncError> {
        let mut all = Vec::new();
        let mut page_token: Option<String> = None;

        loop {
            let mut url = "https://www.googleapis.com/drive/v3/files\
                ?spaces=appDataFolder\
                &fields=nextPageToken,files(id,name,version,modifiedTime,size,trashed)\
                &pageSize=1000"
                .to_string();
            if let Some(tok) = &page_token {
                url.push_str("&pageToken=");
                url.push_str(tok);
            }

            let resp = self.execute_with_backoff(|| {
                self.agent
                    .get(&url)
                    .set("Authorization", &format!("Bearer {access_token}"))
                    .call()
                    .map_err(Box::new)
            })?;

            let parsed: DriveFilesListResponse = resp
                .into_json()
                .map_err(|e| SyncError::Transport(format!("invalid Drive files JSON: {e}")))?;

            for file in parsed.files {
                if !file.trashed {
                    all.push(api_file_to_meta(file, None));
                }
            }

            match parsed.next_page_token {
                Some(next) if !next.is_empty() => page_token = Some(next),
                _ => break,
            }
        }

        Ok(all)
    }

    fn download_file(
        &self,
        access_token: &str,
        file_id: &str,
    ) -> Result<DownloadedFile, SyncError> {
        let url = format!("https://www.googleapis.com/drive/v3/files/{file_id}?alt=media");
        let resp = self.execute_with_backoff(|| {
            self.agent
                .get(&url)
                .set("Authorization", &format!("Bearer {access_token}"))
                .call()
                .map_err(Box::new)
        })?;

        let etag = resp.header("ETag").unwrap_or("").to_string();
        let mut bytes = Vec::new();
        resp.into_reader()
            .take(64 * 1024 * 1024)
            .read_to_end(&mut bytes)
            .map_err(|e| SyncError::Transport(format!("failed reading Drive media stream: {e}")))?;

        Ok(DownloadedFile { etag, bytes })
    }

    fn create_app_data_file(
        &self,
        access_token: &str,
        name: &str,
        mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError> {
        let boundary = format!("txp_{}", Uuid::new_v4().simple());
        let metadata_json = serde_json::json!({
            "name": name,
            "parents": ["appDataFolder"],
            "mimeType": mime_type,
        })
        .to_string();

        let mut body = Vec::with_capacity(metadata_json.len() + bytes.len() + 256);
        body.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
        body.extend_from_slice(b"Content-Type: application/json; charset=UTF-8\r\n\r\n");
        body.extend_from_slice(metadata_json.as_bytes());
        body.extend_from_slice(format!("\r\n--{boundary}\r\n").as_bytes());
        body.extend_from_slice(format!("Content-Type: {mime_type}\r\n\r\n").as_bytes());
        body.extend_from_slice(bytes);
        body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());

        let url = "https://www.googleapis.com/upload/drive/v3/files\
            ?uploadType=multipart&fields=id,name,version,modifiedTime,size";
        let content_type = format!("multipart/related; boundary={boundary}");

        let resp = self.execute_with_backoff(|| {
            self.agent
                .post(url)
                .set("Authorization", &format!("Bearer {access_token}"))
                .set("Content-Type", &content_type)
                .send_bytes(&body)
                .map_err(Box::new)
        })?;

        let header_etag = resp.header("ETag").map(|s| s.to_string());
        let created: DriveApiFile = resp
            .into_json()
            .map_err(|e| SyncError::Transport(format!("invalid create file JSON: {e}")))?;
        Ok(api_file_to_meta(created, header_etag))
    }

    fn update_file_if_match(
        &self,
        access_token: &str,
        file_id: &str,
        expected_etag: &str,
        mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError> {
        let url = format!(
            "https://www.googleapis.com/upload/drive/v3/files/{file_id}\
            ?uploadType=media&fields=id,name,version,modifiedTime,size"
        );
        let resp = self.execute_with_backoff(|| {
            let mut req = self
                .agent
                .patch(&url)
                .set("Authorization", &format!("Bearer {access_token}"))
                .set("Content-Type", mime_type);
            if !expected_etag.is_empty() {
                req = req.set("If-Match", expected_etag);
            }
            req.send_bytes(bytes).map_err(Box::new)
        })?;

        let header_etag = resp.header("ETag").map(|s| s.to_string());
        let updated: DriveApiFile = resp
            .into_json()
            .map_err(|e| SyncError::Transport(format!("invalid update file JSON: {e}")))?;
        Ok(api_file_to_meta(updated, header_etag))
    }

    fn delete_file(&self, access_token: &str, file_id: &str) -> Result<(), SyncError> {
        let url = format!("https://www.googleapis.com/drive/v3/files/{file_id}");
        match self.execute_with_backoff(|| {
            self.agent
                .delete(&url)
                .set("Authorization", &format!("Bearer {access_token}"))
                .call()
                .map_err(Box::new)
        }) {
            Ok(_) | Err(SyncError::NotFound) => Ok(()),
            Err(err) => Err(err),
        }
    }

    fn get_start_page_token(&self, access_token: &str) -> Result<String, SyncError> {
        let url = "https://www.googleapis.com/drive/v3/changes/startPageToken";
        let resp = self.execute_with_backoff(|| {
            self.agent
                .get(url)
                .set("Authorization", &format!("Bearer {access_token}"))
                .call()
                .map_err(Box::new)
        })?;
        let parsed: StartPageTokenResponse = resp
            .into_json()
            .map_err(|e| SyncError::Transport(format!("invalid startPageToken JSON: {e}")))?;
        Ok(parsed.start_page_token)
    }

    fn list_changes(&self, access_token: &str, page_token: &str) -> Result<ChangesPage, SyncError> {
        let url = format!(
            "https://www.googleapis.com/drive/v3/changes\
            ?pageToken={page_token}\
            &spaces=appDataFolder\
            &restrictToMyDrive=false\
            &fields=nextPageToken,newStartPageToken,changes(fileId,removed,file(id,name,version,modifiedTime,size,trashed))"
        );
        let resp = self.execute_with_backoff(|| {
            self.agent
                .get(&url)
                .set("Authorization", &format!("Bearer {access_token}"))
                .call()
                .map_err(Box::new)
        })?;
        let parsed: DriveChangesListResponse = resp
            .into_json()
            .map_err(|e| SyncError::Transport(format!("invalid changes JSON: {e}")))?;

        let changes = parsed
            .changes
            .into_iter()
            .map(|c| {
                let removed = c.removed || c.file.as_ref().is_some_and(|f| f.trashed);
                let file = c.file.map(|f| api_file_to_meta(f, None));
                DriveChange {
                    file_id: c.file_id,
                    removed,
                    file,
                }
            })
            .collect();

        Ok(ChangesPage {
            changes,
            next_page_token: parsed.next_page_token,
            new_start_page_token: parsed.new_start_page_token,
        })
    }

    fn revoke_oauth_token(&self, token: &str) -> Result<(), SyncError> {
        if token.is_empty() {
            return Ok(());
        }
        self.execute_with_backoff(|| {
            self.agent
                .post("https://oauth2.googleapis.com/revoke")
                .send_form(&[("token", token)])
                .map_err(Box::new)
        })?;
        Ok(())
    }
}

fn api_file_to_meta(file: DriveApiFile, header_etag: Option<String>) -> DriveFileMeta {
    let etag = header_etag
        .filter(|h| !h.is_empty())
        .or(file.version)
        .unwrap_or_default();
    let size = file.size.and_then(|s| s.parse::<u64>().ok());
    DriveFileMeta {
        id: file.id,
        name: file.name.unwrap_or_default(),
        etag,
        size,
        modified_time: file.modified_time,
    }
}

fn sleep_backoff(attempt: usize) {
    let base_ms = 250u64.saturating_mul(1u64 << attempt.min(5));
    let jitter_ms: u64 = rand::thread_rng().gen_range(0..=150);
    std::thread::sleep(Duration::from_millis(base_ms + jitter_ms));
}

#[derive(Debug, Clone)]
struct StoredMockFile {
    meta: DriveFileMeta,
    bytes: Vec<u8>,
}

#[derive(Debug, Default)]
struct MockDriveState {
    files_by_id: BTreeMap<String, StoredMockFile>,
    change_log: Vec<(usize, DriveChange)>,
    next_version: u64,
    revoked_tokens: Vec<String>,
}

/// Deterministic in-memory Google Drive `appDataFolder` simulator for multi-device unit tests.
/// Enforces `If-Match` ETag preconditions and maintains an incremental `changes.list` log.
#[derive(Debug, Clone, Default)]
pub struct InMemoryDriveTransport {
    state: Arc<Mutex<MockDriveState>>,
    valid_tokens: Arc<Mutex<HashMap<String, String>>>,
}

impl InMemoryDriveTransport {
    pub fn new() -> Self {
        Self::default()
    }

    /// Registers a valid mock access token associated with an arbitrary test account label.
    pub fn authorize_token(&self, token: impl Into<String>, account_id: impl Into<String>) {
        self.valid_tokens
            .lock()
            .unwrap()
            .insert(token.into(), account_id.into());
    }

    pub fn revoked_tokens(&self) -> Vec<String> {
        self.state.lock().unwrap().revoked_tokens.clone()
    }

    fn require_auth(&self, token: &str) -> Result<(), SyncError> {
        if !self.valid_tokens.lock().unwrap().contains_key(token) {
            return Err(SyncError::Unauthorized);
        }
        Ok(())
    }
}

impl DriveTransport for InMemoryDriveTransport {
    fn list_app_data_files(&self, access_token: &str) -> Result<Vec<DriveFileMeta>, SyncError> {
        self.require_auth(access_token)?;
        let guard = self.state.lock().unwrap();
        Ok(guard.files_by_id.values().map(|f| f.meta.clone()).collect())
    }

    fn download_file(
        &self,
        access_token: &str,
        file_id: &str,
    ) -> Result<DownloadedFile, SyncError> {
        self.require_auth(access_token)?;
        let guard = self.state.lock().unwrap();
        let stored = guard.files_by_id.get(file_id).ok_or(SyncError::NotFound)?;
        Ok(DownloadedFile {
            etag: stored.meta.etag.clone(),
            bytes: stored.bytes.clone(),
        })
    }

    fn create_app_data_file(
        &self,
        access_token: &str,
        name: &str,
        _mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError> {
        self.require_auth(access_token)?;
        let mut guard = self.state.lock().unwrap();
        guard.next_version += 1;
        let id = format!("file-{}", Uuid::new_v4().simple());
        let meta = DriveFileMeta {
            id: id.clone(),
            name: name.to_string(),
            etag: format!("etag-{}", guard.next_version),
            size: Some(bytes.len() as u64),
            modified_time: None,
        };
        guard.files_by_id.insert(
            id.clone(),
            StoredMockFile {
                meta: meta.clone(),
                bytes: bytes.to_vec(),
            },
        );
        let seq = guard.change_log.len() + 1;
        guard.change_log.push((
            seq,
            DriveChange {
                file_id: id,
                removed: false,
                file: Some(meta.clone()),
            },
        ));
        Ok(meta)
    }

    fn update_file_if_match(
        &self,
        access_token: &str,
        file_id: &str,
        expected_etag: &str,
        _mime_type: &str,
        bytes: &[u8],
    ) -> Result<DriveFileMeta, SyncError> {
        self.require_auth(access_token)?;
        let mut guard = self.state.lock().unwrap();
        let current_etag = guard
            .files_by_id
            .get(file_id)
            .ok_or(SyncError::NotFound)?
            .meta
            .etag
            .clone();
        if current_etag != expected_etag {
            return Err(SyncError::PreconditionFailed);
        }

        guard.next_version += 1;
        let next_etag = format!("etag-{}", guard.next_version);
        let stored = guard.files_by_id.get_mut(file_id).unwrap();
        stored.meta.etag = next_etag;
        stored.meta.size = Some(bytes.len() as u64);
        stored.bytes = bytes.to_vec();
        let meta = stored.meta.clone();

        let seq = guard.change_log.len() + 1;
        guard.change_log.push((
            seq,
            DriveChange {
                file_id: file_id.to_string(),
                removed: false,
                file: Some(meta.clone()),
            },
        ));
        Ok(meta)
    }

    fn delete_file(&self, access_token: &str, file_id: &str) -> Result<(), SyncError> {
        self.require_auth(access_token)?;
        let mut guard = self.state.lock().unwrap();
        if guard.files_by_id.remove(file_id).is_some() {
            let seq = guard.change_log.len() + 1;
            guard.change_log.push((
                seq,
                DriveChange {
                    file_id: file_id.to_string(),
                    removed: true,
                    file: None,
                },
            ));
        }
        Ok(())
    }

    fn get_start_page_token(&self, access_token: &str) -> Result<String, SyncError> {
        self.require_auth(access_token)?;
        let guard = self.state.lock().unwrap();
        Ok((guard.change_log.len() + 1).to_string())
    }

    fn list_changes(&self, access_token: &str, page_token: &str) -> Result<ChangesPage, SyncError> {
        self.require_auth(access_token)?;
        let start_seq: usize = page_token
            .parse()
            .map_err(|_| SyncError::Transport("invalid mock pageToken".to_string()))?;
        let guard = self.state.lock().unwrap();
        let changes: Vec<DriveChange> = guard
            .change_log
            .iter()
            .filter(|(seq, _)| *seq >= start_seq)
            .map(|(_, change)| change.clone())
            .collect();
        let new_start_page_token = Some((guard.change_log.len() + 1).to_string());
        Ok(ChangesPage {
            changes,
            next_page_token: None,
            new_start_page_token,
        })
    }

    fn revoke_oauth_token(&self, token: &str) -> Result<(), SyncError> {
        self.state
            .lock()
            .unwrap()
            .revoked_tokens
            .push(token.to_string());
        self.valid_tokens.lock().unwrap().remove(token);
        Ok(())
    }
}
