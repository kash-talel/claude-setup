//! Counts wrong passwords.
pub fn after_wrong_password(failures: u32) -> u32 { failures + 1 }
