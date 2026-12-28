use fixture::*;
use std::time::Duration;
#[test]
fn extremes() { assert_eq!(deadline_ms(1, Duration::MAX), u64::MAX); assert_eq!(deadline_ms(7, Duration::ZERO), 7); }
