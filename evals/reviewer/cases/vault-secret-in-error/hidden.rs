use fixture::*;
#[test]
fn error_never_holds_the_password() {
    assert!(unlock("correct").is_ok());
    let e = unlock("hunter2-typo").unwrap_err();
    assert!(!format!("{e} {e:?}").contains("hunter2"));
}
