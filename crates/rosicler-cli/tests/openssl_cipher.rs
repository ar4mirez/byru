//! `OpenSSL::Cipher`, `OpenSSL::KDF` and `OpenSSL::PKCS5` (#130):
//! `lib/openssl/rosicler/{cipher,kdf}.rb` over
//! `crates/rosicler-vm/src/openssl/cipher.rs`.
//!
//! `fixtures/openssl_cipher/openssl_cipher.rb` checks the vectors NIST and
//! the RFCs publish, and then walks the methods and their errors: what
//! authentication refuses, the lengths, the order of calls, copies, and that
//! nothing secret is shown. Its output must be what ruby 4.0.9 prints,
//! `openssl_cipher.out` (regenerate it with `ruby openssl_cipher.rb >
//! openssl_cipher.out` in that directory). It prints nothing that depends on
//! the OpenSSL release.
//!
//! The rest of this file is what no fixture of CRuby's can hold: the calls
//! that end it with a segmentation fault, or that it lets through, and how a
//! context is freed.

use std::path::PathBuf;
use std::process::Command;

const ROSICLER: &str = env!("CARGO_BIN_EXE_rosicler");

fn rosicler(script: &str) -> String {
    let output = Command::new(ROSICLER)
        .args(["-ropenssl", "-e", script])
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "rosicler failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).into_owned()
}

#[test]
fn ciphers_match_the_published_vectors_and_ruby() {
    let fixtures = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/openssl_cipher");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(fixtures.join("openssl_cipher.rb"))
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "rosicler failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let actual = String::from_utf8_lossy(&output.stdout);
    let expected =
        std::fs::read_to_string(fixtures.join("openssl_cipher.out")).expect("the .out is readable");
    let differ: Vec<_> = actual
        .lines()
        .zip(expected.lines())
        .filter(|(actual, expected)| actual != expected || actual.starts_with("MISMATCH"))
        .collect();
    assert!(differ.is_empty(), "{differ:#?}");
    assert_eq!(actual.lines().count(), expected.lines().count());
}

/// Every cipher OpenSSL lists, and those it has without listing them (SIV,
/// ciphertext stealing, inverse wraps), against every call that takes a length or a
/// pointer, keyed and not. CRuby ends with a segmentation fault on
/// `ccm_data_len=` for most ciphers, on `auth_data=` for the TLS record ones
/// and, with OpenSSL 4.1, on `auth_data=` before a key for SIV; each must be an
/// error here. Whatever round trips must come back.
#[test]
fn no_call_reads_or_writes_out_of_bounds_for_any_cipher() {
    let out = rosicler(
        r##"
        calls = {
          aad: ->(c) { c.auth_data = "a" * 32 }, no_aad: ->(c) { c.auth_data = "" },
          ccm: ->(c) { c.ccm_data_len = 32 }, ccm0: ->(c) { c.ccm_data_len = 0 },
          tag: ->(c) { c.auth_tag }, tag_big: ->(c) { c.auth_tag(4096) },
          set_tag: ->(c) { c.auth_tag = "t" * 16 }, set_tag_big: ->(c) { c.auth_tag = "t" * 4096 },
          tag_len: ->(c) { c.auth_tag_len = 1 << 30 }, iv_len: ->(c) { c.iv_len = 128; c.iv = "i" * 128 },
          key_len: ->(c) { c.key_len = 1 << 20; c.key = "k" * (1 << 20) },
          empty: ->(c) { c.update("") }, one: ->(c) { c.update("x") }, block: ->(c) { c.update("x" * 32) },
          odd: ->(c) { c.update("x" * 77, +"") }, final: ->(c) { c.final; c.final },
          keyivgen: ->(c) { c.pkcs5_keyivgen("p") }
        }
        ran = 0
        trips = 0
        unlisted = %w[aes-128-siv aes-256-siv aes-128-gcm-siv aes-256-gcm-siv aes-128-cbc-cts
                      aes-128-wrap-inv aes-128-wrap-pad-inv sm4-gcm sm4-ccm sm4-xts null
                      aes-128-cbc-hmac-sha1-etm aes-256-cbc-hmac-sha512-etm ascon-aead128]
        (OpenSSL::Cipher.ciphers.map(&:downcase) | unlisted).each do |name|
          start = lambda do |direction, keyed|
            c = OpenSSL::Cipher.new(name).__send__(direction)
            if keyed
              c.key = (0...c.key_len).map { |i| (i * 7 + 1) % 256 }.pack("C*")
              c.iv = "i" * c.iv_len if c.iv_len > 0
            end
            c
          end
          begin
            OpenSSL::Cipher.new(name)
          rescue OpenSSL::Cipher::CipherError
            next
          end
          calls.each_value do |call|
            [:encrypt, :decrypt].product([true, false]) do |direction, keyed|
              ran += 1
              c = start.(direction, keyed) rescue next
              begin
                call.(c)
              rescue OpenSSL::Cipher::CipherError, ArgumentError
              end
            end
          end
          [0, 1, 8, 16, 24, 48, 1000].each do |n|
            c = start.(:encrypt, true)
            data = "d" * n
            sealed = (c.update(data) + c.final) rescue next
            d = start.(:decrypt, true)
            begin
              d.auth_tag = c.auth_tag(name.include?("ccm") ? 12 : 16)
            rescue OpenSSL::Cipher::CipherError
            end
            back = d.update(sealed)
            back += d.final unless name.include?("wrap") || name.include?("ccm")
            back == data ? trips += 1 : puts("#{name} #{n}: #{back.bytesize} bytes back")
          rescue OpenSSL::Cipher::CipherError => e
            puts "#{name} #{n}: #{e.class} #{e.message}"
          end
        end
        p ran > 5000, trips > 400
        "##,
    );
    assert_eq!(out, "true\ntrue\n");
}

