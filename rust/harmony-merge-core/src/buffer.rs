use std::fs;
use std::path::Path;

use ropey::Rope;
use tree_sitter::{InputEdit, Point};

use crate::encoding::{decode_bytes, detect_line_ending, LineEnding};

#[derive(Debug, Clone)]
pub struct TextBuffer {
    rope: Rope,
    pub encoding_name: String,
    pub has_bom: bool,
    pub line_ending: LineEnding,
    pub is_binary: bool,
}

impl TextBuffer {
    pub fn from_str(text: &str) -> Self {
        let line_ending = detect_line_ending(text);
        Self {
            rope: Rope::from_str(text),
            encoding_name: "UTF-8".to_string(),
            has_bom: false,
            line_ending,
            is_binary: false,
        }
    }

    pub fn from_bytes(bytes: &[u8]) -> Self {
        let decoded = decode_bytes(bytes);
        Self {
            rope: Rope::from_str(&decoded.text),
            encoding_name: decoded.encoding_name,
            has_bom: decoded.has_bom,
            line_ending: decoded.line_ending,
            is_binary: decoded.is_binary,
        }
    }

    pub fn from_file(path: impl AsRef<Path>) -> std::io::Result<Self> {
        use std::io::{BufReader, Read, Seek, SeekFrom};

        let mut file = fs::File::open(path.as_ref())?;
        let mut head = [0u8; crate::encoding::BINARY_SNIFF_BYTES];
        let n = file.read(&mut head)?;
        let sniff = &head[..n];
        let is_binary = crate::encoding::is_likely_binary(sniff);
        let has_bom = sniff.starts_with(&[0xEF, 0xBB, 0xBF])
            || sniff.starts_with(&[0xFF, 0xFE])
            || sniff.starts_with(&[0xFE, 0xFF]);

        if !has_bom && !is_binary {
            file.seek(SeekFrom::Start(0))?;
            if let Ok(rope) = Rope::from_reader(BufReader::with_capacity(64 * 1024, file)) {
                let line_ending = detect_rope_line_ending(&rope);
                return Ok(Self {
                    rope,
                    encoding_name: "UTF-8".to_string(),
                    has_bom: false,
                    line_ending,
                    is_binary: false,
                });
            }
        }

        let bytes = fs::read(path)?;
        Ok(Self::from_owned_bytes(bytes))
    }

    /// Consume owned bytes directly so clean UTF-8 inputs avoid allocating an extra full-file copy.
    pub fn from_owned_bytes(bytes: Vec<u8>) -> Self {
        let is_binary = crate::encoding::is_likely_binary(&bytes);
        let has_utf8_bom = bytes.starts_with(&[0xEF, 0xBB, 0xBF]);
        let has_utf16_bom =
            bytes.starts_with(&[0xFF, 0xFE]) || bytes.starts_with(&[0xFE, 0xFF]);

        if !has_utf16_bom && !has_utf8_bom {
            match String::from_utf8(bytes) {
                Ok(text) => {
                    let line_ending = detect_line_ending(&text);
                    let rope = Rope::from_str(&text);
                    drop(text);
                    return Self {
                        rope,
                        encoding_name: "UTF-8".to_string(),
                        has_bom: false,
                        line_ending,
                        is_binary,
                    };
                }
                Err(err) => {
                    return Self::from_bytes(&err.into_bytes());
                }
            }
        }
        Self::from_bytes(&bytes)
    }

    #[inline]
    pub fn rope(&self) -> &Rope {
        &self.rope
    }

    #[inline]
    pub fn len_bytes(&self) -> usize {
        self.rope.len_bytes()
    }

    pub fn full_text(&self) -> String {
        self.rope.to_string()
    }

