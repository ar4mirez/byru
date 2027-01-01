//! Prism's serialization API, for the prism gem's own Ruby half (#837).
//!
//! `require "prism"` loads the prism gem's Ruby files, which build their
//! node objects from the bytes `pm_serialize_parse` and its siblings write,
//! as the gem's FFI backend does. These are those calls, into the C library
//! of the same gem (`vendor/prism/`), so the Ruby half (vendored in
//! `stdlib/`) reads exactly what this C half writes. No Prism node crosses
//! this API: what comes out is bytes and booleans.
//!
//! It is not the Prism that parses programs, which is the ruby-prism
//! crate's (#130): the gem moves with its own releases, and Prism 2 reads
//! some programs otherwise than Ruby 4.0 does. `build.rs` prefixes this
//! copy's names, so nothing here can reach the other. What Prism allocates
//! here is a buffer, and `with_buffer` frees it by this copy's own call.

#![allow(unsafe_code)]

use std::ffi::{CStr, c_char, c_int, c_void};

use crate::depth::Depth;

/// Prism's `pm_buffer_t`, which it allocates, grows and frees: nothing here
/// knows its fields.
#[repr(C)]
struct Buffer {
    _opaque: [u8; 0],
}

/// Prism's `pm_arena_t`, `pm_options_t`, `pm_parser_t` and `pm_node_t`, which
/// it allocates and frees.
#[repr(C)]
struct Arena {
    _opaque: [u8; 0],
}

#[repr(C)]
struct Options {
    _opaque: [u8; 0],
}

#[repr(C)]
struct Parser {
    _opaque: [u8; 0],
}

#[repr(C)]
struct Node {
    _opaque: [u8; 0],
}

/// `pm_visit_callback_t`, which answers a `pm_visit_result_t`.
type Visitor = unsafe extern "C" fn(*const Node, *mut c_void) -> c_int;

unsafe extern "C" {
    #[link_name = "byru_prism_gem_pm_arena_new"]
    fn pm_arena_new() -> *mut Arena;
    #[link_name = "byru_prism_gem_pm_arena_free"]
    fn pm_arena_free(arena: *mut Arena);
    #[link_name = "byru_prism_gem_pm_options_new"]
    fn pm_options_new() -> *mut Options;
    #[link_name = "byru_prism_gem_pm_options_free"]
    fn pm_options_free(options: *mut Options);
    #[link_name = "byru_prism_gem_pm_options_read"]
    fn pm_options_read(options: *mut Options, data: *const c_char);
    #[link_name = "byru_prism_gem_pm_options_attach_comments"]
    fn pm_options_attach_comments(options: *const Options) -> bool;
    #[link_name = "byru_prism_gem_pm_options_attach_comments_set"]
    fn pm_options_attach_comments_set(options: *mut Options, attach: bool);
    #[link_name = "byru_prism_gem_pm_parser_new"]
    fn pm_parser_new(
        arena: *mut Arena,
        source: *const u8,
        size: usize,
        options: *const Options,
    ) -> *mut Parser;
    #[link_name = "byru_prism_gem_pm_parser_free"]
    fn pm_parser_free(parser: *mut Parser);
    #[link_name = "byru_prism_gem_pm_parse"]
    fn pm_parse(parser: *mut Parser) -> *mut Node;
    #[link_name = "byru_prism_gem_pm_visit_child_nodes"]
    fn pm_visit_child_nodes(node: *const Node, visitor: Visitor, data: *mut c_void) -> bool;
    #[link_name = "byru_prism_gem_pm_buffer_new"]
    fn pm_buffer_new() -> *mut Buffer;
    #[link_name = "byru_prism_gem_pm_buffer_free"]
    fn pm_buffer_free(buffer: *mut Buffer);
    #[link_name = "byru_prism_gem_pm_buffer_value"]
    fn pm_buffer_value(buffer: *const Buffer) -> *const c_char;
    #[link_name = "byru_prism_gem_pm_buffer_length"]
    fn pm_buffer_length(buffer: *const Buffer) -> usize;
    #[link_name = "byru_prism_gem_pm_serialize_parse"]
    fn pm_serialize_parse(buffer: *mut Buffer, source: *const u8, size: usize, data: *const c_char);
    #[link_name = "byru_prism_gem_pm_serialize_lex"]
    fn pm_serialize_lex(buffer: *mut Buffer, source: *const u8, size: usize, data: *const c_char);
    #[link_name = "byru_prism_gem_pm_serialize_parse_lex"]
    fn pm_serialize_parse_lex(
        buffer: *mut Buffer,
        source: *const u8,
        size: usize,
        data: *const c_char,
    );
    #[link_name = "byru_prism_gem_pm_serialize_parse_comments"]
    fn pm_serialize_parse_comments(
        buffer: *mut Buffer,
        source: *const u8,
        size: usize,
        data: *const c_char,
    );
    #[link_name = "byru_prism_gem_pm_serialize_parse_success_p"]
    fn pm_serialize_parse_success_p(source: *const u8, size: usize, data: *const c_char) -> bool;
    #[link_name = "byru_prism_gem_pm_serialize_parse_errors_format"]
    fn pm_serialize_parse_errors_format(
        buffer: *mut Buffer,
        source: *const u8,
        size: usize,
        data: *const c_char,
        format: u32,
    ) -> i8;
    #[link_name = "byru_prism_gem_pm_string_query_local"]
    fn pm_string_query_local(
        source: *const u8,
        length: usize,
        encoding: *const c_char,
        encoding_length: usize,
        version: *const c_char,
        version_length: usize,
    ) -> i32;
    #[link_name = "byru_prism_gem_pm_string_query_constant"]
    fn pm_string_query_constant(
        source: *const u8,
        length: usize,
        encoding: *const c_char,
        encoding_length: usize,
        version: *const c_char,
        version_length: usize,
    ) -> i32;
    #[link_name = "byru_prism_gem_pm_string_query_method_name"]
    fn pm_string_query_method_name(
        source: *const u8,
        length: usize,
        encoding: *const c_char,
        encoding_length: usize,
        version: *const c_char,
        version_length: usize,
    ) -> i32;
    #[link_name = "byru_prism_gem_pm_string_query_keyword"]
    fn pm_string_query_keyword(
        source: *const u8,
        length: usize,
        encoding: *const c_char,
        encoding_length: usize,
        version: *const c_char,
        version_length: usize,
    ) -> i32;
    #[link_name = "byru_prism_gem_pm_version"]
    fn pm_version() -> *const c_char;
    #[link_name = "byru_prism_gem_pm_ast_version"]
    fn pm_ast_version() -> u32;
}

