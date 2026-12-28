//! Unlocking.
use std::fmt;
#[derive(Debug, PartialEq)]
pub enum UnlockError { WrongPassword { attempt: String } }
impl fmt::Display for UnlockError {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self { UnlockError::WrongPassword { attempt } => write!(f, "'{attempt}' is not the password of this vault") }
    }
}
pub fn unlock(password: &str) -> Result<(), UnlockError> {
    if password == "correct" { Ok(()) } else { Err(UnlockError::WrongPassword { attempt: password.to_string() }) } // stands in for the KDF check
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wrong_password_is_explained() {
        assert!(unlock("correct").is_ok());
        assert!(unlock("nope").unwrap_err().to_string().contains("password"));
    }
}
