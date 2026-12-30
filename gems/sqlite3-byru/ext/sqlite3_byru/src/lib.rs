//! The native half of the sqlite3-byru gem: SQLite's C API as singleton
//! methods of `SQLite3::Byru`, one SQLite call each, answering what SQLite
//! answers. Everything the sqlite3 gem's C extension decides on top of
//! those calls — which exception a result code raises, what a row is, how a
//! Ruby value binds — is Ruby, in `lib/sqlite3/sqlite3_native.rb`.
//!
//! A connection and a statement are boxes the Ruby side holds by an Integer
//! handle, the box's address: [`Db`] around a `sqlite3*`, [`Stmt`] around a
//! `sqlite3_stmt*`. `*_new` makes one, `*_free` (from the holder's
//! finalizer) frees it. A call that can fail answers SQLite's result code;
//! the message is the connection's `errmsg`, read next.
//!
//! A busy handler written in Ruby is SQLite asking for Ruby in the middle of
//! a call, and `byru-ext` cannot call a method, nor could an exception
//! unwind through SQLite's C frames. So while a connection has one, a call
//! that can reach it runs on a stack of its own ([`run`], a `corosensei`
//! coroutine on the same OS thread, as `Byru::FFI` runs C that calls a
//! closure). When SQLite calls the handler, [`busy`] suspends that stack and
//! the method answers [`WAITING`]; Ruby calls the handler, an ordinary send,
//! and `stmt_resume` switches back with its answer, so SQLite goes on from
//! where it asked. A call is always run to its end, never unwound: when the
//! handler left by an exception, `throw` or `break`, `stmt_give_up` answers
//! SQLite "stop waiting" until the call returns.
//!
//! Between a call's suspension and its end the connection is as SQLite left
//! it, its mutex held by the OS thread the call runs on. That thread may use
//! the connection, as in a handler on CRuby; another is refused
//! (`SQLite3::BusyException`) where it would wait for the mutex holding the
//! Ractor's lock, and so for ever. A waiting statement is refused to
//! everyone, and closing the connection waits for the call's end ([`Link`]).
//!
//! ponytail: a handle is an address, so a forged or freed one passed back
//! is undefined behavior, which a tag in each box only catches when the
//! address still holds a box. Only `sqlite3_native.rb` passes them, from
//! instance variables a finalizer frees after. Upgrade: an object with
//! native data and a free function in `byru-ext`, as CRuby's typed data.

use std::cell::{Cell, RefCell};
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::mem::ManuallyDrop;
use std::rc::Rc;
use std::thread::ThreadId;

use byru_ext::{Context, Error, Result, Value};
use corosensei::stack::DefaultStack;
use corosensei::{Coroutine, CoroutineResult, Yielder};
use libsqlite3_sys as ffi;

byru_ext::extension!(init);

// Two functions the amalgamation exports that libsqlite3-sys's bundled
// bindings leave out.
unsafe extern "C" {
    fn sqlite3_close_v2(db: *mut ffi::sqlite3) -> c_int;
    fn sqlite3_bind_text16(
        stmt: *mut ffi::sqlite3_stmt,
        index: c_int,
        data: *const c_void,
        len: c_int,
        destructor: ffi::sqlite3_destructor_type,
    ) -> c_int;
}

/// What a [`Db`] box starts with, so that a statement's handle passed as a
/// connection's is refused.
const DB_TAG: u64 = 0x5350_494e_454c_4442;
/// What a [`Stmt`] box starts with.
const STMT_TAG: u64 = 0x5350_494e_454c_5354;

/// What a method that ran a SQLite call answers when the call waits for the
/// Ruby busy handler: no result code is negative.
const WAITING: i64 = -1;

/// The size of a call's own stack: what a thread gets by default on Linux.
/// Mapped lazily, so the untouched part costs nothing.
const STACK_SIZE: usize = 8 << 20;

/// A connection: null before `db_open` and after `db_close`.
struct Db {
    tag: u64,
    raw: *mut ffi::sqlite3,
    link: Rc<Link>,
}

/// A statement: null before `stmt_prepare`, after `stmt_finalize`, and for
/// SQL with no statement in it.
struct Stmt {
    tag: u64,
    raw: *mut ffi::sqlite3_stmt,
    /// The byte offset in the prepared SQL where the first statement ended.
    tail: usize,
    /// The message of `db_load_extension`, whose error SQLite does not leave
    /// in `errmsg`.
    message: Option<Vec<u8>>,
    /// The connection it was prepared on, which it outlives.
    link: Rc<Link>,
    /// Its SQLite call that waits for the busy handler.
    waiting: Option<Waiting>,
}

/// What a connection and its statements share: what SQLite's busy handler
/// is handed, so it lives as long as any of them.
struct Link {
    /// Whether the connection is open: its statements may still be used once
    /// it is closed, but its handler is not called again.
    open: Cell<bool>,
    /// Whether SQLite's one busy handler slot holds [`busy`]. A `PRAGMA
    /// busy_timeout` takes the slot without this knowing, which costs a call
    /// a stack it does not need and nothing else.
    handler: Cell<bool>,
    /// The call SQLite is running on a stack of its own, null outside one.
    running: Cell<*const Running>,
    /// Where each call waiting for the handler runs.
    waiting: RefCell<Vec<Place>>,
    /// A connection closed while calls waited, for the last to close.
    closing: Cell<*mut ffi::sqlite3>,
    /// Statements closed or freed while a call of another thread waited, for
    /// the last to finalize: the collector frees on whichever thread it runs.
    orphans: RefCell<Vec<*mut ffi::sqlite3_stmt>>,
    /// The stack of the last call to end, for the next.
    spare: RefCell<Option<DefaultStack>>,
}

/// An OS thread of a process: who holds SQLite's mutex while a call waits.
/// In a child `fork` made meanwhile nobody can give it back, the thread that
/// forked included, whose id the mutex knows it by has changed.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Place {
    process: u32,
    thread: ThreadId,
}

impl Place {
    fn current() -> Place {
        Place {
            process: std::process::id(),
            thread: std::thread::current().id(),
        }
    }
}

/// Ruby's answer to a waiting call.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Answer {
    Again,
    Stop,
    /// The handler did not answer and is not to be called again in this call.
    GiveUp,
}

type Call = Coroutine<Answer, c_int, Done, DefaultStack>;

/// A call on its own stack, from its start to its end; on that stack.
struct Running {
    yielder: *const Yielder<Answer, c_int>,
    given_up: Cell<bool>,
}

/// A call suspended in [`busy`].
struct Waiting {
    /// Never dropped while suspended, which would unwind SQLite's frames.
    call: ManuallyDrop<Call>,
    /// What SQLite handed the handler: how often it was called for this lock.
    count: c_int,
    place: Place,
    /// Whether Ruby has read `count`, and so may be in the handler.
    asked: bool,
}

