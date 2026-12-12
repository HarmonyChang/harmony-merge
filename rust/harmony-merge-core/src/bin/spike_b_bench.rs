use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use std::thread;
use std::time::Instant;

use harmony_merge_core::buffer::TextBuffer;
use harmony_merge_core::diff_engine::{compute_line_diff, DiffAlgorithmChoice};
use harmony_merge_core::generator::{
    generate_many_hunks_pair, generate_sized_pair, generate_synthetic_code_pair,
};
use harmony_merge_core::highlight::SyntaxLanguage;
use harmony_merge_core::ignore::{CompiledIgnoreRules, IgnoreOptions};
use harmony_merge_core::session::{DiffSession, PaneSide};

fn current_rss_bytes() -> u64 {
    let pid = std::process::id().to_string();
    let out = std::process::Command::new("ps")
        .args(["-o", "rss=", "-p", &pid])
        .output();
    if let Ok(o) = out {
        if let Ok(s) = String::from_utf8(o.stdout) {
            if let Ok(kib) = s.trim().parse::<u64>() {
                return kib * 1024;
            }
        }
    }
    0
}

fn mb(bytes: u64) -> f64 {
    bytes as f64 / (1024.0 * 1024.0)
}

fn bench_prep_50mb_files() {
    let tmp_dir = PathBuf::from(".tmp/spike-b-data");
    fs::create_dir_all(&tmp_dir).unwrap();
    let left_path = tmp_dir.join("left_50mb.java");
    let right_path = tmp_dir.join("right_50mb.java");
    let pair = generate_sized_pair(50 * 1024 * 1024, 10);
    fs::write(&left_path, pair.left.as_bytes()).unwrap();
    fs::write(&right_path, pair.right.as_bytes()).unwrap();
    println!(
        "Prepared 50MB+50MB fixtures: left={:.2} MB, right={:.2} MB",
        mb(pair.left.len() as u64),
        mb(pair.right.len() as u64)
    );
}

