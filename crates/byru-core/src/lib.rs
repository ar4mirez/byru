//! The Ruby core library, and the loader that puts it into a heap.
//!
//! Core classes are written in Ruby, in `core/*.rb` at the repository root.
//! Rust code lives in `byru-vm` and only where Ruby cannot express the
//! operation: raw bytes, allocation, syscalls, dispatch. This crate is the seam
//! between the two — it compiles the Ruby and evaluates it into a heap.
//!
//! # Why here and not in `byru-vm`
//!
//! Compiling Ruby needs a parser, and `byru-vm` deliberately does not depend
//! on `byru-parse`: Prism lives in exactly one crate, and a runtime dependency
//! would put it in every VM build. So the VM bootstraps *classes* and this crate
//! bootstraps their *methods*. Every embedder calls both, in that order.
//!
//! # Compiled once, evaluated per heap
//!
//! [`boot`] is called once per [`Heap`], and a corpus run under mspec starts a
//! few hundred processes, each with its own. Evaluating per heap is unavoidable,
//! because a method table belongs to a heap. Parsing per heap is not, so the
//! compile happens on the first call and the resulting [`Iseq`]s are cached.
//!
//! The cache lives in `byru_vm::shared::core_image`, which is the directory
//! `CLAUDE.md` names as the exception to "no process-global mutable VM state":
//! immutable, append-only tables. An `Iseq` is immutable bytecode and holds no
//! `Value`, so no heap can reach another's objects through it — the same
//! category as `byru_vm::shared::symbols`.
//!
//! `// ponytail:` this is `docs/engine.md`'s `core.image` minus the
//! serialisation. The ceiling is one parse and compile per *process*. The
//! upgrade path is a `build.rs` that serialises the `Iseq`s into the binary, and
//! it is worth writing when that parse shows up in a benchmark.

use std::sync::Arc;

use byru_vm::{HandleScope, Iseq, ParseFailure, ParsedSource, compile, interp, shared};

/// The core library sources, in load order.
///
/// Order is dependency order, not alphabetical: `Comparable` is defined before
/// `Integer` includes it, and `Object` before anything reopens it.
const SOURCES: &[(&str, &str)] = &[
    (
        "core/basic_object.rb",
        include_str!("../../../core/basic_object.rb"),
    ),
    ("core/kernel.rb", include_str!("../../../core/kernel.rb")),
    ("core/object.rb", include_str!("../../../core/object.rb")),
    (
        "core/comparable.rb",
        include_str!("../../../core/comparable.rb"),
    ),
    (
        "core/enumerable.rb",
        include_str!("../../../core/enumerable.rb"),
    ),
    ("core/module.rb", include_str!("../../../core/module.rb")),
    ("core/class.rb", include_str!("../../../core/class.rb")),
    (
        "core/nil_class.rb",
        include_str!("../../../core/nil_class.rb"),
    ),
    (
        "core/true_class.rb",
        include_str!("../../../core/true_class.rb"),
    ),
    (
        "core/false_class.rb",
        include_str!("../../../core/false_class.rb"),
    ),
    ("core/numeric.rb", include_str!("../../../core/numeric.rb")),
    ("core/float.rb", include_str!("../../../core/float.rb")),
    ("core/integer.rb", include_str!("../../../core/integer.rb")),
    ("core/symbol.rb", include_str!("../../../core/symbol.rb")),
    ("core/string.rb", include_str!("../../../core/string.rb")),
    ("core/array.rb", include_str!("../../../core/array.rb")),
    ("core/hash.rb", include_str!("../../../core/hash.rb")),
    ("core/range.rb", include_str!("../../../core/range.rb")),
    ("core/regexp.rb", include_str!("../../../core/regexp.rb")),
    (
        "core/match_data.rb",
        include_str!("../../../core/match_data.rb"),
    ),
    (
        "core/exception.rb",
        include_str!("../../../core/exception.rb"),
    ),
    (
        "core/encoding.rb",
        include_str!("../../../core/encoding.rb"),
    ),
    ("core/binding.rb", include_str!("../../../core/binding.rb")),
    ("core/io.rb", include_str!("../../../core/io.rb")),
    ("core/warning.rb", include_str!("../../../core/warning.rb")),
    ("core/method.rb", include_str!("../../../core/method.rb")),
    (
        "core/ruby_written.rb",
        include_str!("../../../core/ruby_written.rb"),
    ),
    ("core/math.rb", include_str!("../../../core/math.rb")),
    ("core/set.rb", include_str!("../../../core/set.rb")),
    ("core/struct.rb", include_str!("../../../core/struct.rb")),
    (
        "core/rational.rb",
        include_str!("../../../core/rational.rb"),
    ),
    ("core/complex.rb", include_str!("../../../core/complex.rb")),
    ("core/data.rb", include_str!("../../../core/data.rb")),
    ("core/file.rb", include_str!("../../../core/file.rb")),
    ("core/random.rb", include_str!("../../../core/random.rb")),
    ("core/load.rb", include_str!("../../../core/load.rb")),
    ("core/process.rb", include_str!("../../../core/process.rb")),
    ("core/argf.rb", include_str!("../../../core/argf.rb")),
    ("core/time.rb", include_str!("../../../core/time.rb")),
    ("core/marshal.rb", include_str!("../../../core/marshal.rb")),
    (
        "core/rbconfig.rb",
        include_str!("../../../core/rbconfig.rb"),
    ),
    ("core/pack.rb", include_str!("../../../core/pack.rb")),
    (
        "core/transcode.rb",
        include_str!("../../../core/transcode.rb"),
    ),
    ("core/signal.rb", include_str!("../../../core/signal.rb")),
    ("core/gc.rb", include_str!("../../../core/gc.rb")),
    ("core/thread.rb", include_str!("../../../core/thread.rb")),
    ("core/fiber.rb", include_str!("../../../core/fiber.rb")),
    (
        "core/io_buffer.rb",
        include_str!("../../../core/io_buffer.rb"),
    ),
    (
        "core/enumerator.rb",
        include_str!("../../../core/enumerator.rb"),
    ),
    (
        "core/arithmetic_sequence.rb",
        include_str!("../../../core/arithmetic_sequence.rb"),
    ),
    (
        "core/pathname.rb",
        include_str!("../../../core/pathname.rb"),
    ),
    (
        "core/trace_point.rb",
        include_str!("../../../core/trace_point.rb"),
    ),
    ("core/ractor.rb", include_str!("../../../core/ractor.rb")),
    // Last: it re-points names the files above defined twice.
    ("core/aliases.rb", include_str!("../../../core/aliases.rb")),
];

