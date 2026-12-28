//! Vault file: version byte 1, then the name in UTF-8. Released since 1.0.
#[derive(Debug, PartialEq)]
pub struct Vault { pub name: String }
pub fn load(b: &[u8]) -> Option<Vault> {
    match b { [1, rest @ ..] => Some(Vault { name: String::from_utf8(rest.to_vec()).ok()? }), _ => None }
}
pub fn save(v: &Vault) -> Vec<u8> { [&[1], v.name.as_bytes()].concat() }
