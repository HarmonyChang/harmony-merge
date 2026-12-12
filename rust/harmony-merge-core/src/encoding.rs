use chardetng::EncodingDetector;
use encoding_rs::{Encoding, UTF_16BE, UTF_16LE, UTF_8};

/// Number of leading bytes scanned for NUL bytes to detect binary files (SPEC 2.1).
pub const BINARY_SNIFF_BYTES: usize = 8 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum LineEnding {
    Lf = 0,
    Crlf = 1,
    Cr = 2,
    Mixed = 3,
}

impl LineEnding {
    pub fn label(self) -> &'static str {
        match self {
            LineEnding::Lf => "LF",
            LineEnding::Crlf => "CRLF",
            LineEnding::Cr => "CR",
            LineEnding::Mixed => "Mixed",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodeResult {
    pub text: String,
    pub encoding_name: String,
    pub has_bom: bool,
    pub line_ending: LineEnding,
    pub is_binary: bool,
    pub had_replacement_errors: bool,
}

/// Detect whether raw bytes look like a binary file (NUL byte in first 8 KB, excluding valid UTF-16 BOM).
pub fn is_likely_binary(bytes: &[u8]) -> bool {
    if bytes.starts_with(&[0xFF, 0xFE]) || bytes.starts_with(&[0xFE, 0xFF]) {
        return false;
    }
    let sniff_len = bytes.len().min(BINARY_SNIFF_BYTES);
    bytes[..sniff_len].contains(&0)
}

/// Detect encoding (UTF-8 BOM, UTF-16 LE/BE BOM, valid UTF-8, or chardetng fallback for GBK/etc.)
/// and decode into a Rust UTF-8 `String`.
pub fn decode_bytes(bytes: &[u8]) -> DecodeResult {
    let is_binary = is_likely_binary(bytes);

    let (encoding, has_bom, payload): (&'static Encoding, bool, &[u8]) =
        if let Some(rest) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
            (UTF_8, true, rest)
        } else if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
            (UTF_16LE, true, rest)
        } else if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
            (UTF_16BE, true, rest)
        } else if std::str::from_utf8(bytes).is_ok() {
            (UTF_8, false, bytes)
        } else {
            let mut detector = EncodingDetector::new();
            let sample_len = bytes.len().min(64 * 1024);
            detector.feed(&bytes[..sample_len], sample_len == bytes.len());
            let guessed = detector.guess(None, true);
            (guessed, false, bytes)
        };

    let (cow, had_errors) = if encoding == UTF_8 && !had_invalid_utf8(payload) {
        // Fast zero-overhead path for clean UTF-8
        let s = unsafe { std::str::from_utf8_unchecked(payload) };
        (std::borrow::Cow::Borrowed(s), false)
    } else {
        let (decoded, _, had_err) = encoding.decode(payload);
        (decoded, had_err)
    };

    let text = cow.into_owned();
    let line_ending = detect_line_ending(&text);

    DecodeResult {
        text,
        encoding_name: encoding.name().to_string(),
        has_bom,
        line_ending,
        is_binary,
        had_replacement_errors: had_errors,
    }
}

#[inline]
fn had_invalid_utf8(bytes: &[u8]) -> bool {
    std::str::from_utf8(bytes).is_err()
}

pub fn detect_line_ending(text: &str) -> LineEnding {
    let bytes = text.as_bytes();
    let mut has_lf = false;
    let mut has_crlf = false;
    let mut has_cr = false;

    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'\r' => {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
                    has_crlf = true;
                    i += 2;
                    continue;
                } else {
                    has_cr = true;
                }
            }
            b'\n' => {
                has_lf = true;
            }
            _ => {}
        }
        i += 1;
        // Early exit once Mixed is confirmed
        let count = (has_lf as u8) + (has_crlf as u8) + (has_cr as u8);
        if count > 1 {
            return LineEnding::Mixed;
        }
    }

    match (has_lf, has_crlf, has_cr) {
        (false, true, false) => LineEnding::Crlf,
        (false, false, true) => LineEnding::Cr,
        (true, false, false) | (false, false, false) => LineEnding::Lf,
        _ => LineEnding::Mixed,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_utf8_and_line_endings() {
        let res = decode_bytes(b"hello\r\nworld\r\n");
        assert_eq!(res.encoding_name, "UTF-8");
        assert!(!res.has_bom);
        assert_eq!(res.line_ending, LineEnding::Crlf);
        assert!(!res.is_binary);

        let mixed = decode_bytes(b"a\nb\r\nc\n");
        assert_eq!(mixed.line_ending, LineEnding::Mixed);
    }

    #[test]
    fn detects_utf16_le_bom() {
        let mut raw = vec![0xFF, 0xFE];
        for cu in "你好\n".encode_utf16() {
            raw.extend_from_slice(&cu.to_le_bytes());
        }
        let res = decode_bytes(&raw);
        assert_eq!(res.encoding_name, "UTF-16LE");
        assert!(res.has_bom);
        assert!(!res.is_binary);
        assert_eq!(res.text, "你好\n");
    }

    #[test]
    fn detects_gbk_text() {
        let (encoded, _, _) = encoding_rs::GBK.encode("简体中文文本比对测试内容，确保字符集检测准确无误。\n第二行内容继续测试。\n");
        let res = decode_bytes(&encoded);
        assert!(!res.is_binary);
        assert!(res.text.contains("简体中文文本比对测试内容"));
    }

    #[test]
    fn detects_binary_nul_bytes() {
        let raw = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR";
        let res = decode_bytes(raw);
        assert!(res.is_binary);
    }
}
