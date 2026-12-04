use text_expander_engine::{CaseMode, PlatformKind, Snippet, TriggerBoundary};
use uuid::Uuid;

use crate::StorageError;

/// Magic bytes identifying the compact read-only binary index used by iOS/iPadOS
/// keyboard extensions inside the shared App Group container.
pub const COMPACT_MAGIC: &[u8; 4] = b"TXPX";
pub const COMPACT_VERSION: u16 = 1;

/// Lightweight snippet entry stored inside a `CompactIndex`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CompactEntry {
    pub id: Uuid,
    pub trigger: String,
    pub replacement: String,
    pub boundary: TriggerBoundary,
    pub case_mode: CaseMode,
    pub app_exclusions: Vec<String>,
}

/// Read-only compact binary index engineered for low-RAM (< 30 MB) keyboard extensions.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CompactIndex {
    entries: Vec<CompactEntry>,
}

impl CompactIndex {
    /// Serializes all enabled, non-deleted snippets into a versioned `TXPX` binary blob.
    pub fn encode(snippets: &[Snippet]) -> Result<Vec<u8>, StorageError> {
        Self::encode_for_platform(snippets, PlatformKind::Unknown)
    }

    /// Serializes enabled, non-deleted snippets applicable to `platform` into a `TXPX` blob.
    pub fn encode_for_platform(
        snippets: &[Snippet],
        platform: PlatformKind,
    ) -> Result<Vec<u8>, StorageError> {
        let active: Vec<&Snippet> = snippets
            .iter()
            .filter(|s| {
                s.enabled
                    && !s.deleted
                    && !s.trigger.is_empty()
                    && (platform == PlatformKind::Unknown
                        || !s.platform_exclusions.contains(&platform))
            })
            .collect();

        let count = u32::try_from(active.len()).map_err(|_| {
            StorageError::InvalidCompactIndex("too many snippets for compact index".to_string())
        })?;

        let mut buf = Vec::with_capacity(16 + active.len() * 64);
        buf.extend_from_slice(COMPACT_MAGIC);
        buf.extend_from_slice(&COMPACT_VERSION.to_le_bytes());
        buf.extend_from_slice(&count.to_le_bytes());

        for snippet in active {
            buf.extend_from_slice(snippet.id.as_bytes());
            buf.push(encode_boundary(snippet.boundary));
            buf.push(encode_case_mode(snippet.case_mode));
            write_str(&mut buf, &snippet.trigger)?;
            write_str(&mut buf, &snippet.replacement)?;

            let excl_count = u32::try_from(snippet.app_exclusions.len()).map_err(|_| {
                StorageError::InvalidCompactIndex("too many app exclusions".to_string())
            })?;
            buf.extend_from_slice(&excl_count.to_le_bytes());
            for excl in &snippet.app_exclusions {
                write_str(&mut buf, excl)?;
            }
        }

        Ok(buf)
    }

    /// Parses a versioned `TXPX` binary blob produced by `CompactIndex::encode`.
    pub fn decode(bytes: &[u8]) -> Result<Self, StorageError> {
        let mut cursor = 0usize;
        if bytes.len() < 10 {
            return Err(StorageError::InvalidCompactIndex(
                "compact index truncated header".to_string(),
            ));
        }

        if &bytes[..4] != COMPACT_MAGIC {
            return Err(StorageError::InvalidCompactIndex(
                "invalid magic header".to_string(),
            ));
        }
        cursor += 4;

        let version = read_u16(bytes, &mut cursor)?;
        if version != COMPACT_VERSION {
            return Err(StorageError::InvalidCompactIndex(format!(
                "unsupported compact index version: {version}"
            )));
        }

        let count = read_u32(bytes, &mut cursor)? as usize;
        let mut entries = Vec::with_capacity(count.min(1024));

        for _ in 0..count {
            let uuid_bytes = read_exact::<16>(bytes, &mut cursor)?;
            let id = Uuid::from_bytes(uuid_bytes);
            let boundary = decode_boundary(read_u8(bytes, &mut cursor)?)?;
            let case_mode = decode_case_mode(read_u8(bytes, &mut cursor)?)?;
            let trigger = read_str(bytes, &mut cursor)?;
            let replacement = read_str(bytes, &mut cursor)?;
            let excl_count = read_u32(bytes, &mut cursor)? as usize;
            let mut app_exclusions = Vec::with_capacity(excl_count.min(32));
            for _ in 0..excl_count {
                app_exclusions.push(read_str(bytes, &mut cursor)?);
            }

            entries.push(CompactEntry {
                id,
                trigger,
                replacement,
                boundary,
                case_mode,
                app_exclusions,
            });
        }

        Ok(Self { entries })
    }

