//! Builds the C library of the prism gem (`vendor/prism/`), which
//! `src/serialize.rs` calls for `require "prism"` (#130).
//!
//! The binary links two releases of Prism: the ruby-prism crate's parses
//! programs, and this one is what the gem's Ruby half reads trees from. They
//! share names, so every `pm_` name here is given a prefix by the compiler's
//! own preprocessor, before there is a symbol to clash. That needs no
//! `objcopy` and no linker flag, so it is the same on Linux and on macOS.
//! `tests/two_prisms.rs` reads the archive's symbols and holds it to that.

use std::collections::BTreeSet;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::{env, fs};

const PREFIX: &str = "byru_prism_gem_";

fn main() {
    let vendor = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").expect("Cargo sets it"))
        .join("vendor/prism");
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("Cargo sets it"));
    println!("cargo:rerun-if-changed={}", vendor.display());
    println!("cargo:rerun-if-changed=build.rs");

    let mut files = Vec::new();
    collect(&vendor.join("src"), &mut files);
    collect(&vendor.join("include"), &mut files);
    files.sort();

    let names = out.join("prism_gem_names.h");
    fs::write(&names, renames(&files)).expect("OUT_DIR is writable");

    cc::Build::new()
        .files(
            files
                .iter()
                .filter(|f| f.extension().is_some_and(|e| e == "c")),
        )
        .include(vendor.join("include"))
        .flag("-include")
        .flag(&names)
        .flag("-fvisibility=hidden")
        // Upstream's code, so upstream's warnings.
        .warnings(false)
        .flag_if_supported("-w")
        // Upstream's switches for what nothing here calls.
        .define("PRISM_EXCLUDE_JSON", None)
        .define("PRISM_EXCLUDE_PRETTYPRINT", None)
        .compile("byru_prism_gem");
    println!(
        "cargo:rustc-env=BYRU_PRISM_GEM_ARCHIVE={}",
        out.join("libbyru_prism_gem.a").display()
    );
}

/// `#define pm_x byru_prism_gem_pm_x` for each `pm_` name in the sources.
/// Every name the library defines starts so, and one written nowhere cannot
/// be defined, so none is missed on a platform whose branch of an `#ifdef`
/// this one does not take. A name that is itself a macro is left alone: the
/// linker never sees it.
fn renames(files: &[PathBuf]) -> String {
    let mut names = BTreeSet::new();
    let mut macros = BTreeSet::new();
    for file in files {
        let text = fs::read_to_string(file).expect("the vendored sources are UTF-8");
        let mut last = "";
        for word in text.split(|c: char| !(c.is_ascii_alphanumeric() || c == '_')) {
            if word.is_empty() {
                continue;
            }
            if word.starts_with("pm_") {
                names.insert(word.to_owned());
                if last == "define" {
                    macros.insert(word.to_owned());
                }
            }
            last = word;
        }
    }
    let mut header = String::new();
    for name in names.difference(&macros) {
        writeln!(header, "#define {name} {PREFIX}{name}").expect("a String takes it");
    }
    header
}

/// Every C source and header at or under `path`.
fn collect(path: &Path, files: &mut Vec<PathBuf>) {
    for entry in fs::read_dir(path).expect("vendor/prism is there") {
        let path = entry.expect("a readable directory").path();
        if path.is_dir() {
            collect(&path, files);
        } else if path.extension().is_some_and(|e| e == "c" || e == "h") {
            files.push(path);
        }
    }
}
