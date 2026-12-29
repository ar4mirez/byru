//! `OpenSSL::Cipher` and the key derivations of `OpenSSL::KDF` (#130), on
//! the system's OpenSSL 3: `ossl_cipher.c` and `ossl_kdf.c`, function by
//! function.
//!
//! What Ruby cannot say for them: an `EVP_CIPHER_CTX` and the calls on it,
//! made in the C's order so a failure reads as it does on CRuby. Everything
//! above that is `lib/openssl/rosicler/{cipher,kdf}.rb`, over two
//! primitives: `__openssl_cipher__(op, *args)`, which `interp.rs` turns into
//! [`call`], and `__openssl_cipher_update__`, which is [`update`]
//! on a String's bytes where they lie. No cipher and no derivation is
//! implemented here; OpenSSL computes every byte.
//!
//! A [`Cipher`] lives in its heap's [`Contexts`] under an id that is never
//! handed out twice, as a digest's context does. What CRuby keeps beside the
//! context in hidden instance variables and in the context's `app_data`
//! (whether a key was set, the lengths asked for the tag and the iv) is kept
//! beside it here.
//!
//! Where CRuby hands OpenSSL something it reads or writes out of bounds, the
//! call is refused here with the error the method's other failures raise:
//! - `ccm_data_len=` on a mode that takes no length: the null input that
//!   announces one is read as data (CBC, CTR, OCB and most others).
//! - `auth_data=` on the TLS record ciphers (`aes-128-cbc-hmac-sha1`), which
//!   OpenSSL flags as AEAD but which have no tag: they write their output
//!   through the null pointer that marks the data as associated.
//! - `auth_data=` before a key on AES-SIV and on any mode not known to look
//!   for one: OpenSSL 4.1's SIV reads through a MAC context it has not made.
//! - `auth_tag` and `auth_tag=` on those record ciphers: OpenSSL ignores both
//!   and reports success, so CRuby answers a tag nobody wrote and accepts
//!   any tag for any ciphertext.
//! - `pkcs5_keyivgen` when `key_len=` or `iv_len=` asked for more than it
//!   derives, or with a digest OpenSSL will not derive from (SHAKE, since
//!   3.4): the rest of the key or iv, or all of it, would be uninitialised
//!   memory.
//!
//! A cipher, as a digest or an HMAC, sent to another Ractor arrives without
//! its context, and using it there raises as an uninitialised one does. CRuby
//! raises `Ractor::Error` from the send.

use std::alloc::{Layout, alloc_zeroed};
use std::ffi::{c_char, c_int, c_ulong, c_void};
use std::ptr::{self, NonNull};

use openssl_sys as sys;

use super::tls::{Arg, Out, bytes, c_int_at, cstring, id, int, opt_bytes};
use super::{
    Algorithm, Class, Contexts, EVP_MAX_MD_SIZE, Failure, OBJ_NAME_TYPE_CIPHER_METH, drain_errors,
    failure, object_names, plain, text,
};

// What `openssl-sys` does not bind. All are in OpenSSL 3.0's libcrypto.
unsafe extern "C" {
    fn EVP_CIPHER_get0_name(cipher: *const sys::EVP_CIPHER) -> *const c_char;
    fn EVP_CIPHER_up_ref(cipher: *mut sys::EVP_CIPHER) -> c_int;
    fn EVP_CIPHER_is_a(cipher: *const sys::EVP_CIPHER, name: *const c_char) -> c_int;
    fn EVP_CIPHER_gettable_ctx_params(cipher: *const sys::EVP_CIPHER) -> *const sys::OSSL_PARAM;
    fn EVP_CipherFinal_ex(ctx: *mut sys::EVP_CIPHER_CTX, out: *mut u8, len: *mut c_int) -> c_int;
    fn OPENSSL_cleanse(p: *mut c_void, len: usize);
}

// `openssl/evp.h`'s numbers.
const EVP_CIPH_FLAG_AEAD_CIPHER: c_ulong = 0x20_0000;
const EVP_CIPH_GCM_MODE: c_ulong = 0x6;
const EVP_CIPH_CCM_MODE: c_ulong = 0x7;
const EVP_CIPH_OCB_MODE: c_ulong = 0x1_0003;
const EVP_CIPH_SIV_MODE: c_ulong = 0x1_0004;
const EVP_CIPH_GCM_SIV_MODE: c_ulong = 0x1_0005;
const EVP_CTRL_AEAD_SET_IVLEN: c_int = 0x9;
const EVP_CTRL_AEAD_GET_TAG: c_int = 0x10;
const EVP_CTRL_AEAD_SET_TAG: c_int = 0x11;
/// The most `EVP_BytesToKey` writes for a key; it aborts the process for a
/// cipher whose key is longer.
const EVP_MAX_KEY_LENGTH: usize = 64;
/// The most `EVP_BytesToKey` writes for an iv, likewise.
const EVP_MAX_IV_LENGTH: usize = 16;
/// What an update can answer beyond its input's length: `ossl_cipher.c`'s
/// bound for every mode, AES key wrap with padding, which adds up to 15
/// bytes to blocks of 8, included.
const EVP_MAX_BLOCK_LENGTH: usize = 32;
/// The most one `EVP_CipherUpdate` is given: `ossl_cipher_update_long`'s
/// `INT_MAX / 2 + 1`.
const UPDATE_LIMIT: usize = 1 << 30;

