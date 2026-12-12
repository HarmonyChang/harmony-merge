use regex::RegexBuilder;

use crate::buffer::TextBuffer;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub struct SearchMatch {
    pub side: u32, // 0 = left, 1 = right
    pub line_idx: u32,
    pub byte_start: u32,
    pub byte_len: u32,
}

#[derive(Debug, Clone, Copy)]
pub struct SearchOptions {
    pub case_sensitive: bool,
    pub use_regex: bool,
    pub search_left: bool,
    pub search_right: bool,
}

pub fn search_buffer(
    buf: &TextBuffer,
    side: u32,
    query: &str,
    case_sensitive: bool,
    use_regex: bool,
    max_matches: usize,
    out: &mut Vec<SearchMatch>,
) -> Result<(), regex::Error> {
    if query.is_empty() {
        return Ok(());
    }
    let pattern = if use_regex {
        query.to_string()
    } else {
        regex::escape(query)
    };
    let re = RegexBuilder::new(&pattern)
        .case_insensitive(!case_sensitive)
        .build()?;

    let line_count = buf.line_count();
    for line_idx in 0..line_count {
        if out.len() >= max_matches {
            break;
        }
        let line = buf.line_text_stripped(line_idx);
        for m in re.find_iter(&line) {
            if out.len() >= max_matches {
                break;
            }
            if m.end() > m.start() {
                out.push(SearchMatch {
                    side,
                    line_idx: line_idx as u32,
                    byte_start: m.start() as u32,
                    byte_len: (m.end() - m.start()) as u32,
                });
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_literal_and_regex_matches_case_insensitively() {
        let buf = TextBuffer::from_str("RetryPolicy retry = 3;\nretry_count = 5;\n");
        let mut out = Vec::new();
        search_buffer(&buf, 0, "retry", false, false, 100, &mut out).unwrap();
        assert_eq!(out.len(), 3);

        out.clear();
        search_buffer(&buf, 0, r"\d+", true, true, 100, &mut out).unwrap();
        assert_eq!(out.len(), 2);
        assert_eq!(out[0].line_idx, 0);
        assert_eq!(out[1].line_idx, 1);
    }
}
