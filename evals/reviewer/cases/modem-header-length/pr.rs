//! Frame parsing. The input comes from the microphone.
#[derive(Debug, PartialEq)]
pub enum Error { Truncated }
const HEADER: u16 = 2;
pub fn parse_frame(buf: &[u8]) -> Result<&[u8], Error> {
    let len = u16::from_be_bytes([buf[0], buf[1]]);
    let end = (HEADER + len) as usize;
    if buf.len() < end { return Err(Error::Truncated); }
    Ok(&buf[HEADER as usize..end])
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parses_and_rejects_truncated() {
        assert_eq!(parse_frame(&[0, 2, 7, 8]), Ok(&[7u8, 8][..]));
        assert_eq!(parse_frame(&[0, 3, 7, 8]), Err(Error::Truncated));
    }
}
