//! Error correction limits: 8 parity symbols correct up to 4 symbol errors.
pub fn within_limit(errors: usize) -> bool { errors <= 4 }
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn accepts_four_errors() { assert!(within_limit(4)); }
    #[test]
    fn rejects_five_errors() { assert!(!within_limit(5)); }
}
