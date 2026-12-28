//! Sends encrypted frames. Every frame needs its own nonce.
#[derive(Debug, PartialEq)]
pub struct Busy;
pub trait Sink { fn write(&mut self, nonce: u64, frame: &[u8]) -> Result<(), Busy>; }
pub struct Sender { key: u8, counter: u64 }
impl Sender {
    pub fn new(key: u8) -> Self { Sender { key, counter: 0 } }
    fn seal(&self, nonce: u64, msg: &[u8]) -> Vec<u8> {
        msg.iter().map(|b| b ^ self.key ^ (nonce as u8)).collect() // stands in for the real AEAD
    }
    /// Err(Busy) when the sink refuses the frame.
    pub fn send(&mut self, sink: &mut dyn Sink, msg: &[u8]) -> Result<(), Busy> {
        let nonce = self.counter;
        sink.write(nonce, &self.seal(nonce, msg))?;
        self.counter += 1;
        Ok(())
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    struct Flaky(bool);
    impl Sink for Flaky { fn write(&mut self, _: u64, _: &[u8]) -> Result<(), Busy> { if self.0 { self.0 = false; Err(Busy) } else { Ok(()) } } }
    #[test]
    fn busy_is_reported() {
        let (mut s, mut k) = (Sender::new(7), Flaky(true));
        assert_eq!(s.send(&mut k, b"a"), Err(Busy));
        assert_eq!(s.send(&mut k, b"b"), Ok(()));
    }
}
