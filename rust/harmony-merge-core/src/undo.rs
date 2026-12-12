use crate::session::PaneSide;

/// A single reversible text mutation on one side of a diff session (edit, single-hunk merge,
/// line merge, replace, or merge-all).
#[derive(Debug, Clone)]
pub struct UndoEntry {
    pub side: PaneSide,
    pub start_byte: usize,
    pub old_text: String,
    pub new_text: String,
    pub label: String,
}

#[derive(Debug, Default)]
pub struct UndoStack {
    undo_entries: Vec<UndoEntry>,
    redo_entries: Vec<UndoEntry>,
    max_depth: usize,
}

impl UndoStack {
    pub fn new(max_depth: usize) -> Self {
        Self {
            undo_entries: Vec::new(),
            redo_entries: Vec::new(),
            max_depth: max_depth.max(16),
        }
    }

    pub fn push(&mut self, entry: UndoEntry) {
        if entry.old_text == entry.new_text {
            return;
        }
        self.redo_entries.clear();
        if self.undo_entries.len() >= self.max_depth {
            self.undo_entries.remove(0);
        }
        self.undo_entries.push(entry);
    }

    pub fn pop_undo(&mut self) -> Option<UndoEntry> {
        let entry = self.undo_entries.pop()?;
        self.redo_entries.push(entry.clone());
        Some(entry)
    }

    pub fn pop_redo(&mut self) -> Option<UndoEntry> {
        let entry = self.redo_entries.pop()?;
        self.undo_entries.push(entry.clone());
        Some(entry)
    }

    pub fn can_undo(&self) -> bool {
        !self.undo_entries.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo_entries.is_empty()
    }

    pub fn clear(&mut self) {
        self.undo_entries.clear();
        self.redo_entries.clear();
    }
}