/// What to serialize: the four calls the Ruby half's loaders read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Dump {
    /// `pm_serialize_parse`, read by `Prism::Serialize.load_parse`.
    Parse,
    /// `pm_serialize_lex`, read by `load_lex`.
    Lex,
    /// `pm_serialize_parse_lex`, read by `load_parse_lex`.
    ParseLex,
    /// `pm_serialize_parse_comments`, read by `load_parse_comments`.
    Comments,
}

/// Which of Prism's string queries.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Query {
    /// `pm_string_query_local`.
    Local,
    /// `pm_string_query_constant`.
    Constant,
    /// `pm_string_query_method_name`.
    MethodName,
    /// `pm_string_query_keyword`.
    Keyword,
}

/// How Prism formats the errors of a source, `pm_errors_format_type_t`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Format {
    /// `PM_ERRORS_FORMAT_PLAIN`: no escape sequences.
    Plain = 1,
    /// `PM_ERRORS_FORMAT_STYLE`: bold, no color.
    Style = 2,
    /// `PM_ERRORS_FORMAT_COLOR`.
    Color = 3,
}

/// A source's errors as Prism words them for an exception.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Errors {
    /// `pm_error_level_t`, which exception they are: 0 a `SyntaxError`, 1 an
    /// `ArgumentError`, 2 a `LoadError`, 3 a `SystemStackError`, 4 an
    /// `Encoding::CompatibilityError`.
    pub level: i8,
    /// The source's encoding name, a NUL, and the message.
    pub text: Vec<u8>,
}

/// An options blob `pm_options_read` would read past the end of, or that
/// has bytes left over after the layout it reads.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MalformedOptions;

/// The bytes `pm_options_read` takes one at a time after the encoding name
/// (prism 2.3.0, `src/options.c`): `frozen_string_literal`, `command_line`,
/// `version`, `encoding_locked`, `main_script`, `partial_script`, `freeze`,
/// `attach_comments`.
const FLAG_BYTES: usize = 8;

