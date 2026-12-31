//! `require`'s search for a plain name, in one step, and the steps it takes
//! around the file it found (#131).
//!
//! `core/load.rb` says what `require` looks for, for every name and every load
//! path there is. Nearly every call has a plain name, `foo/bar` or
//! `/dir/foo/bar.rb`, and a load path of absolute Strings, and for those the
//! whole search is here: `$LOADED_FEATURES` by its index, the files still
//! loading, then the load path and the disk ([`call`]). It declines anything
//! else before it has changed a thing, and `core/load.rb` goes on as if it had
//! not been asked. So do the others: [`take`] before the file runs, [`record`]
//! once it has, [`relative`] for `require_relative`.
//!
//! Nothing is kept here. The lists are the ones `core/load.rb` keeps, handed
//! over at each call, and a call first checks that they are still of
//! `$LOADED_FEATURES` and `$LOAD_PATH` as those are now, and says which is not.
//! What is on disk is looked at each time.
//!
//! Nothing in here calls Ruby, so a program that redefines `File.file?` or
//! `String#+` is not asked, as it is not by CRuby's `load.c`.

use std::os::unix::ffi::{OsStrExt as _, OsStringExt as _};

use super::{
    HeapKind, array_elements_of, array_push, hash, heap_kind, is_string, new_array,
    string_bytes_in, string_calls, symbol,
};
use crate::class::Builtin;
use crate::heap::HandleScope;
use crate::method::FeatureOp;
use crate::require_map::{Probe, Wanted};
use crate::strings::{self, BINARY, US_ASCII};
use crate::value::Value;

/// The extension of a CRuby C extension: `core/load.rb`'s `__dlext__`.
const DLEXT: &[u8] = if cfg!(target_vendor = "apple") {
    b".bundle"
} else {
    b".so"
};

/// `core/load.rb`'s `__loadable_ext__`, and its `__ruby_ext__`, the first.
const LOADABLE: [&[u8]; 3] = [b".rb", b".byru", DLEXT];

/// Its `__so_exts__`.
fn shared_object(ext: &[u8]) -> bool {
    ext == b".so" || ext == b".o" || ext == b".byru" || ext == DLEXT
}

/// What kind of file provides a feature.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Ruby,
    Shared,
    /// One recorded, or still loading, by a name that does not say.
    Unknown,
}

impl Kind {
    fn value(self) -> Value {
        Value::symbol(symbol(match self {
            Kind::Ruby => "r",
            Kind::Shared => "s",
            Kind::Unknown => "u",
        }))
    }
}

/// The feature asked for, a plain name ([`plain`]).
struct Name {
    bytes: Vec<u8>,
    encoding: u8,
    /// Whether it ends in `.rb`.
    ruby: bool,
}

impl Name {
    /// Without its `.rb`.
    fn base(&self) -> &[u8] {
        &self.bytes[..self.bytes.len() - if self.ruby { 3 } else { 0 }]
    }
}

/// The lists `core/load.rb` keeps.
struct Lists {
    index: Value,
    realpaths: Value,
    loaders: Value,
    /// The expanded load path, `None` when `$LOAD_PATH` has changed since.
    load_path: Option<Value>,
    /// Whether it was asked for then: it is expanded when a search first needs
    /// it, and what is on disk at that moment counts.
    wanted: bool,
}

impl Lists {
    fn load_path(&mut self) -> Option<Value> {
        self.wanted |= self.load_path.is_none();
        self.load_path
    }
}

/// A [`FeatureOp`], called by `core/load.rb` alone: its answer, or `false`
/// for what is left to Ruby.
pub(super) fn call(scope: &mut HandleScope<'_>, op: FeatureOp, args: &[Value]) -> Value {
    let mut nested = scope.nested();
    for &arg in args {
        nested.root(arg);
    }
    let answer = match op {
        FeatureOp::Plain => plain_feature(&mut nested, args),
        FeatureOp::Walk => walk_from_ruby(&mut nested, args),
        FeatureOp::Directory => directory(&mut nested, args),
        FeatureOp::Request => request(&mut nested, args),
        FeatureOp::Relative => relative(&mut nested, args),
        FeatureOp::Take => take(&mut nested, args),
        FeatureOp::Record => record(&mut nested, args),
        FeatureOp::Names => {
            return names(&mut nested, args).map_or(Value::NIL, super::bool_value);
        }
    };
    answer.unwrap_or(Value::FALSE)
}