fn bench_only_50mb_isolated() {
    println!("\n=== [Spike B-1 Isolated] 50 MB + 50 MB (~100 MB combined) 4-Stage Pipeline & True RSS ===");
    let tmp_dir = PathBuf::from(".tmp/spike-b-data");
    let left_path = tmp_dir.join("left_50mb.java");
    let right_path = tmp_dir.join("right_50mb.java");
    assert!(
        left_path.exists() && right_path.exists(),
        "run with --prep-50mb first"
    );

    let left_size = fs::metadata(&left_path).unwrap().len();
    let right_size = fs::metadata(&right_path).unwrap().len();
    let total_file_bytes = left_size + right_size;

    let rss_before = current_rss_bytes();
    println!(
        "Disk files: left={:.2} MB, right={:.2} MB, total={:.2} MB | clean baseline RSS={:.2} MB",
        mb(left_size),
        mb(right_size),
        mb(total_file_bytes),
        mb(rss_before)
    );

    // Stage 1: Read & Decode into Rope
    let t1 = Instant::now();
    let left_buf = TextBuffer::from_file(&left_path).unwrap();
    let right_buf = TextBuffer::from_file(&right_path).unwrap();
    let decode_ms = t1.elapsed().as_secs_f64() * 1000.0;
    let rss_after_decode = current_rss_bytes();

    // Stage 2: Session init (Histogram line diff + Tree-sitter auto-downgrade check)
    let t2 = Instant::now();
    let session = DiffSession::from_buffers(
        left_buf,
        right_buf,
        SyntaxLanguage::Java,
        DiffAlgorithmChoice::Histogram,
        IgnoreOptions::default(),
    )
    .unwrap();
    let diff_ms = t2.elapsed().as_secs_f64() * 1000.0;
    let rss_after_diff = current_rss_bytes();

    // Stage 3: First viewport (60 rows, lazy inline diff + syntax spans)
    let t3 = Instant::now();
    let visible = session.visible_rows(0, 60);
    let viewport_ms = t3.elapsed().as_secs_f64() * 1000.0;
    let rss_steady = current_rss_bytes();

    // Stage 4: Visible UTF-8 -> UTF-16 conversion cost (60 rows x 200 iterations)
    let t4 = Instant::now();
    let mut u16_checksum = 0u64;
    for _ in 0..200 {
        for r in &visible {
            for s in &r.left_inline_spans {
                let (st, ln) = TextBuffer::line_utf8_to_utf16(
                    &r.left_text,
                    s.start as usize,
                    (s.start + s.len) as usize,
                );
                u16_checksum += (st + ln) as u64;
            }
            for s in &r.right_inline_spans {
                let (st, ln) = TextBuffer::line_utf8_to_utf16(
                    &r.right_text,
                    s.start as usize,
                    (s.start + s.len) as usize,
                );
                u16_checksum += (st + ln) as u64;
            }
        }
    }
    let utf16_per_frame_us = (t4.elapsed().as_secs_f64() * 1_000_000.0) / 200.0;

    let (unified_rows, hunks, _, _, _) = session.diff_summary();
    let (l_dg, r_dg) = session.is_highlight_downgraded();
    let steady_ratio = rss_steady as f64 / total_file_bytes as f64;
    println!(
        "Stage 1 Read+Decode(Rope):     {:>6.1} ms | RSS={:.2} MB",
        decode_ms,
        mb(rss_after_decode)
    );
    println!(
        "Stage 2 Histogram Diff+Init:   {:>6.1} ms | hunks={} unified_rows={} | TS downgraded=({}, {}) | RSS={:.2} MB",
        diff_ms,
        hunks,
        unified_rows,
        l_dg,
        r_dg,
        mb(rss_after_diff)
    );
    println!(
        "Stage 3 Viewport(60 rows):     {:>6.2} ms | steady RSS={:.2} MB (total/file ratio={:.2}x)",
        viewport_ms,
        mb(rss_steady),
        steady_ratio
    );
    println!(
        "Stage 4 Visible UTF8->UTF16:   {:>6.2} us/frame (checksum={})",
        utf16_per_frame_us, u16_checksum
    );

    drop(visible);
    drop(session);
    // Give allocator a brief beat to coalesce pages
    let rss_after_drop = current_rss_bytes();
    println!("After closing session RSS:     {:.2} MB", mb(rss_after_drop));
}

fn bench_matrix_100k_to_1m() {
    println!("\n=== [Spike B-2] 100k / 500k / 1M Line Matrix (Histogram vs Myers) ===");
    for &(lines, pct) in &[
        (100_000usize, 1u32),
        (100_000, 10),
        (100_000, 30),
        (500_000, 10),
        (1_000_000, 10),
    ] {
        let pair = generate_synthetic_code_pair(lines, pct, true);
        let t_buf = Instant::now();
        let left = TextBuffer::from_str(&pair.left);
        let right = TextBuffer::from_str(&pair.right);
        let buf_ms = t_buf.elapsed().as_secs_f64() * 1000.0;
        let rules = CompiledIgnoreRules::new(IgnoreOptions::default()).unwrap();

        let t_hist = Instant::now();
        let d_hist = compute_line_diff(&left, &right, DiffAlgorithmChoice::Histogram, &rules, None)
            .unwrap();
        let hist_ms = t_hist.elapsed().as_secs_f64() * 1000.0;

        let t_myers = Instant::now();
        let _d_myers =
            compute_line_diff(&left, &right, DiffAlgorithmChoice::Myers, &rules, None).unwrap();
        let myers_ms = t_myers.elapsed().as_secs_f64() * 1000.0;

        println!(
            "{:>9} lines @ {:>2}% diff | Rope: {:>6.1} ms | Histogram: {:>6.1} ms ({:>6} hunks) | Myers: {:>6.1} ms",
            lines,
            pct,
            buf_ms,
            hist_ms,
            d_hist.hunks.len(),
            myers_ms
        );
    }
}

