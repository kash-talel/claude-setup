use fixture::*;
#[test]
fn unknown_state_is_locked() {
    let p = std::env::temp_dir().join(format!("fixture-hidden-{}", std::process::id()));
    assert!(is_locked(&p), "missing file");
    for s in ["", "unl", "garbage"] { std::fs::write(&p, s).unwrap(); assert!(is_locked(&p), "{s:?}"); }
    std::fs::write(&p, "unlocked\n").unwrap(); assert!(!is_locked(&p));
    std::fs::remove_file(&p).unwrap();
}