/// `Kernel.__plain_feature__`: `__search_required__(name)`, or without
/// `searching` `__feature_p__` of it, for a plain name.
fn plain_feature(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<Value> {
    let &[
        searching,
        name,
        features,
        known,
        index,
        realpaths,
        loaders,
        given,
        seen,
        expanded,
        odd,
    ] = args
    else {
        return None;
    };
    let current = same_elements(scope, given, seen);
    if (current && odd != Value::NIL) || (!current && !absolute(scope, given)?) {
        return None;
    }
    let (bytes, encoding) = text(scope, name)?;
    let ruby = match extension(bytes) {
        None => false,
        Some(b".rb") => true,
        // Of the others, one `require` does not know is looked for on disk
        // before `$LOADED_FEATURES` is asked.
        Some(_) => return None,
    };
    let name = Name {
        bytes: plain(bytes).then(|| bytes.to_vec())?,
        encoding,
        ruby,
    };
    if !same_elements(scope, features, known) {
        return Some(Value::symbol(symbol("features")));
    }
    let mut lists = Lists {
        index,
        realpaths,
        loaders,
        load_path: current.then_some(expanded),
        wanted: false,
    };
    let answer = search(scope, &name, &mut lists, searching.is_truthy());
    if answer.is_none() && lists.wanted {
        return Some(Value::symbol(symbol("load_path")));
    }
    answer
}

/// Whether every entry of `$LOAD_PATH` is an absolute String, which is
/// expanded once and with nothing the program could see.
fn absolute(scope: &mut HandleScope<'_>, load_path: Value) -> Option<bool> {
    if heap_kind(scope, load_path) != Some(HeapKind::Array) {
        return None;
    }
    let entries = array_elements_of(scope, load_path)?.to_vec();
    Some(
        entries
            .into_iter()
            .all(|entry| text(scope, entry).is_some_and(|(path, _)| path.first() == Some(&b'/'))),
    )
}

fn search(
    scope: &mut HandleScope<'_>,
    name: &Name,
    lists: &mut Lists,
    searching: bool,
) -> Option<Value> {
    let provided = provided(scope, name, lists)?;
    if !searching {
        return Some(match provided {
            Some((kind, loading)) => answer(scope, kind, loading),
            None => Value::NIL,
        });
    }
    let exts: &[&[u8]] = match provided {
        Some((kind, loading)) if name.ruby || kind == Kind::Ruby => {
            return Some(answer(scope, kind, loading));
        }
        _ if name.ruby => &[b""],
        // A name a shared object provides is searched for as Ruby only.
        Some((Kind::Shared, _)) => &LOADABLE[..1],
        _ => &LOADABLE,
    };
    let found = if name.bytes[0] == b'/' {
        exts.iter().enumerate().find_map(|(at, ext)| {
            let path = [&name.bytes[..], ext].concat();
            is_file(name.encoding, &path).then_some((at, path, name.encoding))
        })
    } else {
        let dirs = array_elements_of(scope, lists.load_path()?)?.to_vec();
        walk(scope, &dirs, &name.bytes, name.encoding, exts)?
    };
    let ruby = matches!(found, Some((0, ..)));
    let (path, encoding) = match (found, provided) {
        (Some((_, path, encoding)), provided) if ruby || provided.is_none() => (path, encoding),
        (_, Some((kind, loading))) => return Some(answer(scope, kind, loading)),
        (_, None) => return Some(Value::NIL),
    };
    let path = string_bytes_in(scope, Builtin::String.id(), &path, encoding);
    scope.root(path);
    let loaded = hash::fetch(scope, lists.realpaths, path)?.is_some();
    let kind = if ruby { Kind::Ruby } else { Kind::Shared };
    Some(answer(scope, kind, if loaded { Value::NIL } else { path }))
}

/// `[kind, path]`, whose path is nil for a feature that has loaded.
fn answer(scope: &mut HandleScope<'_>, kind: Kind, path: Value) -> Value {
    scope.root(path);
    new_array(scope, &[kind.value(), path])
}

/// `Kernel.__walk_load_path__(dirs, name, exts)`: `__search__` of a plain
/// relative name.
fn walk_from_ruby(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<Value> {
    let &[dirs, name, exts] = args else {
        return None;
    };
    let dirs = array_elements_of(scope, dirs)?.to_vec();
    let exts = array_elements_of(scope, exts)?.to_vec();
    let (bytes, encoding) = text(scope, name)?;
    if !plain(bytes) || bytes[0] == b'/' {
        return None;
    }
    let name = bytes.to_vec();
    let mut tried = Vec::with_capacity(exts.len());
    for &ext in &exts {
        tried.push(text(scope, ext)?.0.to_vec());
    }
    let tried: Vec<&[u8]> = tried.iter().map(Vec::as_slice).collect();
    let Some((at, path, encoding)) = walk(scope, &dirs, &name, encoding, &tried)? else {
        return Some(Value::NIL);
    };
    let path = string_bytes_in(scope, Builtin::String.id(), &path, encoding);
    scope.root(path);
    Some(new_array(scope, &[exts[at], path]))
}

/// `Kernel.__plain_directory__(entry)`: `__expand_load_path_entry__` of an
/// absolute String that is already normal.
fn directory(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<Value> {
    let &[entry] = args else {
        return None;
    };
    let (path, encoding) = text(scope, entry)?;
    // A path that is not ASCII may have to be converted, for the system or
    // from what it answers.
    if path.first() != Some(&b'/') || !path.is_ascii() || !(path == b"/" || plain(path)) {
        return None;
    }
    let path = path.to_vec();
    let real = match std::fs::canonicalize(std::ffi::OsStr::from_bytes(&path)) {
        Ok(real) => real.into_os_string().into_vec(),
        Err(_) => path,
    };
    real.is_ascii()
        .then(|| string_bytes_in(scope, Builtin::String.id(), &real, encoding))
}

/// `Kernel.__plain_request__?(name)`: a String `File.__path__` answers as it
/// is, and `core/load.rb`'s `__builtin_feature__` not at all.
fn request(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<Value> {
    let &[name] = args else {
        return None;
    };
    let name = String::from_utf8(text(scope, name)?.0.to_vec()).ok()?;
    let stem = name
        .strip_suffix(".so")
        .or_else(|| name.strip_suffix(".rb"))
        .unwrap_or(&name);
    let own = matches!(stem, "rbconfig" | "rbconfig/sizeof" | "io/wait")
        || scope.library(&name).is_some()
        || scope.library(stem).is_some();
    (!own && !name.contains('\0')).then_some(Value::TRUE)
}

/// `Kernel.__plain_relative__(name, file)`: `name` beside the real path of
/// `file`, with its `.` and `..` resolved, for ASCII names and paths.
fn relative(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<Value> {
    let &[name, file] = args else {
        return None;
    };
    let name = text(scope, name)?.0.to_vec();
    let (file, _) = text(scope, file)?;
    if !name.is_ascii() || name.contains(&0) || name.first() == Some(&b'/') {
        return None;
    }
    // An `eval` with no file of its own is beside nothing, which Ruby raises.
    if !file.is_ascii() || file.starts_with(b"(eval at ") {
        return None;
    }
    let real = std::fs::canonicalize(std::ffi::OsStr::from_bytes(file)).ok()?;
    let mut path = real.into_os_string().into_vec();
    if !path.is_ascii() {
        return None;
    }
    // Up to the last separator and without it, so nothing for the root.
    let up = |path: &mut Vec<u8>| path.truncate(path.iter().rposition(|&b| b == b'/').unwrap_or(0));
    up(&mut path);
    for part in name.split(|&b| b == b'/') {
        match part {
            b"" | b"." => {}
            b".." => up(&mut path),
            part => {
                path.push(b'/');
                path.extend_from_slice(part);
            }
        }
    }
    if path.is_empty() {
        path.push(b'/');
    }
    Some(string_bytes_in(
        scope,
        Builtin::String.id(),
        &path,
        strings::UTF_8,
    ))
}

/// `Kernel.__take_file__`: what `require` does between finding a file and
/// running it, for an absolute ASCII path whose realpath is ASCII too.
fn take(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<Value> {
    let &[path, thread, features, known, realpaths, others, loaders] = args else {
        return None;
    };
    if !same_elements(scope, features, known) {
        return None;
    }
    let bytes = text(scope, path)?.0.to_vec();
    if bytes.first() != Some(&b'/') || !bytes.is_ascii() {
        return None;
    }
    let real = match hash::fetch(scope, realpaths, path)? {
        Some(real) => real,
        None => match std::fs::canonicalize(std::ffi::OsStr::from_bytes(&bytes)) {
            Ok(real) => {
                let real = real.into_os_string().into_vec();
                if !real.is_ascii() {
                    return None;
                }
                if real == bytes {
                    path
                } else {
                    let id = Builtin::String.id();
                    string_bytes_in(scope, id, &real, strings::UTF_8)
                }
            }
            Err(_) => path,
        },
    };
    let held = scope.root(real);
    if hash::fetch(scope, others, real)?.is_some() {
        return Some(Value::NIL);
    }
    // An entry of the list that is its own realpath.
    if let Some(entry) = hash::fetch(scope, realpaths, real)?
        && same_text(scope, entry, real)?
    {
        return Some(Value::NIL);
    }
    let last = &bytes[bytes
        .iter()
        .rposition(|&b| b == b'/')
        .map_or(0, |at| at + 1)..];
    let key = &last[..last.iter().rposition(|&b| b == b'.').unwrap_or(last.len())];
    let key = string_bytes_in(scope, Builtin::String.id(), key, BINARY);
    scope.root(key);
    let real = scope.get(held);
    let answer = new_array(scope, &[real, key]);
    scope.root(answer);
    // Last, so that all before it can still be left to Ruby.
    hash::add(scope, loaders, path, thread)?;
    Some(answer)
}

/// `Kernel.__names_file__?`: one entry of `core/load.rb`'s
/// `__autoloads_naming__`, for a plain name that says Ruby or nothing.
fn names(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<bool> {
    let &[name, path, load_path] = args else {
        return None;
    };
    let (bytes, encoding) = text(scope, name)?;
    let ruby = match extension(bytes) {
        None => false,
        Some(b".rb") => true,
        Some(_) => return None,
    };
    let name = Name {
        bytes: plain(bytes).then(|| bytes.to_vec())?,
        encoding,
        ruby,
    };
    if name.bytes[0] != b'/' {
        return Some(under_load_path(scope, path, &name, load_path)?.is_some());
    }
    let (path, encoding) = text(scope, path)?;
    let dot = dot_of(path)?;
    if ruby && &path[dot..] != b".rb" {
        return Some(false);
    }
    equal((&path[..dot], encoding), (name.base(), name.encoding))
}

/// `Kernel.__record_file__`: `core/load.rb`'s `__provide_feature__` with the
/// lists up to date.
fn record(scope: &mut HandleScope<'_>, args: &[Value]) -> Option<Value> {
    let &[path, real, key, features, known, index, realpaths, others] = args else {
        return None;
    };
    if scope.is_frozen_or_chilled_of(features)
        || !same_elements(scope, features, known)
        || !is_string(scope, path)
    {
        return None;
    }
    // Everything that can be left to Ruby is asked before anything changes.
    let own = same_text(scope, real, path)?;
    let listed = hash::fetch(scope, realpaths, path)?.is_some();
    let under = hash::fetch(scope, index, key)?;
    let apart = !own && hash::fetch(scope, others, real)?.is_none();
    if listed {
        return None;
    }
    for held in [path, real, key] {
        let held = scope.root(held);
        scope.freeze(held);
    }
    match under {
        None => hash::add(scope, index, key, path)?,
        Some(under) if is_string(scope, under) => {
            let both = new_array(scope, &[under, path]);
            scope.root(both);
            hash::replace(scope, index, key, both)?;
        }
        Some(under) => push(scope, under, path),
    }
    hash::add(scope, realpaths, path, if own { path } else { real })?;
    if apart {
        hash::add(scope, others, real, Value::TRUE)?;
    }
    push(scope, known, path);
    push(scope, features, path);
    Some(Value::TRUE)
}

/// [`equal`] of two Strings.
fn same_text(scope: &mut HandleScope<'_>, one: Value, other: Value) -> Option<bool> {
    let (bytes, encoding) = text(scope, one)?;
    let bytes = bytes.to_vec();
    equal((&bytes, encoding), text(scope, other)?)
}

fn push(scope: &mut HandleScope<'_>, array: Value, value: Value) {
    let array = scope.root(array);
    array_push(scope, array, value);
}

/// Whether two Arrays hold the very same objects.
fn same_elements(scope: &mut HandleScope<'_>, one: Value, other: Value) -> bool {
    // By `heap_kind`: `$LOAD_PATH` has a singleton class.
    if heap_kind(scope, one) != Some(HeapKind::Array)
        || heap_kind(scope, other) != Some(HeapKind::Array)
    {
        return false;
    }
    let (one, other) = (
        array_elements_of(scope, one),
        array_elements_of(scope, other),
    );
    let (Some(one), Some(other)) = (one, other) else {
        return one == other;
    };
    // Every `require` compares all of `$LOADED_FEATURES`, and nearly always
    // finds it the same: a run at a time with no way out part-way, which
    // compiles to compares of several elements at once.
    one.len() == other.len()
        && one.chunks(32).zip(other.chunks(32)).all(|(one, other)| {
            let pairs = one.iter().zip(other);
            pairs.fold(true, |same, (one, other)| same & (one == other))
        })
}

/// The bytes and the encoding of a String a path can be.
fn text<'s>(scope: &'s mut HandleScope<'_>, value: Value) -> Option<(&'s [u8], u8)> {
    // A String itself, as nearly every one is, by its header alone.
    if !string_calls::is_plain(scope, value) && !is_string(scope, value) {
        return None;
    }
    strings::content_of(scope, value).filter(|&(_, encoding)| strings::ascii_compatible(encoding))
}

/// Whether two Strings of these bytes are equal, `None` when their encodings
/// decide it.
fn equal(one: (&[u8], u8), other: (&[u8], u8)) -> Option<bool> {
    if one.0 != other.0 {
        return Some(false);
    }
    (one.1 == other.1 || one.0.is_ascii()).then_some(true)
}

/// Whether `File.expand_path` has nothing to do to `name` but put a directory
/// in front of it if it is relative, and it has no NUL, which the look on disk
/// refuses. A relative one that starts with a `.` is left to Ruby too.
fn plain(name: &[u8]) -> bool {
    let parts = name.strip_prefix(b"/").unwrap_or(name);
    !matches!(name.first(), None | Some(b'.' | b'~'))
        && !name.contains(&0)
        && !parts
            .split(|&b| b == b'/')
            .any(|part| matches!(part, b"" | b"." | b".."))
}

/// Where the extension of `path` starts, at its last `.` unless a separator
/// follows it.
fn dot_of(path: &[u8]) -> Option<usize> {
    let at = path.iter().rposition(|&b| b == b'.' || b == b'/')?;
    (path[at] == b'.').then_some(at)
}

fn extension(path: &[u8]) -> Option<&[u8]> {
    dot_of(path).map(|dot| &path[dot..])
}

/// CRuby's `rb_feature_p`, `core/load.rb`'s `__feature_p__` of a name that is
/// not expanded: what provides `name`, and the path of the file if it is still
/// loading, or nil.
fn provided(
    scope: &mut HandleScope<'_>,
    name: &Name,
    lists: &mut Lists,
) -> Option<Option<(Kind, Value)>> {
    let slash = name.bytes.iter().rposition(|&b| b == b'/');
    let last = &name.bytes[slash.map_or(0, |at| at + 1)..];
    let mut listed = named(scope, lists.index, last, name)?;
    if let Some(dot) = last.iter().rposition(|&b| b == b'.') {
        let whole = named(scope, lists.index, &last[..dot], name)?;
        if !whole.is_empty() {
            // Which comes first in `$LOADED_FEATURES` is Ruby's to tell.
            if !listed.is_empty() {
                return None;
            }
            listed = whole;
        }
    }
    if !name.ruby && listed.len() > 1 {
        let mut ordered = Vec::with_capacity(listed.len());
        for ruby in [true, false] {
            for &entry in &listed {
                if (extension(text(scope, entry)?.0) == Some(b".rb")) == ruby {
                    ordered.push(entry);
                }
            }
        }
        listed = ordered;
    }
    let mut expanded = false;
    let len = name.base().len();
    for &entry in &listed {
        let mut from = 0;
        if !begins_with(scope, entry, name)? {
            if expanded {
                continue;
            }
            let Some(at) = under_load_path(scope, entry, name, lists.load_path()?)? else {
                continue;
            };
            // After one entry matches through the load path, only the name as
            // given does: CRuby's "distractor" rule.
            expanded = true;
            from = at;
        }
        match &text(scope, entry)?.0[from + len..] {
            b"" if name.ruby => {}
            b"" => return Some(Some((Kind::Unknown, Value::NIL))),
            b".rb" => return Some(Some((Kind::Ruby, Value::NIL))),
            rest if !name.ruby && shared_object(rest) => {
                return Some(Some((Kind::Shared, Value::NIL)));
            }
            _ => {}
        }
    }
    loading(scope, name, lists, expanded)
}

/// `core/load.rb`'s `__loading_p__`: whether a file part-way through loading
/// will provide `name`.
fn loading(
    scope: &mut HandleScope<'_>,
    name: &Name,
    lists: &mut Lists,
    expanded: bool,
) -> Option<Option<(Kind, Value)>> {
    if lists.loaders == Value::NIL {
        return Some(None);
    }
    let paths = hash::keys(scope, lists.loaders)?;
    let kind = if name.ruby { Kind::Ruby } else { Kind::Unknown };
    if !expanded && !paths.is_empty() {
        let load_path = lists.load_path()?;
        for &path in &paths {
            if under_load_path(scope, path, name, load_path)?.is_some() {
                return Some(Some((kind, path)));
            }
        }
    }
    let ways: &[(&[u8], Kind)] = &[
        (b"", kind),
        (LOADABLE[0], Kind::Ruby),
        (LOADABLE[1], Kind::Shared),
        (LOADABLE[2], Kind::Shared),
    ];
    // The first way that any of them is, so each path is read once.
    let mut first = if name.ruby { 1 } else { ways.len() };
    let mut found = None;
    for &path in &paths {
        let (held, encoding) = text(scope, path)?;
        let Some(ext) = held.strip_prefix(&name.bytes[..]) else {
            continue;
        };
        if let Some(way) = ways[..first].iter().position(|way| way.0 == ext) {
            let stem = &held[..name.bytes.len()];
            equal((&name.bytes, name.encoding), (stem, encoding))?;
            (first, found) = (way, Some((ways[way].1, path)));
        }
    }
    Some(found)
}

/// `core/load.rb`'s `__candidates__`: the entries the index has under `key`
/// that CRuby's would list under `name`.
fn named(scope: &mut HandleScope<'_>, index: Value, key: &[u8], name: &Name) -> Option<Vec<Value>> {
    let key = string_bytes_in(scope, Builtin::String.id(), key, BINARY);
    scope.root(key);
    let Some(under) = hash::fetch(scope, index, key)? else {
        return Some(Vec::new());
    };
    let mut entries = if is_string(scope, under) {
        vec![under]
    } else {
        array_elements_of(scope, under)?.to_vec()
    };
    let mut unclear = false;
    entries.retain(|&entry| {
        let listed = is_listed(scope, entry, name);
        unclear |= listed.is_none();
        listed == Some(true)
    });
    (!unclear).then_some(entries)
}

/// `core/load.rb`'s `__feature_candidate__`: whether `entry` is `name`, or
/// ends in it after a separator, with or without its extension.
fn is_listed(scope: &mut HandleScope<'_>, entry: Value, name: &Name) -> Option<bool> {
    let (entry, encoding) = text(scope, entry)?;
    let ends = |entry: &[u8]| {
        let Some(at) = entry.len().checked_sub(name.bytes.len()) else {
            return Some(false);
        };
        if at > 0 && entry[at - 1] != b'/' {
            return Some(false);
        }
        equal((&entry[at..], encoding), (&name.bytes, name.encoding))
    };
    if ends(entry)? {
        return Some(true);
    }
    match dot_of(entry) {
        Some(dot) if dot > 0 => ends(&entry[..dot]),
        _ => Some(false),
    }
}

/// Whether `entry` begins with `name`, its `.rb` aside.
fn begins_with(scope: &mut HandleScope<'_>, entry: Value, name: &Name) -> Option<bool> {
    let (entry, encoding) = text(scope, entry)?;
    let base = name.base();
    match entry.get(..base.len()) {
        Some(start) => equal((start, encoding), (base, name.encoding)),
        None => Some(false),
    }
}

/// CRuby's `loaded_feature_path`, `core/load.rb`'s `__loaded_feature_path__`:
/// where `name` starts in `path`, when that is "load path entry/name.ext" with
/// an extension the name allows.
fn under_load_path(
    scope: &mut HandleScope<'_>,
    path: Value,
    name: &Name,
    load_path: Value,
) -> Option<Option<usize>> {
    let base = name.base();
    let len = base.len();
    let (dir, encoding) = {
        let (path, encoding) = text(scope, path)?;
        let is_base = |at: usize| equal((&path[at..at + len], encoding), (base, name.encoding));
        let Some(end) = path.len().checked_sub(len).filter(|&at| at > 0) else {
            return Some(None);
        };
        let at = if name.bytes.contains(&b'.') && is_base(end)? {
            end
        } else {
            let Some(at) = dot_of(path).and_then(|dot| dot.checked_sub(len)) else {
                return Some(None);
            };
            if !is_base(at)? {
                return Some(None);
            }
            at
        };
        // No entry of an expanded load path is empty.
        if at < 2 || path[at - 1] != b'/' || (name.ruby && &path[at + len..] != b".rb") {
            return Some(None);
        }
        (path[..at - 1].to_vec(), encoding)
    };
    let mut at = 0;
    while let Some(&entry) = array_elements_of(scope, load_path)?.get(at) {
        if equal(text(scope, entry)?, (&dir, encoding))? {
            return Some(Some(dir.len() + 1));
        }
        at += 1;
    }
    Some(None)
}

/// CRuby's `rb_find_file_ext`: the first file that is `name` with one of
/// `exts` in one of `dirs`, each extension across all of them before the next,
/// as the extension's place, the path and its encoding. `None` when the
/// encodings of a directory and the name are not simply put together.
fn walk(
    scope: &mut HandleScope<'_>,
    dirs: &[Value],
    name: &[u8],
    encoding: u8,
    exts: &[&[u8]],
) -> Option<Option<(usize, Vec<u8>, u8)>> {
    let ascii = name.is_ascii();
    let mut path = Vec::new();
    for (which, ext) in exts.iter().enumerate() {
        let file = [b"/", name, ext].concat();
        let wanted = Wanted::new(&file[1..]);
        for &dir in dirs {
            path.clear();
            let (bytes, own) = text(scope, dir)?;
            path.extend_from_slice(bytes);
            // `fs_enc_check` of the two.
            let encoding = match own {
                own if own == encoding => encoding,
                _ if !ascii => return None,
                US_ASCII => encoding,
                own => own,
            };
            let size = path.len();
            // The root is the one entry that ends in a separator.
            path.extend_from_slice(&file[usize::from(path == b"/")..]);
            // The require map (#66) answers for the directories it lists.
            let probe = match scope.require_map_mut().zip(wanted.as_ref()) {
                Some((map, wanted)) => map.probe_path(&path, size, wanted),
                None => Probe::Unknown,
            };
            let there = match probe {
                Probe::Present => true,
                Probe::Absent => false,
                Probe::Unknown => is_file(encoding, &path),
            };
            if there {
                return Some(Some((which, path, encoding)));
            }
        }
    }
    Some(None)
}

/// `File.file?` of a path.
fn is_file(encoding: u8, path: &[u8]) -> bool {
    // As `path_arg` hands one over.
    #[cfg(target_vendor = "apple")]
    let path = &crate::transcode::ospath(encoding, path.to_vec())[..];
    #[cfg(not(target_vendor = "apple"))]
    let _ = encoding;
    std::fs::metadata(std::ffi::OsStr::from_bytes(path)).is_ok_and(|file| file.is_file())
}