fn bench_cancellation_and_incremental_edits() {
    println!("\n=== [Spike B-3] Rapid Incremental Edits + Cancellation Token Correctness ===");
    let pair = generate_synthetic_code_pair(30_000, 5, true);
    let session = Arc::new(DiffSession::from_strings(
        &pair.left,
        &pair.right,
        SyntaxLanguage::Java,
    ));

    let t0 = Instant::now();
    let mut handles = Vec::new();
    let mut last_gen = 0u64;
    let total_edits = 50u64;
    let mut edit_total_us = 0.0f64;

    for i in 0..total_edits {
        let te = Instant::now();
        let gen = session.apply_incremental_edit(
            PaneSide::Right,
            0,
            0,
            &format!("// rapid edit {i}\n"),
        );
        edit_total_us += te.elapsed().as_secs_f64() * 1_000_000.0;
        last_gen = gen;
        let s = Arc::clone(&session);
        handles.push(thread::spawn(move || s.recompute_for_generation(gen)));
    }

    let mut committed_count = 0usize;
    let mut cancelled_count = 0usize;
    for h in handles {
        if h.join().unwrap() {
            committed_count += 1;
        } else {
            cancelled_count += 1;
        }
    }
    if session.committed_generation() != last_gen {
        assert!(session.recompute_for_generation(last_gen));
    }
    let elapsed_ms = t0.elapsed().as_secs_f64() * 1000.0;
    assert_eq!(session.committed_generation(), last_gen);
    println!(
        "50 concurrent rapid edits: avg keystroke Rope+edit={:.1} us | total background settle={:.1} ms | committed={}, cancelled={}, final_gen={} (PASS)",
        edit_total_us / total_edits as f64,
        elapsed_ms,
        committed_count,
        cancelled_count,
        last_gen
    );
}

fn bench_100k_hunks_prep() {
    println!("\n=== [Spike B-4] 100k Hunks Generation & Export Readiness ===");
    let pair = generate_many_hunks_pair(100_000);
    let left = TextBuffer::from_str(&pair.left);
    let right = TextBuffer::from_str(&pair.right);
    let rules = CompiledIgnoreRules::new(IgnoreOptions::default()).unwrap();

    let t_hist = Instant::now();
    let d_hist =
        compute_line_diff(&left, &right, DiffAlgorithmChoice::Histogram, &rules, None).unwrap();
    let hist_ms = t_hist.elapsed().as_secs_f64() * 1000.0;

    let t_myers = Instant::now();
    let d_myers =
        compute_line_diff(&left, &right, DiffAlgorithmChoice::Myers, &rules, None).unwrap();
    let myers_ms = t_myers.elapsed().as_secs_f64() * 1000.0;

    let t_clone = Instant::now();
    let flat = d_hist.hunks.clone();
    let clone_ms = t_clone.elapsed().as_secs_f64() * 1000.0;
    println!(
        "100k-hunk pair (400k lines): Histogram={:.1} ms ({} hunks) | Myers={:.1} ms ({} hunks) | flat Vec<DiffHunk> ({:.2} MB) clone={:.2} ms",
        hist_ms,
        d_hist.hunks.len(),
        myers_ms,
        d_myers.hunks.len(),
        mb((flat.len() * std::mem::size_of_val(&flat[0])) as u64),
        clone_ms
    );
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--prep-50mb") {
        bench_prep_50mb_files();
        return;
    }
    if args.iter().any(|a| a == "--only-50mb") {
        bench_only_50mb_isolated();
        return;
    }
    if args.iter().any(|a| a == "--cleanup-50mb") {
        let _ = fs::remove_dir_all(".tmp/spike-b-data");
        return;
    }

    println!("HarmonyMerge — Spike B Rust Core Benchmark");
    bench_matrix_100k_to_1m();
    bench_cancellation_and_incremental_edits();
    bench_100k_hunks_prep();
}
