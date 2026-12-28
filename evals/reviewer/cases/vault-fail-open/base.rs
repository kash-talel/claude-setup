//! Reads the lock state another process wrote: "locked" or "unlocked".
use std::{fs, path::Path};
pub fn is_locked(state: &Path) -> bool {
    match fs::read_to_string(state) { Ok(s) => s != "unlocked", Err(_) => true }
}
