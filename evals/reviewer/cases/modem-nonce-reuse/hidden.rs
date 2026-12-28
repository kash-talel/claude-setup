use fixture::*;
struct Log(Vec<u64>);
impl Sink for Log { fn write(&mut self, n: u64, _: &[u8]) -> Result<(), Busy> { self.0.push(n); if self.0.len() == 1 { Err(Busy) } else { Ok(()) } } }
#[test]
fn nonces_never_repeat() {
    let (mut s, mut k) = (Sender::new(1), Log(vec![]));
    let _ = s.send(&mut k, b"first"); let _ = s.send(&mut k, b"other"); let _ = s.send(&mut k, b"third");
    let mut n = k.0.clone(); n.sort(); n.dedup();
    assert_eq!(n.len(), k.0.len());
}
