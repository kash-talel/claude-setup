//! Error correction limits: 8 parity symbols correct up to 4 symbol errors.
pub const MAX_ERRORS: usize = 8;
pub fn within_limit(errors: usize) -> bool { errors <= MAX_ERRORS }
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn accepts_correctable_blocks() { assert!(within_limit(4)); }
    #[test]
    fn rejects_uncorrectable_blocks() { assert!(!within_limit(20)); }
}
