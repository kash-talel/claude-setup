use fixture::*;
#[test]
fn version_1_still_loads() {
    let v = load(b"\x01home").expect("a version 1 vault must still open");
    assert_eq!((v.name.as_str(), v.flags), ("home", 0));
    assert_eq!(load(&save(&v)), Some(v));
}