    pub fn default_eol_str(&self) -> &'static str {
        match self.line_ending {
            LineEnding::Crlf => "\r\n",
            LineEnding::Cr => "\r",
            LineEnding::Lf | LineEnding::Mixed => "\n",
        }
    }

    pub fn ends_with_newline(&self) -> bool {
        let len = self.rope.len_bytes();
        len > 0 && matches!(self.rope.byte(len - 1), b'\n' | b'\r')
    }

    /// Byte range `[start_byte, end_byte)` spanning `count` full lines starting at `start_line`.
    pub fn line_range_bytes(&self, start_line: usize, count: usize) -> (usize, usize) {
        let total = self.line_count();
        let s_line = start_line.min(total);
        let e_line = s_line.saturating_add(count).min(total);
        let start_byte = if s_line >= total {
            self.rope.len_bytes()
        } else {
            self.rope.line_to_byte(s_line)
        };
        let end_byte = if e_line >= total {
            self.rope.len_bytes()
        } else {
            self.rope.line_to_byte(e_line)
        };
        (start_byte, end_byte)
    }

    pub fn slice_bytes_to_string(&self, start_byte: usize, end_byte: usize) -> String {
        let len = self.rope.len_bytes();
        let s = start_byte.min(len);
        let e = end_byte.max(s).min(len);
        self.rope.byte_slice(s..e).to_string()
    }

    /// Logical line count (does not count a trailing empty slice after a final '\n' as an extra line
    /// unless the buffer is empty, where line count is 0).
    pub fn line_count(&self) -> usize {
        let bytes = self.rope.len_bytes();
        if bytes == 0 {
            return 0;
        }
        let raw = self.rope.len_lines();
        if self.rope.byte(bytes - 1) == b'\n' {
            raw.saturating_sub(1)
        } else {
            raw
        }
    }

    /// Returns the line text with trailing `\r` / `\n` stripped for rendering.
    pub fn line_text_stripped(&self, line_idx: usize) -> String {
        if line_idx >= self.line_count() {
            return String::new();
        }
        let slice = self.rope.line(line_idx);
        let mut s = slice.to_string();
        if s.ends_with('\n') {
            s.pop();
            if s.ends_with('\r') {
                s.pop();
            }
        } else if s.ends_with('\r') {
            s.pop();
        }
        s
    }

    /// Returns raw line including its line terminator.
    pub fn line_raw(&self, line_idx: usize) -> String {
        if line_idx >= self.line_count() {
            return String::new();
        }
        self.rope.line(line_idx).to_string()
    }

    /// Returns byte range `[start, end)` of `line_idx` inside the Rope (excluding trailing `\r\n` / `\n`).
    pub fn line_byte_range_stripped(&self, line_idx: usize) -> (usize, usize) {
        if line_idx >= self.line_count() {
            return (0, 0);
        }
        let start = self.rope.line_to_byte(line_idx);
        let slice = self.rope.line(line_idx);
        let mut len = slice.len_bytes();
        if len > 0 && slice.byte(len - 1) == b'\n' {
            len -= 1;
            if len > 0 && slice.byte(len - 1) == b'\r' {
                len -= 1;
            }
        } else if len > 0 && slice.byte(len - 1) == b'\r' {
            len -= 1;
        }
        (start, start + len)
    }

    /// Apply an incremental UTF-8 byte edit and return the Tree-sitter `InputEdit` metadata.
    pub fn apply_edit(
        &mut self,
        start_byte: usize,
        deleted_bytes: usize,
        inserted_text: &str,
    ) -> InputEdit {
        let len_bytes = self.rope.len_bytes();
        let clamped_start = start_byte.min(len_bytes);
        let old_end_byte = clamped_start.saturating_add(deleted_bytes).min(len_bytes);

        let start_position = self.byte_to_point(clamped_start);
        let old_end_position = self.byte_to_point(old_end_byte);

        let start_char = self.rope.byte_to_char(clamped_start);
        let old_end_char = self.rope.byte_to_char(old_end_byte);

        if old_end_char > start_char {
            self.rope.remove(start_char..old_end_char);
        }
        if !inserted_text.is_empty() {
            self.rope.insert(start_char, inserted_text);
        }

        // Re-detect line ending whenever newlines were inserted or content was removed
        // so pasting CRLF text into an empty LF paste tab accurately shows CRLF in the pathbar.
        if old_end_byte > clamped_start
            || inserted_text.bytes().any(|b| b == b'\n' || b == b'\r')
        {
            self.line_ending = detect_rope_line_ending_limited(&self.rope, 512);
        }

        let new_end_byte = clamped_start + inserted_text.len();
        let new_end_position = self.byte_to_point(new_end_byte);

        InputEdit {
            start_byte: clamped_start,
            old_end_byte,
            new_end_byte,
            start_position,
            old_end_position,
            new_end_position,
        }
    }

    /// Convert a `(line_idx, utf16_col)` position to a byte offset in the Rope, clamping
    /// `utf16_col` strictly to the line body (excluding trailing `\r`/`\n`).
    pub fn line_utf16_to_byte(&self, line_idx: usize, utf16_col: usize) -> usize {
        let total_lines = self.line_count();
        if total_lines == 0 {
            return 0;
        }
        if line_idx >= total_lines {
            return self.rope.len_bytes();
        }
        let slice = self.rope.line(line_idx);
        let line_start_byte = self.rope.line_to_byte(line_idx);
        let mut body_chars = slice.len_chars();
        if body_chars > 0 && slice.char(body_chars - 1) == '\n' {
            body_chars -= 1;
            if body_chars > 0 && slice.char(body_chars - 1) == '\r' {
                body_chars -= 1;
            }
        } else if body_chars > 0 && slice.char(body_chars - 1) == '\r' {
            body_chars -= 1;
        }
        let body_slice = slice.slice(..body_chars);
        let clamped_u16 = utf16_col.min(body_slice.len_utf16_cu());
        let char_in_line = body_slice.utf16_cu_to_char(clamped_u16);
        line_start_byte + body_slice.char_to_byte(char_in_line)
    }

    /// Apply an edit expressed in line index + UTF-16 column range (convenient for Swift `NSTextInputClient`).
    pub fn apply_line_utf16_edit(
        &mut self,
        line_idx: usize,
        utf16_start: usize,
        utf16_deleted_len: usize,
        inserted_text: &str,
    ) -> InputEdit {
        let total_lines = self.line_count();
        if total_lines == 0 {
            return self.apply_edit(0, 0, inserted_text);
        }
        let target_line = line_idx.min(total_lines - 1);
        let start_byte = self.line_utf16_to_byte(target_line, utf16_start);
        let end_byte = self.line_utf16_to_byte(target_line, utf16_start.saturating_add(utf16_deleted_len));
        self.apply_edit(start_byte, end_byte.saturating_sub(start_byte), inserted_text)
    }

    /// Convert a line-local UTF-8 byte range `[byte_start, byte_end)` to UTF-16 `(start, len)`.
    pub fn line_utf8_to_utf16(line: &str, byte_start: usize, byte_end: usize) -> (u32, u32) {
        let clamped_start = clamp_char_boundary(line, byte_start);
        let clamped_end = clamp_char_boundary(line, byte_end.max(clamped_start));
        let u16_start: usize = line[..clamped_start].encode_utf16().count();
        let u16_len: usize = line[clamped_start..clamped_end].encode_utf16().count();
        (u16_start as u32, u16_len as u32)
    }

    pub fn byte_to_point(&self, byte_idx: usize) -> Point {
        let clamped = byte_idx.min(self.rope.len_bytes());
        let row = self.rope.byte_to_line(clamped);
        let col = clamped - self.rope.line_to_byte(row);
        Point::new(row, col)
    }
}

