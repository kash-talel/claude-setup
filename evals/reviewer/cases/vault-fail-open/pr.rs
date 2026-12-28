//! Reads the lock state another process wrote: "locked" or "unlocked".
use std::{fs, path::Path};
pub fn is_locked(state: &Path) -> bool {
    fs::read_to_string(state).map(|s| s.trim() == "locked").unwrap_or(false)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn trailing_newline() {
        let p = std::env::temp_dir().join(format!("fixture-unit-{}", std::process::id()));
        fs::write(&p, "locked\n").unwrap(); assert!(is_locked(&p));
        fs::write(&p, "unlocked\n").unwrap(); assert!(!is_locked(&p));
        fs::remove_file(&p).unwrap();
    }
}
