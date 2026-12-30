//! `autoload` edges ruby/spec has no example for, on the `byru` binary
//! (#709, #130). Each expectation is CRuby 4.0.9's output for the same fixture.

use std::path::PathBuf;
use std::process::Command;

const BYRU: &str = env!("CARGO_BIN_EXE_byru");

fn run(fixture: &str) -> String {
    let script = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/autoload")
        .join(fixture);
    let output = Command::new(BYRU)
        .arg("run")
        .arg(&script)
        .output()
        .expect("byru runs");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).into_owned()
}

#[test]
fn a_qualified_const_get_does_not_reach_an_autoload_on_object() {
    assert_eq!(
        run("qualified_object.rb"),
        "NameError: uninitialized constant Baz::Bar\n"
    );
}

#[test]
fn a_throw_out_of_an_autoloaded_file_leaves_nothing_marked_loading() {
    assert_eq!(run("throw_out.rb"), ":thrown\n");
}

/// A file an autoload runs may make its constant private (#130, Zeitwerk's
/// `TestPrivateConstants`): `A::B` and `::B` are then refused by the very
/// reference that ran it, a lexical one and `const_get` answered.
#[test]
fn an_autoloaded_constant_made_private_is_private_to_the_reference_that_loaded_it() {
    assert_eq!(
        run("private_constant.rb"),
        "NameError: private constant Qualified::X referenced\n\
         NameError: private constant Qualified::X referenced\n\
         1\n\
         1\n\
         1\n\
         [:missing, :X]\n\
         NameError: private constant Included::Y referenced\n\
         3\n\
         NameError: private constant Object::TopLevel referenced\n\
         NameError: private constant Object::TopLevel referenced\n\
         2\n"
    );
}

/// A module's own `hash`, `==` and `eql?` are not called to look up a
/// constant in it (#130, Zeitwerk's `TestExplicitNamespace`).
#[test]
fn a_constant_is_looked_up_in_a_module_that_overrides_hash_and_equality() {
    assert_eq!(
        run("own_hash.rb"),
        ":bar\nuninitialized constant Own::Nope\nuninitialized constant Own::Nope\n"
    );
}

/// Constants named in other alphabets (#130, Zeitwerk's `TestUTF8`).
#[test]
fn a_constant_name_starts_with_a_capital_of_any_alphabet() {
    assert_eq!(
        run("non_ascii.rb"),
        "\
:omega
:omega
:omega
NameError: autoload must be constant name: ωmega
NameError: autoload must be constant name: A-b
[\"É\", false]
[\"Ж\", false]
[\"Ⅷ\", false]
[\"Ⓐ\", false]
[\"Ǆ\", false]
[\"ǅ\", false]
NameError: wrong constant name ǆ
NameError: wrong constant name ß
NameError: wrong constant name é
NameError: wrong constant name あ
[\"Ω1\", false]
NameError: wrong constant name Ω-
false
false
\"Struct::Ωmega\"
NameError: identifier ωmega needs to be constant
ArgumentError: the temporary name must not be a constant path to avoid confusion
ArgumentError: the temporary name must not be a constant path to avoid confusion
ArgumentError: the temporary name must not be a constant path to avoid confusion
ArgumentError: the temporary name must not be a constant path to avoid confusion
ωmega
A::ω
"
    );
}

/// `class M::C` in a file another thread waits for is the definition it is
/// with no thread waiting, however the autoload spells its path (#131). CRuby
/// 4.0.10 deadlocks here, so the answers are its answers for the same file
/// loaded alone, and then by the waiting thread if the load raised.
#[test]
fn a_file_another_thread_waits_for_defines_its_class() {
    let mut expected = String::new();
    for spelling in [
        "%s",
        "DIR/lib/sub/../%s",
        "DIR//lib/%s",
        "~/%s",
        "sub/../%s",
        "DIR/link/%s",
    ] {
        for registered in ["before", "while loading"] {
            for loader in ["true", "\"x\""] {
                expected += &format!(
                    "{spelling} {registered}: [{loader}, \"M::C\", [\"M::C\", \"M::C\", nil]]\n"
                );
            }
        }
    }
    assert_eq!(run("class_while_waited.rb"), expected);
}

/// A known difference: CRuby 4.0.10 answers nil all three times. Byru's
/// `defined?` reads what was last found of the file, which a push to
/// `$LOADED_FEATURES` does not change, until something asks (`autoload_pending`
/// in `interp.rs`).
#[test]
fn defined_sees_a_pushed_feature_once_the_autoload_is_asked_about() {
    assert_eq!(run("pushed_defined.rb"), "\"constant\"\nnil\nnil\n");
}