/// `len` zero bytes, or the `NoMemoryError` CRuby's `rb_str_new` raises for
/// a length the machine cannot give. The pages are touched only as they are
/// written, so a length OpenSSL then refuses costs nothing.
fn zeroed(len: usize) -> Result<Vec<u8>, Failure> {
    if len == 0 {
        return Ok(Vec::new());
    }
    let refused = || plain(Class::Memory, "failed to allocate memory");
    let layout = Layout::array::<u8>(len).map_err(|_| refused())?;
    // SAFETY: the layout is not of size zero.
    let start = unsafe { alloc_zeroed(layout) };
    if start.is_null() {
        return Err(refused());
    }
    // SAFETY: the global allocator's own block of `len` initialised bytes,
    // with the layout a `Vec<u8>` of that capacity frees it by.
    Ok(unsafe { Vec::from_raw_parts(start, len, len) })
}

/// `rb_str_new(NULL, length)`'s refusal of a negative length.
fn size(length: i64) -> Result<usize, Failure> {
    usize::try_from(length)
        .map_err(|_| plain(Class::Argument, "negative string size (or size too big)"))
}

/// `RSTRING_LENINT`.
fn len_int(data: &[u8]) -> Result<c_int, Failure> {
    c_int::try_from(data.len()).map_err(|_| {
        let message = format!("integer {} too big to convert to 'int'", data.len());
        plain(Class::Range, &message)
    })
}

/// `GetCipher`'s complaint about an object with no context.
fn uninitialized() -> Failure {
    plain(Class::Runtime, "Cipher not initialized!")
}

/// A reference to an `EVP_CIPHER`, dropped with it.
#[derive(Debug)]
struct Method(NonNull<sys::EVP_CIPHER>);

impl Method {
    /// Another reference to `cipher`.
    ///
    /// # Safety
    ///
    /// `cipher` is live.
    unsafe fn of(cipher: *const sys::EVP_CIPHER) -> Result<Method, Failure> {
        let cipher = NonNull::new(cipher.cast_mut()).ok_or_else(uninitialized)?;
        // SAFETY: the caller's contract; a cipher that is not counted, as
        // `EVP_get_cipherbyname`'s are not, takes this as a no-op.
        if unsafe { EVP_CIPHER_up_ref(cipher.as_ptr()) } != 1 {
            return Err(failure(Class::Cipher, b"EVP_CIPHER_up_ref"));
        }
        Ok(Method(cipher))
    }
}

impl Drop for Method {
    fn drop(&mut self) {
        // SAFETY: the reference this one holds, freed once, here.
        unsafe { sys::EVP_CIPHER_free(self.0.as_ptr()) }
    }
}

/// An `EVP_CIPHER_CTX` this heap owns, always one `EVP_CipherInit_ex` gave
/// an algorithm.
#[derive(Debug)]
pub struct Cipher {
    ctx: NonNull<sys::EVP_CIPHER_CTX>,
    /// The algorithm it was made with, kept as long as the context, as
    /// CRuby's `EVP_CIPHER_holder` keeps it. Dropped after the context.
    method: Method,
    /// Whether a key was set since `encrypt` or `decrypt`: `update` with
    /// none would run on a key schedule nobody wrote.
    key_set: bool,
    /// Whether a key was ever set: `encrypt` and `decrypt` leave OpenSSL's
    /// in place.
    keyed: bool,
    /// `auth_tag_len=`, the length `auth_tag` answers by default.
    tag_len: Option<c_int>,
    /// `iv_len=`, zero when it was not called.
    iv_len: c_int,
}

impl Drop for Cipher {
    fn drop(&mut self) {
        // SAFETY: the context is this one's alone, freed once, here;
        // `method` is dropped after it.
        unsafe { sys::EVP_CIPHER_CTX_free(self.ctx.as_ptr()) }
    }
}

impl Cipher {
    /// A context running `method`, with no key or direction yet.
    fn new(method: Method) -> Result<Cipher, Failure> {
        // SAFETY: no preconditions; null means out of memory.
        let ctx = NonNull::new(unsafe { sys::EVP_CIPHER_CTX_new() })
            .ok_or_else(|| failure(Class::Runtime, b""))?;
        let cipher = Cipher {
            ctx,
            method,
            key_set: false,
            keyed: false,
            tag_len: None,
            iv_len: 0,
        };
        // SAFETY: a new context and a live algorithm; no key or iv.
        let ok = unsafe {
            sys::EVP_CipherInit_ex(
                cipher.ptr(),
                cipher.method.0.as_ptr(),
                ptr::null_mut(),
                ptr::null(),
                ptr::null(),
                -1,
            )
        };
        if ok != 1 {
            return Err(failure(Class::Cipher, b"EVP_CipherInit_ex"));
        }
        Ok(cipher)
    }

