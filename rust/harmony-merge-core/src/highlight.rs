use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use ropey::Rope;
use tree_sitter::{InputEdit, Language, ParseOptions, Parser, Tree};

/// Auto-downgrade thresholds from SPEC.md (Section 2.1 & 9).
pub const HIGHLIGHT_MAX_BYTES: usize = 5 * 1024 * 1024;
pub const HIGHLIGHT_MAX_LINES: usize = 50_000;
/// Safety ceiling per background Tree-sitter parse to avoid stalling on pathological error recovery.
const MAX_PARSE_DURATION: Duration = Duration::from_millis(80);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum SyntaxLanguage {
    PlainText = 0,
    Java = 1,
    Python = 2,
    Json = 3,
    Yaml = 4,
    Sql = 5,
    Markdown = 6,
}

impl SyntaxLanguage {
    pub fn from_extension(ext: &str) -> Self {
        match ext.to_ascii_lowercase().as_str() {
            "java" => SyntaxLanguage::Java,
            "py" | "pyw" => SyntaxLanguage::Python,
            "json" | "jsonc" => SyntaxLanguage::Json,
            "yml" | "yaml" => SyntaxLanguage::Yaml,
            "sql" => SyntaxLanguage::Sql,
            "md" | "markdown" => SyntaxLanguage::Markdown,
            _ => SyntaxLanguage::PlainText,
        }
    }

    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => SyntaxLanguage::Java,
            2 => SyntaxLanguage::Python,
            3 => SyntaxLanguage::Json,
            4 => SyntaxLanguage::Yaml,
            5 => SyntaxLanguage::Sql,
            6 => SyntaxLanguage::Markdown,
            _ => SyntaxLanguage::PlainText,
        }
    }

    pub(crate) fn ts_language(self) -> Option<Language> {
        match self {
            SyntaxLanguage::PlainText => None,
            SyntaxLanguage::Java => Some(tree_sitter_java::LANGUAGE.into()),
            SyntaxLanguage::Python => Some(tree_sitter_python::LANGUAGE.into()),
            SyntaxLanguage::Json => Some(tree_sitter_json::LANGUAGE.into()),
            SyntaxLanguage::Yaml => Some(tree_sitter_yaml::LANGUAGE.into()),
            SyntaxLanguage::Sql => Some(tree_sitter_sequel::LANGUAGE.into()),
            SyntaxLanguage::Markdown => Some(tree_sitter_md::LANGUAGE.into()),
        }
    }
}

/// Token classes aligned with SPEC.md Section 3.2 color tokens.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum HighlightTokenKind {
    Plain = 0,
    Keyword = 1,
    String = 2,
    Comment = 3,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub struct HighlightSpan {
    /// Line-local UTF-8 byte offset.
    pub start: u32,
    /// Line-local UTF-8 byte length.
    pub len: u32,
    /// `HighlightTokenKind` as u32.
    pub kind: u32,
}

pub struct SyntaxHighlighter {
    language: SyntaxLanguage,
    parser: Option<Parser>,
    tree: Option<Tree>,
    pub downgraded: bool,
    pub dirty: bool,
}

impl SyntaxHighlighter {
    pub fn new(language: SyntaxLanguage) -> Self {
        let parser = language.ts_language().and_then(|ts_lang| {
            let mut p = Parser::new();
            p.set_language(&ts_lang).ok()?;
            Some(p)
        });
        Self {
            language,
            parser,
            tree: None,
            downgraded: false,
            dirty: false,
        }
    }

    pub fn language(&self) -> SyntaxLanguage {
        self.language
    }

    pub fn tree_snapshot(&self) -> Option<Tree> {
        self.tree.clone()
    }

    pub fn replace_tree(&mut self, tree: Option<Tree>, downgraded: bool) {
        self.tree = tree;
        self.downgraded = downgraded;
        self.dirty = false;
    }