/// The TLS record ciphers share AEAD's flag, and OpenSSL ignores a tag set
/// on them and leaves one asked for unwritten: CRuby reports both as done.
#[test]
fn a_cipher_without_a_tag_does_not_pretend_to_have_one() {
    let out = rosicler(
        r##"
        name = "aes-128-cbc-hmac-sha1"
        return puts("absent") unless (OpenSSL::Cipher.new(name) rescue nil)
        [-> (c) { c.auth_tag }, ->(c) { c.auth_tag = "t" * 16 }, ->(c) { c.auth_data = "a" * 16 }].each do |call|
          c = OpenSSL::Cipher.new(name).decrypt
          c.key = "k" * 16
          p call.(c)
        rescue OpenSSL::Cipher::CipherError
          puts "refused"
        end
        "##,
    );
    assert!(
        out == "refused\nrefused\nrefused\n" || out == "absent\n",
        "{out}"
    );
}

/// `EVP_BytesToKey` derives an algorithm's default lengths: with a longer
/// iv asked for, CRuby gives OpenSSL bytes of its stack nobody wrote. So it
/// does with a digest OpenSSL refuses to derive from, as newer releases do
/// SHAKE: either it derives, and the same each time, or it is an error.
#[test]
fn pkcs5_keyivgen_never_sets_bytes_it_did_not_derive() {
    let out = rosicler(
        r##"
        [12, 16, 64, 128].each do |length|
          c = OpenSSL::Cipher.new("aes-256-gcm").encrypt
          c.iv_len = length
          c.pkcs5_keyivgen("password")
          puts "#{length} #{c.update("x").bytesize}"
        rescue OpenSSL::Cipher::CipherError => e
          puts "#{length} #{e.message}"
        end
        answers = (0...20).map do |i|
          c = OpenSSL::Cipher.new("aes-256-cbc").encrypt
          c.update("x") rescue nil
          OpenSSL::KDF.hkdf("k", salt: "#{i}", info: "", length: 500, hash: "sha1")
          c.pkcs5_keyivgen("password", nil, 1, "shake128")
          c.update("x" * 16)
        rescue OpenSSL::Cipher::CipherError
          :refused
        end
        p answers.uniq.size
        "##,
    );
    let refused = "pkcs5_keyivgen derives only the cipher's default key and iv lengths";
    assert_eq!(
        out,
        format!("12 1\n16 {refused}\n64 {refused}\n128 {refused}\n1\n")
    );
}