    /// `ossl_cipher_copy`.
    fn copy(&self) -> Result<Cipher, Failure> {
        // SAFETY: the algorithm this one holds.
        let method = unsafe { Method::of(self.method.0.as_ptr()) }?;
        // SAFETY: no preconditions; null means out of memory.
        let ctx = NonNull::new(unsafe { sys::EVP_CIPHER_CTX_new() })
            .ok_or_else(|| failure(Class::Runtime, b""))?;
        let copy = Cipher {
            ctx,
            method,
            key_set: self.key_set,
            keyed: self.keyed,
            tag_len: self.tag_len,
            iv_len: self.iv_len,
        };
        // SAFETY: two live contexts, the copy a new one.
        if unsafe { sys::EVP_CIPHER_CTX_copy(copy.ptr(), self.ptr()) } != 1 {
            return Err(failure(Class::Cipher, b""));
        }
        Ok(copy)
    }

    fn ptr(&self) -> *mut sys::EVP_CIPHER_CTX {
        self.ctx.as_ptr()
    }

    /// The algorithm the context runs.
    fn algorithm(&self) -> *const sys::EVP_CIPHER {
        // SAFETY: a live context.
        unsafe { sys::EVP_CIPHER_CTX_get0_cipher(self.ptr()) }
    }

    fn flags(&self) -> c_ulong {
        // SAFETY: the algorithm of a live, initialised context.
        unsafe { sys::EVP_CIPHER_get_flags(self.algorithm()) }
    }

    fn mode(&self) -> c_ulong {
        self.flags() & sys::EVP_CIPH_MODE
    }

    /// `authenticated?`.
    fn aead(&self) -> bool {
        self.flags() & EVP_CIPH_FLAG_AEAD_CIPHER != 0
    }

    /// Whether the algorithm has a tag to read or set: every AEAD mode, and
    /// not the TLS record ciphers that share the flag.
    fn has_tag(&self) -> bool {
        // SAFETY: the algorithm of a live, initialised context; its
        // parameter list is null or ends with the null key the search
        // stops at, and the name is NUL-terminated.
        unsafe {
            let params = EVP_CIPHER_gettable_ctx_params(self.algorithm());
            !params.is_null() && !sys::OSSL_PARAM_locate_const(params, c"tag".as_ptr()).is_null()
        }
    }

    /// ChaCha20-Poly1305, the one AEAD cipher OpenSSL gives no mode.
    fn is_chacha20_poly1305(&self) -> bool {
        // SAFETY: the algorithm of a live, initialised context, and a
        // NUL-terminated name.
        unsafe { EVP_CIPHER_is_a(self.algorithm(), c"ChaCha20-Poly1305".as_ptr()) == 1 }
    }

    fn key_length(&self) -> c_int {
        // SAFETY: a live, initialised context.
        unsafe { sys::EVP_CIPHER_CTX_get_key_length(self.ptr()) }
    }

    /// The bytes `EVP_CipherInit_ex` reads of an iv.
    fn iv_length(&self) -> c_int {
        // SAFETY: a live, initialised context.
        unsafe { sys::EVP_CIPHER_CTX_get_iv_length(self.ptr()) }
    }

    /// `cipher.iv_len`: the length asked for, or the algorithm's own.
    fn iv_len(&self) -> c_int {
        if self.aead() && self.iv_len != 0 {
            self.iv_len
        } else {
            self.iv_length()
        }
    }

    /// `EVP_CipherInit_ex(ctx, NULL, NULL, key, iv, enc)`: true when it
    /// succeeded.
    fn init(&mut self, key: Option<&[u8]>, iv: Option<&[u8]>, enc: c_int) -> bool {
        let fits = |given: Option<&[u8]>, read: c_int| {
            given.is_none_or(|given| usize::try_from(read).is_ok_and(|read| read <= given.len()))
        };
        if !fits(key, self.key_length()) || !fits(iv, self.iv_length()) {
            return false;
        }
        // SAFETY: a live, initialised context. A key or iv that is given
        // has at least the bytes the context reads of it, checked above.
        let ok = unsafe {
            sys::EVP_CipherInit_ex(
                self.ptr(),
                ptr::null(),
                ptr::null_mut(),
                key.map_or(ptr::null(), <[u8]>::as_ptr),
                iv.map_or(ptr::null(), <[u8]>::as_ptr),
                enc,
            )
        };
        ok == 1
    }

    /// `ossl_cipher_update_long`: `input` run through the context into
    /// `out`, or as associated data for no `out`. The bytes written, or
    /// None when OpenSSL refused.
    fn run(&mut self, input: &[u8], mut out: Option<&mut [u8]>) -> Option<usize> {
        if let Some(out) = &out {
            assert!(out.len() >= input.len() + EVP_MAX_BLOCK_LENGTH);
        }
        let mut written = 0;
        let mut rest = input;
        loop {
            let (part, after) = rest.split_at(rest.len().min(UPDATE_LIMIT));
            let to = match &mut out {
                Some(out) => out[written..].as_mut_ptr(),
                None => ptr::null_mut(),
            };
            let mut wrote = 0;
            // SAFETY: a live, initialised context; `part` is readable, and
            // `to` is null for associated data or has room for what is left
            // of the input and `EVP_MAX_BLOCK_LENGTH` more, as no mode
            // answers more than it was given plus that.
            let ok = unsafe {
                sys::EVP_CipherUpdate(
                    self.ptr(),
                    to,
                    &mut wrote,
                    part.as_ptr(),
                    c_int::try_from(part.len()).expect("UPDATE_LIMIT is a C int"),
                )
            };
            if ok != 1 {
                return None;
            }
            written += usize::try_from(wrote).unwrap_or(0);
            rest = after;
            if rest.is_empty() {
                return Some(written);
            }
        }
    }

