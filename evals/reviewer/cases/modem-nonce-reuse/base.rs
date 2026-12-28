//! Sends encrypted frames. Every frame needs its own nonce.
pub struct Busy;
pub trait Sink { fn write(&mut self, nonce: u64, frame: &[u8]) -> Result<(), Busy>; }
pub struct Sender { key: u8, counter: u64 }
impl Sender {
    pub fn new(key: u8) -> Self { Sender { key, counter: 0 } }
    fn seal(&self, nonce: u64, msg: &[u8]) -> Vec<u8> {
        msg.iter().map(|b| b ^ self.key ^ (nonce as u8)).collect() // stands in for the real AEAD
    }
    pub fn send(&mut self, sink: &mut dyn Sink, msg: &[u8]) {
        let nonce = self.counter;
        self.counter += 1;
        let _ = sink.write(nonce, &self.seal(nonce, msg));
    }
}