    /// Microsecond edit-only update on the UI/keystroke thread; actual reparse runs asynchronously.
    pub fn record_edit(&mut self, edit: InputEdit) {
        if let Some(tree) = self.tree.as_mut() {
            tree.edit(&edit);
        }
        self.dirty = true;
    }

    /// Zero-copy full parse directly over `ropey::Rope` chunks with cancellation & timeout guard.
    pub fn reparse_full(&mut self, rope: &Rope) {
        if rope.len_bytes() > HIGHLIGHT_MAX_BYTES || rope.len_lines() > HIGHLIGHT_MAX_LINES {
            self.tree = None;
            self.downgraded = true;
            self.dirty = false;
            return;
        }
        self.downgraded = false;
        let Some(parser) = self.parser.as_mut() else {
            self.tree = None;
            self.dirty = false;
            return;
        };
        let deadline = Instant::now() + MAX_PARSE_DURATION;
        let mut progress = |_state: &tree_sitter::ParseState| Instant::now() > deadline;
        let opts = ParseOptions::new().progress_callback(&mut progress);
        self.tree = parser.parse_with_options(
            &mut |byte_offset, _pos| {
                if byte_offset >= rope.len_bytes() {
                    return &[][..];
                }
                let (chunk, chunk_start, _, _) = rope.chunk_at_byte(byte_offset);
                &chunk.as_bytes()[byte_offset - chunk_start..]
            },
            None,
            Some(opts),
        );
        self.dirty = false;
    }

    /// Background incremental reparse using an O(1) cloned Rope + Tree snapshot and AtomicBool cancel flag.
    pub fn parse_snapshot_in_background(
        language: SyntaxLanguage,
        rope: &Rope,
        old_tree: Option<&Tree>,
        cancel: Option<&AtomicBool>,
    ) -> Option<(Option<Tree>, bool)> {
        if rope.len_bytes() > HIGHLIGHT_MAX_BYTES || rope.len_lines() > HIGHLIGHT_MAX_LINES {
            return Some((None, true));
        }
        let Some(ts_lang) = language.ts_language() else {
            return Some((None, false));
        };
        let mut parser = Parser::new();
        if parser.set_language(&ts_lang).is_err() {
            return Some((None, false));
        }
        let deadline = Instant::now() + MAX_PARSE_DURATION;
        let mut cancelled = false;
        let mut progress = |_state: &tree_sitter::ParseState| {
            if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
                cancelled = true;
                return true;
            }
            Instant::now() > deadline
        };
        let opts = ParseOptions::new().progress_callback(&mut progress);
        let parsed = parser.parse_with_options(
            &mut |byte_offset, _pos| {
                if byte_offset >= rope.len_bytes() {
                    return &[][..];
                }
                let (chunk, chunk_start, _, _) = rope.chunk_at_byte(byte_offset);
                &chunk.as_bytes()[byte_offset - chunk_start..]
            },
            old_tree,
            Some(opts),
        );
        if cancelled {
            return None;
        }
        Some((parsed, false))
    }

    /// Query highlight spans intersecting `[line_start_byte, line_end_byte)` in O(log AST + tokens_on_line).
    pub fn highlight_line_range(
        &self,
        line_start_byte: usize,
        line_end_byte: usize,
        out: &mut Vec<HighlightSpan>,
    ) {
        out.clear();
        if self.downgraded || line_end_byte <= line_start_byte {
            return;
        }
        let Some(tree) = self.tree.as_ref() else {
            return;
        };

        let mut cursor = tree.walk();
        collect_spans(&mut cursor, line_start_byte, line_end_byte, out);
    }
}