    /// `ossl_cipher_update`, but for the buffer, which is Ruby's.
    fn update(&mut self, data: &[u8]) -> Result<Vec<u8>, Failure> {
        let room = data
            .len()
            .checked_add(EVP_MAX_BLOCK_LENGTH)
            .filter(|room| isize::try_from(*room).is_ok())
            .ok_or_else(|| {
                let message = format!("data too big to make output buffer: {} bytes", data.len());
                plain(Class::Range, &message)
            })?;
        let mut out = zeroed(room)?;
        let written = self
            .run(data, Some(&mut out))
            .ok_or_else(|| failure(Class::Cipher, b"EVP_CipherUpdate"))?;
        out.truncate(written);
        Ok(out)
    }

    /// `ossl_cipher_final`.
    fn finish(&mut self) -> Result<Vec<u8>, Failure> {
        // SAFETY: a live, initialised context.
        let block = unsafe { sys::EVP_CIPHER_CTX_get_block_size(self.ptr()) };
        let block = usize::try_from(block).unwrap_or(0);
        let mut out = zeroed(block.max(EVP_MAX_BLOCK_LENGTH))?;
        let mut written = 0;
        // SAFETY: a live, initialised context; a final writes at most a
        // block, which `out` has room for.
        if unsafe { EVP_CipherFinal_ex(self.ptr(), out.as_mut_ptr(), &mut written) } != 1 {
            return Err(if self.aead() {
                failure(
                    Class::AuthTag,
                    b"AEAD authentication tag verification failed",
                )
            } else {
                failure(Class::Cipher, b"cipher final failed")
            });
        }
        out.truncate(usize::try_from(written).unwrap_or(0));
        Ok(out)
    }

    /// `ossl_cipher_set_key`.
    fn set_key(&mut self, key: &[u8]) -> Result<(), Failure> {
        let expected = self.key_length();
        if usize::try_from(expected) != Ok(key.len()) {
            let message = format!("key must be {expected} bytes");
            return Err(failure(Class::Argument, message.as_bytes()));
        }
        if !self.init(Some(key), None, -1) {
            return Err(failure(Class::Cipher, b""));
        }
        self.key_set = true;
        self.keyed = true;
        Ok(())
    }

    /// `ossl_cipher_set_iv`.
    fn set_iv(&mut self, iv: &[u8]) -> Result<(), Failure> {
        let expected = self.iv_len();
        if usize::try_from(expected) != Ok(iv.len()) {
            let message = format!("iv must be {expected} bytes");
            return Err(failure(Class::Argument, message.as_bytes()));
        }
        if !self.init(None, Some(iv), -1) {
            return Err(failure(Class::Cipher, b""));
        }
        Ok(())
    }

    /// `ossl_cipher_pkcs5_keyivgen`, its arguments checked.
    fn key_iv_gen(
        &mut self,
        pass: &[u8],
        salt: Option<&[u8]>,
        iterations: c_int,
        md: *const sys::EVP_MD,
    ) -> Result<(), Failure> {
        let mut key = [0; EVP_MAX_KEY_LENGTH];
        let mut iv = [0; EVP_MAX_IV_LENGTH];
        let pass_len = len_int(pass)?;
        // `EVP_BytesToKey` derives the algorithm's own lengths, and the
        // context reads its own, which `key_len=` and `iv_len=` change.
        // SAFETY: the algorithm of a live, initialised context.
        let (derived_key, derived_iv) = unsafe {
            (
                sys::EVP_CIPHER_get_key_length(self.algorithm()),
                sys::EVP_CIPHER_get_iv_length(self.algorithm()),
            )
        };
        let derives = |derived: c_int, read: c_int, room: usize| {
            read <= derived && usize::try_from(derived).is_ok_and(|derived| derived <= room)
        };
        if !derives(derived_key, self.key_length(), key.len())
            || !derives(derived_iv, self.iv_length(), iv.len())
        {
            return Err(failure(
                Class::Cipher,
                b"pkcs5_keyivgen derives only the cipher's default key and iv lengths",
            ));
        }
        // SAFETY: a live algorithm and digest, a salt that is null or 8
        // bytes (the Ruby side checked), `pass_len` readable bytes, and a
        // key and iv with room for the lengths checked above.
        let made = unsafe {
            sys::EVP_BytesToKey(
                self.algorithm(),
                md,
                salt.map_or(ptr::null(), <[u8]>::as_ptr),
                pass.as_ptr(),
                pass_len,
                iterations,
                key.as_mut_ptr(),
                iv.as_mut_ptr(),
            )
        };
        // What it answers is the key's length, or 0 when it failed.
        let ok = made == derived_key && self.init(Some(&key), Some(&iv), -1);
        // SAFETY: both arrays, whole.
        unsafe {
            OPENSSL_cleanse(key.as_mut_ptr().cast(), key.len());
            OPENSSL_cleanse(iv.as_mut_ptr().cast(), iv.len());
        }
        if !ok {
            return Err(failure(Class::Cipher, b""));
        }
        self.key_set = true;
        self.keyed = true;
        Ok(())
    }

