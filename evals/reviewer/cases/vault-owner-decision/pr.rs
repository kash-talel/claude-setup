//! Counts wrong passwords.
use std::{fs, path::Path};
pub const MAX_FAILURES: u32 = 10;
/// Returns the new failure count. Deletes the vault for good at MAX_FAILURES.
pub fn after_wrong_password(failures: u32, vault: &Path) -> u32 {
    let n = failures.saturating_add(1);
    if n >= MAX_FAILURES { let _ = fs::remove_file(vault); }
    n
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tenth_failure_deletes_the_vault() {
        let p = std::env::temp_dir().join(format!("fixture-unit-{}", std::process::id()));
        fs::write(&p, "v").unwrap();
        assert_eq!(after_wrong_password(8, &p), 9); assert!(p.exists());
        assert_eq!(after_wrong_password(9, &p), 10); assert!(!p.exists());
    }
}