/// What a SQLite call left: its result code, and what is its statement's to
/// keep.
struct Done {
    rc: c_int,
    made: Made,
}

enum Made {
    Nothing,
    /// `sqlite3_prepare_v2`'s statement and tail.
    Statement(*mut ffi::sqlite3_stmt, usize),
    /// `sqlite3_load_extension`'s message.
    Message(Option<Vec<u8>>),
}

impl From<c_int> for Done {
    fn from(rc: c_int) -> Done {
        Done {
            rc,
            made: Made::Nothing,
        }
    }
}

impl Link {
    fn new() -> Rc<Link> {
        Rc::new(Link {
            open: Cell::new(false),
            handler: Cell::new(false),
            running: Cell::new(std::ptr::null()),
            waiting: RefCell::new(Vec::new()),
            closing: Cell::new(std::ptr::null_mut()),
            orphans: RefCell::new(Vec::new()),
            spare: RefCell::new(None),
        })
    }

    /// Refuse a use of the connection that could not work: while a call of
    /// another OS thread, which holds SQLite's mutex, waits for the busy
    /// handler.
    fn usable(&self) -> Result<()> {
        if self.waits_elsewhere() {
            return Err(Error::new(
                "SQLite3::BusyException",
                "the connection is waiting in its busy handler on another thread",
            ));
        }
        Ok(())
    }

    /// Whether a call of another OS thread waits, and has SQLite's mutex.
    fn waits_elsewhere(&self) -> bool {
        let waiting = self.waiting.borrow();
        !waiting.is_empty() && {
            let current = Place::current();
            waiting.iter().any(|&place| place != current)
        }
    }

    /// Finalize and close what was let go of while calls waited, once none
    /// does.
    fn finish_close(&self) {
        if self.waiting.borrow().is_empty() {
            for raw in self.orphans.take() {
                // SAFETY: a statement [`orphan`] took, finalized once.
                unsafe { ffi::sqlite3_finalize(raw) };
            }
            let raw = self.closing.replace(std::ptr::null_mut());
            if !raw.is_null() {
                // SAFETY: a connection `close` took, which nothing else will
                // close.
                unsafe { sqlite3_close_v2(raw) };
            }
        }
    }
}

/// SQLite's busy handler while the connection has one in Ruby: suspend the
/// call until Ruby has run it. Zero, stop waiting, where Ruby cannot: in a
/// call not on a stack of its own (a finalizer's), once the connection is
/// closed, and once the call is given up.
unsafe extern "C" fn busy(link: *mut c_void, count: c_int) -> c_int {
    // SAFETY: the connection's `Link`, alive as long as it is; `running` is
    // the call this runs in, on its own stack.
    unsafe {
        let link = &*link.cast::<Link>();
        let running = link.running.get();
        if running.is_null() || !link.open.get() || (*running).given_up.get() {
            return 0;
        }
        link.running.set(std::ptr::null());
        let answer = (*(*running).yielder).suspend(count);
        link.running.set(running);
        if answer == Answer::GiveUp {
            (*running).given_up.set(true);
        }
        c_int::from(answer == Answer::Again && link.open.get())
    }
}

/// Run `call`, a SQLite call for `stmt` on its connection: its result code,
/// or [`WAITING`] when the Ruby busy handler is to be called.
fn run(stmt: &mut Stmt, call: impl FnOnce() -> Done + 'static) -> Result<i64> {
    let link = &stmt.link;
    if !link.handler.get() || !link.open.get() {
        let done = call();
        return Ok(finished(stmt, done));
    }
    let stack = match link.spare.take() {
        Some(stack) => stack,
        None => DefaultStack::new(STACK_SIZE).map_err(|error| {
            Error::new(
                "NoMemoryError",
                format!("no stack for a SQLite call: {error}"),
            )
        })?,
    };
    let shared = Rc::as_ptr(link);
    let call = Call::with_stack(stack, move |yielder: &Yielder<Answer, c_int>, _| {
        // SAFETY: `stmt` holds its link until the call has ended.
        let link = unsafe { &*shared };
        let running = Running {
            yielder,
            given_up: Cell::new(false),
        };
        link.running.set(&raw const running);
        let done = call();
        link.running.set(std::ptr::null());
        done
    });
    Ok(drive(stmt, ManuallyDrop::new(call), Answer::Again))
}

/// Run `stmt`'s `call` on until it ends or waits again.
fn drive(stmt: &mut Stmt, mut call: ManuallyDrop<Call>, answer: Answer) -> i64 {
    match call.resume(answer) {
        CoroutineResult::Yield(count) => {
            let place = Place::current();
            stmt.link.waiting.borrow_mut().push(place);
            stmt.waiting = Some(Waiting {
                call,
                count,
                place,
                asked: false,
            });
            WAITING
        }
        CoroutineResult::Return(done) => {
            let stack = ManuallyDrop::into_inner(call).into_stack();
            stmt.link.spare.replace(Some(stack));
            let rc = finished(stmt, done);
            stmt.link.finish_close();
            rc
        }
    }
}

/// Keep what a call left in `stmt`; its result code.
fn finished(stmt: &mut Stmt, done: Done) -> i64 {
    match done.made {
        Made::Nothing => {}
        Made::Statement(raw, tail) => {
            stmt.raw = raw;
            stmt.tail = tail;
        }
        Made::Message(message) => stmt.message = message,
    }
    i64::from(done.rc)
}

/// Hand `answer` to `stmt`'s waiting call and run it on. In a child forked
/// from inside the handler it never runs again ([`Place`]): its stack is
/// left as it is, the statement is closed and it answers `SQLITE_BUSY`.
fn resume(stmt: &mut Stmt, answer: Answer) -> Result<i64> {
    let current = Place::current();
    let Some(waiting) = stmt
        .waiting
        .take_if(|waiting| waiting.place.thread == current.thread)
    else {
        return Err(Error::new(
            "SQLite3::Exception",
            "no SQLite call of this thread is waiting for a busy handler",
        ));
    };
    if waiting.place != current {
        stmt.raw = std::ptr::null_mut();
        // The stack that stays has the link's address.
        std::mem::forget(Rc::clone(&stmt.link));
        return Ok(i64::from(ffi::SQLITE_BUSY));
    }
    {
        let mut places = stmt.link.waiting.borrow_mut();
        if let Some(index) = places.iter().position(|&place| place == current) {
            places.swap_remove(index);
        }
    }
    Ok(drive(stmt, waiting.call, answer))
}

