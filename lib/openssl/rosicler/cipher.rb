# frozen_string_literal: true

# `ossl_cipher.c`: `OpenSSL::Cipher` (#130), over `__openssl_cipher__` and
# `__openssl_cipher_update__` (`rosicler-vm/src/openssl/cipher.rs`), whose
# every answer comes from the system's OpenSSL 3. `stdlib/openssl/cipher.rb`
# is the gem's own Ruby half, on top of this.
#
# The context lives in the heap under an id its object holds in a holder,
# as a digest's does (`openssl/rosicler.rb` says how it is freed). Which
# algorithms there are is OpenSSL's to say: one its loaded providers do not
# offer, as Blowfish without the legacy provider, raises what CRuby raises.
module OpenSSL
  class Cipher
    class CipherError < OpenSSLError; end
    class AuthTagError < CipherError; end

    # Made in C on CRuby, so `Marshal.dump` refuses one.
    Marshal.__opaque_class__(self)

    # :call-seq:
    #    OpenSSL::Cipher.ciphers -> array[string...]
    #
    # Returns the names of all available ciphers in an array.
    def self.ciphers = OpenSSL.__send__(:__cipher__, "ciphers")

    def ciphers = OpenSSL.__send__(:__cipher__, "ciphers")
    private :ciphers

    # :call-seq:
    #    Cipher.new(string) -> cipher
    #
    # The string must contain a valid cipher name like "aes-256-cbc". A list
    # of cipher names is available by calling OpenSSL::Cipher.ciphers.
    def initialize(name)
      raise RuntimeError, "Cipher already initialized!" unless @__ctx__.nil?
      # Not `Cipher`, which is `OpenSSL::Cipher::Cipher` in here once the
      # gem's half has defined that.
      name = OpenSSL::Cipher === name ? name.__send__(:__ctx_id__) : OpenSSL.__send__(:__cstr__, name)
      id = OpenSSL.__send__(:__cipher__, "new", name)
      @__ctx__ = OpenSSL.__send__(:__holder__, id)
      self
    end

    def initialize_copy(other)
      __check_frozen__
      return self if equal?(other)
      # The holder came over with the instance variables; it is the
      # original's, so let go of it before anything can fail.
      @__ctx__ = nil
      id = OpenSSL.__send__(:__cipher__, "copy", other.__send__(:__ctx_id__))
      @__ctx__ = OpenSSL.__send__(:__holder__, id)
      self
    end
    private :initialize_copy

    # :call-seq:
    #    cipher.reset -> self
    #
    # Fully resets the internal state of the Cipher. By using this, the same
    # Cipher instance may be used several times for encryption or decryption
    # tasks.
    def reset
      __call__("reset")
      self
    end

    # :call-seq:
    #    cipher.encrypt -> self
    #
    # Initializes the Cipher for encryption. Call it before any of #key=,
    # #iv=, #random_key, #random_iv and #pkcs5_keyivgen.
    def encrypt
      __call__("start", 1)
      __check_frozen__
      self
    end

    # :call-seq:
    #    cipher.decrypt -> self
    #
    # Initializes the Cipher for decryption. Call it before any of #key=,
    # #iv=, #random_key, #random_iv and #pkcs5_keyivgen.
    def decrypt
      __call__("start", 0)
      __check_frozen__
      self
    end

    # :call-seq:
    #    cipher.pkcs5_keyivgen(pass, salt = nil, iterations = 2048, digest = "MD5") -> nil
    #
    # Generates and sets the key/IV based on a password. Only PKCS5 v1.5
    # compliant, and only for old data: new programs derive a key with
    # OpenSSL::PKCS5 or OpenSSL::KDF.
    def pkcs5_keyivgen(*args)
      unless args.size.between?(1, 4)
        raise ArgumentError, "wrong number of arguments (given #{args.size}, expected 1..4)"
      end
      pass, salt, iterations, digest = args
      pass = IO.__str__(pass)
      unless salt.nil?
        salt = IO.__str__(salt)
        # With the empty `errors` that `ossl_raise` gives it.
        raise OpenSSL.__send__(:__error__, [17, "salt must be an 8-octet string", []]) unless salt.bytesize == 8
      end
      iterations = iterations.nil? ? 2048 : OpenSSL.__send__(:__int__, iterations)
      raise ArgumentError, "iterations must be a positive integer" unless iterations > 0
      digest = OpenSSL.__send__(:__algorithm__, digest) unless digest.nil?
      __call__("key_iv_gen", pass, salt, iterations, digest)
      __check_frozen__
      nil
    end

    # :call-seq:
    #    cipher.update(data [, buffer]) -> string or buffer
    #
    # Encrypts data in a streaming fashion. Hand consecutive blocks of data
    # to the #update method in order to encrypt it. Returns the encrypted
    # data chunk. When done, the output of Cipher#final should be
    # additionally added to the result.
    #
    # If _buffer_ is given, the encryption/decryption result will be written
    # to it. _buffer_ will be resized automatically.
    def update(*args)
      unless args.size == 1 || args.size == 2
        raise ArgumentError, "wrong number of arguments (given #{args.size}, expected 1..2)"
      end
      data, buffer = args
      # The usual call converts nothing, and so leaves every check to the
      # primitive. Otherwise the checks go in the C's order.
      unless String === data && (buffer.nil? || (String === buffer && !buffer.frozen?))
        __call__("ready")
        data = IO.__str__(data)
        unless buffer.nil?
          __call__("name")
          buffer = IO.__str__(buffer)
          raise FrozenError.new("can't modify frozen #{buffer.class}: #{buffer.inspect}", receiver: buffer) if buffer.frozen?
        end
      end
      value = __openssl_cipher_update__(@__ctx__&.first, data, buffer)
      raise OpenSSL.__send__(:__error__, value[1]) if Array === value
      value
    end

    # :call-seq:
    #    cipher.final -> string
    #
    # Returns the remaining data held in the cipher object. Further calls to
    # Cipher#update or Cipher#final are invalid. When decrypting with an
    # authenticated cipher, raises AuthTagError unless the tag, the
    # associated data and the ciphertext belong together: what #update
    # answered is not to be used before this returns.
    def final = __call__("final")

    # :call-seq:
    #    cipher.name -> string
    #
    # Returns the short name of the cipher which may differ slightly from
    # the original name provided.
    def name = __call__("name")

    # :call-seq:
    #    cipher.key = string -> string
    #
    # Sets the cipher key. To generate a key, use OpenSSL::Random or
    # #random_key. Its length must be #key_len.
    def key=(key)
      key = IO.__str__(key)
      __call__("key", key)
      __check_frozen__
      key
    end

    # :call-seq:
    #    cipher.iv = string -> string
    #
    # Sets the cipher IV. Its length must be #iv_len.
    def iv=(iv)
      iv = IO.__str__(iv)
      __call__("iv", iv)
      iv
    end

    # :call-seq:
    #    cipher.authenticated? -> true | false
    #
    # Indicated whether this Cipher instance uses an Authenticated
    # Encryption mode.
    def authenticated? = __call__("authenticated")

    # :call-seq:
    #    cipher.auth_data = string -> string
    #
    # Sets additional authenticated data (AAD), also called associated data,
    # for this Cipher.
    def auth_data=(data)
      data = IO.__str__(data)
      __call__("auth_data", data)
      data
    end

    # :call-seq:
    #    cipher.auth_tag(tag_len = 16) -> string
    #
    # Gets the generated authentication tag. This method is available for
    # AEAD ciphers, and should be called after encryption has been finalized
    # by calling #final.
    def auth_tag(*args)
      if args.size > 1
        raise ArgumentError, "wrong number of arguments (given #{args.size}, expected 0..1)"
      end
      length = args[0]
      length = OpenSSL.__send__(:__int__, length) unless length.nil?
      __call__("auth_tag", length)
    end

    # :call-seq:
    #    cipher.auth_tag = string -> string
    #
    # Sets the authentication tag to verify the integrity of the ciphertext.
    # The tag may be shorter than the cipher's own, so its length is for the
    # caller to check: a forger needs only match the bytes given here.
    def auth_tag=(tag)
      tag = IO.__str__(tag)
      __call__("set_auth_tag", tag)
      tag
    end

    # :call-seq:
    #    cipher.auth_tag_len = integer -> integer
    #
    # Sets the length of the expected authentication tag for this Cipher.
    def auth_tag_len=(length)
      __call__("set_tag_len", OpenSSL.__send__(:__int__, length))
      __check_frozen__
      length
    end

    # :call-seq:
    #    cipher.iv_len -> integer
    #
    # Returns the expected length in bytes for an IV for this Cipher.
    def iv_len = __call__("iv_len")

    # :call-seq:
    #    cipher.iv_len = integer -> integer
    #
    # Sets the IV/nonce length for this Cipher, an AEAD one.
    def iv_len=(length)
      __call__("set_iv_len", OpenSSL.__send__(:__int__, length))
      length
    end

    # :call-seq:
    #    cipher.key_len -> integer
    #
    # Returns the key length in bytes of the Cipher.
    def key_len = __call__("key_len")

    # :call-seq:
    #    cipher.key_len = integer -> integer
    #
    # Sets the key length of the cipher. If the cipher is a fixed length
    # cipher then attempting to set the key length to any value other than
    # the fixed value is an error.
    def key_len=(length)
      __call__("set_key_len", OpenSSL.__send__(:__int__, length))
      length
    end

    # :call-seq:
    #    cipher.block_size -> integer
    #
    # Returns the size in bytes of the blocks on which this Cipher operates.
    def block_size = __call__("block_size")

    # :call-seq:
    #    cipher.padding = 1 or 0
    #
    # Enables or disables padding. By default encryption operations are
    # padded using standard block padding and the padding is checked and
    # removed when decrypting.
    def padding=(padding)
      __call__("set_padding", OpenSSL.__send__(:__int__, padding))
      padding
    end

    # :call-seq:
    #    cipher.ccm_data_len = integer -> integer
    #
    # Sets the total length of the plaintext / ciphertext message that will
    # be processed by #update in CCM mode.
    def ccm_data_len=(length)
      __call__("set_ccm_data_len", OpenSSL.__send__(:__int__, length))
      length
    end

    private

    # The context's id, or nil when there is none, which every primitive
    # refuses as `GetCipher` does.
    def __ctx_id__ = @__ctx__&.first

    def __call__(op, *args)
      value = __openssl_cipher__(op, @__ctx__&.first, *args)
      # No operation on a context answers an Array.
      raise OpenSSL.__send__(:__error__, value[1]) if Array === value
      value
    end

    # `rb_check_frozen`, which CRuby comes to after the call to OpenSSL
    # where a method also sets an instance variable.
    def __check_frozen__
      raise FrozenError.new("can't modify frozen #{self.class}: #{inspect}", receiver: self) if frozen?
    end
  end
end