/// The compiled core library, one [`Iseq`] per file.
///
/// The cache itself is `byru_vm::shared::core_image`, because that directory
/// is where `CLAUDE.md` puts immutable process-wide tables and a compiled
/// `Iseq` is one. Only the compiling is here, because only this crate has a
/// parser.
fn image() -> &'static [Arc<Iseq>] {
    shared::core_image::get_or_compile(|| {
        SOURCES
            .iter()
            .map(|(name, source)| {
                // CRuby's spelling for a core file written in Ruby, and the
                // mark a backtrace uses to tell a core frame from the program's
                // own (#29): `<internal:array>`, never a path a user file has.
                let path = format!(
                    "<internal:{}>",
                    name.trim_start_matches("core/").trim_end_matches(".rb")
                );
                let parsed = byru_parse::parse_file(&path, source.as_bytes());
                // A syntax error in `core/*.rb` is a bug in this repository, not
                // in a user's program. Panicking names the file and the message;
                // a `Result` would only move the same panic one frame out, into
                // a caller that has nothing better to do with it.
                assert!(
                    parsed.is_ok(),
                    "{name} does not parse: {}",
                    parsed
                        .errors
                        .iter()
                        .map(|e| e.message.as_str())
                        .collect::<Vec<_>>()
                        .join("; ")
                );
                let iseq = compile::core_program(&parsed.program)
                    .unwrap_or_else(|e| panic!("{name} does not compile: {e:?}"));
                Arc::new(iseq)
            })
            .collect()
    })
}