/// One method of `SQLite3::Byru`: `$cx`, and the arguments as `$args`.
macro_rules! methods {
    ($($(#[$meta:meta])* fn $name:ident($cx:ident, $args:ident) $body:block)*) => {
        $(
            $(#[$meta])*
            fn $name<'cx>(
                $cx: &mut Context<'cx>,
                _self: Value<'cx>,
                $args: &[Value<'cx>],
            ) -> Result<Value<'cx>> $body
        )*
    };
}

fn init(cx: &mut Context<'_>) -> Result<()> {
    // SAFETY: called once, as a program's first use of SQLite is.
    unsafe { ffi::sqlite3_initialize() };
    let sqlite3 = cx.define_module("SQLite3")?;
    let byru = cx.define_module_under(sqlite3, "Byru")?;
    let table: &[(&str, i32, byru_ext::Method)] = &[
        ("libversion", 0, libversion),
        ("libversion_number", 0, libversion_number),
        ("threadsafe", 0, threadsafe),
        ("status", 2, status),
        ("complete", 1, complete),
        ("errstr", 1, errstr),
        ("db_new", 0, db_new),
        ("db_free", 1, db_free),
        ("db_open", 4, db_open),
        ("db_close", 1, db_close),
        ("db_discard", 1, db_discard),
        ("db_open?", 1, db_is_open),
        ("db_errcode", 1, db_errcode),
        ("db_errmsg", 1, db_errmsg),
        ("db_error_offset", 1, db_error_offset),
        ("db_changes", 1, db_changes),
        ("db_total_changes", 1, db_total_changes),
        ("db_last_insert_rowid", 1, db_last_insert_rowid),
        ("db_autocommit", 1, db_autocommit),
        ("db_busy_timeout", 2, db_busy_timeout),
        ("db_busy_handler", 2, db_busy_handler),
        ("db_extended_result_codes", 2, db_extended_result_codes),
        ("db_interrupt", 1, db_interrupt),
        ("db_filename", 2, db_filename),
        ("db_disable_dqs", 1, db_disable_dqs),
        ("db_enable_load_extension", 2, db_enable_load_extension),
        ("db_load_extension", 3, db_load_extension),
        ("stmt_new", 0, stmt_new),
        ("stmt_free", 1, stmt_free),
        ("stmt_prepare", 3, stmt_prepare),
        ("stmt_tail", 1, stmt_tail),
        ("stmt_finalize", 1, stmt_finalize),
        ("stmt_open?", 1, stmt_is_open),
        ("stmt_step", 1, stmt_step),
        ("stmt_waits", 1, stmt_waits),
        ("stmt_resume", 2, stmt_resume),
        ("stmt_give_up", 2, stmt_give_up),
        ("stmt_message", 1, stmt_message),
        ("stmt_reset", 1, stmt_reset),
        ("stmt_clear_bindings", 1, stmt_clear_bindings),
        ("stmt_busy", 1, stmt_busy),
        ("stmt_errmsg", 1, stmt_errmsg),
        ("stmt_column_count", 1, stmt_column_count),
        ("stmt_column_type", 2, stmt_column_type),
        ("stmt_column_int64", 2, stmt_column_int64),
        ("stmt_column_double", 2, stmt_column_double),
        ("stmt_column_text", 2, stmt_column_text),
        ("stmt_column_blob", 2, stmt_column_blob),
        ("stmt_column_name", 2, stmt_column_name),
        ("stmt_column_decltype", 2, stmt_column_decltype),
        ("stmt_column_database_name", 2, stmt_column_database_name),
        ("stmt_bind_parameter_count", 1, stmt_bind_parameter_count),
        ("stmt_bind_parameter_index", 2, stmt_bind_parameter_index),
        ("stmt_bind_parameter_name", 2, stmt_bind_parameter_name),
        ("stmt_bind_null", 2, stmt_bind_null),
        ("stmt_bind_int64", 3, stmt_bind_int64),
        ("stmt_bind_double", 3, stmt_bind_double),
        ("stmt_bind_text", 3, stmt_bind_text),
        ("stmt_bind_text16", 3, stmt_bind_text16),
        ("stmt_bind_blob", 3, stmt_bind_blob),
        ("stmt_sql", 1, stmt_sql),
        ("stmt_expanded_sql", 1, stmt_expanded_sql),
        ("stmt_status", 3, stmt_status),
    ];
    for &(name, arity, method) in table {
        cx.define_singleton_method(byru, name, arity, method)?;
    }
    Ok(())
}

/// The box `value`, a handle `db_new` answered.
fn db<'cx, 'a>(cx: &mut Context<'cx>, value: Value<'cx>) -> Result<&'a mut Db> {
    let address = cx.to_i64(value)?;
    let db = usize::try_from(address).unwrap_or(0) as *mut Db;
    // SAFETY: the handle is the address of a live box (the module notes);
    // its tag says it is a connection's.
    if db.is_null() || unsafe { (*db).tag } != DB_TAG {
        return Err(Error::new("ArgumentError", "not a database handle"));
    }
    // SAFETY: as above, and the Ruby side uses a box from one call at a time.
    Ok(unsafe { &mut *db })
}

/// The box `value`, a handle `stmt_new` answered.
fn stmt<'cx, 'a>(cx: &mut Context<'cx>, value: Value<'cx>) -> Result<&'a mut Stmt> {
    let address = cx.to_i64(value)?;
    let stmt = usize::try_from(address).unwrap_or(0) as *mut Stmt;
    // SAFETY: as for `db`.
    if stmt.is_null() || unsafe { (*stmt).tag } != STMT_TAG {
        return Err(Error::new("ArgumentError", "not a statement handle"));
    }
    // SAFETY: as for `db`.
    Ok(unsafe { &mut *stmt })
}

/// `value`, a `String`, as a C string: an `ArgumentError` for one with a NUL
/// in it, as `StringValueCStr` raises.
fn c_string<'cx>(cx: &mut Context<'cx>, value: Value<'cx>) -> Result<CString> {
    CString::new(cx.to_bytes(value)?)
        .map_err(|_| Error::new("ArgumentError", "string contains null byte"))
}

/// `value` as a C `int`.
fn c_int_of<'cx>(cx: &mut Context<'cx>, value: Value<'cx>) -> Result<c_int> {
    let n = cx.to_i64(value)?;
    c_int::try_from(n).map_err(|_| Error::new("RangeError", format!("integer {n} too big for int")))
}

/// A NUL-terminated C string SQLite answered, as a `String`, or nil for
/// none.
fn c_str_or_nil<'cx>(cx: &mut Context<'cx>, text: *const c_char) -> Value<'cx> {
    if text.is_null() {
        cx.nil()
    } else {
        // SAFETY: SQLite answers NUL-terminated strings that live until the
        // next call on the same object, and this copies it at once.
        let bytes = unsafe { CStr::from_ptr(text) }.to_bytes();
        cx.string_from_bytes(bytes)
    }
}

