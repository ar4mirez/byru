# `Array#pack`, `String#unpack` and `#unpack1` (#19): CRuby's `pack.c`. The VM
# reads the format and has every directive (`crates/byru-vm/src/pack.rs`); what
# is here is what a program's own code decides, and the words of some errors.
# The pointer directives `p` and `P` are refused: there are no raw pointers to
# give. Every message here was measured on ruby 4.0.10.
module Pack
  # `value` as the VM has asked for it: 0 an Integer, 1 a Float, 2 a String by
  # `to_str`, 3 one by `to_s`. Each answers that or raises.
  def self.convert(want, value)
    case want
    when 0 then integer_arg(value)
    when 1 then float_arg(value)
    when 2 then String.__coerce__(value)
    # `rb_obj_as_string`: a `to_s` that answers something else is replaced by
    # `Kernel#to_s`'s `#<Class:0x...>`.
    else Array.__as_string__(value.to_s, value)
    end
  end

  def self.integer_arg(value)
    case value
    when Integer then value
    when Float then __math__(:truncate, value)
    when nil then raise TypeError, "no implicit conversion of nil into Integer"
    # `rb_to_int`, so a `to_int` that answers something else is a TypeError.
    else Integer.__to_int__(value)
    end
  end

  def self.float_arg(value)
    case value
    when Float then value
    when nil then raise TypeError, "can't convert nil into Float"
    when String then raise TypeError, "can't convert String into Float"
    else
      float = Kernel.__check_funcall__(value, :to_f) do
        raise TypeError, "can't convert #{value.class} into Float"
      end
      return float if Float === float
      klass = Kernel.__class_of__(value)
      raise TypeError, "can't convert #{klass} to Float (#{klass}#to_f gives #{Kernel.__class_of__(float)})"
    end
  end

  # CRuby's `unknown_directive`, which shows a letter as itself or its byte, and
  # the format as `rb_str_escape` does: `inspect` without its quotes, and
  # without a backslash for what it would escape only inside them.
  def self.unknown(verb, letter, format)
    shown = letter >= 32 && letter < 127 ? letter.chr : "\\x" + Integer.__hex__(letter, 2).downcase
    text = +""
    format.__each_char__ do |char|
      text << (char == "\"" || char == "\\" || char == "#" ? char : char == "\0" ? "\\0" : char.inspect[1...-1])
    end
    raise ArgumentError, "unknown #{verb} directive '#{shown}' in '#{text}'"
  end
end

class Array
  def pack(format, buffer: nil)
    __pack__(format, buffer)
  end

  # `__pack__` again, with a format that is a String, or a buffer that is one
  # and may change.
  def __pack_asked__(format, buffer)
    return __pack__(String.__coerce__(format), buffer) unless String === format
    raise TypeError, "buffer must be String, not #{Kernel.__class_of__(buffer)}" unless String === buffer
    Kernel.__check_frozen__(buffer)
    __pack__(format, buffer)
  end

  # The rest of a `__pack__` that has come to an element to convert. `saved`
  # starts with the String so far, what the element has to be, and the element.
  def __pack_rest__(saved)
    string = saved.__aref__(0)
    while saved
      value = Pack.convert(saved.__aref__(1), saved.__aref__(2))
      Kernel.__check_frozen__(string)
      saved = __pack_on__(saved, value)
    end
    string
  end

  def __pack_unknown__(letter, format)
    Pack.unknown("pack", letter, format)
  end
end

class String
  def unpack(format, offset: 0, &block)
    return __unpack__(format, offset, 0) if block.nil?
    offset = Integer.__c_long__(offset)
    format = String.__coerce__(format)
    values = __unpack__(format, offset, 2)
    failed = values.__pop__
    values.__each__(&block)
    # The same again raises what stopped it, after the values before that.
    __unpack__(format, offset, 0) if failed
    nil
  end

  def unpack1(format, offset: 0)
    __unpack__(format, offset, 1)
  end

  # `__unpack__` again, with an offset and a format it can read.
  def __unpack_asked__(format, offset, mode)
    offset = Integer.__c_long__(offset)
    __unpack__(String.__coerce__(format), offset, mode)
  end

  def __unpack_unknown__(letter, format)
    Pack.unknown("unpack", letter, format)
  end
end