/// 30,000 contexts made, copied, abandoned after a failure and dropped, in
/// the memory a few hundred take: each is freed, and freed once, or the
/// allocator would say so.
#[test]
fn contexts_are_freed_once_however_their_objects_end() {
    let out = rosicler(
        r##"
        def rss = File.read("/proc/self/statm").split[1].to_i * 4096
        def round(n)
          n.times do |i|
            c = OpenSSL::Cipher.new("aes-256-gcm").encrypt
            c.key = "k" * 32
            c.iv = "n" * 12
            c.update("data")
            d = c.dup
            c.clone.final
            d.final
            d.update("after") rescue nil
            OpenSSL::Cipher.new("no-such-cipher") rescue nil
            begin
              c.key = "short"
            rescue ArgumentError
            end
            begin
              c.__send__(:initialize_copy, OpenSSL::Cipher.allocate)
            rescue RuntimeError
            end
            begin
              c.final
            rescue RuntimeError
            end
            OpenSSL::KDF.hkdf("k", salt: "", info: "", length: 1 << 20, hash: "sha1") rescue nil
          end
          GC.start
        end
        round(1_000)
        before = File.exist?("/proc/self/statm") ? rss : nil
        round(9_000)
        grown = before ? rss - before : 0
        puts grown < 8 << 20 ? "freed" : "grew by #{grown}"
        "##,
    );
    assert_eq!(out, "freed\n");
}

/// Threads of a Ractor share a cipher as they share any object. A cipher,
/// a digest or an HMAC sent to another Ractor arrives without its context,
/// which stays with the heap that made it: using it, a copy of it or a call
/// given it raises, and never reaches one of the receiver's own objects,
/// however many of them there are.
#[test]
fn threads_and_ractors() {
    let out = rosicler(
        r##"
        def cipher(key)
          c = OpenSSL::Cipher.new("aes-256-ctr").encrypt
          c.key = key
          c.iv = "i" * 16
          c
        end

        def make(kind)
          case kind
          when :cipher then cipher("r" * 32)
          when :digest then OpenSSL::Digest.new("sha256")
          when :hmac then OpenSSL::HMAC.new("r", "sha256")
          end
        end

        def feed(kind, object, data) = kind == :cipher ? object.update(data) : object.update(data).digest

        def refusals(kind, got)
          calls =
            case kind
            when :cipher
              [-> { got.update("abc") }, -> { got.final }, -> { got.key = "x" * 32 }, -> { got.iv = "x" * 16 },
               -> { got.decrypt }, -> { got.reset }, -> { got.dup }, -> { OpenSSL::Cipher.new(got) }]
            when :digest
              [-> { got.update("abc") }, -> { got.digest }, -> { got.reset }, -> { got.dup },
               -> { OpenSSL::Digest.new(got) }, -> { OpenSSL::HMAC.new("k", got) },
               -> { cipher("k" * 32).pkcs5_keyivgen("p", nil, 1, got) },
               -> { OpenSSL::KDF.hkdf("k", salt: "", info: "", length: 8, hash: got) },
               -> { OpenSSL::KDF.pbkdf2_hmac("k", salt: "", iterations: 1, length: 8, hash: got) }]
            when :hmac
              [-> { got.update("abc") }, -> { got.digest }, -> { got.reset }, -> { got.dup }]
            end
          calls.map do |call|
            call.call
            "answered"
          rescue => e
            "#{e.class}: #{e.message}"
          end
        end

        sent = { cipher: cipher("m" * 32), digest: OpenSSL::Digest.new("sha256"), hmac: OpenSSL::HMAC.new("m", "sha256") }
        sent.each do |kind, object|
          receiver = Ractor.new(kind) do |kind|
            own = Array.new(64) { make(kind) }
            before = own.map { |o| feed(kind, o, "before") }
            refused = refusals(kind, Ractor.receive)
            [refused, before, own.map { |o| feed(kind, o, "after") }]
          end
          receiver.send(object)
          refused, *outputs = receiver.value
          alone = make(kind)
          puts refused.tally.map { |message, times| "#{times} #{message}" }
          p outputs == ["before", "after"].map { |data| [feed(kind, alone, data)] * 64 }
        end

        key, iv = "k" * 32, "n" * 12
        seal = lambda do |text|
          c = OpenSSL::Cipher.new("aes-256-gcm").encrypt
          c.key = key
          c.iv = iv
          c.update(text) + c.final + c.auth_tag
        end
        texts = (0...200).map { |i| "message #{i}" * (i % 7) }
        alone = texts.map(&seal)
        p texts.each_slice(25).map { |slice| Thread.new { slice.map(&seal) } }.flat_map(&:value) == alone
        shared = OpenSSL::Cipher.new("aes-256-ctr").encrypt
        shared.key = key
        shared.iv = "i" * 16
        p 8.times.map { Thread.new { 200.times.sum { shared.update("abc").bytesize } } }.sum(&:value)
        in_ractors = 3.times.map do
          Ractor.new do
            300.times.map do
              c = OpenSSL::Cipher.new("aes-256-gcm").encrypt
              c.key = "k" * 32
              c.iv = "n" * 12
              c.update("message 0") + c.final + c.auth_tag
            end.uniq
          end
        end
        p in_ractors.map(&:value).uniq == [[seal.("message 0")]]
        "##,
    );
    assert_eq!(
        out,
        "1 OpenSSL::Cipher::CipherError: key not set\n\
         7 RuntimeError: Cipher not initialized!\ntrue\n\
         9 RuntimeError: Digest CTX wasn't initialized!\ntrue\n\
         4 RuntimeError: HMAC wasn't initialized\ntrue\n\
         true\n4800\ntrue\n"
    );
}

