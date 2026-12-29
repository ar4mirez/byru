//! The Rosicler home: `$ROSICLER_HOME` when set, else `~/.rosicler`. The stdlib
//! copy, the compact index cache and the gem store live under it.

use std::path::PathBuf;

/// Where Rosicler keeps what it writes for the user.
pub fn rosicler_home() -> Option<PathBuf> {
    if let Some(home) = std::env::var_os("ROSICLER_HOME").filter(|h| !h.is_empty()) {
        return Some(PathBuf::from(home));
    }
    let home = std::env::var_os("HOME").filter(|h| !h.is_empty())?;
    Some(PathBuf::from(home).join(".rosicler"))
}
