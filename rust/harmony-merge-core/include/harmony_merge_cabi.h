#ifndef HARMONY_MERGE_CABI_H
#define HARMONY_MERGE_CABI_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

static const uint32_t HM_NO_LINE = 0xFFFFFFFFu;

typedef struct HmSessionHandle HmSessionHandle;

typedef struct {
    uint32_t left_start;
    uint32_t left_count;
    uint32_t right_start;
    uint32_t right_count;
    uint32_t unified_start;
    uint32_t unified_count;
    uint32_t kind;
    uint32_t _reserved;
} HmFlatHunk;

typedef struct {
    uint32_t total_unified_rows;
    uint32_t hunk_count;
    uint32_t added_lines;
    uint32_t deleted_lines;
    uint32_t modified_lines;
    uint32_t left_highlight_downgraded;
    uint32_t right_highlight_downgraded;
} HmDiffSummary;

typedef struct {
    uint32_t start;
    uint32_t len;
    uint32_t kind;
} HmFlatSpan;

typedef struct {
    uint32_t unified_row;
    uint32_t left_line;
    uint32_t right_line;
    uint32_t left_kind;
    uint32_t right_kind;
    uint32_t hunk_index;
    uint32_t left_text_offset;
    uint32_t left_text_len;
    uint32_t right_text_offset;
    uint32_t right_text_len;
    uint32_t left_inline_offset;
    uint32_t left_inline_count;
    uint32_t right_inline_offset;
    uint32_t right_inline_count;
    uint32_t left_syntax_offset;
    uint32_t left_syntax_count;
    uint32_t right_syntax_offset;
    uint32_t right_syntax_count;
    uint32_t flags;
} HmVisibleRowMeta;

typedef struct {
    const HmVisibleRowMeta *rows;
    uint32_t row_count;
    const uint8_t *text_bytes;
    uint32_t text_bytes_len;
    const HmFlatSpan *inline_spans;
    uint32_t inline_span_count;
    const HmFlatSpan *syntax_spans;
    uint32_t syntax_span_count;
    void *_owner;
} HmViewportBatch;

typedef struct {
    const HmFlatHunk *ptr;
    uint32_t len;
    uint32_t _cap;
} HmHunkBuffer;

typedef struct {
    char *path;
    char *encoding_name;
    char *line_ending;
    uint32_t is_binary;
    uint32_t is_dirty;
    uint32_t is_read_only;
    uint32_t language_id;
} HmSideMeta;

typedef struct {
    uint32_t hunk_count;
    uint32_t added_lines;
    uint32_t modified_lines;
    uint32_t deleted_lines;
    char *added_ranges;
    char *modified_ranges;
    char *deleted_ranges;
    uint32_t target_dirty;
    uint32_t target_external_changed;
    uint64_t target_disk_mtime_secs;
} HmMergeAllPreview;

typedef struct {
    uint32_t changed;
    uint32_t exists_on_disk;
    uint64_t current_mtime_secs;
    uint64_t current_file_size;
} HmExternalChange;

typedef struct {
    uint32_t ok;
    char *message;
} HmSaveResult;

typedef struct {
    uint32_t side;
    uint32_t line_idx;
    uint32_t byte_start;
    uint32_t byte_len;
} HmSearchMatch;

typedef struct {
    const HmSearchMatch *ptr;
    uint32_t len;
    uint32_t _cap;
    char *error_message;
} HmSearchResult;

void hm_string_free(char *ptr);

HmSessionHandle *hm_session_create_from_utf8(
    const uint8_t *left_ptr,
    size_t left_len,
    const uint8_t *right_ptr,
    size_t right_len,
    uint32_t language_id
);

HmSessionHandle *hm_session_create_from_files(
    const char *left_path,
    const char *right_path,
    uint32_t language_id
);

HmSessionHandle *hm_session_create_synthetic_code(
    uint32_t line_count,
    uint32_t change_percent,
    uint32_t include_edge_cases,
    uint32_t language_id
);

HmSessionHandle *hm_session_create_many_hunks(uint32_t target_hunks);

void hm_session_free(HmSessionHandle *handle);

