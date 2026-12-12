use std::fmt::Write;

/// Deterministic synthetic test dataset generator covering SPEC.md Section 6 requirements:
/// - 100k / 500k / 1M lines at 1% / 10% / 30% change rates with varied hunk lengths
/// - Single-line compressed JSON with tens of thousands of characters
/// - Mixed CRLF / LF line endings
/// - Heavy CJK (Chinese) + Emoji content
/// - 50 MB + 50 MB (100 MB combined) large-file benchmark pair
pub struct GeneratedPair {
    pub left: String,
    pub right: String,
}

/// Simple fast xorshift64 PRNG for deterministic reproducible benchmarks.
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x
    }
    fn next_pct(&mut self) -> u32 {
        (self.next() % 100) as u32
    }
}

pub fn generate_synthetic_code_pair(
    line_count: usize,
    change_percent: u32,
    include_edge_cases: bool,
) -> GeneratedPair {
    let mut left = String::with_capacity(line_count * 64);
    let mut right = String::with_capacity(line_count * 64);
    let mut rng = Rng(0x9E37_79B9_7F4A_7C15 ^ (line_count as u64) ^ ((change_percent as u64) << 32));

    let mut i = 0usize;
    while i < line_count {
        if include_edge_cases && i == 12 {
            // Single-line compressed JSON (~50,000 chars) to validate circuit breaker & rendering
            left.push_str("{\"compressed\":true,\"items\":[");
            right.push_str("{\"compressed\":true,\"items\":[");
            for k in 0..1_200 {
                if k > 0 {
                    left.push(',');
                    right.push(',');
                }
                let _ = write!(left, "{{\"id\":{k},\"tag\":\"alpha-{k}\",\"ok\":true}}");
                if k == 600 {
                    let _ = write!(right, "{{\"id\":{k},\"tag\":\"beta-changed-{k}\",\"ok\":false}}");
                } else {
                    let _ = write!(right, "{{\"id\":{k},\"tag\":\"alpha-{k}\",\"ok\":true}}");
                }
            }
            left.push_str("]}\n");
            right.push_str("]}\n");
            i += 1;
            continue;
        }

        let eol = if include_edge_cases && i % 7 == 0 {
            "\r\n"
        } else {
            "\n"
        };

        let roll = rng.next_pct();
        if roll < change_percent {
            // Varied hunk lengths: 1, 2, 5, or 12 lines
            let hunk_len = match rng.next() % 10 {
                0..=4 => 1,
                5..=7 => 2,
                8 => 5,
                _ => 12,
            }
            .min(line_count - i);

            let mode = rng.next() % 3;
            for offset in 0..hunk_len {
                let ln = i + offset;
                match mode {
                    0 => {
                        // Modified line (with CJK + emoji on edge cases)
                        if include_edge_cases && ln % 5 == 0 {
                            let _ = write!(
                                left,
                                "    // 中文日志同步节点 #{ln} 🚀 status = \"READY\" value = {ln};{eol}"
                            );
                            let _ = write!(
                                right,
                                "    // 中文日志同步节点 #{ln} ✅ status = \"SYNCED\" value = {};{eol}",
                                ln + 1
                            );
                        } else {
                            let _ = write!(
                                left,
                                "    private final int retry_{ln} = {}; // old retry count{eol}",
                                ln % 10
                            );
                            let _ = write!(
                                right,
                                "    private final int retry_{ln} = {}; // updated retry count{eol}",
                                (ln % 10) + 5
                            );
                        }
                    }
                    1 => {
                        // Deleted on right (left-only)
                        let _ = write!(
                            left,
                            "    log.debug(\"legacy step {ln} 清理旧状态\");{eol}"
                        );
                    }
                    _ => {
                        // Added on right (right-only)
                        let _ = write!(
                            right,
                            "    Duration timeout_{ln} = Duration.ofSeconds(30); // 新超时配置 ⚡{eol}"
                        );
                    }
                }
            }
            i += hunk_len;
        } else {
            if include_edge_cases && i % 11 == 0 {
                let line = format!(
                    "    // 多语言注释：HarmonyMerge 高性能比对引擎测试行 #{i} 🎯✨{eol}"
                );
                left.push_str(&line);
                right.push_str(&line);
            } else {
                let line = format!(
                    "    public Result executeTask_{i}(Task task) {{ return engine.run(task, {i}); }}{eol}"
                );
                left.push_str(&line);
                right.push_str(&line);
            }
            i += 1;
        }
    }

    GeneratedPair { left, right }
}

/// Generate a pair where each side is approximately `target_bytes_each` (e.g. 50 MB each = 100 MB total).
pub fn generate_sized_pair(target_bytes_each: usize, change_percent: u32) -> GeneratedPair {
    // Average generated line is ~78 bytes
    let estimated_lines = (target_bytes_each / 78).max(1_000);
    generate_synthetic_code_pair(estimated_lines, change_percent, true)
}

/// Generate a high-hunk-count pair (~`target_hunks` distinct hunks with 3-line equal context blocks)
/// to stress UniFFI vs C ABI transfer cleanly without triggering single-line-alternating Histogram pathology.
pub fn generate_many_hunks_pair(target_hunks: usize) -> GeneratedPair {
    let block_stride = 4usize; // 3 equal lines + 1 modified line per hunk
    let line_count = target_hunks * block_stride;
    let mut left = String::with_capacity(line_count * 36);
    let mut right = String::with_capacity(line_count * 36);
    for h in 0..target_hunks {
        let _ = writeln!(left, "fn ctx_a_{h}() {{ /* keep */ }}");
        let _ = writeln!(right, "fn ctx_a_{h}() {{ /* keep */ }}");
        let _ = writeln!(left, "fn ctx_b_{h}() {{ /* keep */ }}");
        let _ = writeln!(right, "fn ctx_b_{h}() {{ /* keep */ }}");
        let _ = writeln!(left, "fn ctx_c_{h}() {{ /* keep */ }}");
        let _ = writeln!(right, "fn ctx_c_{h}() {{ /* keep */ }}");
        let _ = writeln!(left, "const val_{h}: u32 = {h};");
        let _ = writeln!(right, "const val_{h}: u32 = {};", h + 1);
    }
    GeneratedPair { left, right }
}
