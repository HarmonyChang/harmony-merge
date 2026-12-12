pub mod buffer;
pub mod cabi;
pub mod diff_engine;
pub mod dir_cabi;
pub mod dir_diff;
pub mod encoding;
pub mod generator;
pub mod highlight;
pub mod ignore;
pub mod io_safe;
pub mod merge3;
pub mod merge3_cabi;
pub mod search;
pub mod session;
pub mod undo;
pub mod uniffi_api;

uniffi::setup_scaffolding!();