fn collect_spans(
    cursor: &mut tree_sitter::TreeCursor<'_>,
    line_start: usize,
    line_end: usize,
    out: &mut Vec<HighlightSpan>,
) {
    let node = cursor.node();
    let n_start = node.start_byte();
    let n_end = node.end_byte();

    if n_end <= line_start || n_start >= line_end {
        return;
    }

    if let Some(kind) = classify_whole_node(node.kind()) {
        let s = n_start.max(line_start) - line_start;
        let e = n_end.min(line_end) - line_start;
        if e > s {
            out.push(HighlightSpan {
                start: s as u32,
                len: (e - s) as u32,
                kind: kind as u32,
            });
        }
        return;
    }

    if node.child_count() == 0 {
        if let Some(kind) = classify_leaf(node) {
            let s = n_start.max(line_start) - line_start;
            let e = n_end.min(line_end) - line_start;
            if e > s {
                out.push(HighlightSpan {
                    start: s as u32,
                    len: (e - s) as u32,
                    kind: kind as u32,
                });
            }
        }
        return;
    }

    if cursor.goto_first_child() {
        loop {
            let child = cursor.node();
            if child.end_byte() > line_start {
                if child.start_byte() >= line_end {
                    break;
                }
                collect_spans(cursor, line_start, line_end, out);
            }
            if !cursor.goto_next_sibling() {
                break;
            }
        }
        cursor.goto_parent();
    }
}

#[inline]
fn classify_whole_node(kind: &str) -> Option<HighlightTokenKind> {
    if kind.contains("comment") {
        return Some(HighlightTokenKind::Comment);
    }
    if matches!(
        kind,
        "string"
            | "string_literal"
            | "character_literal"
            | "text_block"
            | "double_quote_scalar"
            | "single_quote_scalar"
            | "string_content"
    ) {
        return Some(HighlightTokenKind::String);
    }
    None
}

#[inline]
fn classify_leaf(node: tree_sitter::Node<'_>) -> Option<HighlightTokenKind> {
    let kind = node.kind();
    if kind.contains("comment") {
        return Some(HighlightTokenKind::Comment);
    }
    if !node.is_named()
        && !kind.is_empty()
        && kind
            .bytes()
            .all(|b| b.is_ascii_alphabetic() || b == b'_')
    {
        return Some(HighlightTokenKind::Keyword);
    }
    if matches!(
        kind,
        "integral_type"
            | "floating_point_type"
            | "boolean_type"
            | "void_type"
            | "true"
            | "false"
            | "null_literal"
            | "none"
    ) || kind.starts_with("keyword_")
    {
        return Some(HighlightTokenKind::Keyword);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn highlights_java_keywords_strings_and_comments() {
        let src = "package com.harmony;\npublic class Foo {\n    // comment\n    String s = \"hi\";\n}\n";
        let rope = Rope::from_str(src);
        let mut hl = SyntaxHighlighter::new(SyntaxLanguage::Java);
        hl.reparse_full(&rope);
        assert!(!hl.downgraded);

        let mut spans = Vec::new();
        hl.highlight_line_range(0, 20, &mut spans);
        assert!(spans.iter().any(|s| s.kind == HighlightTokenKind::Keyword as u32));

        let l2_start = rope.line_to_byte(2);
        let l2_end = rope.line_to_byte(3) - 1;
        hl.highlight_line_range(l2_start, l2_end, &mut spans);
        assert!(spans.iter().any(|s| s.kind == HighlightTokenKind::Comment as u32));

        let l3_start = rope.line_to_byte(3);
        let l3_end = rope.line_to_byte(4) - 1;
        hl.highlight_line_range(l3_start, l3_end, &mut spans);
        assert!(spans.iter().any(|s| s.kind == HighlightTokenKind::String as u32));
    }

    #[test]
    fn downgrades_files_above_threshold() {
        let mut big = String::with_capacity(55_000 * 10);
        for i in 0..50_005 {
            big.push_str(&format!("int x{} = 1;\n", i));
        }
        let rope = Rope::from_str(&big);
        let mut hl = SyntaxHighlighter::new(SyntaxLanguage::Java);
        hl.reparse_full(&rope);
        assert!(hl.downgraded);
    }
}
