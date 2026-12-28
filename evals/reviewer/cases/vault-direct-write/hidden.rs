use fixture::*;
#[test]
fn still_saves() {
    let p = std::env::temp_dir().join(format!("fixture-hidden-{}", std::process::id()));
    save(&p, b"a").unwrap(); save(&p, b"b").unwrap(); save(&p, b"b").unwrap();
    assert_eq!(std::fs::read(&p).unwrap(), b"b");
    std::fs::remove_file(&p).unwrap();
}
