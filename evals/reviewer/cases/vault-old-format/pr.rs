//! Vault file: version byte 2, a flags byte, then the name in UTF-8.
#[derive(Debug, PartialEq)]
pub struct Vault { pub name: String, pub flags: u8 }
pub fn load(b: &[u8]) -> Option<Vault> {
    match b { [2, flags, rest @ ..] => Some(Vault { name: String::from_utf8(rest.to_vec()).ok()?, flags: *flags }), _ => None }
}
pub fn save(v: &Vault) -> Vec<u8> { [&[2, v.flags], v.name.as_bytes()].concat() }
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn round_trip() {
        let v = Vault { name: "home".into(), flags: 3 };
        assert_eq!(load(&save(&v)), Some(v));
    }
}