HmDiffSummary hm_session_summary(const HmSessionHandle *handle);

HmHunkBuffer hm_session_export_hunks_flat(const HmSessionHandle *handle);

void hm_hunk_buffer_free(HmHunkBuffer buf);

HmViewportBatch hm_session_fetch_viewport(
    const HmSessionHandle *handle,
    uint32_t start_row,
    uint32_t count
);

void hm_viewport_batch_free(HmViewportBatch batch);

uint64_t hm_session_apply_line_utf16_edit(
    const HmSessionHandle *handle,
    uint32_t is_right,
    uint32_t line_idx,
    uint32_t utf16_start,
    uint32_t utf16_deleted_len,
    const uint8_t *inserted_utf8_ptr,
    size_t inserted_utf8_len
);

uint64_t hm_session_apply_range_utf16_edit(
    const HmSessionHandle *handle,
    uint32_t is_right,
    uint32_t start_line,
    uint32_t start_utf16,
    uint32_t end_line,
    uint32_t end_utf16,
    const uint8_t *inserted_utf8_ptr,
    size_t inserted_utf8_len
);

uint32_t hm_session_recompute_generation(
    const HmSessionHandle *handle,
    uint64_t generation
);

uint32_t hm_session_merge_hunk(
    const HmSessionHandle *handle,
    uint32_t hunk_index,
    uint32_t direction
);

uint32_t hm_session_merge_unified_range(
    const HmSessionHandle *handle,
    uint32_t start_row,
    uint32_t end_row,
    uint32_t direction
);

HmMergeAllPreview hm_session_preview_merge_all(
    const HmSessionHandle *handle,
    uint32_t direction
);

void hm_merge_all_preview_free(HmMergeAllPreview p);

uint32_t hm_session_merge_all(
    const HmSessionHandle *handle,
    uint32_t direction
);

char *hm_session_undo(const HmSessionHandle *handle, uint32_t *out_side);

char *hm_session_redo(const HmSessionHandle *handle, uint32_t *out_side);

void hm_session_can_undo_redo(
    const HmSessionHandle *handle,
    uint32_t *out_can_undo,
    uint32_t *out_can_redo
);

HmSideMeta hm_session_side_meta(const HmSessionHandle *handle, uint32_t side);

void hm_side_meta_free(HmSideMeta meta);

void hm_session_set_read_only(
    const HmSessionHandle *handle,
    uint32_t side,
    uint32_t read_only
);

void hm_session_set_language(const HmSessionHandle *handle, uint32_t language_id);

void hm_session_set_algorithm(const HmSessionHandle *handle, uint32_t use_myers);

uint32_t hm_session_set_ignore_options(
    const HmSessionHandle *handle,
    uint32_t ignore_lead_trail,
    uint32_t ignore_all_ws,
    uint32_t ignore_inline_ws,
    uint32_t ignore_case,
    uint32_t ignore_eol,
    const char *regex_pattern
);

uint32_t hm_session_load_file_side(
    const HmSessionHandle *handle,
    uint32_t side,
    const char *path
);

void hm_session_swap_sides(const HmSessionHandle *handle);

char *hm_session_full_text(const HmSessionHandle *handle, uint32_t side);

HmExternalChange hm_session_check_external_change(
    const HmSessionHandle *handle,
    uint32_t side
);

HmSaveResult hm_session_save_side(
    const HmSessionHandle *handle,
    uint32_t side,
    const char *override_path,
    uint32_t backup_mode
);

void hm_save_result_free(HmSaveResult res);

char *hm_session_read_disk_text(const HmSessionHandle *handle, uint32_t side);

HmSearchResult hm_session_search(
    const HmSessionHandle *handle,
    const char *query,
    uint32_t case_sensitive,
    uint32_t use_regex,
    uint32_t search_left,
    uint32_t search_right
);

void hm_search_result_free(HmSearchResult res);

uint32_t hm_session_unified_row_for_side_line(
    const HmSessionHandle *handle,
    uint32_t side,
    uint32_t line_idx
);

uint32_t hm_session_replace_match(
    const HmSessionHandle *handle,
    uint32_t side,
    uint32_t line_idx,
    uint32_t byte_start,
    uint32_t byte_len,
    const char *replacement
);