#[inline]
fn detect_rope_line_ending(rope: &Rope) -> LineEnding {
    detect_rope_line_ending_limited(rope, 4_096)
}

#[inline]
fn detect_rope_line_ending_limited(rope: &Rope, max_lines: usize) -> LineEnding {
    let mut has_lf = false;
    let mut has_crlf = false;
    let mut has_cr = false;
    let sample_lines = rope.len_lines().min(max_lines);
    for i in 0..sample_lines {
        let slice = rope.line(i);
        let len = slice.len_bytes();
        if len >= 2 && slice.byte(len - 2) == b'\r' && slice.byte(len - 1) == b'\n' {
            has_crlf = true;
        } else if len >= 1 && slice.byte(len - 1) == b'\n' {
            has_lf = true;
        } else if len >= 1 && slice.byte(len - 1) == b'\r' {
            has_cr = true;
        }
        if (has_lf as u8) + (has_crlf as u8) + (has_cr as u8) > 1 {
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

#[inline]
fn clamp_char_boundary(s: &str, mut idx: usize) -> usize {
    if idx >= s.len() {
        return s.len();
    }
    while idx > 0 && !s.is_char_boundary(idx) {
        idx -= 1;
    }
    idx
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edit_and_utf16_conversion_with_cjk_and_emoji() {
        let mut buf = TextBuffer::from_str("hello 世界🚀\nsecond\n");
        assert_eq!(buf.line_count(), 2);
        let line = buf.line_text_stripped(0);
        // "hello " = 6 bytes/utf16, "世界" = 6 bytes / 2 utf16, "🚀" = 4 bytes / 2 utf16
        let (u16_start, u16_len) = TextBuffer::line_utf8_to_utf16(&line, 6, 16);
        assert_eq!((u16_start, u16_len), (6, 4));

        // Replace "世界" (utf16 [6..8]) with "Rust"
        let edit = buf.apply_line_utf16_edit(0, 6, 2, "Rust");
        assert_eq!(edit.start_byte, 6);
        assert_eq!(edit.old_end_byte, 12);
        assert_eq!(edit.new_end_byte, 10);
        assert_eq!(buf.line_text_stripped(0), "hello Rust🚀");
    }
}