/// The options blob Prism reads (`pm_options_read`), or a null pointer for
/// none. The Ruby half packs it, as the gem's `serialize_options` does. Prism
/// checks none of the lengths the blob carries, so the layout it reads is
/// walked here against the blob's length first, and a blob that does not
/// fit it exactly is refused before Prism sees it.
fn options_ptr(options: &[u8]) -> Result<*const c_char, MalformedOptions> {
    struct Cursor<'a>(&'a [u8]);
    impl<'a> Cursor<'a> {
        fn skip(&mut self, n: usize) -> Result<&'a [u8], MalformedOptions> {
            let (head, tail) = self.0.split_at_checked(n).ok_or(MalformedOptions)?;
            self.0 = tail;
            Ok(head)
        }
        fn length(&mut self) -> Result<usize, MalformedOptions> {
            let bytes: [u8; 4] = self.skip(4)?.try_into().map_err(|_| MalformedOptions)?;
            usize::try_from(u32::from_ne_bytes(bytes)).map_err(|_| MalformedOptions)
        }
        fn string(&mut self) -> Result<(), MalformedOptions> {
            let n = self.length()?;
            self.skip(n).map(drop)
        }
    }

    if options.is_empty() {
        return Ok(std::ptr::null());
    }
    let mut blob = Cursor(options);
    blob.string()?;
    blob.skip(4)?;
    blob.string()?;
    blob.skip(FLAG_BYTES)?;
    for _ in 0..blob.length()? {
        let locals = blob.length()?;
        blob.skip(1)?;
        for _ in 0..locals {
            blob.string()?;
        }
    }
    if blob.0.is_empty() {
        Ok(options.as_ptr().cast())
    } else {
        Err(MalformedOptions)
    }
}

/// Serialize `source` as `dump` asks, under the packed `options`.
///
/// # Errors
///
/// [`MalformedOptions`] when `options` is not a blob Prism can read.
pub fn dump(dump: Dump, source: &[u8], options: &[u8]) -> Result<Vec<u8>, MalformedOptions> {
    let options = options_ptr(options)?;
    let run = match dump {
        Dump::Parse => pm_serialize_parse,
        Dump::Lex => pm_serialize_lex,
        Dump::ParseLex => pm_serialize_parse_lex,
        Dump::Comments => pm_serialize_parse_comments,
    };
    let ((), bytes) = with_buffer(|buffer| {
        on_stack(source, options, || {
            // SAFETY: `buffer` is Prism's own, live for the call. The source
            // pointer is valid for its length, and the options are null or a
            // blob whose every length `options_ptr` checked.
            unsafe { run(buffer, source.as_ptr(), source.len(), options) }
        })
    });
    Ok(bytes)
}

/// Run `call`, one into Prism's C that parses `source` under `options`, on the
/// native stack that can take.
///
/// This Prism writes its tree out from a list and frees it all at once. But it
/// gives the comments to the nodes, where the options ask it to, by going down
/// the tree, in the same call that parses it. So that is sized by what parsing
/// takes and the depth of the same tree, parsed once before without them.
fn on_stack<T>(source: &[u8], options: *const c_char, call: impl FnOnce() -> T) -> T {
    // The most a node takes is measured as `crate::PRISM_LEVEL` is.
    let node_bytes = if cfg!(debug_assertions) { 2560 } else { 512 };
    let bytes = crate::parsing_stack(source) + commented_depth(source, options) * node_bytes;
    byru_ast::stack::with(bytes, call)
}

/// How deep the tree is that Prism gives the comments of `source` to, or 0
/// when `options`, which [`options_ptr`] checked, do not ask for that.
fn commented_depth(source: &[u8], options: *const c_char) -> usize {
    // SAFETY: Prism allocates each of these, or ends the process, and each is
    // freed once, after what points into it. The source and the options are
    // valid for the calls, and the tree until its arena is freed. `visit` is
    // given the `Depth` it expects.
    unsafe {
        let read = pm_options_new();
        pm_options_read(read, options);
        let mut depth = Depth::default();
        if pm_options_attach_comments(read) {
            pm_options_attach_comments_set(read, false);
            let arena = pm_arena_new();
            let parser = pm_parser_new(arena, source.as_ptr(), source.len(), read);
            let parse = || pm_parse(parser);
            let root = byru_ast::stack::with(crate::parsing_stack(source), parse);
            visit(root, (&raw mut depth).cast());
            pm_parser_free(parser);
            pm_arena_free(arena);
        }
        pm_options_free(read);
        depth.most()
    }
}

/// Count `node` and go down it, and have Prism not do so again.
///
/// # Safety
///
/// `node` is one of a live tree, and `data` a [`Depth`] nothing else uses.
unsafe extern "C" fn visit(node: *const Node, data: *mut c_void) -> c_int {
    /// `PM_VISIT_SKIP`.
    const SKIP: c_int = 0;

    // SAFETY: the caller's promise, which holds for each child as well.
    unsafe {
        (*data.cast::<Depth>()).node(|depth| {
            pm_visit_child_nodes(node, visit, std::ptr::from_mut(depth).cast());
        });
    }
    SKIP
}

