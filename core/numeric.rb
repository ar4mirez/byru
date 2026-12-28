# Numeric — the coercion protocol, and the operators that reach it.
#
# Ruby's numeric operators do not give up on an operand they do not recognise.
# They ask it to `coerce` itself, expect a two-element array back, and retry the
# operator on that pair. `1 + obj` is not "Integer#+ with a bad argument"; it is
# "ask obj for a pair of numbers, then add those".
#
# Every method here is reached only after the VM's own arithmetic has declined.
# `Insn::BinOp` answers a pair of numbers without dispatching at all, and sends
# when it cannot; the send finds `Integer#+` or `Float#+`, a primitive that is
# the same arithmetic under a method's name (#239), and that primitive calls
# the operator here as its `super` — so by the time one of these runs, the pair
# is either not both numbers, or is a pair this VM has no representation for. Those two cases are told apart below, because they need
# opposite answers: one coerces, the other must refuse.
#
# The protocol has one asymmetry, and it is not a wart to be smoothed over:
# `<=>` answers `nil` exactly where the arithmetic operators raise. Measured
# into `crates/rosicler-vm/tests/coerce.txt`, along with what happens when
# `coerce` raises, answers the wrong shape, or answers a pair of the wrong type.
class Numeric
  # `[Float(other), Float(self)]` — except between two of the same class, where
  # the pair is handed back untouched. That exception is what keeps
  # `1.coerce(2)` a pair of Integers rather than a pair of Floats.
  def coerce(other)
    return [other, self] if __reflect_class_of__(other).equal?(__reflect_class_of__(self))
    mine = Float(self)
    [Float(other), mine]
  end

  # The ten operators, written out rather than routed through one `send`.
  #
  # The retry is the operator *syntax*: `pair[0] + pair[1]` compiles to
  # `Insn::BinOp`, whose fast path adds two numbers without dispatching, where a
  # `send` would pay for a lookup to reach the same arithmetic. It is also what
  # makes the retry land on the right receiver — `"a" + "b"` when `coerce`
  # answered a pair of Strings.
  def +(other)
    pair = __coerce_bin__(other, :+)
    pair[0] + pair[1]
  end

  def -(other)
    pair = __coerce_bin__(other, :-)
    pair[0] - pair[1]
  end

  def *(other)
    pair = __coerce_bin__(other, :*)
    pair[0] * pair[1]
  end

  def /(other)
    pair = __coerce_bin__(other, :/)
    pair[0] / pair[1]
  end

  def %(other)
    return self - other * div(other) unless Integer === self || Float === self
    pair = __coerce_bin__(other, :%)
    pair[0] % pair[1]
  end

  # ponytail: `**` is not an `Insn::BinOp` and no class implements it, so a
  # coerced pair of numbers still refuses here. That is the missing operator,
  # not the missing protocol; this line starts working the day `**` does.
  def **(other)
    pair = __coerce_bin__(other, :**)
    pair[0] ** pair[1]
  end

  def <(other)
    return super unless Integer === self || Float === self
    pair = __coerce_relop__(other, :<)
    __relop_answer__(nil.equal?(pair) ? nil : pair[0] < pair[1], other)
  end

  def <=(other)
    return super unless Integer === self || Float === self
    pair = __coerce_relop__(other, :<=)
    __relop_answer__(nil.equal?(pair) ? nil : pair[0] <= pair[1], other)
  end

  def >(other)
    return super unless Integer === self || Float === self
    pair = __coerce_relop__(other, :>)
    __relop_answer__(nil.equal?(pair) ? nil : pair[0] > pair[1], other)
  end

  def >=(other)
    return super unless Integer === self || Float === self
    pair = __coerce_relop__(other, :>=)
    __relop_answer__(nil.equal?(pair) ? nil : pair[0] >= pair[1], other)
  end

  # The one operator that swallows the failure. An operand with no `coerce`, or
  # a `coerce` answering nil, is "no opinion" rather than an error — which is
  # what lets `1.0 <=> "1"` answer nil while `1.0 + "1"` raises. That asymmetry
  # is the whole of the difference between `rb_num_coerce_cmp` and
  # `rb_num_coerce_bin`, and it is measured, not inferred.
  def <=>(other)
    # A number that is neither Integer nor Float has no order of its own:
    # it is itself, and comparable with nothing else. Measured.
    return equal?(other) ? 0 : nil unless Integer === self || Float === self
    if Integer === other || Float === other
      return -1 if self < other
      return 1 if self > other
      # Neither less, greater nor equal is NaN, which is not comparable.
      return self == other ? 0 : nil
    end
    pair = __coerce_pair__(other, false)
    pair && (pair[0] <=> pair[1])
  end

  def __coerce_bin__(other, op)
    # These operators are Integer's and Float's. A class under Numeric that
    # reaches one by inheritance has not defined it, which is what Ruby says.
    unless Integer === self || Float === self
      raise NoMethodError, "undefined method '" + op.to_s + "' for an instance of " + self.class.to_s
    end
    __refuse_unrepresentable__(other, op)
    __coerce_pair__(other, true)
  end

  # The relational operators retry on the operator itself, not on `<=>`. The two
  # differ where the coerced pair has one and not the other: `nil < nil` is a
  # NoMethodError, while `(nil <=> nil) < 0` would quietly answer false.
  def __coerce_relop__(other, op)
    __refuse_unrepresentable__(other, op)
    __coerce_pair__(other, false)
  end

  # A relational operator that cannot answer raises rather than answering false,
  # and so does one whose retry answered nil.
  def __relop_answer__(answer, other)
    __cmp_failed__(other) if nil.equal?(answer)
    answer
  end

  # Both operands are Integers or Floats and the fast path still declined.
  # `coerce` would hand the same pair straight back and this method would call
  # itself forever, so it refuses instead. Any other `Numeric` — a Rational, or
  # a class a program wrote — is not the fast path's to answer, and goes on to
  # `coerce`.
  def __refuse_unrepresentable__(other, op)
    if Integer === other || Float === other
      raise NoMethodError,
            "undefined method '" + op.to_s + "' for an instance of " + self.class.to_s
    end
  end
