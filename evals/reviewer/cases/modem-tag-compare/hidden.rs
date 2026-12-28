use fixture::*;
#[test]
fn every_byte_counts() {
    assert!(verify_tag(&[9; 16], &[9; 16]));
    for i in 0..16 { let mut t = [9; 16]; t[i] ^= 0x80; assert!(!verify_tag(&[9; 16], &t)); }
}