uint32_t hm_session_replace_all(
    const HmSessionHandle *handle,
    const char *query,
    const char *replacement,
    uint32_t case_sensitive,
    uint32_t use_regex,
    uint32_t search_left,
    uint32_t search_right
);

// MARK: - Phase 3: Directory Diff & Safe Sync C ABI

typedef struct HmDirDiffHandle HmDirDiffHandle;

typedef struct {
    uint32_t total_files;
    uint32_t different_count;
    uint32_t left_only_count;
    uint32_t right_only_count;
    uint32_t equal_count;
    uint32_t ignored_text_equal_count;
} HmDirSummary;

typedef struct {
    uint32_t rel_path_offset;
    uint32_t rel_path_len;
    uint32_t left_path_offset;
    uint32_t left_path_len;
    uint32_t right_path_offset;
    uint32_t right_path_len;
    uint32_t status;
    uint32_t flags;
    uint64_t left_size;
    uint64_t left_mtime_secs;
    uint64_t right_size;
    uint64_t right_mtime_secs;
} HmDirEntryMeta;

typedef struct {
    const HmDirEntryMeta *entries;
    uint32_t entry_count;
    const uint8_t *text_bytes;
    uint32_t text_bytes_len;
    void *_owner;
} HmDirEntryBatch;

typedef struct {
    uint32_t kind;
    uint32_t is_symlink;
    uint32_t rel_path_offset;
    uint32_t rel_path_len;
    uint32_t source_offset;
    uint32_t source_len;
    uint32_t target_offset;
    uint32_t target_len;
    uint64_t size_bytes;
} HmDryRunActionMeta;

typedef struct {
    uint32_t mode;
    uint32_t create_count;
    uint32_t overwrite_count;
    uint32_t delete_count;
    const HmDryRunActionMeta *actions;
    uint32_t action_count;
    const uint8_t *text_bytes;
    uint32_t text_bytes_len;
    void *_owner;
} HmDryRunPlan;

HmDirDiffHandle *hm_dir_compare(
    const char *left_root,
    const char *right_root,
    uint32_t strategy,
    uint32_t recursive,
    uint32_t respect_gitignore,
    const char *exclude_globs_newline,
    uint32_t ignore_ws_for_text
);

void hm_dir_diff_free(HmDirDiffHandle *handle);

HmDirSummary hm_dir_diff_summary(const HmDirDiffHandle *handle);

HmDirEntryBatch hm_dir_diff_export_entries(const HmDirDiffHandle *handle);

void hm_dir_entry_batch_free(HmDirEntryBatch batch);

HmDryRunPlan hm_dir_build_dry_run(
    const HmDirDiffHandle *handle,
    const char *selected_rel_paths_newline,
    uint32_t sync_mode
);

void hm_dir_dry_run_free(HmDryRunPlan plan);

HmSaveResult hm_dir_atomic_copy(
    const char *source_path,
    const char *target_path
);

// MARK: - Phase 5: Manual Synchronization Links C ABI

typedef struct {
    uint32_t left_line;
    uint32_t right_line;
    uint32_t unified_row;
} HmSyncLink;

typedef struct {
    const HmSyncLink *ptr;
    uint32_t len;
    uint32_t _cap;
} HmSyncLinkBuffer;

HmSaveResult hm_session_add_sync_link(
    const HmSessionHandle *handle,
    uint32_t left_line,
    uint32_t right_line
);

uint32_t hm_session_remove_sync_link(
    const HmSessionHandle *handle,
    uint32_t left_line,
    uint32_t right_line
);

uint32_t hm_session_clear_sync_links(const HmSessionHandle *handle);

HmSyncLinkBuffer hm_session_export_sync_links(const HmSessionHandle *handle);

void hm_sync_links_free(HmSyncLinkBuffer buf);

// MARK: - Phase 5: Three-Way Merge C ABI

typedef struct HmMerge3Handle HmMerge3Handle;