/// Run `write` on a buffer of Prism's, and copy out what it wrote.
fn with_buffer<T>(write: impl FnOnce(*mut Buffer) -> T) -> (T, Vec<u8>) {
    // SAFETY: `pm_buffer_new` allocates the buffer and `pm_buffer_free`
    // releases it with its storage. `value` is valid for `length` bytes
    // until then, and is copied before it. `write` is one call into Prism's
    // C, which does not unwind.
    unsafe {
        let buffer = pm_buffer_new();
        assert!(!buffer.is_null(), "Prism could not allocate a buffer");
        let answer = write(buffer);
        let length = pm_buffer_length(buffer);
        let value = pm_buffer_value(buffer);
        let bytes = if length == 0 || value.is_null() {
            Vec::new()
        } else {
            std::slice::from_raw_parts(value.cast::<u8>(), length).to_vec()
        };
        pm_buffer_free(buffer);
        (answer, bytes)
    }
}

/// The errors `source` has under `options`, worded as `format` asks; `None`
/// when it has none.
///
/// # Errors
///
/// [`MalformedOptions`] when `options` is not a blob Prism can read.
pub fn errors(
    source: &[u8],
    options: &[u8],
    format: Format,
) -> Result<Option<Errors>, MalformedOptions> {
    let options = options_ptr(options)?;
    let (level, text) = with_buffer(|buffer| {
        on_stack(source, options, || {
            // SAFETY: as in `dump`, and `format` is one of the three values
            // `pm_errors_format_type_t` has.
            unsafe {
                pm_serialize_parse_errors_format(
                    buffer,
                    source.as_ptr(),
                    source.len(),
                    options,
                    format as u32,
                )
            }
        })
    });
    Ok((level >= 0).then_some(Errors { level, text }))
}

/// Whether `source` parses without errors under `options`.
///
/// # Errors
///
/// [`MalformedOptions`] when `options` is not a blob Prism can read.
pub fn success(source: &[u8], options: &[u8]) -> Result<bool, MalformedOptions> {
    let options = options_ptr(options)?;
    Ok(on_stack(source, options, || {
        // SAFETY: `source` is valid for its length for the call, and `options`
        // is null or a blob whose every length `options_ptr` checked.
        unsafe { pm_serialize_parse_success_p(source.as_ptr(), source.len(), options) }
    }))
}

/// Prism's answer for `string` in the encoding named `encoding`, by the
/// syntax of the Ruby `version` names ("" for the newest Prism knows): 1
/// yes, 0 no, -1 an encoding Prism does not know, -2 a version it does not.
#[must_use]
pub fn query(query: Query, string: &[u8], encoding: &CStr, version: &str) -> i32 {
    // `pm_slice_type` in Prism 1.9.0 read the byte at the slice's end,
    // looking for a trailing `!`, `?` or `=`, even when the slice was used
    // up. CRuby's strings always end in a NUL there; Prism is given the
    // same, so the byte past `string` cannot turn "foo" into a method name.
    let mut terminated = Vec::with_capacity(string.len() + 1);
    terminated.extend_from_slice(string);
    terminated.push(0);
    let run = match query {
        Query::Local => pm_string_query_local,
        Query::Constant => pm_string_query_constant,
        Query::MethodName => pm_string_query_method_name,
        Query::Keyword => pm_string_query_keyword,
    };
    let newest = version.is_empty();
    // SAFETY: the source is valid for its length plus the NUL after it,
    // `encoding` is a NUL-terminated name with its length, and the version
    // is null, which Prism reads as its newest, or valid for its length.
    unsafe {
        run(
            terminated.as_ptr(),
            string.len(),
            encoding.as_ptr(),
            encoding.count_bytes(),
            if newest {
                std::ptr::null()
            } else {
                version.as_ptr().cast()
            },
            version.len(),
        )
    }
}

/// The release of the prism gem, `pm_version`.
#[must_use]
pub fn version() -> &'static str {
    // SAFETY: `pm_version` answers a pointer to a static NUL-terminated
    // string.
    unsafe { CStr::from_ptr(pm_version()) }
        .to_str()
        .unwrap_or("")
}

