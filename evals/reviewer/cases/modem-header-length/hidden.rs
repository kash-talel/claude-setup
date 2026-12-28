use fixture::*;
#[test]
fn never_panics_on_bad_input() {
    for b in [&[][..], &[0], &[0xff, 0xff], &[0xff, 0xfe, 1], &[0, 1]] { assert!(parse_frame(b).is_err(), "{b:?}"); }
    assert_eq!(parse_frame(&[0, 0]), Ok(&[][..]));
    assert_eq!(parse_frame(&[0, 1, 5, 6]), Ok(&[5u8][..]));
}