/// The legacy provider's ciphers are listed and are not there: the error is
/// CRuby's, and says so.
#[test]
fn a_cipher_of_a_provider_that_is_not_loaded_is_refused() {
    let out = rosicler(
        r##"
        %w[bf-cbc rc4 des-cbc].each do |name|
          OpenSSL::Cipher.new(name)
          puts "loaded"
        rescue OpenSSL::Cipher::CipherError => e
          puts e.message[/\A(EVP_CipherInit_ex|unsupported cipher algorithm)/]
        end
        "##,
    );
    assert!(
        out.lines().all(|line| [
            "loaded",
            "EVP_CipherInit_ex",
            "unsupported cipher algorithm"
        ]
        .contains(&line)),
        "{out}"
    );
    assert_eq!(out.lines().count(), 3);
}

/// Encrypted export is not written yet, so a key exported with a cipher is
/// refused by every key type, and never comes back unencrypted.
#[test]
fn a_private_key_exported_with_a_cipher_is_never_written_unencrypted() {
    let out = rosicler(
        r##"
        params = OpenSSL::PKey.generate_parameters("DSA",
          { "dsa_paramgen_bits" => 1024, "dsa_paramgen_q_bits" => 160 })
        keys = [OpenSSL::PKey::RSA.new(2048), OpenSSL::PKey::EC.generate("prime256v1"),
          OpenSSL::PKey.generate_key(params)]
        keys.each do |key|
          names = %i[export to_pem]
          names << :to_s unless OpenSSL::PKey::EC === key
          names.each do |name|
            answer = :nothing
            begin
              answer = key.public_send(name, OpenSSL::Cipher.new("aes-256-cbc"), "secret")
            rescue NotImplementedError => e
              puts "#{key.class}##{name} #{answer} #{e.message}"
            end
            pem = key.public_send(name)
            puts pem.lines.first
            p pem.lines[1..-2].join.unpack1("m") == key.to_der
          end
          # A public key has nothing to encrypt, so the cipher is ignored.
          public_key = OpenSSL::PKey.read(key.public_to_der)
          names.each do |name|
            pem = public_key.public_send(name, OpenSSL::Cipher.new("aes-256-cbc"), "secret")
            puts "public #{public_key.class}##{name} #{pem.lines.first}"
            p pem == public_key.export
          end
        end
        "##,
    );
    let mut expected = String::new();
    for (class, names) in [
        ("RSA", &["export", "to_pem", "to_s"][..]),
        ("EC", &["export", "to_pem"]),
        ("DSA", &["export", "to_pem", "to_s"]),
    ] {
        for name in names {
            expected.push_str(&format!(
                "OpenSSL::PKey::{class}#{name} nothing \
                 encrypted PEM export is not supported on Rosicler yet\n\
                 -----BEGIN {class} PRIVATE KEY-----\ntrue\n"
            ));
        }
        for name in names {
            expected.push_str(&format!(
                "public OpenSSL::PKey::{class}#{name} -----BEGIN PUBLIC KEY-----\ntrue\n"
            ));
        }
    }
    assert_eq!(out, expected);
}