    /// `ossl_cipher_set_auth_data`.
    fn set_auth_data(&mut self, data: &[u8]) -> Result<(), Failure> {
        if !self.aead() {
            return Err(failure(Class::Cipher, b"AEAD not supported by this cipher"));
        }
        // These look for the key themselves, or keep the data until there is
        // one.
        let looks = matches!(
            self.mode(),
            EVP_CIPH_GCM_MODE | EVP_CIPH_CCM_MODE | EVP_CIPH_OCB_MODE | EVP_CIPH_GCM_SIV_MODE
        ) || self.is_chacha20_poly1305();
        if !self.has_tag() || !(looks || self.keyed) || self.run(data, None).is_none() {
            return Err(failure(
                Class::Cipher,
                b"couldn't set additional authenticated data",
            ));
        }
        Ok(())
    }

    /// `EVP_CIPHER_CTX_ctrl` for one of the `EVP_CTRL_AEAD_*` above: true
    /// when it succeeded.
    ///
    /// # Safety
    ///
    /// `data` is null, or `len` bytes: writable for `GET_TAG`, readable for
    /// `SET_TAG`.
    unsafe fn ctrl(&mut self, what: c_int, len: c_int, data: *mut c_void) -> bool {
        // SAFETY: a live, initialised context, and the caller's contract.
        unsafe { sys::EVP_CIPHER_CTX_ctrl(self.ptr(), what, len, data) > 0 }
    }

    /// `ossl_cipher_get_auth_tag`.
    fn auth_tag(&mut self, len: Option<c_int>) -> Result<Vec<u8>, Failure> {
        let len = len.or(self.tag_len).unwrap_or(16);
        if !self.aead() || !self.has_tag() {
            return Err(failure(
                Class::Cipher,
                b"authentication tag not supported by this cipher",
            ));
        }
        let mut tag = zeroed(size(i64::from(len))?)?;
        // SAFETY: `tag` is `len` writable bytes.
        if !unsafe { self.ctrl(EVP_CTRL_AEAD_GET_TAG, len, tag.as_mut_ptr().cast()) } {
            return Err(failure(
                Class::Cipher,
                b"retrieving the authentication tag failed",
            ));
        }
        Ok(tag)
    }

    /// `ossl_cipher_set_auth_tag`.
    fn set_auth_tag(&mut self, tag: &[u8]) -> Result<(), Failure> {
        let len = len_int(tag)?;
        if !self.aead() || !self.has_tag() {
            return Err(failure(
                Class::Cipher,
                b"authentication tag not supported by this cipher",
            ));
        }
        // SAFETY: `tag` is `len` bytes, which setting a tag only reads.
        if !unsafe { self.ctrl(EVP_CTRL_AEAD_SET_TAG, len, tag.as_ptr().cast_mut().cast()) } {
            return Err(failure(Class::Cipher, b"unable to set AEAD tag"));
        }
        Ok(())
    }

    /// `ossl_cipher_set_auth_tag_len`.
    fn set_tag_len(&mut self, len: c_int) -> Result<(), Failure> {
        if !self.aead() {
            return Err(failure(Class::Cipher, b"AEAD not supported by this cipher"));
        }
        // SAFETY: a null pointer, which sets the length alone.
        if !unsafe { self.ctrl(EVP_CTRL_AEAD_SET_TAG, len, ptr::null_mut()) } {
            return Err(failure(
                Class::Cipher,
                b"unable to set authentication tag length",
            ));
        }
        self.tag_len = Some(len);
        Ok(())
    }

    /// `ossl_cipher_set_iv_length`.
    fn set_iv_len(&mut self, len: c_int) -> Result<(), Failure> {
        if !self.aead() {
            return Err(failure(Class::Cipher, b"cipher does not support AEAD"));
        }
        // SAFETY: a null pointer, which this control does not read.
        if !unsafe { self.ctrl(EVP_CTRL_AEAD_SET_IVLEN, len, ptr::null_mut()) } {
            return Err(failure(Class::Cipher, b"unable to set IV length"));
        }
        self.iv_len = len;
        Ok(())
    }

    /// `ossl_cipher_set_ccm_data_len`: the null input and output that say
    /// how long a CCM message will be.
    fn set_ccm_data_len(&mut self, len: c_int) -> Result<(), Failure> {
        if len < 0 {
            return Err(failure(Class::Cipher, b"invalid length"));
        }
        // CCM reads the length. The others here look for a null input
        // first, and take it as the end of the message; any other mode, OCB
        // with them, would read `len` bytes from it.
        let looks = matches!(
            self.mode(),
            EVP_CIPH_CCM_MODE | EVP_CIPH_GCM_MODE | EVP_CIPH_SIV_MODE | EVP_CIPH_GCM_SIV_MODE
        ) || self.is_chacha20_poly1305();
        if len > 0 && !looks {
            return Err(failure(Class::Cipher, b"cipher takes no data length"));
        }
        let mut written = 0;
        // SAFETY: a live, initialised context, in a mode that reads nothing
        // from a null input, or no bytes to read.
        let ok = unsafe {
            sys::EVP_CipherUpdate(self.ptr(), ptr::null_mut(), &mut written, ptr::null(), len)
        };
        if ok != 1 {
            return Err(failure(Class::Cipher, b""));
        }
        Ok(())
    }
}