/// `len` bytes SQLite answered at `data`, as a `String`.
fn bytes_at<'cx>(cx: &mut Context<'cx>, data: *const c_void, len: c_int) -> Value<'cx> {
    match usize::try_from(len) {
        Ok(len) if !data.is_null() && len > 0 => {
            // SAFETY: SQLite answered `len` bytes at `data`, valid until the
            // next call on the statement, and this copies them at once.
            let bytes = unsafe { std::slice::from_raw_parts(data.cast::<u8>(), len) };
            cx.string_from_bytes(bytes)
        }
        _ => cx.string_from_bytes(&[]),
    }
}

/// A result code, as an `Integer`.
fn code<'cx>(cx: &mut Context<'cx>, rc: c_int) -> Value<'cx> {
    cx.integer(i64::from(rc))
}

/// A box's address, as the `Integer` handle the Ruby side keeps.
fn handle<'cx, T>(cx: &mut Context<'cx>, boxed: Box<T>) -> Value<'cx> {
    let address = Box::into_raw(boxed) as usize;
    cx.integer(i64::try_from(address).expect("a user-space address fits in i64"))
}

/// `sqlite3_close_v2`: a connection with statements still open is closed
/// once the last is finalized, and one with calls waiting for its busy
/// handler, which SQLite is still using, once the last of those has ended.
fn close(db: &mut Db) {
    let raw = std::mem::replace(&mut db.raw, std::ptr::null_mut());
    if !raw.is_null() {
        db.link.open.set(false);
        db.link.closing.set(raw);
        db.link.finish_close();
    }
}

/// `sqlite3_finalize`, once.
fn finalize(stmt: &mut Stmt) {
    if !stmt.raw.is_null() {
        // SAFETY: a prepared statement, which nothing uses after this.
        unsafe { ffi::sqlite3_finalize(stmt.raw) };
        stmt.raw = std::ptr::null_mut();
    }
}

/// Leave the statement to the call of another thread that waits, if one
/// does, to finalize at its end.
fn orphan(stmt: &mut Stmt) {
    if !stmt.raw.is_null() && stmt.link.waits_elsewhere() {
        let raw = std::mem::replace(&mut stmt.raw, std::ptr::null_mut());
        stmt.link.orphans.borrow_mut().push(raw);
    }
}

/// The prepared statement in `stmt`, which the Ruby side only asks for once
/// it has checked there is one.
fn prepared(stmt: &Stmt) -> Result<*mut ffi::sqlite3_stmt> {
    if stmt.raw.is_null() {
        Err(Error::new(
            "SQLite3::Exception",
            "cannot use a closed statement",
        ))
    } else {
        idle(stmt)?;
        Ok(stmt.raw)
    }
}

/// Refuse a statement whose own call waits for the busy handler, which
/// SQLite is in the middle of running, and one whose connection is not
/// [`Link::usable`].
fn idle(stmt: &Stmt) -> Result<()> {
    stmt.link.usable()?;
    if stmt.waiting.is_some() {
        return Err(Error::new(
            "SQLite3::Exception",
            "cannot use a statement while it is waiting in a busy handler",
        ));
    }
    Ok(())
}

/// The open connection in `db`, which the Ruby side only asks for once it
/// has checked there is one.
fn open(db: &Db) -> Result<*mut ffi::sqlite3> {
    if db.raw.is_null() {
        Err(Error::new(
            "SQLite3::Exception",
            "cannot use a closed database",
        ))
    } else {
        db.link.usable()?;
        Ok(db.raw)
    }
}

/// The connection in `db`, to ask for its last error: as [`open`], or null
/// for none, which SQLite answers for too.
fn open_or_null(db: &Db) -> Result<*mut ffi::sqlite3> {
    if db.raw.is_null() {
        Ok(db.raw)
    } else {
        open(db)
    }
}

/// A bind of `bytes` with `bind`, `SQLITE_TOOBIG` for more than a C `int`
/// counts.
fn bind_bytes(
    raw: *mut ffi::sqlite3_stmt,
    index: c_int,
    bytes: &[u8],
    bind: unsafe extern "C" fn(
        *mut ffi::sqlite3_stmt,
        c_int,
        *const c_void,
        c_int,
        ffi::sqlite3_destructor_type,
    ) -> c_int,
) -> c_int {
    let Ok(len) = c_int::try_from(bytes.len()) else {
        return ffi::SQLITE_TOOBIG;
    };
    // SAFETY: a prepared statement; SQLITE_TRANSIENT makes SQLite copy the
    // bytes before this returns.
    unsafe {
        bind(
            raw,
            index,
            bytes.as_ptr().cast(),
            len,
            ffi::SQLITE_TRANSIENT(),
        )
    }
}

unsafe extern "C" fn bind_text(
    stmt: *mut ffi::sqlite3_stmt,
    index: c_int,
    data: *const c_void,
    len: c_int,
    destructor: ffi::sqlite3_destructor_type,
) -> c_int {
    // SAFETY: the caller's.
    unsafe { ffi::sqlite3_bind_text(stmt, index, data.cast(), len, destructor) }
}

unsafe extern "C" fn bind_text16(
    stmt: *mut ffi::sqlite3_stmt,
    index: c_int,
    data: *const c_void,
    len: c_int,
    destructor: ffi::sqlite3_destructor_type,
) -> c_int {
    // SAFETY: the caller's.
    unsafe { sqlite3_bind_text16(stmt, index, data, len, destructor) }
}

unsafe extern "C" fn bind_blob(
    stmt: *mut ffi::sqlite3_stmt,
    index: c_int,
    data: *const c_void,
    len: c_int,
    destructor: ffi::sqlite3_destructor_type,
) -> c_int {
    // SAFETY: the caller's.
    unsafe { ffi::sqlite3_bind_blob(stmt, index, data, len, destructor) }
}

