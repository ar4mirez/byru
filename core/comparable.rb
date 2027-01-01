# Comparable — five operators on one, which is the mixin's whole idea.
module Comparable
  # Identity first, and a nil `<=>` means "not equal" rather than an error.
  #
  # `<=>` may itself call `==` — `Kernel#<=>` does, so a class that includes
  # Comparable without defining `<=>`, or whose `<=>` calls `super`, would
  # recurse forever. CRuby's `rb_exec_recursive_paired_outer` stops that: once
  # a pair meets itself, the outermost comparison of it answers false.
  def ==(other)
    return true if __identical__(other)
    comparing = Fiber.current.__comparing__
    unless comparing.empty?
      throw :__byru_comparable_recursion__ if comparing.__holds__?(self, other)
      comparing.push(self, other)
      begin
        return __equal_cmp__(other)
      ensure
        comparing.pop(2)
      end
    end
    comparing.push(self, other)
    begin
      finished = false
      equal = catch(:__byru_comparable_recursion__) do
        answer = __equal_cmp__(other)
        finished = true
        answer
      end
      finished && equal
    ensure
      comparing.clear
    end
  end

  def <(other)
    __cmp__(other) < 0
  end

  def <=(other)
    __cmp__(other) <= 0
  end

  def >(other)
    __cmp__(other) > 0
  end

  def >=(other)
    __cmp__(other) >= 0
  end

  def between?(low, high)
    cmp = self <=> low
    cmp = __cmpint__(cmp, low) unless Integer === cmp
    return false if cmp < 0
    cmp = self <=> high
    cmp = __cmpint__(cmp, high) unless Integer === cmp
    cmp <= 0
  end

  # CRuby's `cmp_clamp`: two bounds or one Range (or, as `rb_range_values`
  # takes it, anything answering `begin`, `end` and `exclude_end?`), and a nil bound (or an
  # endless or beginless Range) leaves that side open. The bounds are checked
  # against each other before `self` is compared with either, so
  # `1.clamp(3, 1)` raises whatever `self` is.
  def clamp(*args)
    if args.size == 1
      ends = Range === args[0] ? args[0].__values__ : Range.__values__(args[0])
      if ends.nil?
        raise TypeError, "wrong argument type #{Hash.__shown_class__(args[0])} (expected Range)"
      end
      low = ends[0]
      high = ends[1]
      if ends[2] && !nil.equal?(high)
        raise ArgumentError, "cannot clamp with an exclusive range"
      end
    elsif args.size == 2
      low = args[0]
      high = args[1]
    else
      raise ArgumentError, "wrong number of arguments (given " + args.size.to_s + ", expected 1..2)"
    end
    # Only nil leaves a side open; `false` is a bound, one that does not compare.
    lower = low || !nil.equal?(low)
    upper = high || !nil.equal?(high)
    if lower && upper && __cmpint__(low <=> high, high, low) > 0
      raise ArgumentError, "min argument must be less than or equal to max argument"
    end
    if lower
      c = __cmp__(low)
      return self if c == 0
      return low if c < 0
    end
    return high if upper && __cmp__(high) > 0
    self
  end

  # `<=>` answering nil means the two are not comparable, and Ruby raises
  # rather than treating "no answer" as "not less than".
  def __cmp__(other)
    __cmpint__(self <=> other, other)
  end

  # `==`'s comparison: nil is "not equal", anything else is read as `rb_cmpint`
  # reads it, so an answer that is not a number raises.
  def __equal_cmp__(other)
    cmp = (self <=> other)
    return cmp == 0 if Integer === cmp
    !nil.equal?(cmp) && __cmpint__(cmp, other) == 0
  end

  # CRuby's `rb_cmpint`: what `<=>` answered, as -1, 0 or 1. An Integer is
  # taken as it is; anything else by asking it how it compares with 0, which
  # is where a String answer raises. `receiver` is whoever answered, which
  # `clamp` needs when it compares its bounds with each other.
  def __cmpint__(cmp, other, receiver = self)
    __cmp_failed__(other, receiver) if nil.equal?(cmp)
    return cmp if Integer === cmp
    return 1 if cmp > 0
    return -1 if cmp < 0
    0
  end

  # CRuby's `rb_invcmp`, for a `<=>` that does not know the other side: that
  # side is asked and its answer turned round. An object that meets itself
  # here again, as when each side asks the other, answers nil.
  def __inverse_cmp__(other)
    asking = (Thread.current.__recursive__[:<=>] ||= [])
    return nil if asking.__holds__?(self)
    asking.push(self)
    begin
      order = other <=> self
    ensure
      asking.pop
      Thread.current.__recursive_done__(:<=>) if asking.empty?
    end
    return nil if nil.equal?(order)
    order > 0 ? -1 : (order < 0 ? 1 : 0)
  end

  # CRuby's `rb_cmperr`, which `Numeric`'s relational operators raise too.
  def __cmp_failed__(other, receiver = self)
    raise ArgumentError,
          "comparison of " + Kernel.__class_of__(receiver).to_s + " with " + __operand_name__(other) + " failed"
  end

  # How Ruby names the other operand when it complains about it.
  #
  # An immediate is named by its `inspect` and everything else by its class:
  # "comparison of Float with nil failed", but "comparison of Float with Object
  # failed" — not `#<Object:0x...>`. Measured; it is `rb_cmperr`'s
  # `SPECIAL_CONST_P` test, and the same rule names the operand `Float()`
  # refuses to convert. An Integer past 62 bits is an object there.
  def __operand_name__(other)
    if nil.equal?(other) || true.equal?(other) || false.equal?(other) ||
       Symbol === other || Float === other || (Integer === other && other.bit_length < 63)
      other.inspect
    else
      Kernel.__class_of__(other).to_s
    end
  end

  # `other.coerce(self)`, checked.
  #
  # `strict` is CRuby's `err` flag, and it decides only what an *absent* or nil
  # answer means: an error for the arithmetic operators, "no opinion" for `<=>`
  # and the relational ones. A `coerce` that answers the wrong *shape* is a
  # TypeError either way — that is a broken object, not a refusal to compare.
  #
  # It is asked as `rb_check_funcall` asks, so a private `coerce` is called too,
  # and nothing else is sent to an object that may forward what it is sent.
  def __coerce_pair__(other, strict)
    found = __reflect_funcall__(other, :coerce)
    if found
      pair = other.__send__(:coerce, self)
    else
      # Nothing to call and nobody to ask, as for nil and most objects.
      return strict ? __coerce_failed__(other) : nil if false.equal?(found)
      pair = Kernel.__check_funcall__(other, :coerce, self) { return strict ? __coerce_failed__(other) : nil }
    end
    return nil if !strict && nil.equal?(pair)
    unless Array === pair && pair.__size__ == 2
      raise TypeError, "coerce must return [x, y]"
    end
    pair
  end

  def __coerce_failed__(other)
    raise TypeError, __operand_name__(other) + " can't be coerced into " + Kernel.__class_of__(self).to_s
  end
end