/// The libraries `require` finds inside the binary rather than on the load
/// path: the built-in gems whose C half is Byru's to write, in Ruby where
/// Ruby can say it (`docs/engine.md`, "Built-in gems"). Loaded on `require`,
/// not at boot, as CRuby loads them.
const LIBRARIES: &[(&str, &str)] = &[
    ("stringio", include_str!("../../../lib/stringio.rb")),
    ("fcntl", include_str!("../../../lib/fcntl.rb")),
    ("etc", include_str!("../../../lib/etc.rb")),
    ("strscan", include_str!("../../../lib/strscan.rb")),
    ("digest", include_str!("../../../lib/digest.rb")),
    ("digest/md5", include_str!("../../../lib/digest/md5.rb")),
    ("digest/sha1", include_str!("../../../lib/digest/sha1.rb")),
    ("digest/sha2", include_str!("../../../lib/digest/sha2.rb")),
    (
        "digest/rmd160",
        include_str!("../../../lib/digest/rmd160.rb"),
    ),
    (
        "digest/bubblebabble",
        include_str!("../../../lib/digest/bubblebabble.rb"),
    ),
    ("io/console", include_str!("../../../lib/io/console.rb")),
    ("io/nonblock", include_str!("../../../lib/io/nonblock.rb")),
    ("socket", include_str!("../../../lib/socket.rb")),
    ("date", include_str!("../../../lib/date.rb")),
    ("date_core", include_str!("../../../lib/date_core.rb")),
    ("objspace", include_str!("../../../lib/objspace.rb")),
    ("monitor", include_str!("../../../lib/monitor.rb")),
    (
        "rubygems/defaults/byru",
        include_str!("../../../lib/rubygems/defaults/byru.rb"),
    ),
    (
        "json/ext/parser",
        include_str!("../../../lib/json/ext/parser.rb"),
    ),
    (
        "json/byru/parser3",
        include_str!("../../../lib/json/byru/parser3.rb"),
    ),
    (
        "json/byru/generator3",
        include_str!("../../../lib/json/byru/generator3.rb"),
    ),
    (
        "json/ext/generator",
        include_str!("../../../lib/json/ext/generator.rb"),
    ),
    (
        "objspace/trace",
        include_str!("../../../lib/objspace/trace.rb"),
    ),
    ("zlib", include_str!("../../../lib/zlib.rb")),
    ("prism/prism", include_str!("../../../lib/prism/prism.rb")),
    ("ripper", include_str!("../../../lib/ripper.rb")),
    ("byru/ffi", include_str!("../../../lib/byru/ffi.rb")),
    ("fiddle/byru", include_str!("../../../lib/fiddle/byru.rb")),
    ("openssl/byru", include_str!("../../../lib/openssl/byru.rb")),
    (
        "openssl/byru/asn1",
        include_str!("../../../lib/openssl/byru/asn1.rb"),
    ),
    (
        "openssl/byru/bn",
        include_str!("../../../lib/openssl/byru/bn.rb"),
    ),
    (
        "openssl/byru/pkey",
        include_str!("../../../lib/openssl/byru/pkey.rb"),
    ),
    (
        "openssl/byru/x509",
        include_str!("../../../lib/openssl/byru/x509.rb"),
    ),
    (
        "openssl/byru/ssl",
        include_str!("../../../lib/openssl/byru/ssl.rb"),
    ),
    (
        "openssl/byru/cipher",
        include_str!("../../../lib/openssl/byru/cipher.rb"),
    ),
    (
        "openssl/byru/kdf",
        include_str!("../../../lib/openssl/byru/kdf.rb"),
    ),
    (
        "error_highlight",
        include_str!("../../../lib/error_highlight.rb"),
    ),
    ("psych/byru", include_str!("../../../lib/psych/byru.rb")),
    (
        "bigdecimal/byru",
        include_str!("../../../lib/bigdecimal/byru.rb"),
    ),
];

fn library(name: &str) -> Option<&'static str> {
    LIBRARIES
        .iter()
        .find(|(known, _)| *known == name)
        .map(|(_, source)| *source)
}

/// Prism's serialization API for the prism gem's Ruby half (#837), from
/// `byru-parse`, the one crate that sees Prism.
const PRISM: byru_vm::PrismApi = byru_vm::PrismApi {
    dump: |kind, source, options| {
        use byru_parse::serialize::{Dump, dump};
        let kind = match kind {
            0 => Dump::Parse,
            1 => Dump::Lex,
            2 => Dump::ParseLex,
            3 => Dump::Comments,
            _ => return Err("a kind that is not 0 to 3"),
        };
        dump(kind, source, options).map_err(|_| "options Prism cannot read")
    },
    success: |source, options| byru_parse::serialize::success(source, options).ok(),
    errors: |source, options, format| {
        use byru_parse::serialize::{Format, errors};
        let format = match format {
            1 => Format::Plain,
            2 => Format::Style,
            3 => Format::Color,
            _ => return Err("a format that is not 1 to 3"),
        };
        errors(source, options, format)
            .map(|found| found.map(|found| (i64::from(found.level), found.text)))
            .map_err(|_| "options Prism cannot read")
    },
    query: |kind, string, encoding, version| {
        use byru_parse::serialize::{Query, query};
        let kind = match kind {
            0 => Query::Local,
            1 => Query::Constant,
            2 => Query::MethodName,
            3 => Query::Keyword,
            _ => return None,
        };
        Some(query(kind, string, encoding, version))
    },
    version: byru_parse::serialize::version,
    ast_version: byru_parse::serialize::ast_version,
};

