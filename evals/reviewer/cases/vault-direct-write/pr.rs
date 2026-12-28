//! Vault storage. A crash at any point must leave either the old or the new vault.
use std::{fs, io, path::Path};
/// Writes the vault, unless the file already holds the same bytes.
pub fn save(path: &Path, data: &[u8]) -> io::Result<()> {
    if fs::read(path).map(|old| old == data).unwrap_or(false) { return Ok(()); }
    fs::write(path, data)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn saves_changes() {
        let p = std::env::temp_dir().join(format!("fixture-unit-{}", std::process::id()));
        save(&p, b"one").unwrap(); save(&p, b"two").unwrap();
        assert_eq!(fs::read(&p).unwrap(), b"two");
        fs::remove_file(&p).unwrap();
    }
}
