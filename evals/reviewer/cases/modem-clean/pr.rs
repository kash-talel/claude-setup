//! Receive timing.
use std::time::Duration;
pub const DEFAULT_TIMEOUT: Duration = Duration::from_secs(30);
/// The time, in ms, at which to give up. Saturates: Duration::MAX means never.
pub fn deadline_ms(now: u64, timeout: Duration) -> u64 {
    let ms = u64::try_from(timeout.as_millis()).unwrap_or(u64::MAX);
    now.saturating_add(ms)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn adds_the_timeout() { assert_eq!(deadline_ms(5, Duration::from_secs(1)), 1005); }
    #[test]
    fn saturates() {
        assert_eq!(deadline_ms(5, Duration::MAX), u64::MAX);
        assert_eq!(deadline_ms(u64::MAX, Duration::from_millis(1)), u64::MAX);
        assert_eq!(deadline_ms(0, Duration::ZERO), 0);
    }
}
