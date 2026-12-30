# frozen_string_literal: true
#
# json 3's parser: what `ext/json/ext/parser/parser.c` defines at json 3.3.2.
# `json/ext/parser.rb` requires this file in an app that locks json 3, whose
# Ruby half is upstream's, in `stdlib/gems/json-3.3.2/`.
#
# The grammar is `__json_run__`, in `crates/byru-vm/src/json3.rs`. It parses a
# whole document in one call, or stops where only Ruby can go on: to call an
# `on_load` proc or a `decimal_class`, and at the end of what a
# `JSON::ResumableParser` has been given. A parse that stops keeps the C
# parser's two stacks here, in a Document.
module JSON
  module Ext
    # A parse in progress: `JSON_ParserState`, and `json_parse_any` around
    # the primitive.
    class Document # :nodoc:
      # `json_frame_type` and `json_frame_phase`, as `json3.rs` numbers them. A
      # frame is four elements of `@frames`: its type, its phase, how many
      # values were on the stack when it opened, and where its `{` is.
      ROOT = 0
      ARRAY = 1
      OBJECT = 2
      DONE = 0
      ARRAY_COMMA = 1
      OBJECT_COMMA = 2
      VALUE = 3
      OBJECT_KEY = 4
      OBJECT_COLON = 5
      FRAGMENT = 32

      # Flags of `__json_run__`: a Document's own, and the ones that make a
      # parse stop for Ruby.
      RESUMABLE = 1024
      STOPS = 256 | 512

      attr_accessor :source, :cursor, :frames, :values, :token, :scan

      def initialize(config, source, resumable)
        @config = config
        @source = source
        @resumable = resumable
        @flags = resumable ? config.flags | RESUMABLE : config.flags
        @cursor = 0
        @token = @scan = nil
        @frames = [ROOT, VALUE, 0, 0]
        @values = []
      end

      # Parse a document that is all there.
      def self.parse(config, source)
        flags = config.flags
        if flags & STOPS == 0
          run = __json_run__(source, nil, config.max_nesting, flags)
          return run[1] if run[0] == 0
          document = new(config, source, false)
          document.keep(run)
          document.failed(run[0], run[1])
        else
          # Frozen, so that no proc changes it between two runs.
          document = new(config, source.frozen? ? source : source.dup.freeze, false)
          document.advance
          document.values[0]
        end
      end

      # Go on until the document is complete, answering true, or false at the
      # end of what there is of it.
      def advance
        while true
          state = [@cursor, @frames, @values, @token, @scan]
          run = __json_run__(@source, state, @config.max_nesting, @flags)
          keep(run)
          case run[0]
          when 0 then return true
          when 1 then return false
          when 2 then push(run[1])
          when 3 then push(@config.decimal(run[1]))
          when 4 then close
          else failed(run[0], run[1])
          end
        end
      end

      def keep(run)
        _, _, @cursor, below, frames, held, values, @token, @scan = run
        @frames.pop(@frames.size - below * 4)
        append(@frames, frames)
        @values.pop(@values.size - held)
        append(@values, values)
      end

      # `Array#concat` copies the Array it adds to, so a stack that is already
      # the longer of the two is pushed to: a deep document that comes in
      # small pieces would copy its whole stack for each piece.
      def append(stack, added)
        if added.size < stack.size
          added.each { |element| stack << element }
        else
          stack.concat(added)
        end
      end

      def phase
        @frames[-3]
      end

      def phase=(phase)
        @frames[-3] = phase
      end

      # `json_push_value` and `json_value_completed`. When the proc raises,
      # the value is dropped and the frame still waits for it.
      def push(value)
        value = @config.load(value)
        @values << value
        self.phase = phase == OBJECT_KEY ? OBJECT_COLON : @frames[-4]
      end

      # The container on top is closed: build it, and leave it first, so that
      # a proc that raises finds the stacks as they are to stay.
      def close
        value = fold
        @frames.pop(4)
        push(value)
      end

      # `json_decode_array` or `json_decode_object`.
      def fold
        count = @values.size - @frames[-2]
        if @frames[-4] == ARRAY
          value = @values.pop(count)
        else
          pairs = @values.last(count)
          value = {}
          index = 0
          while index < count
            value[pairs[index]] = pairs[index + 1]
            index += 2
          end
          if value.size < count / 2 && !@config.allow_duplicate_key?
            duplicated(repeated_key(pairs), @frames[-1])
          end
          @values.pop(count)
        end
        value.freeze if @config.freeze?
        value
      end

      # `cResumableParser_partial_value_body`: what there is so far, folded on
      # copies of the stacks.
      def partial
        return if @values.empty?
        copy = Document.new(@config, @source, @resumable)
        copy.cursor = @cursor
        copy.frames = @frames.dup
        copy.values = @values.dup
        copy.collapse
      end

      def collapse
        if @frames[-4] == OBJECT && (phase == VALUE || phase == OBJECT_COLON)
          @values << nil
        end
        until @frames[-4] == ROOT
          value = @config.load(fold)
          @frames.pop(4)
          @values << value
        end
        @values.last
      end

      def failed(kind, payload)
        case kind
        when 5
          format, offset = payload
          raise error(format.sub("%s") { fragment(offset) }, offset, path)
        when 6
          raise NestingError, "nesting of #{payload} is too deep"
        when 7
          duplicated(payload[0], payload[1])
        else
          raise EncodingError, "invalid symbol in encoding UTF-8 :#{payload.inspect}"
        end
      end

      private

      # `json_find_duplicated_key`.
      def repeated_key(pairs)
        seen = {}
        index = 0
        while index < pairs.size
          before = seen.size
          seen[pairs[index]] = true
          return pairs[index] if seen.size == before
          index += 2
        end
      end

      # `raise_duplicate_key_error`.
      def duplicated(key, offset)
        key = key.name if Symbol === key
        raise error("duplicate key #{key.inspect}", offset, path(key, true))
      end

      # `parse_error_new`. A resumable parse has let go of the input before
      # its buffer, so it reports no line or column.
      def error(message, offset, path)
        line = column = 0
        unless @resumable
          line, column = position(offset)
          message = "#{message} at line #{line} column #{column}"
        end
        error = ParserError.new(message)
        error.instance_variable_set(:@line, line)
        error.instance_variable_set(:@column, column)
        error.instance_variable_set(:@json_path, path)
        error
      end

      # `cursor_position`.
      def position(offset)
        before = @source.byteslice(0, offset)
        newline = before.b.rindex("\n")
        column = newline ? before.byteslice(newline + 1, offset).length : before.length
        [before.b.count("\n") + 1, column + 1]
      end

      # The fragment `build_parse_error_message` quotes: up to 32 bytes, less
      # a character they would split, ending at a blank or a NUL. When that is
      # nothing the C code prints its input from there, up to a NUL.
      def fragment(offset)
        return "EOF" if offset >= @source.bytesize
        bytes = @source.byteslice(offset, FRAGMENT + 1).b
        length = bytes.index(/[\0\n \t\r]/n) || bytes.bytesize
        if length == 0
          rest = @source.byteslice(offset, @source.bytesize).b
          return rest[0, rest.index("\0") || rest.bytesize].force_encoding(::Encoding::UTF_8)
        end
        if length >= FRAGMENT
          length = FRAGMENT
          length -= 1 while length > 0 && (bytes.getbyte(length) || 0) & 0xC0 == 0x80
        end
        "'#{bytes[0, length].force_encoding(::Encoding::UTF_8)}'"
      end

      # `json_path_new`: an index or a key for each open container.
      def path(duplicate = nil, duplicated = false)
        path = []
        index = 4
        while index < @frames.size
          innermost = index + 4 >= @frames.size
          top = innermost ? @values.size : @frames[index + 6]
          count = top - @frames[index + 2]
          phase = @frames[index + 1]
          if @frames[index] == ARRAY
            path << (phase == ARRAY_COMMA ? count - 1 : count)
          elsif innermost && duplicated
            path << duplicate
          elsif count.odd?
            path << @values[top - 1]
          elsif phase == OBJECT_COMMA && count >= 2
            path << @values[top - 2]
          else
            break
          end
          index += 4
        end
        path
      end
    end
    private_constant :Document

    class ParserConfig
      ALLOW_NAN = 1
      ALLOW_TRAILING_COMMA = 2
      ALLOW_CONTROL_CHARACTERS = 4
      SYMBOLIZE_NAMES = 8
      FREEZE = 16
      ALLOW_DUPLICATE_KEY = 32
      ALLOW_COMMENTS = 64
      ALLOW_INVALID_ESCAPE = 128
      DECIMAL = 256
      ON_LOAD = 512
      private_constant :ALLOW_NAN, :ALLOW_TRAILING_COMMA, :ALLOW_CONTROL_CHARACTERS,
        :SYMBOLIZE_NAMES, :FREEZE, :ALLOW_DUPLICATE_KEY, :ALLOW_COMMENTS,
        :ALLOW_INVALID_ESCAPE, :DECIMAL, :ON_LOAD

      # `parser_config_init`. The configuration is in instance variables that
      # Byru does not list, as a C struct is not.
      def initialize(opts)
        raise FrozenError.new("can't modify frozen #{self.class}: #{inspect}", receiver: self) if frozen?
        @__max_nesting__ = 100
        @__flags__ = 0
        @__on_load__ = @__decimal_class__ = @__decimal_method__ = nil
        return if opts.nil?
        unless Hash === opts
          raise TypeError, "wrong argument type #{Ext.type_name(opts)} (expected Hash)"
        end
        unknown = nil
        opts.each do |key, value|
          case key
          when :max_nesting then @__max_nesting__ = Ext.size(value, "max_nesting")
          when :allow_nan then flag(ALLOW_NAN, value)
          when :allow_trailing_comma then flag(ALLOW_TRAILING_COMMA, value)
          when :allow_comments then flag(ALLOW_COMMENTS, value)
          when :allow_control_characters then flag(ALLOW_CONTROL_CHARACTERS, value)
          when :allow_invalid_escape then flag(ALLOW_INVALID_ESCAPE, value)
          when :symbolize_names then flag(SYMBOLIZE_NAMES, value)
          when :freeze then flag(FREEZE, value)
          when :allow_duplicate_key then flag(ALLOW_DUPLICATE_KEY, value)
          when :on_load
            @__on_load__ = value ? Ext.proc_option(value, "on_load") : nil
            flag(ON_LOAD, value)
          when :decimal_class then decimal_class(value) if value
          else (unknown ||= []) << key
          end
        end
        Ext.refuse_unknown_keywords(unknown) if unknown
      end

      # `cParserConfig_parse`.
      def parse(source)
        Document.parse(self, Ext.convert_source(source))
      end

      # What a Document reads.

      def flags # :nodoc:
        @__flags__ || 0
      end

      def max_nesting # :nodoc:
        @__max_nesting__ || 100
      end

      def allow_duplicate_key? # :nodoc:
        flags & ALLOW_DUPLICATE_KEY != 0
      end

      def freeze? # :nodoc:
        flags & FREEZE != 0
      end

      def load(value) # :nodoc:
        @__on_load__ ? @__on_load__.call(value) : value
      end

      def decimal(text) # :nodoc:
        @__decimal_class__.__send__(@__decimal_method__, text)
      end

      private

      def flag(bit, value)
        if value
          @__flags__ |= bit
        else
          @__flags__ &= ~bit
        end
      end

      # What a `decimal_class` is sent: `try_convert` or `new` when it answers
      # one, else a Class's name read as a method, `Kernel#BigDecimal` for
      # `BigDecimal` and `Foo.Bar` for `Foo::Bar`. Anything else is ignored.
      def decimal_class(value)
        if value.respond_to?(:try_convert)
          @__decimal_class__ = value
          @__decimal_method__ = :try_convert
        elsif value.respond_to?(:new)
          @__decimal_class__ = value
          @__decimal_method__ = :new
        elsif Class === value
          name = value.name || value.inspect
          colon = name.rindex(":")
          if colon
            @__decimal_class__ = Object.const_get(name[0, colon - 1])
            @__decimal_method__ = name[(colon + 1)..].to_sym
          else
            @__decimal_class__ = ::Kernel
            @__decimal_method__ = name.to_sym
          end
        else
          return
        end
        @__flags__ |= DECIMAL
      end
    end

    class Parser
      # `cParser_m_parse`: the options are checked before the source is.
      def self.parse(source, opts)
        ParserConfig.new(opts).parse(source)
      end
    end

    class << self
      # `StringValue` then `convert_encoding`: a UTF-8 String is parsed as it
      # is, a BINARY one is read as UTF-8, and any other is transcoded.
      def convert_source(source) # :nodoc:
        source = string_value(source) unless String === source
        encoding = source.encoding
        if encoding == ::Encoding::UTF_8
          source
        elsif encoding == ::Encoding::BINARY
          source.dup.force_encoding(::Encoding::UTF_8)
        else
          string_value(source.encode(::Encoding::UTF_8))
        end
      end

      def string_value(value) # :nodoc:
        return value if String === value
        unless ::Hash.__responds__(value, :to_str)
          raise TypeError, "no implicit conversion of #{type_name(value)} into String"
        end
        converted = value.to_str
        return converted if String === converted
        raise TypeError, "can't convert #{value.class} to String (#{value.class}#to_str gives #{converted.class})"
      end

      # The name `rb_builtin_class_name` gives a value in a TypeError.
      def type_name(value) # :nodoc:
        case value
        when nil then "nil"
        when true then "true"
        when false then "false"
        else ::Kernel.__class_of__(value).to_s
        end
      end

      # `json_num2size`, 0 for nil and false: `NUM2INT`, and not negative.
      def size(value, name) # :nodoc:
        return 0 unless value
        size = value
        if Float === size
          unless size < 9223372036854775808.0 && size >= -9223372036854775808.0
            raise RangeError, "float #{format("%-.10g", size)} out of range of integer"
          end
          size = size.to_i
        elsif !(Integer === size)
          unless size.respond_to?(:to_int)
            raise TypeError, "no implicit conversion of #{type_name(size)} into Integer"
          end
          size = size.to_int
          unless Integer === size
            raise TypeError, "can't convert #{value.class} to Integer (#{value.class}#to_int gives #{size.class})"
          end
        end
        unless size.bit_length < 64
          raise RangeError, "bignum too big to convert into 'long'"
        end
        unless size.bit_length < 32
          raise RangeError, "integer #{size} too #{size < 0 ? "small" : "big"} to convert to 'int'"
        end
        raise ArgumentError, "#{name} must be >= 0 (got #{size})" if size < 0
        size
      end

      # A Proc, or what `to_proc` makes of anything else.
      def proc_option(value, name) # :nodoc:
        return value if Proc === value
        value = value.respond_to?(:to_proc) ? value.to_proc : nil
        return value if Proc === value
        raise TypeError, "#{name} must be a Proc"
      end

      # `raise_argument_error_on_unknown_keywords`.
      def refuse_unknown_keywords(keywords) # :nodoc:
        raise ArgumentError, "unknown keyword#{"s" if keywords.size > 1}: #{keywords.join(", ")}"
      end
    end
  end

  # A parser fed a document, or several, a piece at a time.
  class ResumableParser
    # The state is in instance variables Byru does not list, as a C struct is
    # not. `@__document__` holds the unread input in its `source`, nil when
    # there is none.
    def self.allocate
      parser = super
      parser.__send__(:reset)
      parser
    end

    def initialize(opts = nil)
      check_frozen
      raise TypeError, "already initialized parser" if @__initialized__
      @__initialized__ = true
      @__config__ = Ext::ParserConfig.new(opts)
      reset
    end

    undef_method :initialize_copy

    def <<(source)
      check_frozen
      acquire
      source = Ext.convert_source(source)
      return self if source.empty?
      document = @__document__
      buffer = document.source
      if buffer.nil? || document.cursor >= buffer.bytesize
        document.source = source.frozen? ? source : source.dup
        document.cursor = 0
        document.token = nil
      else
        # What has been read is let go once it is most of the buffer.
        consumed = document.cursor
        if buffer.frozen? || (consumed > buffer.bytesize / 2 && buffer.bytesize >= 512)
          document.source = buffer = buffer.byteslice(consumed, buffer.bytesize).dup
          document.cursor = 0
          if document.token
            document.token -= consumed
            document.scan -= consumed
          end
        end
        buffer.__splice__(buffer.bytesize, 0, source)
      end
      self
    end

    def parse
      acquire
      document = @__document__
      if @__complete__
        @__parsed_bytes__ = @__incomplete_bytes__ = 0
        @__complete__ = false
      end
      return false unless document.source
      if document.frames.empty?
        document.frames.push(ROOT, VALUE, 0, 0)
      elsif document.phase == DONE
        document.phase = VALUE
        document.values.pop
      end
      @__in_use__ = true
      start = document.cursor
      # An error, or a proc that does not return, completes the parse too.
      @__complete__ = true
      begin
        @__complete__ = document.advance
      ensure
        source = document.source
        @__parsed_bytes__ += document.cursor - start
        @__incomplete_bytes__ = @__complete__ ? 0 : source.bytesize - document.cursor
        document.token = nil if @__complete__
        document.cursor = skip_blank(source, document.cursor)
        if document.cursor >= source.bytesize
          document.source = nil
          document.cursor = 0
          document.token = nil
        end
        @__in_use__ = false
      end
      @__complete__
    end

    def value?
      acquire
      document = @__document__
      !document.values.empty? && document.phase == DONE
    end

    def value
      acquire
      document = @__document__
      if !document.frames.empty? && document.phase == DONE
        document.frames.pop(4)
        return document.values.pop
      end
      raise ArgumentError, "no ready value"
    end

    def partial_value
      acquire
      @__in_use__ = true
      begin
        @__document__.partial
      ensure
        @__in_use__ = false
      end
    end

    def partial_value?
      document = @__document__
      !document.values.empty? && document.phase != DONE
    end

    def clear
      acquire
      reset
      self
    end

    def rest
      document = @__document__
      return +"" unless document.source
      document.source.byteslice(document.cursor, document.source.bytesize).dup.force_encoding(::Encoding::UTF_8)
    end

    def eos?
      source = @__document__.source
      source.nil? || @__document__.cursor >= source.bytesize
    end

    def parsed_bytes
      @__parsed_bytes__ + @__incomplete_bytes__
    end

    ROOT = 0
    DONE = 0
    VALUE = 3
    private_constant :ROOT, :DONE, :VALUE

    private

    def reset
      @__config__ ||= Ext::ParserConfig.new(nil)
      @__document__ = Ext.const_get(:Document).new(@__config__, nil, true)
      @__document__.frames.clear
      @__complete__ = false
      @__in_use__ = false
      @__parsed_bytes__ = @__incomplete_bytes__ = 0
    end

    def check_frozen
      raise FrozenError.new("can't modify frozen #{self.class}: #{inspect}", receiver: self) if frozen?
    end

    def acquire
      raise ArgumentError, "ResumableParser can't be used recursively" if @__in_use__
    end

    def skip_blank(source, cursor)
      size = source.bytesize
      while cursor < size
        case source.getbyte(cursor)
        when 32, 9, 10, 13 then cursor += 1
        else break
        end
      end
      cursor
    end
  end
end