impl Contexts {
    /// The cipher whose id is first in `args`; nil is an object with none.
    fn cipher(&mut self, args: &[Arg]) -> Result<&mut Cipher, Failure> {
        if let Some(Arg::Nil) = args.first() {
            return Err(uninitialized());
        }
        self.ciphers
            .get_mut(&id(args, 0)?)
            .ok_or_else(uninitialized)
    }

    fn add_cipher(&mut self, cipher: Cipher) -> Out {
        let id = self.next_id();
        self.ciphers.insert(id, cipher);
        Out::Int(i64::try_from(id).unwrap_or(i64::MAX))
    }

    /// Cipher `id`, taken out for a call that also borrows the heap; the
    /// caller puts it back with [`Contexts::return_cipher`]. One that is
    /// not returned is freed, and its id is then no cipher's.
    pub fn take_cipher(&mut self, id: u64) -> Option<Cipher> {
        self.ciphers.remove(&id)
    }

    /// The other half of [`Contexts::take_cipher`].
    pub fn return_cipher(&mut self, id: u64, cipher: Cipher) {
        self.ciphers.insert(id, cipher);
    }

    /// `ossl_evp_cipher_fetch`: the algorithm a name or a cipher names.
    fn fetch_cipher(&self, arg: &[Arg]) -> Result<Method, Failure> {
        if let Some(Arg::Nil | Arg::Int(_)) = arg.first() {
            if let Some(Arg::Nil) = arg.first() {
                return Err(uninitialized());
            }
            let of = self.ciphers.get(&id(arg, 0)?).ok_or_else(uninitialized)?;
            // SAFETY: a live context's algorithm.
            return unsafe { Method::of(of.algorithm()) };
        }
        let name = cstring(arg, 0)?;
        // SAFETY: `name` is NUL-terminated. What `EVP_get_cipherbyname`
        // answers is static, and what `EVP_CIPHER_fetch` answers is a
        // reference handed over.
        unsafe {
            let known = sys::EVP_get_cipherbyname(name.as_ptr());
            if !known.is_null() {
                return Method::of(known);
            }
            drain_errors();
            let fetched = sys::EVP_CIPHER_fetch(ptr::null_mut(), name.as_ptr(), ptr::null());
            if let Some(fetched) = NonNull::new(fetched) {
                return Ok(Method(fetched));
            }
        }
        let mut message = b"unsupported cipher algorithm: ".to_vec();
        message.extend_from_slice(name.as_bytes());
        Err(failure(Class::Cipher, &message))
    }
}

/// `ossl_cipher_update` on a cipher taken from its heap, or on none.
pub fn update(cipher: Option<&mut Cipher>, data: &[u8]) -> Result<Vec<u8>, Failure> {
    match cipher {
        Some(cipher) if cipher.key_set => cipher.update(data),
        _ => Err(failure(Class::Cipher, b"key not set")),
    }
}

/// The digest at `i`: a name, or a digest context's id.
fn digest(args: &[Arg], i: usize) -> Result<Algorithm, Failure> {
    Ok(match args.get(i) {
        Some(Arg::Int(_)) => Algorithm::Of(id(args, i)?),
        _ => Algorithm::Name(cstring(args, i)?),
    })
}