    /// Finds an active entry matching `trigger` (respecting `CaseMode`).
    pub fn find_trigger(&self, trigger: &str) -> Option<&CompactEntry> {
        self.entries.iter().find(|entry| match entry.case_mode {
            CaseMode::Exact => entry.trigger == trigger,
            CaseMode::CaseInsensitive | CaseMode::PropagateCase => {
                entry.trigger.to_lowercase() == trigger.to_lowercase()
            }
        })
    }

    pub fn entries(&self) -> &[CompactEntry] {
        &self.entries
    }
}

fn encode_boundary(b: TriggerBoundary) -> u8 {
    match b {
        TriggerBoundary::Immediate => 0,
        TriggerBoundary::WordBoundary => 1,
        TriggerBoundary::Delimiter => 2,
    }
}

fn decode_boundary(byte: u8) -> Result<TriggerBoundary, StorageError> {
    match byte {
        0 => Ok(TriggerBoundary::Immediate),
        1 => Ok(TriggerBoundary::WordBoundary),
        2 => Ok(TriggerBoundary::Delimiter),
        other => Err(StorageError::InvalidCompactIndex(format!(
            "invalid boundary byte: {other}"
        ))),
    }
}

fn encode_case_mode(c: CaseMode) -> u8 {
    match c {
        CaseMode::Exact => 0,
        CaseMode::CaseInsensitive => 1,
        CaseMode::PropagateCase => 2,
    }
}

fn decode_case_mode(byte: u8) -> Result<CaseMode, StorageError> {
    match byte {
        0 => Ok(CaseMode::Exact),
        1 => Ok(CaseMode::CaseInsensitive),
        2 => Ok(CaseMode::PropagateCase),
        other => Err(StorageError::InvalidCompactIndex(format!(
            "invalid case_mode byte: {other}"
        ))),
    }
}

fn write_str(buf: &mut Vec<u8>, s: &str) -> Result<(), StorageError> {
    let len = u32::try_from(s.len())
        .map_err(|_| StorageError::InvalidCompactIndex("string exceeds u32 length".to_string()))?;
    buf.extend_from_slice(&len.to_le_bytes());
    buf.extend_from_slice(s.as_bytes());
    Ok(())
}

fn read_exact<const N: usize>(bytes: &[u8], cursor: &mut usize) -> Result<[u8; N], StorageError> {
    if bytes.len().saturating_sub(*cursor) < N {
        return Err(StorageError::InvalidCompactIndex(
            "unexpected EOF in compact index".to_string(),
        ));
    }
    let mut out = [0u8; N];
    out.copy_from_slice(&bytes[*cursor..*cursor + N]);
    *cursor += N;
    Ok(out)
}

fn read_u8(bytes: &[u8], cursor: &mut usize) -> Result<u8, StorageError> {
    Ok(read_exact::<1>(bytes, cursor)?[0])
}

fn read_u16(bytes: &[u8], cursor: &mut usize) -> Result<u16, StorageError> {
    Ok(u16::from_le_bytes(read_exact::<2>(bytes, cursor)?))
}

fn read_u32(bytes: &[u8], cursor: &mut usize) -> Result<u32, StorageError> {
    Ok(u32::from_le_bytes(read_exact::<4>(bytes, cursor)?))
}

fn read_str(bytes: &[u8], cursor: &mut usize) -> Result<String, StorageError> {
    let len = read_u32(bytes, cursor)? as usize;
    if bytes.len().saturating_sub(*cursor) < len {
        return Err(StorageError::InvalidCompactIndex(
            "string length exceeds remaining compact index bytes".to_string(),
        ));
    }
    let slice = &bytes[*cursor..*cursor + len];
    *cursor += len;
    String::from_utf8(slice.to_vec())
        .map_err(|e| StorageError::InvalidCompactIndex(format!("invalid UTF-8 string: {e}")))
}
