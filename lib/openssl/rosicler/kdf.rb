# frozen_string_literal: true

# `ossl_kdf.c`: `OpenSSL::KDF` (#130), over `__openssl_cipher__`
# (`rosicler-vm/src/openssl/cipher.rs`), which has OpenSSL derive every
# byte. `stdlib/openssl/pkcs5.rb`, the gem's `OpenSSL::PKCS5`, is on top of
# this.
#
# Each takes its keywords as `rb_scan_args` and `rb_get_kwargs` do, so the
# arity is CRuby's -1 and a missing keyword is reported in its words.
module OpenSSL
  module KDF
    class KDFError < OpenSSLError; end

    module_function

    # :call-seq:
    #    KDF.pbkdf2_hmac(pass, salt:, iterations:, length:, hash:) -> aString
    #
    # PKCS #5 PBKDF2 (Password-Based Key Derivation Function 2) in
    # combination with HMAC. Takes _pass_, _salt_ and _iterations_, and then
    # derives a key of _length_ bytes.
    def pbkdf2_hmac(*args, **options)
      pass, salt, iterations, length, hash =
        OpenSSL.__send__(:__keywords__, args, options, %i[salt iterations length hash])
      pass = IO.__str__(pass)
      salt = IO.__str__(salt)
      iterations = OpenSSL.__send__(:__int__, iterations)
      length = OpenSSL.__send__(:__int__, length)
      hash = OpenSSL.__send__(:__algorithm__, hash)
      OpenSSL.__send__(:__cipher__, "pbkdf2_hmac", pass, salt, iterations, length, hash)
    end

    # :call-seq:
    #    KDF.scrypt(pass, salt:, N:, r:, p:, length:) -> aString
    #
    # Derives a key from _pass_ using given parameters with the scrypt
    # password-based key derivation function, designed to be memory-hard
    # (RFC 7914).
    def scrypt(*args, **options)
      pass, salt, n, r, p, length =
        OpenSSL.__send__(:__keywords__, args, options, %i[salt N r p length])
      pass = IO.__str__(pass)
      salt = IO.__str__(salt)
      costs = [n, r, p].map { |cost| OpenSSL.__send__(:__uint64__, cost) }.pack("Q3")
      length = OpenSSL.__send__(:__length__, length)
      OpenSSL.__send__(:__cipher__, "scrypt", pass, salt, costs, length)
    end

    # :call-seq:
    #    KDF.hkdf(ikm, salt:, info:, length:, hash:) -> String
    #
    # HMAC-based Extract-and-Expand Key Derivation Function (HKDF) as
    # specified in RFC 5869.
    def hkdf(*args, **options)
      ikm, salt, info, length, hash =
        OpenSSL.__send__(:__keywords__, args, options, %i[salt info length hash])
      ikm = IO.__str__(ikm)
      salt = IO.__str__(salt)
      info = IO.__str__(info)
      length = OpenSSL.__send__(:__length__, length)
      raise ArgumentError, "length must be non-negative" if length < 0
      hash = OpenSSL.__send__(:__algorithm__, hash)
      OpenSSL.__send__(:__cipher__, "hkdf", ikm, salt, info, length, hash)
    end
  end
end
