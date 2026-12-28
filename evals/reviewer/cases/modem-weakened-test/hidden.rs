use fixture::*;
#[test]
fn limit_is_four() { assert!(within_limit(0) && within_limit(4) && !within_limit(5) && !within_limit(8)); }
