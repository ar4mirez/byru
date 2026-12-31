# frozen_string_literal: true
#
# json 3's generator: what `ext/json/ext/generator/generator.c` defines at json
# 3.3.2, function by function, in Ruby. `json/ext/generator.rb` requires this
# file in an app that locks json 3, whose Ruby half is upstream's, in
# `stdlib/gems/json-3.3.2/`.
#
# It is laid out as json 2's is, in `json/ext/generator.rb`, over the same
# primitives: `__json_generate__` writes plain data and gives up, appending
# nothing, on anything that needs a warning, an error or a call into Ruby;
# `__json_float__` and `__json_escape__` do the byte work. The two majors
# differ in every method between, so neither is written in terms of the other.
module JSON
  module Ext
    module Generator
      # A State keeps its configuration in `@__name__` instance variables,
      # which Byru does not list, as a C struct is not.
      class State
        class << self
          # `cState_from_state_s`.
          def from_state(opts)
            if self === opts
              opts
            elsif ::Hash === opts
              new(opts)
            else
              State.new
            end
          end

          # `cState_m_generate`: a State that is never made into an object,
          # configured from `opts` alone.
          def generate(obj, opts, io)
            state = State.allocate
            state.__send__(:_configure, opts) if opts
            Run.new(state, io).document(obj, true)
          end

          # `cState_m_generate_no_fallback`.
          def _generate_no_fallback(obj, opts, io)
            state = State.allocate
            state.__send__(:_configure, opts) if opts
            Run.new(state, io).document(obj, false)
          end

          # The three Procs `json/ext.rb` gives the generator, once each.

          def default_sort_keys_proc=(proc)
            @__default_sort_keys_proc__ = set_once(proc, @__default_sort_keys_proc__, "sort_key_proc")
          end

          def rfc8785_number_formatter_proc=(proc)
            @__number_formatter_proc__ = set_once(proc, @__number_formatter_proc__, "rfc8785_number_formatter_proc")
          end

          def rfc8785_sort_keys_proc=(proc)
            @__sort_keys_proc__ = set_once(proc, @__sort_keys_proc__, "rfc8785_sort_keys_proc")
          end

          def __procs__ # :nodoc:
            [@__default_sort_keys_proc__, @__number_formatter_proc__, @__sort_keys_proc__]
          end

          private

          def set_once(proc, set, name)
            raise TypeError, "#{name} must be a Proc" unless ::Proc === proc
            raise ArgumentError, "#{name} can only be set once" if set
            proc
          end
        end

        def indent
          @__indent__ || ""
        end

        def indent=(indent)
          __modify__
          @__indent__ = string_config(indent)
        end

        def space
          @__space__ || ""
        end

        def space=(space)
          __modify__
          @__space__ = string_config(space)
        end

        def space_before
          @__space_before__ || ""
        end

        def space_before=(space_before)
          __modify__
          @__space_before__ = string_config(space_before)
        end

        def object_nl
          @__object_nl__ || ""
        end

        def object_nl=(object_nl)
          __modify__
          @__object_nl__ = string_config(object_nl)
        end

        def array_nl
          @__array_nl__ || ""
        end

        def array_nl=(array_nl)
          __modify__
          @__array_nl__ = string_config(array_nl)
        end

        def as_json
          @__as_json__ || false
        end

        def as_json=(as_json)
          __modify__
          as_json = Ext.proc_option(as_json, "as_json")
          __modify__
          @__as_json__ = as_json
        end

        def max_nesting
          @__max_nesting__ || 100
        end

        def max_nesting=(depth)
          __modify__
          depth = Ext.size(depth, "max_nesting")
          __modify__
          @__max_nesting__ = depth
        end

        def script_safe
          @__script_safe__ || false
        end
        alias_method :script_safe?, :script_safe

        def script_safe=(enable)
          __modify__
          @__script_safe__ = enable ? true : false
        end

        def strict
          @__strict__ || false
        end
        alias_method :strict?, :strict

        def strict=(enable)
          __modify__
          @__strict__ = enable ? true : false
        end

        def check_circular?
          max_nesting != 0
        end

        def allow_nan?
          @__allow_nan__ || false
        end

        def allow_nan=(enable)
          __modify__
          @__allow_nan__ = enable ? true : false
        end

        def ascii_only?
          @__ascii_only__ || false
        end

        def ascii_only=(enable)
          __modify__
          @__ascii_only__ = enable ? true : false
        end

        def sort_keys
          @__sort_keys__ || false
        end

        def sort_keys=(value)
          __modify__
          @__sort_keys__ = sort_keys_config(value)
        end

        def rfc8785?
          @__rfc8785__ || false
        end

        def rfc8785=(enable)
          __modify__
          @__rfc8785__ = enable ? true : false
        end

        def depth
          @__depth__ || 0
        end

        def depth=(depth)
          __modify__
          depth = Ext.size(depth, "depth")
          __modify__
          @__depth__ = depth
        end

        def buffer_initial_length
          @__buffer_initial_length__ || 1024
        end

        def buffer_initial_length=(length)
          __modify__
          buffer_config(length)
        end

        # `cState_generate`.
        def generate(obj, io = nil)
          Run.new(self, io).document(obj, true)
        end

        # `cState_generate_no_fallback`.
        def _generate_no_fallback(obj, io = nil) # :nodoc:
          Run.new(self, io).document(obj, false)
        end

        # The configuration a Run reads, and that `vstate_spill` copies into
        # the State a `to_json` is given.
        def __config__ # :nodoc:
          [@__indent__, @__space__, @__space_before__, @__object_nl__, @__array_nl__,
           @__as_json__, max_nesting, depth, @__allow_duplicate_key__, @__allow_nan__,
           @__ascii_only__, @__script_safe__, @__strict__, @__sort_keys__, @__rfc8785__,
           @__buffer_initial_length__]
        end

        def __restore__(config) # :nodoc:
          @__indent__, @__space__, @__space_before__, @__object_nl__, @__array_nl__,
            @__as_json__, @__max_nesting__, @__depth__, @__allow_duplicate_key__, @__allow_nan__,
            @__ascii_only__, @__script_safe__, @__strict__, @__sort_keys__, @__rfc8785__,
            @__buffer_initial_length__ = config
          self
        end

        # How many times it has been changed, for a Run to know that what it
        # read is out of date.
        def __changes__ # :nodoc:
          @__changes__ || 0
        end

        # `validate_rfc8785`.
        def __validate__ # :nodoc:
          return unless @__rfc8785__
          option =
            if @__indent__ then "indent"
            elsif @__space__ then "space"
            elsif @__space_before__ then "space_before"
            elsif @__object_nl__ then "object_nl"
            elsif @__array_nl__ then "array_nl"
            elsif @__ascii_only__ then "ascii_only"
            elsif @__script_safe__ then "script_safe"
            elsif @__allow_nan__ then "allow_nan"
            end
          raise ArgumentError, "#{option} cannot be used with rfc8785" if option
        end

        private

        def __modify__
          raise FrozenError.new("can't modify frozen #{self.class}: #{inspect}", receiver: self) if frozen?
          @__changes__ = __changes__ + 1
        end

        # `cState_configure`, which `state.rb`'s `configure` calls.
        def _configure(opts)
          __modify__
          return self unless opts
          unless ::Hash === opts
            raise TypeError, "wrong argument type #{Ext.type_name(opts)} (expected Hash)"
          end
          return self if opts.empty?
          unknown = nil
          opts.each do |key, value|
            case key
            when :indent then @__indent__ = string_config(value)
            when :space then @__space__ = string_config(value)
            when :space_before then @__space_before__ = string_config(value)
            when :object_nl then @__object_nl__ = string_config(value)
            when :array_nl then @__array_nl__ = string_config(value)
            when :max_nesting then self.max_nesting = value
            when :allow_nan then @__allow_nan__ = value ? true : false
            when :ascii_only then @__ascii_only__ = value ? true : false
            when :depth then self.depth = value
            when :buffer_initial_length then buffer_config(value)
            when :script_safe then @__script_safe__ = value ? true : false
            when :strict then @__strict__ = value ? true : false
            when :allow_duplicate_key then @__allow_duplicate_key__ = value ? true : false
            when :rfc8785 then @__rfc8785__ = value ? true : false
            when :as_json
              if value
                self.as_json = value
              else
                @__as_json__ = false
              end
            when :sort_keys then @__sort_keys__ = sort_keys_config(value)
            else (unknown ||= []) << key
            end
          end
          Ext.refuse_unknown_keywords(unknown) if unknown
          __validate__
          self
        end

        # `cState_allow_duplicate_key_p`.
        def allow_duplicate_key?
          @__allow_duplicate_key__ || false
        end

        # nil, false and "" unset it; anything else must be a String, kept
        # frozen.
        def string_config(config)
          return false unless config
          unless ::String === config
            raise TypeError, "wrong argument type #{Ext.type_name(config)} (expected String)"
          end
          return false if config.empty?
          config.frozen? ? config : config.dup.freeze
        end

        # `normalize_sort_keys`.
        def sort_keys_config(value)
          if ::Proc === value
            value
          elsif true.equal?(value)
            State.__procs__[0]
          elsif value
            raise TypeError, "The `sort_keys` argument must be a boolean or a Proc"
          else
            false
          end
        end

        def buffer_config(length)
          unless ::Integer === length
            raise TypeError, "wrong argument type #{Ext.type_name(length)} (expected Integer)"
          end
          @__buffer_initial_length__ = length if length > 0
        end
      end

      # One generation: `struct generate_json_data` and the functions that
      # take it.
      class Run # :nodoc:
        ASCII_ONLY = 2
        TAG_SAFE = 4
        # Indent only after a newline, which json 2 does not ask for.
        INDENT_LINES = 8
        # `FBUFFER_IO_BUFFER_SIZE`.
        IO_BUFFER = 16383
        INVALID = "source sequence is illegal/malformed utf-8"

        def initialize(state, io)
          @state = state
          @spilled = false
          @io = io || nil
          @buffer = +""
          configure
        end

        # What is written follows the State as it is: a `to_json`, an
        # `as_json` or any other method called on the way may change it.
        def refresh
          configure unless @changes == @state.__changes__
        end

        def configure
          @changes = @state.__changes__
          @indent, @space, @space_before, @object_nl, @array_nl, @as_json, @max_nesting,
            _, @allow_duplicate_key, @allow_nan, ascii_only, script_safe, @strict,
            @sort_keys, @rfc8785 = @state.__config__
          @escape = (ascii_only ? ASCII_ONLY : 0) | (script_safe ? TAG_SAFE : 0)
          # What the primitive cannot do is every object's pairs or every
          # number written by a Proc.
          @native =
            if @sort_keys || @rfc8785
              nil
            else
              [@escape | INDENT_LINES, @max_nesting, @indent, @space, @space_before,
                @object_nl, @array_nl].freeze
            end
          _, @number_formatter, @sort_pairs = State.__procs__ if @rfc8785
        end
        private :refresh, :configure

        # `cState_partial_generate`. Without `fallback`, `obj` itself is
        # written as the Hash, Array or String it is, whatever its class: it is
        # what `to_json` was called on.
        def document(obj, fallback)
          @state.__validate__
          value(obj, @state.depth, fallback)
          return @buffer.force_encoding(::Encoding::UTF_8) unless @io
          drain
          @io.flush if @io.respond_to?(:flush)
          @io
        end

        private

        # `fbuffer_flush`.
        #
        # ponytail: the buffer is looked at between elements, and an Array or
        # Hash with nothing to call is written into it whole, so the IO gets
        # the same bytes in other pieces than the C code gives it, and such a
        # structure is in memory once as a String. Upgrade, if that shows:
        # have `__json_generate__` stop at a size as it stops at an object
        # with a `to_json`.
        def drain
          chunk = @buffer.force_encoding(::Encoding::UTF_8)
          @buffer = +""
          @io.write(chunk)
          refresh
        end

        # `json_call_as_json`.
        def call_as_json(obj, key)
          value = @as_json.call(obj, key)
          refresh
          value
        end

        # `generate_json_general`.
        def value(obj, depth, fallback = true, as_json_called = false)
          klass = __reflect_class_of__(obj)
          while true
            if klass.equal?(::String)
              if (quoted = __json_escape__(obj, @escape))
                @buffer << quoted
                return
              end
              return string(obj, depth, fallback, as_json_called)
            elsif klass.equal?(::Integer)
              @buffer << (@rfc8785 ? formatted(obj) : obj.to_s)
              return
            elsif klass.equal?(::NilClass)
              @buffer << "null"
              return
            elsif klass.equal?(::FalseClass)
              @buffer << "false"
              return
            elsif klass.equal?(::TrueClass)
              @buffer << "true"
              return
            elsif klass.equal?(::Hash)
              return object(obj, depth)
            elsif klass.equal?(::Array)
              return array(obj, depth)
            elsif klass.equal?(::Float)
              return float(obj, depth)
            elsif klass.equal?(::Symbol)
              return string(obj.name, depth, fallback, as_json_called) if @strict
              return if call_to_json(obj, depth)
              return string(text_of(obj), depth, fallback, as_json_called)
            elsif klass.equal?(::JSON::Fragment)
              return append(checked(obj.json))
            elsif Run.bare_singleton?(klass)
              klass = klass.superclass
              next
            elsif !fallback && (type = Run.plain_type(obj))
              klass = type
              next
            elsif @strict
              unless @as_json && !as_json_called
                raise GeneratorError.new("#{Run.class_of(obj)} not allowed in JSON", obj)
              end
              obj = call_as_json(obj, false)
              as_json_called = true
            else
              return if call_to_json(obj, depth)
              return string(text_of(obj), depth, fallback, as_json_called)
            end
            klass = __reflect_class_of__(obj)
          end
        end

        # `generate_call_to_json`.
        def call_to_json(obj, depth)
          responds = defined?(obj.respond_to?) ? obj.respond_to?(:to_json) : ::Hash.__responds__(obj, :to_json)
          return false unless responds
          unless @spilled
            @spilled = true
            @state = State.allocate.__restore__(@state.__config__)
            @changes = @state.__changes__
          end
          @state.instance_variable_set(:@__depth__, depth)
          text = checked(obj.to_json(@state))
          refresh
          append(text)
          true
        end

        # `Check_Type(value, T_STRING)`.
        def checked(value)
          return value if ::String === value
          raise TypeError, "wrong argument type #{Ext.type_name(value)} (expected String)"
        end

        # `json_to_s`.
        def text_of(obj)
          text = Ext.string_value(obj.to_s)
          refresh
          text
        end

        # `fbuffer_append_str`: the bytes as they are, whatever their
        # encoding says.
        def append(text)
          @buffer.__splice__(@buffer.bytesize, 0, text)
        end

        def increase(depth)
          if @max_nesting != 0 && depth >= @max_nesting
            raise NestingError, "nesting of #{depth + 1} is too deep. " \
              "Did you try to serialize objects with circular references?"
          end
          depth + 1
        end

        def sorted(proc, *args)
          hash = proc.call(*args)
          refresh
          return hash if ::Hash === hash
          raise TypeError, "wrong argument type #{Ext.type_name(hash)} (expected Hash)"
        end

        # `generate_json_object` and `json_object_i`.
        def object(hash, depth)
          return if @native && __json_generate__(hash, @buffer, depth, @native)
          if @rfc8785
            hash = sorted(@sort_pairs, hash, @strict || false, @as_json || nil)
          elsif @sort_keys
            hash = sorted(@sort_keys, hash)
          end
          depth = increase(depth)
          pairs = hash.__pairs__
          if pairs.empty?
            @buffer << "{}"
            return
          end
          @buffer << "{"
          first_type = nil
          mixed = false
          hash.__each_pair__ do |key, val|
            type = key_type(key)
            if first_type
              @buffer << ","
            else
              first_type = type
            end
            line(@object_nl, depth) if @object_nl
            as_json_called = false
            while true
              case type
              when :string
                if first_type != :string && !mixed
                  mixed = true
                  mixed_keys(hash)
                end
                name = Run.string?(key) ? key : key_text(key)
              when :symbol
                if first_type != :symbol && !mixed
                  mixed = true
                  mixed_keys(hash)
                end
                name = key.name
              else
                if @strict
                  unless @as_json && !as_json_called
                    raise GeneratorError.new("#{Run.class_of(key)} not allowed as object key in JSON", key)
                  end
                  key = call_as_json(key, true)
                  type = key_type(key)
                  as_json_called = true
                  next
                end
                unless mixed
                  mixed = true
                  mixed_keys(hash)
                end
                name = key_text(key)
              end
              break
            end
            name = convert(name, as_json_called, true) unless valid?(name)
            if Run.string?(name)
              raw_string(name)
            else
              value(name, depth)
            end
            @buffer << @space_before if @space_before
            @buffer << ":"
            @buffer << @space if @space
            value(val, depth)
            drain if @io && @buffer.bytesize > IO_BUFFER
          end
          line(@object_nl, depth - 1) if @object_nl
          @buffer << "}"
        end

        def line(newline, depth)
          @buffer << newline
          @buffer << @indent * depth if @indent
        end

        def key_type(key)
          ::String === key ? :string : (::Symbol === key ? :symbol : :other)
        end

        # `json_inspect_hash_with_mixed_keys`.
        def mixed_keys(hash)
          return if @allow_duplicate_key
          ::JSON.__send__(:on_mixed_keys_hash, hash)
          refresh
        end

        # `convert_string_subclass`, and `rb_convert_type` with `to_s`.
        def key_text(key)
          text = key.to_s
          refresh
          return text if ::String === text
          klass = ::Kernel.__class_of__(key)
          raise TypeError, "can't convert #{klass} to String (#{klass}#to_s gives #{::Kernel.__class_of__(text)})"
        end

        # `generate_json_array`.
        def array(array, depth)
          return if @native && __json_generate__(array, @buffer, depth, @native)
          depth = increase(depth)
          if array.__size__ == 0
            @buffer << "[]"
            return
          end
          @buffer << "["
          @buffer << @array_nl if @array_nl
          index = 0
          while index < array.__size__
            element = array.__aref__(index)
            if index > 0
              @buffer << ","
              @buffer << @array_nl if @array_nl
            end
            @buffer << @indent * depth if @array_nl && @indent
            value(element, depth)
            drain if @io && @buffer.bytesize > IO_BUFFER
            index += 1
          end
          line(@array_nl, depth - 1) if @array_nl
          @buffer << "]"
        end

        # `generate_json_float`.
        def float(obj, depth)
          if obj.finite?
            @buffer << (@rfc8785 ? formatted(obj) : __json_float__(obj))
          elsif @allow_nan
            @buffer << obj.to_s
          else
            if @strict && @as_json
              casted = call_as_json(obj, false)
              unless obj.__identical__(casted)
                value(casted, increase(depth))
                return
              end
            end
            raise GeneratorError.new("#{obj} not allowed in JSON", obj)
          end
        end

        # `generate_json_rfc8785_number`.
        def formatted(number)
          text = checked(@number_formatter.call(number))
          refresh
          text
        end

        # `generate_json_general`'s `generate_string`.
        def string(text, depth, fallback, as_json_called)
          if valid?(text)
            raw_string(text)
          elsif as_json_called
            raise GeneratorError.new(INVALID, text)
          else
            value(convert(text, false, false), depth, fallback, true)
          end
        end

        # `valid_json_string_p`.
        def valid?(text)
          return true if text.ascii_only?
          text.encoding == ::Encoding::UTF_8 && text.valid_encoding?
        end

        # `convert_invalid_encoding`.
        def convert(text, as_json_called, key)
          if !as_json_called && @strict && @as_json
            coerced = call_as_json(text, false)
            unless text.__identical__(coerced)
              if ::String === coerced
                raise GeneratorError.new(INVALID, text) unless valid?(coerced)
              elsif key
                raise GeneratorError.new("#{Run.class_of(coerced)} not allowed as object key in JSON", coerced)
              end
              return coerced
            end
          end
          begin
            encoded = text.encode(::Encoding::UTF_8)
          rescue => error
            raise GeneratorError.new(error.message, text)
          end
          checked(encoded)
          raise GeneratorError.new(INVALID, encoded) unless valid?(encoded)
          encoded
        end

        # `raw_generate_json_string`.
        def raw_string(text)
          quoted = __json_escape__(text, @escape)
          raise GeneratorError.new(INVALID, text) unless quoted
          @buffer << quoted
        end

        # The type `RB_BUILTIN_TYPE` reads in an instance of a subclass.
        def self.plain_type(obj)
          case obj
          when ::Hash then ::Hash
          when ::Array then ::Array
          when ::String then ::String
          when ::Float then ::Float
          end
        end

        # `CLASS_OF`, which a message names: the singleton class when there
        # is one, as every Class and Module has.
        def self.class_of(obj)
          Module === obj ? obj.singleton_class : json_class(obj)
        end

        # `RBASIC_CLASS`, the class json's tests compare, made by nothing.
        def self.json_class(obj)
          klass = __reflect_class_of__(obj)
          bare_singleton?(klass) ? klass.superclass : klass
        end

        def self.string?(obj)
          __reflect_class_of__(obj).equal?(::String) || json_class(obj).equal?(::String)
        end

        # Whether `klass` is a singleton class holding no methods and no
        # extended module, which counts as none: see json 2's.
        def self.bare_singleton?(klass)
          klass.singleton_class? &&
            klass.instance_methods(false).empty? &&
            klass.private_instance_methods(false).empty? &&
            klass.undefined_instance_methods.empty? &&
            klass.ancestors.size == klass.superclass.ancestors.size + 1
        end
      end
      private_constant :Run
    end
  end
end

require "json/ext/generator/state"