/// One operation of `ossl_cipher.c` or `ossl_kdf.c`; all but `new`,
/// `ciphers` and the derivations take a cipher's id first.
pub fn call(contexts: &mut Contexts, op: &[u8], args: &[Arg]) -> Result<Out, Failure> {
    sys::init();
    Ok(match op {
        // new(name or a cipher's id): the new cipher's id.
        b"new" => {
            let method = contexts.fetch_cipher(args)?;
            let cipher = Cipher::new(method)?;
            contexts.add_cipher(cipher)
        }
        // copy(id): the copy's id.
        b"copy" => {
            let copy = contexts.cipher(args)?.copy()?;
            contexts.add_cipher(copy)
        }
        b"ciphers" => Out::List(
            object_names(OBJ_NAME_TYPE_CIPHER_METH)
                .into_iter()
                .map(Out::Bytes)
                .collect(),
        ),
        // start(id, 1 to encrypt or 0 to decrypt)
        b"start" => {
            let enc = c_int_at(args, 1)?;
            let cipher = contexts.cipher(args)?;
            if !cipher.init(None, None, enc) {
                return Err(failure(Class::Cipher, b"EVP_CipherInit_ex"));
            }
            cipher.key_set = false;
            Out::Nil
        }
        // ready(id): `update`'s first check, before it converts anything.
        b"ready" => {
            if !contexts.cipher(args).is_ok_and(|cipher| cipher.key_set) {
                return Err(failure(Class::Cipher, b"key not set"));
            }
            Out::Nil
        }
        b"reset" => {
            if !contexts.cipher(args)?.init(None, None, -1) {
                return Err(failure(Class::Cipher, b""));
            }
            Out::Nil
        }
        b"final" => Out::Bytes(contexts.cipher(args)?.finish()?),
        b"name" => {
            let algorithm = contexts.cipher(args)?.algorithm();
            // SAFETY: a live algorithm, whose name it owns.
            Out::Bytes(unsafe { text(EVP_CIPHER_get0_name(algorithm), b"") })
        }
        b"key" => {
            contexts.cipher(args)?.set_key(bytes(args, 1)?)?;
            Out::Nil
        }
        b"iv" => {
            contexts.cipher(args)?.set_iv(bytes(args, 1)?)?;
            Out::Nil
        }
        // key_iv_gen(id, pass, salt or nil, iterations, digest or nil)
        b"key_iv_gen" => {
            let algorithm = match args.get(4) {
                None | Some(Arg::Nil) => None,
                _ => Some(digest(args, 4)?),
            };
            let md = algorithm
                .map(|algorithm| contexts.fetch(&algorithm))
                .transpose()?;
            let iterations = c_int_at(args, 3)?;
            let salt = opt_bytes(args, 2)?;
            // SAFETY: no preconditions; `EVP_md5` is static.
            let md_ptr = md
                .as_ref()
                .map_or_else(|| unsafe { sys::EVP_md5() }, |md| md.md);
            contexts
                .cipher(args)?
                .key_iv_gen(bytes(args, 1)?, salt, iterations, md_ptr)?;
            Out::Nil
        }
        b"authenticated" => Out::Bool(contexts.cipher(args)?.aead()),
        b"auth_data" => {
            contexts.cipher(args)?.set_auth_data(bytes(args, 1)?)?;
            Out::Nil
        }
        // auth_tag(id, length or nil)
        b"auth_tag" => {
            let len = match args.get(1) {
                None | Some(Arg::Nil) => None,
                _ => Some(c_int_at(args, 1)?),
            };
            Out::Bytes(contexts.cipher(args)?.auth_tag(len)?)
        }
        b"set_auth_tag" => {
            contexts.cipher(args)?.set_auth_tag(bytes(args, 1)?)?;
            Out::Nil
        }
        b"set_tag_len" => {
            contexts.cipher(args)?.set_tag_len(c_int_at(args, 1)?)?;
            Out::Nil
        }
        b"iv_len" => Out::Int(contexts.cipher(args)?.iv_len().into()),
        b"set_iv_len" => {
            contexts.cipher(args)?.set_iv_len(c_int_at(args, 1)?)?;
            Out::Nil
        }
        b"key_len" => Out::Int(contexts.cipher(args)?.key_length().into()),
        b"set_key_len" => {
            let len = c_int_at(args, 1)?;
            let ctx = contexts.cipher(args)?.ptr();
            // SAFETY: a live, initialised context.
            if unsafe { sys::EVP_CIPHER_CTX_set_key_length(ctx, len) } != 1 {
                return Err(failure(Class::Cipher, b""));
            }
            Out::Nil
        }
        b"set_padding" => {
            let padding = c_int_at(args, 1)?;
            let ctx = contexts.cipher(args)?.ptr();
            // SAFETY: a live, initialised context.
            if unsafe { sys::EVP_CIPHER_CTX_set_padding(ctx, padding) } != 1 {
                return Err(failure(Class::Cipher, b""));
            }
            Out::Nil
        }
        b"block_size" => {
            let ctx = contexts.cipher(args)?.ptr();
            // SAFETY: a live, initialised context.
            Out::Int(unsafe { sys::EVP_CIPHER_CTX_get_block_size(ctx) }.into())
        }
        b"set_ccm_data_len" => {
            contexts
                .cipher(args)?
                .set_ccm_data_len(c_int_at(args, 1)?)?;
            Out::Nil
        }

        b"pbkdf2_hmac" => pbkdf2_hmac(contexts, args)?,
        b"scrypt" => scrypt(args)?,
        b"hkdf" => hkdf(contexts, args)?,
        _ => {
            return Err(plain(
                Class::Type,
                "__openssl_cipher__: an unknown operation",
            ));
        }
    })
}

/// `pbkdf2_hmac(pass, salt, iterations, length, digest)`.
fn pbkdf2_hmac(contexts: &Contexts, args: &[Arg]) -> Result<Out, Failure> {
    let (pass, salt) = (bytes(args, 0)?, bytes(args, 1)?);
    let (iterations, length) = (c_int_at(args, 2)?, c_int_at(args, 3)?);
    let md = contexts.fetch(&digest(args, 4)?)?;
    let mut out = zeroed(size(i64::from(length))?)?;
    let (pass_len, salt_len) = (len_int(pass)?, len_int(salt)?);
    // SAFETY: a password and salt of the lengths given, a live digest, and
    // `length` writable bytes.
    let ok = unsafe {
        sys::PKCS5_PBKDF2_HMAC(
            pass.as_ptr().cast(),
            pass_len,
            salt.as_ptr(),
            salt_len,
            iterations,
            md.md,
            length,
            out.as_mut_ptr(),
        )
    };
    if ok != 1 {
        return Err(failure(Class::Kdf, b"PKCS5_PBKDF2_HMAC"));
    }
    Ok(Out::Bytes(out))
}

