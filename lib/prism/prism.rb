# `prism/prism` (#837): the prism gem's C extension, which `prism.rb` loads
# on CRuby. Its Ruby half is the gem's own `lib/`, vendored in `stdlib/`, and
# its C half is the same gem's C library, vendored in
# `crates/byru-parse/vendor/prism/`: `byru-parse/src/serialize.rs` behind six
# primitives. The Prism that parses programs is another copy, of the release
# Ruby 4.0's syntax needs (#130), as CRuby's own is beside this gem.
#
# - `__prism_dump__(kind, source, options)`: Prism's serialization of a
#   source, read back by the gem's `Prism::Serialize` — the route the gem's
#   own FFI backend (`prism/ffi.rb`) takes, so the node objects are built in
#   Ruby by the gem's own code, never by Byru;
# - `__prism_success__(source, options)`: `pm_serialize_parse_success_p`;
# - `__prism_errors__(source, options, format)`:
#   `pm_serialize_parse_errors_format`, for the `raise_error` option;
# - `__prism_query__(kind, string, encoding, version)`: the `StringQuery`
#   predicates;
# - `__prism_version__` and `__prism_ast_version__`: `pm_version` and
#   `pm_ast_version`.
#
# The methods are the extension's (`ext/prism/extension.c`), and the options
# are packed as `prism/ffi.rb` packs them, checked as the extension checks
# them and in its order: each keyword as it is given, before a file is
# opened. Adapted from prism 2.3.0, Copyright 2022-present, Ruby developers,
# under the MIT license (`stdlib/LICENSE/prism/LICENSE.md`).