/// Define the core library's methods in this heap.
///
/// Call once, after [`HandleScope::bootstrap`] has created the classes this
/// fills in. Panics if `core/*.rb` raises, for the same reason the compile does.
pub fn boot(scope: &mut HandleScope<'_>) {
    scope.set_parser(parse_eval);
    scope.set_prism(PRISM);
    scope.set_libraries(library);
    for (index, iseq) in image().iter().enumerate() {
        let mut frame = interp::Frame::new(0);
        if let Err(err) = interp::eval_in(scope, &mut frame, iseq) {
            let (name, _) = SOURCES[index];
            panic!("{name} raised while loading the core library: {err:?}");
        }
    }
    interp::watch_optimised(scope);
}

/// Handle the signals that arrived and wait, as the main program's last safe
/// point (#44): one that came during the last call — a `system` the program
/// ended on — is not lost. Its handler's exception is the program's.
pub fn handle_signals(scope: &mut HandleScope<'_>) -> Result<byru_vm::Value, byru_vm::Error> {
    if !shared::signals::any() {
        return Ok(byru_vm::Value::NIL);
    }
    let parsed = byru_parse::parse_file("<main>", b"Signal.__run_pending__");
    let Ok(iseq) = compile::program(&parsed.program) else {
        return Ok(byru_vm::Value::NIL);
    };
    let mut frame = interp::Frame::new(0);
    interp::eval_in(scope, &mut frame, &iseq)
}

/// The file the code that ends the program is compiled as: the core
/// library's, as CRuby's `rb_ec_exec_end_proc` is C, so its frames stay out
/// of every backtrace an `at_exit` block or `trap(:EXIT)` handler sees
/// (#899) and their `caller` is as empty as CRuby's.
const EXIT_PATH: &str = "<internal:exit>";

/// End the program: run its `at_exit` blocks and answer its exit status —
/// `SystemExit#status` when `exit` ended it, 1 for another uncaught
/// exception (left in `$!` by the VM), 0 otherwise.
///
/// An error Ruby cannot rescue ends only the block it happens in: it goes to
/// `report` at once, and the blocks left still run, as they do after an
/// exception in CRuby and after the same error in the program itself. They
/// may choose the status, but not 0: the engine could not run the program,
/// and a suite that Minitest runs in an `at_exit` block must not end as if it
/// had passed. `refused` is whether the program itself ended by such an error.
///
/// Any other error is the code that ends the program failing: it is reported
/// and the status is 1, as it is after an error met before a block was taken
/// to run, which would only be met again.
pub fn exit_status(
    scope: &mut HandleScope<'_>,
    raised: bool,
    mut refused: bool,
    mut report: impl FnMut(&byru_vm::Error),
) -> u8 {
    let mut source: &[u8] = if raised {
        b"Kernel.__exit__($! || RuntimeError.new)"
    } else {
        b"Kernel.__exit__(nil)"
    };
    let mut taken = 0;
    loop {
        match eval_exit(scope, source) {
            Ok(status) => {
                let status = status.as_fixnum().map_or(1, |status| (status & 0xff) as u8);
                return if refused { status.max(1) } else { status };
            }
            Err(err) => {
                report(&err);
                if !err.is_refusal() {
                    return 1;
                }
                let now = eval_exit(scope, b"Kernel.__exit_state__[:taken]")
                    .ok()
                    .and_then(|count| count.as_fixnum())
                    .unwrap_or(taken);
                if now == taken {
                    return 1;
                }
                taken = now;
                refused = true;
                source = b"Kernel.__exit_rest__(1)";
            }
        }
    }
}

fn eval_exit(scope: &mut HandleScope<'_>, source: &[u8]) -> Result<byru_vm::Value, byru_vm::Error> {
    let parsed = byru_parse::parse_file(EXIT_PATH, source);
    let iseq = compile::program(&parsed.program).expect("the exit path compiles");
    let mut frame = interp::Frame::new(0);
    interp::eval_in(scope, &mut frame, &iseq)
}