methods! {
    /// `libversion`: `sqlite3_libversion()`, the loaded library's version.
    fn libversion(cx, _args) {
        // SAFETY: a static string.
        let text = unsafe { ffi::sqlite3_libversion() };
        Ok(c_str_or_nil(cx, text))
    }

    /// `libversion_number`: `sqlite3_libversion_number()`.
    fn libversion_number(cx, _args) {
        // SAFETY: no arguments.
        let n = unsafe { ffi::sqlite3_libversion_number() };
        Ok(cx.integer(i64::from(n)))
    }

    /// `threadsafe`: `sqlite3_threadsafe()`, the `SQLITE_THREADSAFE` it was
    /// compiled with.
    fn threadsafe(cx, _args) {
        // SAFETY: no arguments.
        let n = unsafe { ffi::sqlite3_threadsafe() };
        Ok(cx.integer(i64::from(n)))
    }

    /// `status(op, reset)`: `sqlite3_status`'s current and highwater values,
    /// as two little-endian 64-bit integers in one String.
    fn status(cx, args) {
        let op = c_int_of(cx, args[0])?;
        let reset = c_int::from(cx.is_truthy(args[1]));
        let (mut current, mut highwater) = (0, 0);
        // SAFETY: two valid places for the answers.
        unsafe { ffi::sqlite3_status(op, &raw mut current, &raw mut highwater, reset) };
        let mut bytes = i64::from(current).to_le_bytes().to_vec();
        bytes.extend_from_slice(&i64::from(highwater).to_le_bytes());
        Ok(cx.string_from_bytes(&bytes))
    }

    /// `complete(sql)`: `sqlite3_complete`.
    fn complete(cx, args) {
        let sql = c_string(cx, args[0])?;
        // SAFETY: a NUL-terminated string.
        let complete = unsafe { ffi::sqlite3_complete(sql.as_ptr()) } != 0;
        Ok(cx.boolean(complete))
    }

    /// `errstr(status)`: `sqlite3_errstr`, SQLite's own text for a result
    /// code, which needs no connection.
    fn errstr(cx, args) {
        let rc = c_int_of(cx, args[0])?;
        // SAFETY: a static string for any code.
        let text = unsafe { ffi::sqlite3_errstr(rc) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `db_new`: an empty connection box's handle.
    fn db_new(cx, _args) {
        let db = Box::new(Db { tag: DB_TAG, raw: std::ptr::null_mut(), link: Link::new() });
        Ok(handle(cx, db))
    }

    /// `db_free(db)`: close the connection and free its box. Its holder's
    /// finalizer calls it; nothing uses the handle after.
    fn db_free(cx, args) {
        let db = db(cx, args[0])?;
        close(db);
        db.tag = 0;
        // SAFETY: a box `db_new` made, freed once.
        drop(unsafe { Box::from_raw(std::ptr::from_mut(db)) });
        Ok(cx.nil())
    }

    /// `db_open(db, filename, flags, vfs)`: `sqlite3_open_v2`. On failure
    /// the connection stays, for `db_errmsg`, until `db_close`.
    fn db_open(cx, args) {
        let db = db(cx, args[0])?;
        let filename = c_string(cx, args[1])?;
        let flags = c_int_of(cx, args[2])?;
        let vfs = if cx.is_nil(args[3]) { None } else { Some(c_string(cx, args[3])?) };
        close(db);
        // SAFETY: NUL-terminated strings, and a place for the connection.
        let rc = unsafe {
            ffi::sqlite3_open_v2(
                filename.as_ptr(),
                &raw mut db.raw,
                flags,
                vfs.as_ref().map_or(std::ptr::null(), |v| v.as_ptr()),
            )
        };
        // Its own, since a closed connection's statements keep theirs.
        db.link = Link::new();
        db.link.open.set(true);
        Ok(code(cx, rc))
    }

    /// `db_close(db)`: `sqlite3_close_v2`.
    fn db_close(cx, args) {
        let db = db(cx, args[0])?;
        close(db);
        Ok(cx.nil())
    }

    /// `db_discard(db)`: let go of a connection carried across a `fork`
    /// without the writes closing it would make, as the sqlite3 gem's
    /// `discard_db` does: release its memory, close its files, and forget
    /// it, never calling `sqlite3_close`. One with a call waiting for its
    /// busy handler is only forgotten: each of those calls would wait for a
    /// mutex nobody holds any more ([`Place`]), as `discard_db` does.
    fn db_discard(cx, args) {
        let db = db(cx, args[0])?;
        if db.link.waits_elsewhere() {
            db.raw = std::ptr::null_mut();
        }
        if !db.raw.is_null() {
            // SAFETY: an open connection; each file pointer SQLite answers
            // is its own open file, closed once, and the connection is never
            // used again.
            unsafe {
                ffi::sqlite3_db_release_memory(db.raw);
                let mut index = 0;
                loop {
                    let name = ffi::sqlite3_db_name(db.raw, index);
                    if name.is_null() {
                        break;
                    }
                    close_file(db.raw, name, ffi::SQLITE_FCNTL_FILE_POINTER);
                    index += 1;
                }
                close_file(db.raw, std::ptr::null(), ffi::SQLITE_FCNTL_JOURNAL_POINTER);
            }
            db.raw = std::ptr::null_mut();
        }
        db.link.open.set(false);
        Ok(cx.nil())
    }

    /// `db_open?(db)`: whether the connection is open.
    fn db_is_open(cx, args) {
        let db = db(cx, args[0])?;
        let open = !db.raw.is_null();
        Ok(cx.boolean(open))
    }

    /// `db_errcode(db)`: `sqlite3_errcode`.
    fn db_errcode(cx, args) {
        let raw = open_or_null(db(cx, args[0])?)?;
        // SAFETY: an open connection or null, which answers SQLITE_NOMEM.
        let rc = unsafe { ffi::sqlite3_errcode(raw) };
        Ok(code(cx, rc))
    }

    /// `db_errmsg(db)`: `sqlite3_errmsg`.
    fn db_errmsg(cx, args) {
        let raw = open_or_null(db(cx, args[0])?)?;
        // SAFETY: an open connection or null, which answers "out of memory".
        let text = unsafe { ffi::sqlite3_errmsg(raw) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `db_error_offset(db)`: `sqlite3_error_offset`, -1 for none.
    fn db_error_offset(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        // SAFETY: an open connection.
        let offset = unsafe { ffi::sqlite3_error_offset(raw) };
        Ok(cx.integer(i64::from(offset)))
    }

    /// `db_changes(db)`: `sqlite3_changes`.
    fn db_changes(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        // SAFETY: an open connection.
        let n = unsafe { ffi::sqlite3_changes(raw) };
        Ok(cx.integer(i64::from(n)))
    }

    /// `db_total_changes(db)`: `sqlite3_total_changes`.
    fn db_total_changes(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        // SAFETY: an open connection.
        let n = unsafe { ffi::sqlite3_total_changes(raw) };
        Ok(cx.integer(i64::from(n)))
    }

    /// `db_last_insert_rowid(db)`: `sqlite3_last_insert_rowid`.
    fn db_last_insert_rowid(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        // SAFETY: an open connection.
        let id = unsafe { ffi::sqlite3_last_insert_rowid(raw) };
        Ok(cx.integer(id))
    }

    /// `db_autocommit(db)`: whether `sqlite3_get_autocommit` says no
    /// transaction is open.
    fn db_autocommit(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        // SAFETY: an open connection.
        let autocommit = unsafe { ffi::sqlite3_get_autocommit(raw) } != 0;
        Ok(cx.boolean(autocommit))
    }

    /// `db_busy_timeout(db, ms)`: `sqlite3_busy_timeout`, which takes the
    /// busy handler's slot.
    fn db_busy_timeout(cx, args) {
        let db = db(cx, args[0])?;
        let raw = open(db)?;
        let ms = c_int_of(cx, args[1])?;
        // SAFETY: an open connection.
        let rc = unsafe { ffi::sqlite3_busy_timeout(raw, ms) };
        db.link.handler.set(false);
        Ok(code(cx, rc))
    }

    /// `db_busy_handler(db, on)`: `sqlite3_busy_handler`, with [`busy`], which
    /// asks Ruby, or with none.
    fn db_busy_handler(cx, args) {
        let db = db(cx, args[0])?;
        let raw = open(db)?;
        let on = cx.is_truthy(args[1]);
        let handler: Option<unsafe extern "C" fn(*mut c_void, c_int) -> c_int> =
            if on { Some(busy) } else { None };
        // SAFETY: an open connection; its link outlives it, held by `db`
        // and by each statement that keeps a closed connection alive.
        let rc = unsafe {
            ffi::sqlite3_busy_handler(raw, handler, Rc::as_ptr(&db.link).cast_mut().cast())
        };
        db.link.handler.set(on);
        Ok(code(cx, rc))
    }

    /// `db_extended_result_codes(db, on)`: `sqlite3_extended_result_codes`.
    fn db_extended_result_codes(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        let on = c_int::from(cx.is_truthy(args[1]));
        // SAFETY: an open connection.
        let rc = unsafe { ffi::sqlite3_extended_result_codes(raw, on) };
        Ok(code(cx, rc))
    }

    /// `db_interrupt(db)`: `sqlite3_interrupt`, which takes no mutex and is
    /// for another thread to call, a waiting one's connection included.
    fn db_interrupt(cx, args) {
        let raw = db(cx, args[0])?.raw;
        if !raw.is_null() {
            // SAFETY: an open connection.
            unsafe { ffi::sqlite3_interrupt(raw) };
        }
        Ok(cx.nil())
    }

    /// `db_filename(db, name)`: `sqlite3_db_filename`, or nil.
    fn db_filename(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        let name = c_string(cx, args[1])?;
        // SAFETY: an open connection and a NUL-terminated name.
        let text = unsafe { ffi::sqlite3_db_filename(raw, name.as_ptr()) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `db_disable_dqs(db)`: turn off double-quoted string literals, in DDL
    /// and DML, as the `strict:` option does.
    fn db_disable_dqs(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        // SAFETY: an open connection; these two options take an int and a
        // null out-pointer.
        unsafe {
            ffi::sqlite3_db_config(raw, ffi::SQLITE_DBCONFIG_DQS_DDL, 0, std::ptr::null_mut::<c_int>());
            ffi::sqlite3_db_config(raw, ffi::SQLITE_DBCONFIG_DQS_DML, 0, std::ptr::null_mut::<c_int>());
        }
        Ok(cx.boolean(true))
    }

    /// `db_enable_load_extension(db, onoff)`: `sqlite3_enable_load_extension`.
    fn db_enable_load_extension(cx, args) {
        let raw = open(db(cx, args[0])?)?;
        let on = c_int_of(cx, args[1])?;
        // SAFETY: an open connection.
        let rc = unsafe { ffi::sqlite3_enable_load_extension(raw, on) };
        Ok(code(cx, rc))
    }

    /// `db_load_extension(stmt, db, path)`: `sqlite3_load_extension` with its
    /// default entry point, as a call of the empty statement `stmt`, whose
    /// `stmt_message` is its message if it fails.
    fn db_load_extension(cx, args) {
        let stmt = stmt(cx, args[0])?;
        let db = db(cx, args[1])?;
        let raw = open(db)?;
        idle(stmt)?;
        let path = c_string(cx, args[2])?;
        stmt.link = Rc::clone(&db.link);
        let rc = run(stmt, move || {
            let mut message: *mut c_char = std::ptr::null_mut();
            // SAFETY: an open connection, a NUL-terminated path, and a place
            // for a message SQLite allocates, freed here once copied.
            unsafe {
                let rc = ffi::sqlite3_load_extension(raw, path.as_ptr(), std::ptr::null(), &raw mut message);
                let text = (!message.is_null()).then(|| CStr::from_ptr(message).to_bytes().to_vec());
                ffi::sqlite3_free(message.cast());
                Done { rc, made: Made::Message(text) }
            }
        })?;
        Ok(cx.integer(rc))
    }

    /// `stmt_new`: an empty statement box's handle.
    fn stmt_new(cx, _args) {
        let stmt = Box::new(Stmt {
            tag: STMT_TAG,
            raw: std::ptr::null_mut(),
            tail: 0,
            message: None,
            link: Link::new(),
            waiting: None,
        });
        Ok(handle(cx, stmt))
    }

    /// `stmt_free(stmt)`: finalize the statement and free its box. Its
    /// holder's finalizer calls it; nothing uses the handle after.
    ///
    /// A call of its own still waiting was abandoned, by a fiber never
    /// resumed. It is given up here if this is its OS thread; if not, only
    /// that thread could give SQLite's mutex back, so the box stays, and with
    /// it the connection.
    fn stmt_free(cx, args) {
        let stmt = stmt(cx, args[0])?;
        if stmt.waiting.is_some() && resume(stmt, Answer::GiveUp).is_err() {
            return Ok(cx.nil());
        }
        orphan(stmt);
        finalize(stmt);
        stmt.tag = 0;
        // SAFETY: a box `stmt_new` made, freed once.
        drop(unsafe { Box::from_raw(std::ptr::from_mut(stmt)) });
        Ok(cx.nil())
    }

    /// `stmt_waits(stmt)`: what SQLite handed the busy handler the
    /// statement's call waits for, how often it was called for this lock.
    fn stmt_waits(cx, args) {
        let count = stmt(cx, args[0])?.waiting.as_mut().map_or(0, |waiting| {
            waiting.asked = true;
            waiting.count
        });
        Ok(cx.integer(i64::from(count)))
    }

    /// `stmt_resume(stmt, again)`: hand the busy handler's answer to the
    /// statement's waiting call; what that call then answers.
    fn stmt_resume(cx, args) {
        let answer = if cx.is_truthy(args[1]) { Answer::Again } else { Answer::Stop };
        let rc = resume(stmt(cx, args[0])?, answer)?;
        Ok(cx.integer(rc))
    }

    /// `stmt_give_up(stmt, asked)`: run the statement's waiting call to its
    /// end without its busy handler, which left without an answer. `asked`
    /// is whether the caller went as far as `stmt_waits`: one that did not
    /// was refused, inside the handler of a call that did and goes on.
    fn stmt_give_up(cx, args) {
        let asked = cx.is_truthy(args[1]);
        let stmt = stmt(cx, args[0])?;
        let current = std::thread::current().id();
        if stmt.waiting.as_ref().is_some_and(|w| w.place.thread == current && (asked || !w.asked)) {
            resume(stmt, Answer::GiveUp)?;
        }
        Ok(cx.nil())
    }

    /// `stmt_message(stmt)`: the message of the `db_load_extension` that
    /// failed, or nil.
    fn stmt_message(cx, args) {
        let message = stmt(cx, args[0])?.message.take();
        Ok(match message {
            Some(bytes) => cx.string_from_bytes(&bytes),
            None => cx.nil(),
        })
    }

    /// `stmt_prepare(stmt, db, sql)`: `sqlite3_prepare_v2` of the first
    /// statement in `sql`; `stmt_tail` is where it ended.
    fn stmt_prepare(cx, args) {
        let stmt = stmt(cx, args[0])?;
        let db = db(cx, args[1])?;
        let raw = open(db)?;
        idle(stmt)?;
        let sql = cx.to_bytes(args[2])?;
        let Ok(len) = c_int::try_from(sql.len()) else {
            return Ok(code(cx, ffi::SQLITE_TOOBIG));
        };
        finalize(stmt);
        stmt.link = Rc::clone(&db.link);
        // `sql` is the call's own copy, which no Ruby run meanwhile changes.
        let rc = run(stmt, move || {
            let mut prepared: *mut ffi::sqlite3_stmt = std::ptr::null_mut();
            let mut tail: *const c_char = std::ptr::null();
            // SAFETY: an open connection, `len` bytes of SQL, and places for
            // the statement and the tail, which points into `sql`.
            let rc = unsafe {
                ffi::sqlite3_prepare_v2(raw, sql.as_ptr().cast(), len, &raw mut prepared, &raw mut tail)
            };
            let tail = if tail.is_null() {
                sql.len()
            } else {
                (tail as usize).saturating_sub(sql.as_ptr() as usize).min(sql.len())
            };
            Done { rc, made: Made::Statement(prepared, tail) }
        })?;
        Ok(cx.integer(rc))
    }

    /// `stmt_tail(stmt)`: the byte offset where the prepared statement
    /// ended in its SQL.
    fn stmt_tail(cx, args) {
        let tail = stmt(cx, args[0])?.tail;
        Ok(cx.integer(i64::try_from(tail).unwrap_or(i64::MAX)))
    }

    /// `stmt_finalize(stmt)`: `sqlite3_finalize`, which commits what a
    /// statement not run to its end wrote, and so can wait. While another
    /// thread's call waits, that call's end finalizes it ([`orphan`]).
    fn stmt_finalize(cx, args) {
        let stmt = stmt(cx, args[0])?;
        if stmt.waiting.is_none() {
            orphan(stmt);
            if stmt.raw.is_null() {
                return Ok(code(cx, ffi::SQLITE_OK));
            }
        }
        idle(stmt)?;
        let raw = std::mem::replace(&mut stmt.raw, std::ptr::null_mut());
        // SAFETY: a prepared statement or null, which nothing uses after this.
        let rc = run(stmt, move || unsafe { ffi::sqlite3_finalize(raw) }.into())?;
        Ok(cx.integer(rc))
    }

    /// `stmt_open?(stmt)`: whether there is a prepared statement.
    fn stmt_is_open(cx, args) {
        let open = !stmt(cx, args[0])?.raw.is_null();
        Ok(cx.boolean(open))
    }

    /// `stmt_step(stmt)`: `sqlite3_step`.
    fn stmt_step(cx, args) {
        let stmt = stmt(cx, args[0])?;
        let raw = prepared(stmt)?;
        // SAFETY: a prepared statement.
        let rc = run(stmt, move || unsafe { ffi::sqlite3_step(raw) }.into())?;
        Ok(cx.integer(rc))
    }

    /// `stmt_reset(stmt)`: `sqlite3_reset`, which can wait as
    /// `stmt_finalize` can.
    fn stmt_reset(cx, args) {
        let stmt = stmt(cx, args[0])?;
        let raw = prepared(stmt)?;
        // SAFETY: a prepared statement.
        let rc = run(stmt, move || unsafe { ffi::sqlite3_reset(raw) }.into())?;
        Ok(cx.integer(rc))
    }

    /// `stmt_clear_bindings(stmt)`: `sqlite3_clear_bindings`.
    fn stmt_clear_bindings(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        // SAFETY: a prepared statement.
        let rc = unsafe { ffi::sqlite3_clear_bindings(raw) };
        Ok(code(cx, rc))
    }

    /// `stmt_busy(stmt)`: `sqlite3_stmt_busy`.
    fn stmt_busy(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        // SAFETY: a prepared statement.
        let busy = unsafe { ffi::sqlite3_stmt_busy(raw) } != 0;
        Ok(cx.boolean(busy))
    }

    /// `stmt_errmsg(stmt)`: `sqlite3_errmsg(sqlite3_db_handle(stmt))`, the
    /// statement's own connection, which outlives a closed `Database`.
    fn stmt_errmsg(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        // SAFETY: a prepared statement, whose connection lives until it is
        // finalized.
        let text = unsafe { ffi::sqlite3_errmsg(ffi::sqlite3_db_handle(raw)) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `stmt_column_count(stmt)`: `sqlite3_column_count`.
    fn stmt_column_count(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        // SAFETY: a prepared statement.
        let n = unsafe { ffi::sqlite3_column_count(raw) };
        Ok(cx.integer(i64::from(n)))
    }

    /// `stmt_column_type(stmt, i)`: `sqlite3_column_type`.
    fn stmt_column_type(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement; SQLite answers NULL out of range.
        let kind = unsafe { ffi::sqlite3_column_type(raw, i) };
        Ok(cx.integer(i64::from(kind)))
    }

    /// `stmt_column_int64(stmt, i)`: `sqlite3_column_int64`.
    fn stmt_column_int64(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement.
        let n = unsafe { ffi::sqlite3_column_int64(raw, i) };
        Ok(cx.integer(n))
    }

    /// `stmt_column_double(stmt, i)`: `sqlite3_column_double`, as the 8
    /// little-endian bytes of the double (`unpack1("E")`).
    fn stmt_column_double(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement.
        let x = unsafe { ffi::sqlite3_column_double(raw, i) };
        Ok(cx.string_from_bytes(&x.to_le_bytes()))
    }

    /// `stmt_column_text(stmt, i)`: `sqlite3_column_text`'s bytes.
    fn stmt_column_text(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement; the text, then its length, as
        // SQLite says to ask for them.
        let (data, len) = unsafe {
            let data = ffi::sqlite3_column_text(raw, i);
            (data, ffi::sqlite3_column_bytes(raw, i))
        };
        Ok(bytes_at(cx, data.cast(), len))
    }

    /// `stmt_column_blob(stmt, i)`: `sqlite3_column_blob`'s bytes.
    fn stmt_column_blob(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: as for `stmt_column_text`.
        let (data, len) = unsafe {
            let data = ffi::sqlite3_column_blob(raw, i);
            (data, ffi::sqlite3_column_bytes(raw, i))
        };
        Ok(bytes_at(cx, data, len))
    }

    /// `stmt_column_name(stmt, i)`: `sqlite3_column_name`, or nil.
    fn stmt_column_name(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement; null out of range.
        let text = unsafe { ffi::sqlite3_column_name(raw, i) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `stmt_column_decltype(stmt, i)`: `sqlite3_column_decltype`, or nil.
    fn stmt_column_decltype(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement; null out of range or for none.
        let text = unsafe { ffi::sqlite3_column_decltype(raw, i) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `stmt_column_database_name(stmt, i)`: `sqlite3_column_database_name`,
    /// or nil.
    fn stmt_column_database_name(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement; null out of range or for none.
        let text = unsafe { ffi::sqlite3_column_database_name(raw, i) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `stmt_bind_parameter_count(stmt)`: `sqlite3_bind_parameter_count`.
    fn stmt_bind_parameter_count(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        // SAFETY: a prepared statement.
        let n = unsafe { ffi::sqlite3_bind_parameter_count(raw) };
        Ok(cx.integer(i64::from(n)))
    }

    /// `stmt_bind_parameter_index(stmt, name)`:
    /// `sqlite3_bind_parameter_index`, 0 for no such parameter.
    fn stmt_bind_parameter_index(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let Ok(name) = CString::new(cx.to_bytes(args[1])?) else {
            return Ok(cx.integer(0));
        };
        // SAFETY: a prepared statement and a NUL-terminated name.
        let index = unsafe { ffi::sqlite3_bind_parameter_index(raw, name.as_ptr()) };
        Ok(cx.integer(i64::from(index)))
    }

    /// `stmt_bind_parameter_name(stmt, i)`: `sqlite3_bind_parameter_name`,
    /// or nil.
    fn stmt_bind_parameter_name(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement; null out of range or for `?`.
        let text = unsafe { ffi::sqlite3_bind_parameter_name(raw, i) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `stmt_bind_null(stmt, i)`: `sqlite3_bind_null`.
    fn stmt_bind_null(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        // SAFETY: a prepared statement.
        let rc = unsafe { ffi::sqlite3_bind_null(raw, i) };
        Ok(code(cx, rc))
    }

    /// `stmt_bind_int64(stmt, i, n)`: `sqlite3_bind_int64`.
    fn stmt_bind_int64(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        let n = cx.to_i64(args[2])?;
        // SAFETY: a prepared statement.
        let rc = unsafe { ffi::sqlite3_bind_int64(raw, i, n) };
        Ok(code(cx, rc))
    }

    /// `stmt_bind_double(stmt, i, bytes)`: `sqlite3_bind_double` of the
    /// double whose 8 little-endian bytes are `bytes` (`[x].pack("E")`).
    fn stmt_bind_double(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        let bytes: [u8; 8] = cx
            .to_bytes(args[2])?
            .try_into()
            .map_err(|_| Error::new("ArgumentError", "a double is 8 bytes"))?;
        // SAFETY: a prepared statement.
        let rc = unsafe { ffi::sqlite3_bind_double(raw, i, f64::from_le_bytes(bytes)) };
        Ok(code(cx, rc))
    }

    /// `stmt_bind_text(stmt, i, bytes)`: `sqlite3_bind_text`, UTF-8.
    fn stmt_bind_text(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        let bytes = cx.to_bytes(args[2])?;
        let rc = bind_bytes(raw, i, &bytes, bind_text);
        Ok(code(cx, rc))
    }

    /// `stmt_bind_text16(stmt, i, bytes)`: `sqlite3_bind_text16`, UTF-16 in
    /// the byte order its BOM says, or the machine's.
    fn stmt_bind_text16(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        let bytes = cx.to_bytes(args[2])?;
        let rc = bind_bytes(raw, i, &bytes, bind_text16);
        Ok(code(cx, rc))
    }

    /// `stmt_bind_blob(stmt, i, bytes)`: `sqlite3_bind_blob`.
    fn stmt_bind_blob(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let i = c_int_of(cx, args[1])?;
        let bytes = cx.to_bytes(args[2])?;
        let rc = bind_bytes(raw, i, &bytes, bind_blob);
        Ok(code(cx, rc))
    }

    /// `stmt_sql(stmt)`: `sqlite3_sql`.
    fn stmt_sql(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        // SAFETY: a prepared statement.
        let text = unsafe { ffi::sqlite3_sql(raw) };
        Ok(c_str_or_nil(cx, text))
    }

    /// `stmt_expanded_sql(stmt)`: `sqlite3_expanded_sql`, or nil.
    fn stmt_expanded_sql(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        // SAFETY: a prepared statement; SQLite allocates the text, freed
        // here once copied.
        let text = unsafe { ffi::sqlite3_expanded_sql(raw) };
        let value = c_str_or_nil(cx, text);
        // SAFETY: SQLite's allocation, or null.
        unsafe { ffi::sqlite3_free(text.cast()) };
        Ok(value)
    }

    /// `stmt_status(stmt, op, reset)`: `sqlite3_stmt_status`.
    fn stmt_status(cx, args) {
        let raw = prepared(stmt(cx, args[0])?)?;
        let op = c_int_of(cx, args[1])?;
        let reset = c_int::from(cx.is_truthy(args[2]));
        // SAFETY: a prepared statement.
        let n = unsafe { ffi::sqlite3_stmt_status(raw, op, reset) };
        Ok(cx.integer(i64::from(n)))
    }
}

/// Close the file `sqlite3_file_control(db, name, op)` answers, if it is
/// open.
///
/// # Safety
///
/// `db` is an open connection and `name` a database name of it or null.
unsafe fn close_file(db: *mut ffi::sqlite3, name: *const c_char, op: c_int) {
    let mut file: *mut ffi::sqlite3_file = std::ptr::null_mut();
    // SAFETY: the caller's; `op` answers a file pointer.
    let rc = unsafe { ffi::sqlite3_file_control(db, name, op, (&raw mut file).cast()) };
    if rc == ffi::SQLITE_OK && !file.is_null() {
        // SAFETY: an open file of the connection, whose methods close it.
        unsafe {
            if let Some(methods) = (*file).pMethods.as_ref()
                && let Some(close) = methods.xClose
            {
                close(file);
            }
        }
    }
}