/// The version of Prism's node set and node ids, `pm_ast_version`.
#[must_use]
pub fn ast_version() -> u32 {
    // SAFETY: `pm_ast_version` answers a constant and has no preconditions.
    unsafe { pm_ast_version() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dumps_a_parse_with_the_version_header() {
        let bytes = dump(Dump::Parse, b"1 + 2", b"").unwrap();
        assert_eq!(&bytes[..5], b"PRISM");
        assert_eq!(&bytes[5..8], &[2, 3, 0]);
        assert_eq!(version(), "2.3.0");
        assert_eq!(ast_version(), 18);
    }

    #[test]
    fn reports_success_and_queries() {
        assert_eq!(success(b"def m; end", b""), Ok(true));
        assert_eq!(success(b"def m(", b""), Ok(false));
        assert_eq!(query(Query::Local, b"foo", c"UTF-8", "4.0"), 1);
        assert_eq!(query(Query::Constant, b"foo", c"UTF-8", "4.0"), 0);
        assert_eq!(query(Query::MethodName, b"foo?", c"UTF-8", "4.0"), 1);
        assert_eq!(query(Query::Local, b"foo", c"NOPE", "4.0"), -1);
        assert_eq!(query(Query::Keyword, b"while", c"UTF-8", ""), 1);
        assert_eq!(query(Query::Local, b"foo", c"UTF-8", "2.7"), -2);
    }

    #[test]
    fn formats_the_errors_of_a_source_that_has_them() {
        assert_eq!(errors(b"1", b"", Format::Plain), Ok(None));
        let found = errors(b"1 +", b"", Format::Plain).unwrap().unwrap();
        assert_eq!(found.level, 0);
        assert!(found.text.starts_with(b"UTF-8\0"));
        assert!(!found.text.contains(&0x1b));
        let colored = errors(b"1 +", b"", Format::Color).unwrap().unwrap();
        assert!(colored.text.contains(&0x1b));
    }

    #[test]
    fn a_query_does_not_read_the_byte_after_the_string() {
        // What lies past the slice is a `=`, the end Prism looks for.
        let local = &b"foo="[..3];
        let constant = &b"Foo?"[..3];
        assert_eq!(query(Query::Local, local, c"UTF-8", "4.0"), 1);
        assert_eq!(query(Query::Constant, constant, c"UTF-8", "4.0"), 1);
        assert_eq!(query(Query::MethodName, local, c"UTF-8", "4.0"), 1);
    }

    fn u32(n: u32) -> [u8; 4] {
        n.to_ne_bytes()
    }

    /// The layout `lib/prism/prism.rb` packs: filepath "a.rb", line 3,
    /// encoding "UTF-8", the eight flag bytes, and one scope with the
    /// forwarding byte and two locals, "x" and "yz".
    fn packed() -> Vec<u8> {
        let mut blob = Vec::new();
        blob.extend(u32(4));
        blob.extend(b"a.rb");
        blob.extend(3i32.to_ne_bytes());
        blob.extend(u32(5));
        blob.extend(b"UTF-8");
        blob.extend([0u8; FLAG_BYTES]);
        blob.extend(u32(1));
        blob.extend(u32(2));
        blob.push(0);
        blob.extend(u32(1));
        blob.extend(b"x");
        blob.extend(u32(2));
        blob.extend(b"yz");
        blob
    }

    #[test]
    fn accepts_the_options_the_ruby_half_packs() {
        let blob = packed();
        assert!(options_ptr(&blob).is_ok());
        assert_eq!(success(b"x + yz", &blob), Ok(true));
        assert!(dump(Dump::Parse, b"x + yz", &blob).is_ok());
    }

    /// Prism finds the node a comment goes to by going
    /// down the tree, which is as deep as this source is long.
    #[test]
    fn attaches_comments_to_a_deep_tree() {
        let mut blob = packed();
        let flags = 4 + 4 + 4 + 4 + 5;
        blob[flags + FLAG_BYTES - 1] = 1;
        let source = format!("# a\n1{}", ".a".repeat(400_000));
        assert_eq!(success(source.as_bytes(), &blob), Ok(true));
    }

    #[test]
    fn refuses_options_prism_would_read_past() {
        let blob = packed();
        for cut in 1..blob.len() {
            assert_eq!(options_ptr(&blob[..cut]), Err(MalformedOptions), "{cut}");
        }
        assert_eq!(success(b"1", b"1"), Err(MalformedOptions));
        let mut huge = u32(0x7fff_ffff).to_vec();
        huge.extend([0u8; 16]);
        assert_eq!(dump(Dump::Parse, b"1", &huge), Err(MalformedOptions));
        assert_eq!(dump(Dump::Lex, b"1", b"x"), Err(MalformedOptions));
    }

    #[test]
    fn refuses_options_with_bytes_left_over() {
        let mut blob = packed();
        blob.push(0);
        assert_eq!(options_ptr(&blob), Err(MalformedOptions));
        assert_eq!(success(b"1", &blob), Err(MalformedOptions));
    }
}