module Prism
  # The extension refuses to load against another release of the library.
  VERSION = __prism_version__.freeze

  # Releases with the same number have the same nodes and node ids.
  AST_VERSION = __prism_ast_version__

  # A call's keywords, read: `bytes` as `pm_options_read` reads them, and what
  # is not Prism's to act on.
  SerializedOptions = Struct.new(:bytes, :error_format, :filepath, :freeze_result)
  private_constant :SerializedOptions

  class << self
    # In place of `prism.rb`'s own, which on another Ruby than CRuby answers
    # the first node that starts on the callable's line, and on CRuby one with
    # the id its own Prism numbered, which is another node's in this release.
    # A method's or a proc's node is the `def`, block or lambda at the byte its
    # body was compiled from, and nil when the file has none there now or
    # there is no file.
    # ponytail: a frame knows its line and not its node, so one is refused;
    # the upgrade is an offset for each instruction beside `Iseq::lines`.
    remove_method :find
    def find(callable)
      case callable
      when Proc
        method = callable.__ivar_get__(:@__callable__)&.last
        return method && find(method) if callable.__ivar_get__(:@__callable__)
        body = callable
      when Method, UnboundMethod
        body = callable.__found__[6]
        name = callable.original_name
      when Thread::Backtrace::Location
        raise ArgumentError, "a frame's node cannot be found: Byru keeps its line, #{callable.path}:#{callable.lineno}"
      else
        raise ArgumentError, "Expected a Method, UnboundMethod, Proc, or Thread::Backtrace::Location, got #{callable.class}"
      end

      file, = callable.source_location
      return unless file && (offset = __source_offset__(body)) && File.readable?(file)
      result = parse_file(file)
      return unless result.success?
      result.value.breadth_first_search do |node|
        next unless node.start_offset == offset
        case node
        when DefNode then name == node.name
        when BlockNode, LambdaNode then true
        end
      end
    end

    # Mirror the extension's Prism.dump.
    def dump(source, **options)
      __prism_check_string__(source)
      __prism_dump_string__(source, __prism_options__(options))
    end

    # Mirror the extension's Prism.dump_file.
    def dump_file(filepath, **options)
      __prism_with_file__(filepath, options) { |source, read| __prism_dump_string__(source, read) }
    end

    # Mirror the extension's Prism.lex.
    def lex(code, **options)
      __prism_check_string__(code)
      __prism_lex__(code, __prism_options__(options))
    end

    # Mirror the extension's Prism.lex_file.
    def lex_file(filepath, **options)
      __prism_with_file__(filepath, options) { |source, read| __prism_lex__(source, read) }
    end

    # Mirror the extension's Prism.parse.
    def parse(code, **options)
      __prism_check_string__(code)
      __prism_parse__(code, __prism_options__(options))
    end

    # Mirror the extension's Prism.parse_file.
    def parse_file(filepath, **options)
      __prism_with_file__(filepath, options) { |source, read| __prism_parse__(source, read) }
    end

    # Mirror the extension's Prism.parse_stream: lines read with `gets`, as
    # `pm_parse_stream` reads them, stopping at an `__END__` line so the rest
    # stays in the stream.
    # ponytail: Prism reads on past `__END__` when it ends an unterminated
    # heredoc; that needs the parser's lexer state, so it is not done here.
    def parse_stream(stream, **options)
      read = __prism_options__(options)
      source = +""
      while (line = String.try_convert(stream.gets(4090)))
        source << line
        break if line == "__END__" || line == "__END__\n" || line == "__END__\r\n"
        break if stream.eof?
      end
      __prism_parse__(source, read)
    end

    # Mirror the extension's Prism.parse_comments.
    def parse_comments(code, **options)
      __prism_check_string__(code)
      __prism_comments__(code, __prism_options__(options))
    end

    # Mirror the extension's Prism.parse_file_comments.
    def parse_file_comments(filepath, **options)
      __prism_with_file__(filepath, options) { |source, read| __prism_comments__(source, read) }
    end

    # Mirror the extension's Prism.parse_lex.
    def parse_lex(code, **options)
      __prism_check_string__(code)
      __prism_parse_lex__(code, __prism_options__(options))
    end

    # Mirror the extension's Prism.parse_lex_file.
    def parse_lex_file(filepath, **options)
      __prism_with_file__(filepath, options) { |source, read| __prism_parse_lex__(source, read) }
    end

    # Mirror the extension's Prism.parse_success?.
    def parse_success?(code, **options)
      __prism_check_string__(code)
      __prism_parses__(code, __prism_options__(options))
    end

    # Mirror the extension's Prism.parse_failure?.
    def parse_failure?(code, **options)
      !parse_success?(code, **options)
    end

    # Mirror the extension's Prism.parse_file_success?.
    def parse_file_success?(filepath, **options)
      __prism_with_file__(filepath, options) { |source, read| __prism_parses__(source, read) }
    end

    # Mirror the extension's Prism.parse_file_failure?.
    def parse_file_failure?(filepath, **options)
      !parse_file_success?(filepath, **options)
    end

    # Mirror the extension's Prism.profile: parse, and build nothing.
    def profile(source, **options)
      __prism_check_string__(source)
      __prism_parses__(source, __prism_options__(options))
      nil
    end

    # Mirror the extension's Prism.profile_file.
    def profile_file(filepath, **options)
      __prism_with_file__(filepath, options) { |source, read| __prism_parses__(source, read) }
      nil
    end

    private

    def __prism_dump_string__(source, options)
      __prism_raise_errors__(source, options)
      dumped = __prism_dump__(0, source, options.bytes)
      dumped.freeze if options.freeze_result
      dumped
    end

    def __prism_lex__(source, options)
      result = Serialize.load_lex(source, __prism_dump__(1, source, options.bytes), options.freeze_result)
      __prism_raise_errors__(source, options) if result.failure?
      result
    end

    def __prism_parse__(source, options)
      result = Serialize.load_parse(source, __prism_dump__(0, source, options.bytes), options.freeze_result)
      __prism_raise_errors__(source, options) if result.failure?
      result
    end

    def __prism_parse_lex__(source, options)
      result = Serialize.load_parse_lex(source, __prism_dump__(2, source, options.bytes), options.freeze_result)
      __prism_raise_errors__(source, options) if result.failure?
      result
    end

    def __prism_comments__(source, options)
      __prism_raise_errors__(source, options)
      Serialize.load_parse_comments(source, __prism_dump__(3, source, options.bytes), options.freeze_result)
    end

    def __prism_parses__(source, options)
      return true if __prism_success__(source, options.bytes)
      __prism_raise_errors__(source, options)
      false
    end

    # The extension's `check_raise_error_option`: with `raise_error` given,
    # a source's errors as the exception Ruby would raise for them.
    def __prism_raise_errors__(source, options)
      return unless options.error_format
      level, text = __prism_errors__(source, options.bytes, options.error_format)
      return unless level

      encoding, _, message = text.partition("\0".b)
      message.force_encoding(level == 2 ? Encoding.find("locale") : encoding)
      error =
        case level
        when 0 then SyntaxError.new(message)
        when 1 then ArgumentError.new(message)
        when 2 then LoadError.new(message)
        when 3 then SystemStackError.new(message)
        when 4 then Encoding::CompatibilityError.new(message)
        end
      error.instance_variable_set(:@path, options.filepath || "") if level == 0
      error.instance_variable_set(:@path, nil) if level == 2
      raise error
    end

    # The extension's `check_string`.
    def __prism_check_string__(value)
      return if String === value
      raise TypeError, "wrong argument type #{value.class} (expected String)"
    end

    # A file's source, read as the extension's `file_options` reads it: the
    # path converted as `rb_get_path` converts one, the keywords read, and
    # then the file, with the path as the `filepath` option.
    def __prism_with_file__(filepath, options)
      path = String.new(File.path(filepath))
      read = __prism_options__(options, path)
      source = begin
        File.binread(path)
      rescue SystemCallError => error
        raise error.class, path
      end
      yield source, read
    end

    # The extension's `build_options`: the keywords read in the order given,
    # each one it knows, nil the same as not given, and packed as
    # `pm_options_read` reads them.
    def __prism_options__(options, filepath = nil)
      line = 1
      encoding = ""
      encoding_locked = 0
      frozen_string_literal = 0
      command_line = 0
      version = __prism_version_option__("nearest")
      main_script = 0
      partial_script = 0
      freeze_result = false
      attach_comments = 0
      scopes = nil
      error_format = nil

      options.each do |key, value|
        case key
        when :filepath
          unless value.nil?
            __prism_check_string__(value)
            filepath ||= value
          end
        when :encoding
          if value == false
            encoding_locked = 1
          elsif !value.nil?
            encoding = Encoding === value ? value : Encoding.find(value)
            raise ArgumentError, "invalid source encoding" unless encoding.ascii_compatible?
            encoding = encoding.name
          end
        when :line
          line = __prism_line__(value) unless value.nil?
        when :frozen_string_literal
          frozen_string_literal = value ? 1 : -1 unless value.nil?
        when :version
          version = __prism_version_option__(value) unless value.nil?
        when :scopes
          scopes = __prism_scopes__(value) unless value.nil?
        when :command_line
          command_line = __prism_command_line__(value) unless value.nil?
        when :main_script
          main_script = value ? 1 : 0
        when :partial_script
          partial_script = value ? 1 : 0
        when :freeze
          freeze_result = value ? true : false
        when :attach_comments
          attach_comments = value ? 1 : 0
        when :raise_error
          error_format = __prism_error_format__(value) unless value.nil?
        else
          raise ArgumentError, "unknown keyword: #{key}"
        end
      end

      path = filepath ? String.new(filepath) : ""
      bytes = [
        path.bytesize, path.b, line, encoding.bytesize, encoding.b,
        frozen_string_literal, command_line, version, encoding_locked,
        main_script, partial_script, freeze_result ? 1 : 0, attach_comments
      ].pack("La*lLa*cC7")
      bytes << (scopes || [0].pack("L"))
      SerializedOptions.new(bytes, error_format, filepath && path, freeze_result)
    end

    # `NUM2INT`.
    def __prism_line__(value)
      line = Integer.try_convert(value)
      if line.nil?
        given = value == true || value == false ? value.to_s : value.class
        raise TypeError, "no implicit conversion of #{given} into Integer"
      end
      return line if line >= -2**31 && line < 2**31
      raise RangeError, "bignum too big to convert into 'long'" unless line >= -2**63 && line < 2**63
      raise RangeError, "integer #{line} too #{line < 0 ? "small" : "big"} to convert to 'int'"
    end

    # The extension's `build_options_scopes`.
    def __prism_scopes__(scopes)
      raise TypeError, "wrong argument type #{scopes.class} (expected Array)" unless Array === scopes
      bytes = [scopes.length].pack("L")
      scopes.each do |scope|
        locals = nil
        forwarding = 0
        case scope
        when Array
          locals = scope
        when Scope
          locals = scope.locals
          raise TypeError, "wrong argument type #{locals.class} (expected Array)" unless Array === locals
          names = scope.forwarding
          raise TypeError, "wrong argument type #{names.class} (expected Array)" unless Array === names
          names.each do |forward|
            raise TypeError, "wrong argument type #{forward.class} (expected Symbol)" unless Symbol === forward
            case forward
            when :*     then forwarding |= 0x1
            when :**    then forwarding |= 0x2
            when :&     then forwarding |= 0x4
            when :"..." then forwarding |= 0x8
            else raise ArgumentError, "invalid forwarding value: #{forward}"
            end
          end
        else
          raise TypeError, "wrong argument type #{scope.class} (expected Array or Prism::Scope)"
        end

        bytes << [locals.length, forwarding].pack("LC")
        locals.each do |local|
          raise TypeError, "wrong argument type #{local.class} (expected Symbol)" unless Symbol === local
          name = local.name
          bytes << [name.bytesize, name.b].pack("La*")
        end
      end
      bytes
    end

    def __prism_command_line__(command_line)
      __prism_check_string__(command_line)
      command_line.each_char.inject(0) do |value, char|
        case char
        when "a" then value | 0b000001
        when "e" then value | 0b000010
        when "l" then value | 0b000100
        when "n" then value | 0b001000
        when "p" then value | 0b010000
        when "x" then value | 0b100000
        else raise ArgumentError, "invalid command line flag: '#{char}'"
        end
      end
    end

    # `true` is formatted for `$stderr`: in color on a terminal, bold there
    # under `NO_COLOR`, and plain elsewhere.
    def __prism_error_format__(value)
      case value
      when true
        return 1 unless $stderr.respond_to?(:tty?) && $stderr.tty?
        no_color = ENV["NO_COLOR"]
        no_color.nil? || no_color.empty? ? 3 : 2
      when :plain then 1
      when :style then 2
      when :color then 3
      when Symbol
        raise ArgumentError, "invalid raise_error value: #{value}"
      else
        raise TypeError, "wrong argument type #{value.class} (expected Symbol)"
      end
    end

    # A version's number in `pm_options_version_t`, 0 the newest Prism knows.
    # "current" is RUBY_VERSION's, which Prism must know, and "nearest", the
    # default, is it or the closest Prism has.
    def __prism_version_option__(version)
      __prism_check_string__(version)
      case version
      when "current"
        __prism_version_number__(RUBY_VERSION) || raise(CurrentVersionError, RUBY_VERSION)
      when "nearest"
        __prism_version_number__(RUBY_VERSION) || 0
      else
        __prism_version_number__(version) || raise(ArgumentError, "invalid version: #{version}")
      end
    end

    # `pm_options_version_parse`. `match?`, so the caller's `$~` stays.
    def __prism_version_number__(version)
      if version == "latest" then 0
      elsif /\A3\.3(\.\d+)?\z/.match?(version) then 1
      elsif /\A3\.4(\.\d+)?\z/.match?(version) then 2
      elsif /\A(?:3\.5|4\.0)(\.\d+)?\z/.match?(version) then 3
      elsif /\A4\.1(\.\d+)?\z/.match?(version) then 4
      end
    end
  end

  class StringQuery
    class << self
      # Mirrors the extension's StringQuery::local?.
      def local?(string, version: nil)
        __prism_query_answer__(0, string, version)
      end

      # Mirrors the extension's StringQuery::constant?.
      def constant?(string, version: nil)
        __prism_query_answer__(1, string, version)
      end

      # Mirrors the extension's StringQuery::method_name?.
      def method_name?(string, version: nil)
        __prism_query_answer__(2, string, version)
      end

      # Mirrors the extension's StringQuery::keyword?.
      def keyword?(string, version: nil)
        __prism_query_answer__(3, string, version)
      end

      private

      def __prism_query_answer__(kind, string, version)
        unless String === string
          raise TypeError, "wrong argument type #{string.class} (expected String)"
        end
        wanted = version.nil? ? "nearest" : String.try_convert(version)
        raise TypeError, "no implicit conversion of #{version.class} into String" if wanted.nil?
        raise ArgumentError, "string contains null byte" if wanted.b.include?("\0")
        # The Ruby this one is, whose syntax Prism knows.
        wanted = RUBY_VERSION if wanted == "nearest" || wanted == "current"
        # An empty name is no version; to the primitive it is the newest.
        case wanted.empty? ? -2 : __prism_query__(kind, string, string.encoding.name, wanted)
        when 1 then true
        when 0 then false
        when -2 then raise ArgumentError, "invalid version: #{version}"
        else raise ArgumentError, "Invalid or non ascii-compatible encoding"
        end
      end
    end
  end
end