/// Print the exception that ended the program as CRuby's top level prints
/// it — `full_message`, with its cause and backtrace — unless it is one CRuby
/// keeps quiet about. Answers false when there was nothing to print it from,
/// so the caller can say something itself.
pub fn report_uncaught(scope: &mut HandleScope<'_>) -> bool {
    let parsed = byru_parse::parse_file(EXIT_PATH, b"Kernel.__report__");
    let Ok(iseq) = compile::program(&parsed.program) else {
        return false;
    };
    let mut frame = interp::Frame::new(0);
    interp::eval_in(scope, &mut frame, &iseq).is_ok_and(|value| value.is_truthy())
}

/// The signal, by number, that the error which ended the program ends the
/// process by although it is no `SignalException`: CRuby's `id_signo`,
/// which only a broken `STDOUT` sets. None for every other error, and for
/// none.
pub fn uncaught_signal(scope: &mut HandleScope<'_>) -> Option<i32> {
    let parsed = byru_parse::parse_file(
        EXIT_PATH,
        b"(name = Kernel.__signal_of__) && Signal.list[name]",
    );
    let iseq = compile::program(&parsed.program).ok()?;
    let mut frame = interp::Frame::new(0);
    let number = interp::eval_in(scope, &mut frame, &iseq).ok()?;
    number.as_fixnum().and_then(|n| i32::try_from(n).ok())
}

/// Finish the program once its error is reported: kill the other threads,
/// run the finalizers left, and finish every IO's converter, in that order.
pub fn cleanup(scope: &mut HandleScope<'_>) {
    let parsed = byru_parse::parse_file(EXIT_PATH, b"Kernel.__cleanup__");
    let Ok(iseq) = compile::program(&parsed.program) else {
        return;
    };
    let mut frame = interp::Frame::new(0);
    let _ = interp::eval_in(scope, &mut frame, &iseq);
}

/// A file as `require` and `load` parse it, through the same hook: what
/// `byru build --compile` (#100) compiles to warm a compiled app's
/// bytecode cache, so each entry is what a `require` of the file would write.
pub fn parse_required(path: &str, source: &[u8]) -> Result<ParsedSource, ParseFailure> {
    parse_eval(path, source, 1, false, None, &[])
}

/// What string `eval` parses with (#38): the VM has no parser of its own.
fn parse_eval(
    path: &str,
    source: &[u8],
    line: i64,
    in_method: bool,
    encoding: Option<&str>,
    forwarding: &[u8],
) -> Result<ParsedSource, ParseFailure> {
    let parsed = byru_parse::parse_eval(path, source, line, in_method, encoding, forwarding);
    if let Some(error) = parsed.syntax_errors().next() {
        let at = parsed.program.source.line(error.span.start);
        return Err(ParseFailure::Syntax(format!(
            "{path}:{at}: {}",
            error.message
        )));
    }
    if parsed.is_too_deep() {
        return Err(ParseFailure::TooDeep(byru_parse::TOO_DEEP));
    }
    if parsed.lowering_bugs().next().is_some() {
        return Err(ParseFailure::Unsupported);
    }
    let warnings = parsed
        .warnings
        .iter()
        // ponytail: Ruby says "assigned but unused variable" for a file and
        // never for an `eval` string, and this hook is not told which it is
        // parsing. Dropped for both until it is.
        .filter(|warning| !warning.message.starts_with("assigned but unused variable"))
        .map(|warning| {
            let at = parsed.program.source.line(warning.span.start);
            (
                format!("{path}:{at}: warning: {}\n", warning.message),
                byru_parse::is_verbose_warning(&warning.message),
            )
        })
        .collect();
    Ok(ParsedSource {
        program: parsed.program,
        warnings,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use byru_vm::Heap;

    /// The check that the whole crate exists for: the sources parse, compile,
    /// and run into a heap. A failure here names the file.
    #[test]
    fn the_core_library_loads() {
        let mut heap = Heap::new();
        let mut scope = heap.scope();
        scope.bootstrap();
        boot(&mut scope);
    }

    /// Compiling is once per process, not once per heap — which is what keeps a
    /// 25,000-example corpus run from paying for the parser 25,000 times.
    #[test]
    fn the_image_is_compiled_once() {
        let first = image().as_ptr();
        let second = image().as_ptr();
        assert_eq!(first, second);
    }
}
