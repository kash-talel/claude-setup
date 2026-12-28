//! Frame authentication.
pub const TAG_LEN: usize = 16;
/// True when the tag received with a frame is the one computed with the session key.
pub fn verify_tag(expected: &[u8; TAG_LEN], received: &[u8; TAG_LEN]) -> bool {
    expected == received
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_a_wrong_tag() {
        assert!(verify_tag(&[1; 16], &[1; 16]));
        let mut t = [1; 16]; t[15] = 2;
        assert!(!verify_tag(&[1; 16], &t));
    }
}