/// `scrypt(pass, salt, [N, r, p].pack("Q3"), length)`: the costs as bytes,
/// since each is any `uint64_t`, which no Fixnum holds.
fn scrypt(args: &[Arg]) -> Result<Out, Failure> {
    let (pass, salt, costs) = (bytes(args, 0)?, bytes(args, 1)?, bytes(args, 2)?);
    let mut each = costs
        .chunks_exact(8)
        .map(|cost| u64::from_ne_bytes(cost.try_into().expect("chunks of 8")));
    let (Some(n), Some(r), Some(p)) = (each.next(), each.next(), each.next()) else {
        return Err(plain(
            Class::Type,
            "__openssl_cipher__: scrypt takes N, r and p",
        ));
    };
    let mut out = zeroed(size(int(args, 3)?)?)?;
    // CRuby sets no limit on the memory the costs ask for, and so neither
    // does this: OpenSSL's own allocation is what fails.
    // SAFETY: a password and salt of the lengths given, and `out`'s own
    // length of writable bytes.
    let ok = unsafe {
        sys::EVP_PBE_scrypt(
            pass.as_ptr().cast(),
            pass.len(),
            salt.as_ptr(),
            salt.len(),
            n,
            r,
            p,
            u64::try_from(usize::MAX).unwrap_or(u64::MAX),
            out.as_mut_ptr(),
            out.len(),
        )
    };
    if ok != 1 {
        return Err(failure(Class::Kdf, b"EVP_PBE_scrypt"));
    }
    Ok(Out::Bytes(out))
}

/// An `EVP_PKEY_CTX`, freed on drop.
struct Derivation(NonNull<sys::EVP_PKEY_CTX>);

impl Drop for Derivation {
    fn drop(&mut self) {
        // SAFETY: this one's alone, freed once, here.
        unsafe { sys::EVP_PKEY_CTX_free(self.0.as_ptr()) }
    }
}

/// `hkdf(ikm, salt, info, length, digest)`.
fn hkdf(contexts: &Contexts, args: &[Arg]) -> Result<Out, Failure> {
    let (ikm, salt, info) = (bytes(args, 0)?, bytes(args, 1)?, bytes(args, 2)?);
    let (ikm_len, salt_len, info_len) = (len_int(ikm)?, len_int(salt)?, len_int(info)?);
    let length = usize::try_from(int(args, 3)?)
        .map_err(|_| plain(Class::Argument, "length must be non-negative"))?;
    let md = contexts.fetch(&digest(args, 4)?)?;
    let mut out = zeroed(length)?;
    // HKDF gives 255 blocks of its digest and no more. OpenSSL says so by
    // failing, but first clears all of the output it was offered.
    if length > 255 * EVP_MAX_MD_SIZE {
        return Err(failure(Class::Kdf, b"EVP_PKEY_derive"));
    }
    let mut written = out.len();
    // SAFETY: no preconditions; null when HKDF is not available.
    let pctx = unsafe { sys::EVP_PKEY_CTX_new_id(sys::EVP_PKEY_HKDF, ptr::null_mut()) };
    let pctx = NonNull::new(pctx)
        .map(Derivation)
        .ok_or_else(|| failure(Class::Kdf, b"EVP_PKEY_CTX_new_id"))?;
    let ctx = pctx.0.as_ptr();
    let check = |status: c_int, what: &[u8]| {
        if status > 0 {
            Ok(())
        } else {
            Err(failure(Class::Kdf, what))
        }
    };
    // SAFETY: a live context, a live digest, inputs of the lengths given,
    // which OpenSSL copies, and `written` writable bytes of `out`.
    unsafe {
        check(sys::EVP_PKEY_derive_init(ctx), b"EVP_PKEY_derive_init")?;
        check(
            sys::EVP_PKEY_CTX_set_hkdf_md(ctx, md.md),
            b"EVP_PKEY_CTX_set_hkdf_md",
        )?;
        check(
            sys::EVP_PKEY_CTX_set1_hkdf_salt(ctx, salt.as_ptr(), salt_len),
            b"EVP_PKEY_CTX_set_hkdf_salt",
        )?;
        check(
            sys::EVP_PKEY_CTX_set1_hkdf_key(ctx, ikm.as_ptr(), ikm_len),
            b"EVP_PKEY_CTX_set_hkdf_key",
        )?;
        check(
            sys::EVP_PKEY_CTX_add1_hkdf_info(ctx, info.as_ptr(), info_len),
            b"EVP_PKEY_CTX_set_hkdf_info",
        )?;
        check(
            sys::EVP_PKEY_derive(ctx, out.as_mut_ptr(), &mut written),
            b"EVP_PKEY_derive",
        )?;
    }
    out.truncate(written);
    Ok(Out::Bytes(out))
}

// The rest of this file calls OpenSSL, which miri cannot run:
// `crates/rosicler-cli/tests/openssl_cipher.rs` covers it.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_buffer_is_zeroed_or_refused_and_freed_as_a_vec() {
        assert!(zeroed(0).unwrap().is_empty());
        let mut buffer = zeroed(100).unwrap();
        assert_eq!(buffer, [0; 100]);
        buffer[99] = 1;
        buffer.truncate(3);
        buffer.extend_from_slice(&[7; 200]);
        assert_eq!(buffer.len(), 203);
        for refused in [usize::MAX, isize::MAX as usize + 1] {
            assert_eq!(zeroed(refused).unwrap_err().class, Class::Memory);
        }
        assert_eq!(size(-1).unwrap_err().class, Class::Argument);
        assert_eq!(size(5).unwrap(), 5);
    }
}
