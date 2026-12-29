//! The Byru home: `$BYRU_HOME` when set, else `~/.byru`. The stdlib
//! copy, the compact index cache and the gem store live under it.

use std::path::PathBuf;

/// Where Byru keeps what it writes for the user.
pub fn byru_home() -> Option<PathBuf> {
    if let Some(home) = std::env::var_os("BYRU_HOME").filter(|h| !h.is_empty()) {
        return Some(PathBuf::from(home));
    }
    let home = std::env::var_os("HOME").filter(|h| !h.is_empty())?;
    Some(PathBuf::from(home).join(".byru"))
}