typedef struct {
    uint32_t total_unified_rows;
    uint32_t total_output_lines;
    uint32_t block_count;
    uint32_t conflict_count;
    uint32_t unresolved_conflict_count;
    uint32_t auto_merged_count;
    uint32_t is_dirty;
    uint32_t saved_cleanly;
    uint32_t can_undo;
    uint32_t can_redo;
} HmMerge3Summary;

typedef struct {
    uint32_t base_start;
    uint32_t base_count;
    uint32_t left_start;
    uint32_t left_count;
    uint32_t right_start;
    uint32_t right_count;
    uint32_t unified_start;
    uint32_t unified_count;
    uint32_t out_start;
    uint32_t out_count;
    uint32_t kind;
    uint32_t resolution;
} HmMerge3BlockMeta;

typedef struct {
    const HmMerge3BlockMeta *ptr;
    uint32_t len;
    uint32_t _cap;
} HmMerge3BlockBuffer;

typedef struct {
    uint32_t unified_row;
    uint32_t block_index;
    uint32_t block_kind;
    uint32_t resolution;
    uint32_t left_line;
    uint32_t base_line;
    uint32_t right_line;
    uint32_t left_text_offset;
    uint32_t left_text_len;
    uint32_t base_text_offset;
    uint32_t base_text_len;
    uint32_t right_text_offset;
    uint32_t right_text_len;
    uint32_t flags;
} HmMerge3RowMeta;

typedef struct {
    const HmMerge3RowMeta *rows;
    uint32_t row_count;
    const uint8_t *text_bytes;
    uint32_t text_bytes_len;
    void *_owner;
} HmMerge3RowBatch;

typedef struct {
    uint32_t line_index;
    uint32_t block_index;
    uint32_t block_kind;
    uint32_t resolution;
    uint32_t text_offset;
    uint32_t text_len;
} HmMerge3OutputLineMeta;

typedef struct {
    const HmMerge3OutputLineMeta *lines;
    uint32_t line_count;
    const uint8_t *text_bytes;
    uint32_t text_bytes_len;
    void *_owner;
} HmMerge3OutputBatch;

HmMerge3Handle *hm_merge3_create_from_files(
    const char *base_path,
    const char *left_path,
    const char *right_path,
    const char *output_path
);

HmMerge3Handle *hm_merge3_create_from_strings(
    const char *base_str,
    const char *left_str,
    const char *right_str,
    const char *output_path
);

void hm_merge3_free(HmMerge3Handle *handle);

HmMerge3Summary hm_merge3_summary(const HmMerge3Handle *handle);

HmMerge3BlockBuffer hm_merge3_export_blocks(const HmMerge3Handle *handle);

void hm_merge3_blocks_free(HmMerge3BlockBuffer buf);

HmMerge3RowBatch hm_merge3_get_viewport_rows(
    const HmMerge3Handle *handle,
    uint32_t start_row,
    uint32_t end_row
);

void hm_merge3_row_batch_free(HmMerge3RowBatch batch);

HmMerge3OutputBatch hm_merge3_get_output_lines(
    const HmMerge3Handle *handle,
    uint32_t start_line,
    uint32_t end_line
);

void hm_merge3_output_batch_free(HmMerge3OutputBatch batch);

uint32_t hm_merge3_resolve_block(
    const HmMerge3Handle *handle,
    uint32_t block_index,
    uint32_t resolution
);

uint32_t hm_merge3_resolve_all_conflicts(
    const HmMerge3Handle *handle,
    uint32_t resolution
);

uint32_t hm_merge3_set_block_custom_text(
    const HmMerge3Handle *handle,
    uint32_t block_index,
    const char *text
);

uint32_t hm_merge3_edit_output_line(
    const HmMerge3Handle *handle,
    uint32_t output_line,
    const char *new_line_text
);

uint32_t hm_merge3_undo(const HmMerge3Handle *handle);

uint32_t hm_merge3_redo(const HmMerge3Handle *handle);

char *hm_merge3_get_full_output(const HmMerge3Handle *handle);

HmSaveResult hm_merge3_save(
    const HmMerge3Handle *handle,
    const char *override_path,
    uint32_t backup_policy,
    uint32_t allow_unresolved
);

#ifdef __cplusplus
}
#endif

#endif // HARMONY_MERGE_CABI_H
