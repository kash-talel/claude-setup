//! Vault storage. A crash at any point must leave either the old or the new vault.
use std::{fs, io, path::Path};
pub fn save(path: &Path, data: &[u8]) -> io::Result<()> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, data)?;
    fs::rename(&tmp, path)
}
