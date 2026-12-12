use std::borrow::Cow;

use regex::Regex;

#[derive(Debug, Clone)]
pub struct IgnoreOptions {
    pub ignore_leading_trailing_whitespace: bool,
    pub ignore_all_whitespace: bool,
    pub ignore_inline_whitespace_changes: bool,
    pub ignore_case: bool,
    pub ignore_line_endings: bool,
    pub regex_patterns: Vec<String>,
}

impl Default for IgnoreOptions {
    fn default() -> Self {
        Self {
            ignore_leading_trailing_whitespace: false,
            ignore_all_whitespace: false,
            ignore_inline_whitespace_changes: false,
            ignore_case: false,
            // Industry standard (Araxis Merge / Beyond Compare / VS Code):
            // ignore CRLF vs LF differences by default so identical lines do not
            // turn into a full-file diff; users can uncheck this in Ignore Rules.
            ignore_line_endings: true,
            regex_patterns: Vec::new(),
        }
    }
}

#[derive(Debug, Clone)]
pub struct CompiledIgnoreRules {
    pub options: IgnoreOptions,
    compiled_regexes: Vec<Regex>,
}

impl CompiledIgnoreRules {
    pub fn new(options: IgnoreOptions) -> Result<Self, regex::Error> {
        let mut compiled_regexes = Vec::with_capacity(options.regex_patterns.len());
        for pat in &options.regex_patterns {
            if !pat.is_empty() {
                compiled_regexes.push(Regex::new(pat)?);
            }
        }
        Ok(Self {
            options,
            compiled_regexes,
        })
    }

    pub fn is_noop(&self) -> bool {
        !self.options.ignore_leading_trailing_whitespace
            && !self.options.ignore_all_whitespace
            && !self.options.ignore_inline_whitespace_changes
            && !self.options.ignore_case
            && !self.options.ignore_line_endings
            && self.compiled_regexes.is_empty()
    }

    /// Fast path for the default configuration where only line endings (CRLF/LF/CR) are ignored.
    pub fn is_only_eol_ignored(&self) -> bool {
        self.options.ignore_line_endings
            && !self.options.ignore_leading_trailing_whitespace
            && !self.options.ignore_all_whitespace
            && !self.options.ignore_inline_whitespace_changes
            && !self.options.ignore_case
            && self.compiled_regexes.is_empty()
    }

    /// Normalize a single line according to active ignore rules for diff token interning.
    pub fn normalize_line<'a>(&self, raw_line: &'a str) -> Cow<'a, str> {
        if self.is_noop() {
            return Cow::Borrowed(raw_line);
        }

        let mut s: Cow<'a, str> = Cow::Borrowed(raw_line);

        // 1. Line ending normalization
        if self.options.ignore_line_endings {
            let trimmed = strip_eol(s.as_ref());
            if trimmed.len() != s.len() {
                s = match s {
                    Cow::Borrowed(b) => Cow::Borrowed(strip_eol(b)),
                    Cow::Owned(mut o) => {
                        let new_len = strip_eol(&o).len();
                        o.truncate(new_len);
                        Cow::Owned(o)
                    }
                };
            }
        }

        // 2. Regex ignore patterns (e.g. timestamps, version tags)
        for re in &self.compiled_regexes {
            if re.is_match(s.as_ref()) {
                s = Cow::Owned(re.replace_all(s.as_ref(), "").into_owned());
            }
        }

        // 3. Whitespace normalization
        if self.options.ignore_all_whitespace {
            let filtered: String = s.chars().filter(|c| !c.is_whitespace()).collect();
            s = Cow::Owned(filtered);
        } else {
            if self.options.ignore_leading_trailing_whitespace {
                let body = strip_eol(s.as_ref());
                let eol = &s.as_ref()[body.len()..];
                let trimmed = body.trim();
                if trimmed.len() != body.len() {
                    let mut out = String::with_capacity(trimmed.len() + eol.len());
                    out.push_str(trimmed);
                    out.push_str(eol);
                    s = Cow::Owned(out);
                }
            }
            if self.options.ignore_inline_whitespace_changes {
                let body = strip_eol(s.as_ref());
                let eol = &s.as_ref()[body.len()..];
                let mut out = String::with_capacity(s.len());
                let mut in_ws = false;
                let mut seen_non_ws = false;
                for ch in body.chars() {
                    if ch.is_whitespace() {
                        if !seen_non_ws {
                            out.push(ch);
                        } else if !in_ws {
                            out.push(' ');
                            in_ws = true;
                        }
                    } else {
                        seen_non_ws = true;
                        in_ws = false;
                        out.push(ch);
                    }
                }
                out.push_str(eol);
                s = Cow::Owned(out);
            }
        }

        // 4. Case insensitivity
        if self.options.ignore_case {
            s = Cow::Owned(s.to_lowercase());
        }

        s
    }
}

#[inline]
fn strip_eol(s: &str) -> &str {
    if let Some(rest) = s.strip_suffix("\r\n") {
        rest
    } else if let Some(rest) = s.strip_suffix('\n') {
        rest
    } else if let Some(rest) = s.strip_suffix('\r') {
        rest
    } else {
        s
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_whitespace_case_eol_and_regex() {
        let rules = CompiledIgnoreRules::new(IgnoreOptions {
            ignore_leading_trailing_whitespace: true,
            ignore_inline_whitespace_changes: true,
            ignore_case: true,
            ignore_line_endings: true,
            regex_patterns: vec![r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z".into()],
            ..Default::default()
        })
        .unwrap();

        let a = rules.normalize_line("  2026-12-03T10:00:00Z INFO   Hello   World  \r\n");
        let b = rules.normalize_line("2026-12-03T18:55:11Z info hello world\n");
        assert_eq!(a, b);
    }
}