end

class Numeric
  # Unary plus is the number itself.
  def +@
    self
  end
end

class Numeric
  # `1 == obj`, for an object that is not a number: the object is asked,
  # `obj == 1`, and whatever it answers is made true or false. CRuby's
  # `num_equal`. The VM sends this in place of `==` for that pair.
  def __eq_other__(other)
    other.__equal__(self)
  end
end

# What every number has, written over the operators a class under Numeric
# defines for itself. Integer and Float have their own of most of these; a
# Rational, or a program's number, gets these.
class Numeric
  # A number is immutable, so a copy is the number.
  def dup
    self
  end

  def clone(freeze: true)
    raise ArgumentError, "can't unfreeze " + self.class.to_s if freeze == false
    self
  end

  def eql?(other)
    Kernel.__class_of__(other).equal?(self.class) && self == other
  end

  def integer? = false
  def real? = true
  def real = self
  def finite? = true
  def infinite? = nil

  def zero?
    self == 0
  end

  def nonzero?
    zero? ? nil : self
  end

  def positive?
    self > 0
  end

  def negative?
    self < 0
  end

  # Zero is asked to join this number, and this number is taken from it.
  def -@
    pair = coerce(0)
    pair[0] - pair[1]
  end

  def abs
    self < 0 ? -self : self
  end
  alias magnitude abs

  def abs2
    self * self
  end

  def to_int
    self.to_i
  end

  def div(other)
    raise ZeroDivisionError, "divided by 0" if 0 == other
    (self / other).floor
  end

  alias modulo %

  # The remainder first, which is the order CRuby's compiler makes the two.
  def divmod(other)
    mod = self % other
    [div(other), mod]
  end

  # `%`, moved back across zero when the two signs differ. What is not a
  # number is asked to `coerce` first. CRuby's `num_remainder`.
  def remainder(other)
    left = self
    unless Numeric === other
      pair = __coerce_pair__(other, true)
      left = pair[0]
      other = pair[1]
    end
    mod = left % other
    if !(mod == 0) && ((left < 0 && other > 0) || (left > 0 && other < 0))
      return left if Float === other && !other.infinite?.nil?
      mod - other
    else
      mod
    end
  end

  def fdiv(other)
    Float(self) / other
  end

  # The division that does not truncate: as a Rational, unless by a Float.
  def quo(other)
    return fdiv(other) if Float === other
    Rational.__to_rational__(self) / other
  end

  # What `round`'s `half:` says: `:up`, which nil is too, `:even` or `:down`, by
  # a Symbol or a String in either case. CRuby's `rb_num_get_rounding_option`.
  def self.__rounding__(half)
    return :up if nil.equal?(half) || :up.equal?(half)
    name = Symbol === half ? half.name : String.try_convert(half)
    case name && name.downcase
    when "up" then :up
    when "even" then :even
    when "down" then :down
    else raise ArgumentError, "invalid rounding mode: #{half}"
    end
  end

  def numerator = self.to_r.numerator
  def denominator = self.to_r.denominator

  def floor(*digits) = Float(self).floor(*digits)
  def ceil(*digits) = Float(self).ceil(*digits)
  def round(*digits) = Float(self).round(*digits)
  def truncate(*digits) = Float(self).truncate(*digits)
end

class Numeric
  # What `Integer#<=>` falls back on for anything but two numbers the VM
  # holds unboxed: the method above, under the name the primitive sends.
  alias __cmp_slow__ <=>
end
