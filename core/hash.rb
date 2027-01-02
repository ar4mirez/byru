# Hash.
#
# The pairs are kept by `hash.rs` in `byru-vm` (#131), in one list in insertion
# order: each key's code as it was when stored (#22), the key and the value,
# and past sixteen pairs an index from code to pair (#729). No instance
# variable holds any of it. What is one is the default and whether it is a
# block, and a Hash that was given no default has neither.
#
# The methods here name a pair by its position in that list, which a delete
# leaves as it was for every other: `__live__(at)` is the first pair from a
# position on, `__key_at__` and `__value_at__` what is there, `__put__` and
# `__cut__` change it. Positions are given out anew only while the Hash is not
# being iterated. So a method that calls the program between two pairs either
# counts as an iteration, as below, or asks again where its pair is.
#
# `hash.rs` also answers a call of `[]`, `[]=`, `key?`, `fetch`, `delete`,
# `shift`, `__index__`, `keys`, `values`, `to_a`, `merge`, `size`, `empty?`,
# `compare_by_identity?`, `dup` or `clone` where it stands, without running the
# method here, when the whole answer is in the VM: a key it hashes itself or
# whose `hash` is `Kernel`'s, no block, no `default` of the program's, no frozen
# Hash to change. It calls no Ruby. A key
# with a `hash` of its own is this file's: that is taken here, and `__find__`
# asks a key's `eql?` about each pair the walk stops at. The two have to agree,
# so what changes in one of those methods changes there too.
#
# So are the passes over all the pairs: a copy (`__fill__`, `__copied__`,
# `__bare__`), the keys, the values or the pairs (`__column__`), and the pairs
# of another Hash taken in (`__take_in__`) or compared (`__same__`). A copy
# keeps the codes, as CRuby's does, so a key's `hash` is not asked again and one
# that changed since it was stored is not found in the copy either. A copy is
# made whole; the others go over some thousands of pairs at most, and the loops
# here go on from there.
# `__take_in__` and `__same__` stop at a pair whose key or value has a method of
# its own to ask, which is asked here, and go on after it.
#
# A Hash that is being iterated takes no new key, as in CRuby: an `each` would
# go on into the ones its block adds. Its cell counts the iterations under way,
# where no program can see them. `__iterate__` adds one and says whether it did,
# which it does not for a frozen Hash, and `__iterated__` takes that one back,
# in an `ensure`. So what leaves the block leaves the count as it was, and an
# iteration that is never finished, by an Enumerator's `next`, keeps it.
# `__append__` refuses the key, and it is the only way to store one. Every
# method here that calls the program between two pairs walks them with
# `__each_pair__`, which counts, or, where CRuby walks a copy it made first,
# makes that copy.
#
# A subclass may override any public method, and CRuby's C calls almost none
# of them from another: `merge` does not call `to_a`, `[]=` or `dup`. So a
# method here reaches the receiver, and a Hash it is given, through the private
# names, `hash.rs`'s and those at the end of this file, and asks a class with
# `===`. What CRuby does call is written as the plain send it is: `default` on a
# miss, `inspect` in a FrozenError, a key's `hash` and `eql?`; a value's `==` is
# asked with `__equal__`. The calls CRuby 4.0.9 makes are in
# `crates/byru-vm/tests/overrides.txt`.
class Hash
  include Enumerable

  # `Hash.new`, `Hash.new(0)`, `Hash.new { |h, k| ... }`, and the `capacity:`
  # keyword, which is a sizing hint this representation has no use for.
  def initialize(*default, capacity: 0, &blk)
    # A block *and* a positional default is an error even when that default is
    # `nil`: `Hash.new(nil) { 0 }` raises. So this counts arguments given rather
    # than testing one for nil.
    given = default.__size__
    if given > 0 && (given > 1 || blk)
      raise ArgumentError, "wrong number of arguments (given #{given}, expected #{blk ? "0" : "0..1"})"
    end
    __check_frozen__ if __frozen__
    if blk
      __set_default__(blk, true)
    else
      __set_default__(default.__aref__(0), false)
    end
    self
  end

  # `Hash[...]` takes one Array of pairs, one Hash, or an even-length flat
  # argument list. An odd flat list is an ArgumentError, not a dropped value.
  def self.[](*given)
    return __from_pairs_or_hash__(given[0]) if given.size == 1
    if given.size % 2 != 0
      raise ArgumentError, "odd number of arguments for Hash"
    end
    # An instance of the class it was called on, never initialized: measured,
    # `MyHash[...]` is a MyHash and its `initialize` does not run.
    out = allocate
    i = 0
    while i < given.size
      out.__store__(given[i], given[i + 1])
      i = i + 2
    end
    out
  end

  # `rb_hash_s_create`: what converts with `to_hash`, then with `to_ary`, whose
  # elements convert with `to_ary` too.
  def self.__from_pairs_or_hash__(source)
    hash = try_convert(source)
    out = allocate
    unless hash.nil?
      # One that compares by identity gives its pairs to one that does not.
      return out.__fill_from__(hash, false) unless hash.__identity__
      return out.__merge_one__(hash)
    end
    pairs = Array.__check_array__(source)
    raise ArgumentError, "odd number of arguments for Hash" if pairs.nil?
    i = 0
    while i < pairs.__size__
      element = pairs.__aref__(i)
      pair = Array.__check_array__(element)
      if pair.nil?
        raise ArgumentError, "wrong element type #{__shown_class__(element)} at #{i} (expected array)"
      end
      count = pair.__size__
      raise ArgumentError, "invalid number of elements (#{count} for 1..2)" if count < 1 || count > 2
      out.__store__(pair.__aref__(0), count == 2 ? pair.__aref__(1) : nil)
      i = i + 1
    end
    out
  end

  # A hash literal is `Hash.__new_hash__(key, value, ...)` (#157), and the pairs
  # it has after a `**` are `__add_pairs__`'s. A `**kw` parameter is
  # `Hash.__hash_of_rest__(pairs)` (#193): the binder is Rust and cannot send, so
  # it leaves the keywords no named parameter claimed as an `Array` of
  # `[key, value]` pairs, and the method's prologue makes the Hash of them, in
  # the call's source order.
  #
  # `hash.rs` does all three, and hands them to these when a key has a `hash` or
  # an `eql?` of its own.
  def self.__new_hash_asking__(*pairs)
    __new_hash__.__add_pairs_asking__(*pairs)
  end

  def self.__hash_of_rest_asking__(pairs)
    out = __new_hash__
    i = 0
    while i < pairs.__size__
      pair = pairs.__aref__(i)
      out.__store__(pair.__aref__(0), pair.__aref__(1))
      i = i + 1
    end
    out
  end

  def __add_pairs_asking__(*pairs)
    i = 0
    while i < pairs.__size__
      __store__(pairs.__aref__(i), pairs.__aref__(i + 1))
      i = i + 2
    end
    self
  end

  # `{ **other }`. Ruby converts with `to_hash`, so a Hash is used as it is and
  # anything else is asked to become one.
  def __merge_literal__(other)
    # `**nil` contributes nothing, and so does a `**h` whose `h` is nil —
    # measured, both answer `{}` rather than raising. Anything else that is not
    # a Hash still raises, which is why this is a nil check and not a rescue:
    # `{**5}` is `no implicit conversion of Integer into Hash`.
    return self if nil.equal?(other)

    __merge_one__(Hash.__to_hash__(other))
  end

  # A copy has to get its own pairs.
  #
  # `__dup__` leaves the copy empty, without a default, as CRuby's allocator
  # does, and this fills it. A class whose own `initialize_copy` does not call
  # this has an empty copy. Measured.
  #
  # `Kernel#dup` and `Kernel#clone` both call this (#201), but where `hash.rs`
  # answers them, which takes that there is no `initialize_copy` of the
  # program's.
  def initialize_copy(other)
    __check_frozen__ if __frozen__
    # An iterated Hash is left as it is by itself, and refuses any other.
    if __iterating__?
      return self if __identical__(other)
      raise RuntimeError, "can't replace hash during iteration"
    end
    __fill_from__(Hash.__to_hash__(other), true)
  end
  alias __copy_table__ initialize_copy

  # The pairs of `other`, with their codes and `compare_by_identity`, for this
  # Hash's own, and its default when `default` says so.
  def __fill_from__(other, default)
    __check_frozen__ if __frozen__
    __fill__(other, default)
  end

  # CRuby's `rb_hash_dup`, which `merge`, `compact` and `ruby2_keywords_hash`
  # copy with: the class, the instance variables, the default and
  # `compare_by_identity`, without a subclass's own `dup` or `initialize_copy`.
  alias __copy__ __copied__

  # `ruby2_keywords` (#200). The flag is a header bit that only the binder and
  # `ruby2_keywords_hash` set, so every other copy — `dup`, `merge` — is
  # unmarked, and `inspect` never shows it. Measured.
  def self.ruby2_keywords_hash?(hash)
    __check_hash__(hash)
    __reflect_keywords_hash__(hash, false)
  end

  # A marked copy: the class, the instance variables, the default and
  # `compare_by_identity` carry over, and the frozen state does not.
  def self.ruby2_keywords_hash(hash)
    __check_hash__(hash)
    copy = hash.__copy__
    __reflect_keywords_hash__(copy, true)
    copy
  end

  # CRuby's `Check_Type`, which names `nil`, `true` and `false` themselves.
  def self.__check_hash__(hash)
    return if Hash === hash
    raise TypeError, "wrong argument type #{__shown_class__(hash)} (expected Hash)"
  end

  # `default` and `default(key)` are the same method: with a key it runs the
  # default block, without one it answers nil where a block is what was set.
  # Measured — `Hash.new { |h, k| k }.default` is nil and `.default(:k)` is `:k`.
  def default(*key)
    return @__default__ unless @__default_is_proc__
    key.empty? ? nil : @__default__.__call__(self, key[0])
  end

  def default=(value)
    __check_frozen__
    @__default__ = value
    @__default_is_proc__ = false
    value
  end

  def default_proc
    @__default_is_proc__ ? @__default__ : nil
  end

  # Two checks Ruby makes and the messages it makes them with, measured: what
  # has no `to_proc`, or one that answers nil, is "wrong default_proc type X
  # (expected Proc)", and a *lambda* that cannot take two arguments is
  # "default_proc takes two arguments (2 for N)", N being how many it needs. A
  # plain proc is not arity-checked, because a proc ignores extra arguments
  # anyway. A Proc is sent `to_proc` too.
  def default_proc=(block)
    __check_frozen__
    if nil.equal?(block)
      @__default__ = nil
      @__default_is_proc__ = false
      return nil
    end
    made = Kernel.__check_funcall__(block, :to_proc) { nil }
    unless Proc === made
      given = Kernel.__class_of__(block)
      raise TypeError, "wrong default_proc type #{given} (expected Proc)" if nil.equal?(made)
      raise TypeError, "can't convert #{given} to Proc (#{given}#to_proc gives #{Kernel.__class_of__(made)})"
    end
    if Proc.instance_method(:lambda?).bind_call(made)
      arity = Proc.instance_method(:arity).bind_call(made)
      if arity != 2 && (arity >= 0 || arity < -3)
        raise TypeError, "default_proc takes two arguments (2 for #{arity < 0 ? -arity - 1 : arity})"
      end
    end
    @__default__ = made
    @__default_is_proc__ = true
    made
  end

  def size
    __count__
  end
  alias length size

  def empty?
    __empty__?
  end

  # Key identity is `hash` then `eql?`, not `==`, which is CRuby's (#22): a
  # candidate must have the same hash code *and* be `eql?` — asked of the key
  # being looked up — or be the very same object. `1` and `1.0` stay distinct
  # keys because they are `==` but not `eql?`, and a key class whose `hash`
  # disagrees with its `eql?` is not found, as in Ruby. Every lookup here is
  # the same walk, `__seek__` and then `__find__`, so `[]`, `[]=`, `key?`,
  # `fetch` and `delete` all agree by construction.
  #
  # A key's code is taken when it is stored, and kept with the pair, so a key
  # mutated afterwards is not found until `rehash` — which is Ruby's behaviour
  # and what `rehash_spec.rb` checks.
  #
  # Under `compare_by_identity` the only question is identity, and neither
  # `hash` nor `equal?` is called: measured. `__code__` answers a code of the
  # object itself there.
  #
  # `__seek__` is the walk, in the VM, and answers unless a stored key with the
  # same code has to be asked about with `eql?`: `__find__` is then the rest.
  # `[]`, `fetch`, `key?` and `[]=` write these lines out themselves, since
  # every look-up pays for each send on this path.
  def __index__(key)
    code = __code__(key) || __element_hash__(key)
    at = __seek__(key, code)
    at && at < 0 ? __find__(key, code, at) : at
  end

  # The rest of a look-up `__seek__` could not finish, `at` being its answer:
  # -1 when it did not begin, for want of the codes, and less when only
  # `key.eql?` can tell whether the pair there is the one. That may change this
  # very Hash, and when the pairs have other positions after it the look-up
  # begins again, as CRuby's does after a rebuild. In a small Hash it ends where
  # the pairs ended when it began. A pair that `eql?` deletes and calls equal is
  # found all the same, and what is stored in it is lost. Measured.
  def __find__(key, code, at)
    while at && at < 0
      if at == -1
        __take_codes__
        at = __seek__(key, code)
      else
        at = __next__(key, code, at, key.eql?(__key_at__(at)))
      end
    end
    at
  end

  # The codes of pairs the VM filed without asking: those of a `**` argument.
  def __take_codes__
    at = nil
    while at = __uncoded__(at)
      __file_code__(at, __element_hash__(__key_at__(at)))
    end
  end

  # CRuby's Hash has one of its own, which `instance_methods(false)` shows.
  def freeze
    super
  end

  # A key's hash code. CRuby's `any_hash` hashes nil, true, false, an Integer,
  # a Float, a Symbol and any String itself, a String subclass's included, and
  # calls `hash` only for the rest: a program that redefines `Integer#hash` does
  # not move its keys (#320). Measured on ruby 4.0.7.
  def __key_hash__(key)
    code = __any_hash__(key)
    code.nil? ? __element_hash__(key) : code
  end

  def compare_by_identity
    # Once it does, asking again changes nothing, frozen or not. Measured.
    return self if __identity__
    __check_frozen__
    raise RuntimeError, "compare_by_identity during iteration" if __iterating__?
    __by_identity__
  end

  def compare_by_identity?
    __identity__
  end

  # Every key's hash code taken afresh. Two keys that have become `eql?` since
  # they were stored collapse into the first one's position, keeping the later
  # value — CRuby re-inserts in order. Measured. They are stored into another
  # Hash first, so a key whose `hash` raises leaves this one as it was.
  def rehash
    raise RuntimeError, "rehash during iteration" if __iterating__?
    __check_frozen__
    fresh = __like_self__
    __each_pair__ { |key, value| fresh.__store__(key, value) }
    __fill__(fresh, false)
  end

  # A miss goes through `default`, which is a method rather than the ivar: a
  # `Hash` subclass overriding `default(key)` is how ruby/spec's `DefaultHash`
  # answers 100 for every key, and reading `@__default__` here would never see it.
  def [](key)
    code = __code__(key) || __element_hash__(key)
    at = __seek__(key, code)
    at = __find__(key, code, at) if at && at < 0
    return __value_at__(at) unless at.nil?
    default(key)
  end

  # `fetch(k, nil)` answers nil; only `fetch(k)` with no block raises. So this
  # counts the arguments given rather than testing one for nil.
  def fetch(*fallback)
    if fallback.size < 1 || fallback.size > 2
      raise ArgumentError,
            "wrong number of arguments (given " + fallback.size.to_s + ", expected 1..2)"
    end
    __warning__("block supersedes default value argument") if fallback.size > 1 && block_given?
    key = fallback[0]
    code = __code__(key) || __element_hash__(key)
    at = __seek__(key, code)
    at = __find__(key, code, at) if at && at < 0
    return __value_at__(at) unless at.nil?
    return yield(key) if block_given?
    return fallback[1] if fallback.size > 1
    raise KeyError, "key not found: " + key.inspect
  end

  # A String key that is not frozen is stored as a frozen copy, so mutating
  # the caller's String cannot move it in the table — measured, and
  # `compare_by_identity` is the one table that keeps the caller's own object.
  # So does a key of a String subclass: it is stored as it is, unfrozen. Measured.
  # `String === key`, not `key.is_a?`: a key may be a `BasicObject`.
  #
  # The key's code is taken once and filed with it, so a key's `hash` runs
  # once per store, as CRuby's does.
  def []=(key, value)
    __check_frozen__
    code = __code__(key) || __element_hash__(key)
    at = __seek__(key, code)
    at = __find__(key, code, at) if at && at < 0
    if at.nil?
      __add__(key, value, code)
    else
      __set_value__(at, value)
    end
    value
  end

  alias store []=

  # Another value for the pair at `at`. What the program did meanwhile may have
  # frozen this, and then the very value it has is still no error. Measured.
  def __set_value__(at, value)
    __check_frozen__ if __frozen__ && !value.__identical__(__value_at__(at))
    __put__(at, value)
  end

  # A pair whose key the Hash does not have, `code` being the key's.
  def __add__(key, value, code)
    __check_frozen__ if __frozen__
    # The class is asked through its singleton only when it has one.
    if !__identity__ && String === key &&
       (String.equal?(__reflect_class_of__(key)) || String.equal?(Kernel.__class_of__(key))) && !key.__frozen__
      key = key.__dup__.freeze
    end
    __append__(key, value, code)
  end

  def key?(key)
    code = __code__(key) || __element_hash__(key)
    at = __seek__(key, code)
    at = __find__(key, code, at) if at && at < 0
    !at.nil?
  end

  alias has_key? key?
  alias include? key?
  alias member? key?

  def value?(value)
    __each_pair__ { |_, held| return true if held.__equal__(value) }
    false
  end

  alias has_value? value?

  # The implicit conversion: the receiver, a subclass's included. Measured.
  def to_hash = self

  # `to_h` hands the block the key and the value as two arguments, where
  # Enumerable's would hand it the one pair. Without a block it answers the
  # receiver itself, not a copy. Measured.
  def to_h
    # A subclass answers a plain Hash copy, default included; a Hash answers
    # itself. Measured.
    unless block_given?
      return self if Hash.equal?(__reflect_class_of__(self)) || Hash.equal?(Kernel.__class_of__(self))
      out = {}
      out.__send__(:__copy_table__, self)
      return out
    end
    out = {}
    # `__each_pair__`, written out, as `each_pair` has it.
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        made = yield(__key_at__(i), __value_at__(i))
        row = Array === made ? made : Array.__check_array__(made)
        if row.nil?
          raise TypeError, "wrong element type #{Kernel.__class_of__(made)} (expected array)"
        end
        unless row.__size__ == 2
          raise ArgumentError, "element has wrong array length (expected 2, was #{row.__size__})"
        end
        out.__store__(row.__aref__(0), row.__aref__(1))
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
    out
  end

  # `select`, `filter` and `reject` answer a Hash, not the Array of pairs
  # Enumerable would build. Hash overrides exactly these three — `find_all`,
  # `filter_map`, `map` and `partition` all still answer Arrays. Measured.
  # CRuby makes a copy and takes pairs out of it: the block may add keys, which
  # are not reached, and sees no change to this Hash in what it is handed. The
  # copy has no holes, so its positions are 0 up, and counts as iterated to
  # keep them. The loop is written out in each, since a block of its own would
  # be a second call for every pair.
  def select
    return __sized_enum__(:filter.equal?(__callee__) ? :filter : :select) unless block_given?
    out = __bare__
    out.__iterate__
    count = out.__count__
    i = 0
    while i < count
      out.__cut__(i) unless yield(out.__key_at__(i), out.__value_at__(i))
      i = i + 1
    end
    out.__iterated__
    out
  end
  alias filter select

  def reject
    return __sized_enum__(:reject) unless block_given?
    out = __bare__
    out.__iterate__
    count = out.__count__
    i = 0
    while i < count
      out.__cut__(i) if yield(out.__key_at__(i), out.__value_at__(i))
      i = i + 1
    end
    out.__iterated__
    out
  end

  def keys
    __column__(0) || __columns__(0)
  end

  def values
    __column__(1) || __columns__(1)
  end

  # An Array of what `__column__` says of every pair, where they are too many
  # for it to answer at once: by as many passes as it takes.
  def __columns__(which)
    out = []
    at = 0
    while at
      at = __column__(which, out, at)
    end
    out
  end

  # Yields one value, the `[key, value]` pair — not two. Measured: a
  # `{ |x| }` block over a hash binds `x` to the pair, and a `{ |k, v| }` one
  # gets its two locals from the block's own auto-splat rather than from here.
  # Yielding two would leave the first shape holding only the key.
  #
  # ponytail: a program's own alias of `each_pair` makes an `each` enumerator,
  # where CRuby's names `each_pair`. So does one of `filter` a `select`
  # enumerator, and one of `filter!` a `select!`. Exact once a method keeps the
  # name it was aliased from.
  def each_pair
    # Each pair is a new Array, as CRuby's is, but one serves for all when the
    # block takes it apart. Nil when there is no block.
    row = __pair_row__
    return __sized_enum__(:each_pair.equal?(__callee__) ? :each_pair : :each) unless row
    # `__each_pair__`, written out: a block of its own would be a second call
    # for every pair.
    counted = __iterate__
    begin
      i = 0
      begin
        while pair = __pair__(i, row)
          yield pair
          i = i + 1
        end
        # The end, or a hole.
      end while i = __live__(i)
    ensure
      __iterated__ if counted
    end
    self
  end
  alias each each_pair

  # CRuby's `rb_hash_foreach`: each key and value, while the Hash takes no new
  # key. A pair deleted before it is reached is not reached.
  def __each_pair__
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        yield __key_at__(i), __value_at__(i)
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
  end

  def each_key
    return __sized_enum__(:each_key) unless block_given?
    # `__each_pair__`, written out.
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        yield __key_at__(i)
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
    self
  end

  def each_value
    return __sized_enum__(:each_value) unless block_given?
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        yield __value_at__(i)
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
    self
  end

  # A block is the "not found" answer, and it is called with the key — so
  # `{}.delete(:x) { |k| 5 }` is 5 rather than nil.
  def delete(key)
    __check_frozen__
    at = __index__(key)
    if at.nil?
      return yield(key) if block_given?
      return nil
    end
    __cut__(at)
  end

  # A Hash is its own hash pattern subject (#165). The key list is ignored:
  # Ruby's own `Hash#deconstruct_keys` answers the whole hash either way, and
  # the pattern picks what it wants out of it.
  def deconstruct_keys(keys)
    self
  end

  def to_a
    __column__(2) || __columns__(2)
  end

  # Every mutation checks first, the way `core/regexp.rb` and `core/range.rb`
  # already do. Measured: "can't modify frozen Hash: {}".
  # --- merging ---------------------------------------------------------------

  # `merge` answers a new Hash even with no arguments at all — measured:
  # `h.merge.equal?(h)` is false. The block sees `(key, old, new)` and its value
  # becomes the entry, and it only fires on a key both sides hold.
  def merge(*others, &block)
    out = __copy__
    out.__merge_from__(others, block)
    out
  end

  def merge!(*others, &block)
    __check_frozen__
    __merge_from__(others, block)
    self
  end

  alias update merge!

  def __merge_from__(others, block)
    i = 0
    while i < others.size
      other = Hash.__to_hash__(others[i])
      block.nil? ? __merge_one__(other) : __merge_asking__(other, &block)
      i = i + 1
    end
    self
  end

  # The pairs of `other` stored here: by `__take_in__` as far as it goes, and
  # one at a time where a key has its own `hash` or `eql?`, which may change
  # either Hash. A Hash merged into itself has every key already, so it gains
  # none.
  def __merge_one__(other)
    i = __take_in__(other, 0)
    return self unless other.__live__(i)
    # `__each_pair__`, written out.
    counted = other.__iterate__
    begin
      while i = other.__live__(i)
        __store__(other.__key_at__(i), other.__value_at__(i))
        i = __take_in__(other, i + 1)
      end
    ensure
      other.__iterated__ if counted
    end
    self
  end

  # The same where the block says what becomes of a key both have.
  def __merge_asking__(other)
    counted = other.__iterate__
    begin
      i = 0
      while i = other.__live__(i)
        key = other.__key_at__(i)
        value = other.__value_at__(i)
        code = __code__(key) || __element_hash__(key)
        at = __seek__(key, code)
        at = __find__(key, code, at) if at && at < 0
        if at.nil?
          __add__(key, value, code)
        else
          # The block is called with the entry in hand, and may add no other.
          # One it deletes stays deleted. Measured.
          entered = __iterate__
          begin
            value = yield(key, __value_at__(at), value)
            __set_value__(at, value)
          ensure
            __iterated__ if entered
          end
        end
        i = i + 1
      end
    ensure
      other.__iterated__ if counted
    end
  end

  # The argument's comparison and default come over with its pairs, and the
  # receiver's own are dropped: measured both ways.
  def replace(other)
    __check_frozen__
    return self if __identical__(other)
    # Before the argument is converted. Measured.
    raise RuntimeError, "can't replace hash during iteration" if __iterating__?
    other = Hash.__to_hash__(other)
    return self if other.__identical__(self)
    __copy_table__(other)
  end

  def clear
    __check_frozen__
    __clear__
  end

  # --- lookup ----------------------------------------------------------------

  # `==`, not the table's `eql?`: `{1.0 => :v}.assoc(1)` finds the entry where
  # `key?(1)` would not, because `1.0.eql?(1)` is false while `1.0 == 1` is
  # true. So this scans rather than indexes.
  def assoc(key)
    __each_pair__ { |held, value| return [held, value] if key.__equal__(held) }
    nil
  end

  def rassoc(value)
    __each_pair__ { |key, held| return [key, held] if value.__equal__(held) }
    nil
  end

  # A step that is present but cannot be dug into is a TypeError naming the
  # class, not a nil — measured: `{a: 1}.dig(:a, :b)` says
  # "Integer does not have #dig method". A step that is *absent* stops at nil.
  def dig(*path)
    if path.empty?
      raise ArgumentError, "wrong number of arguments (given 0, expected 1+)"
    end
    value = __aref__(path[0])
    return value if path.size == 1 || nil.equal?(value)
    # The rest of the path goes to the inner object in one call, which does
    # the rest itself: measured, an object's own `dig` is not recursed into.
    Kernel.__check_funcall__(value, :dig, *path.__take__(1, path.size - 1)) do
      raise TypeError, "#{__reflect_class_of__(value)} does not have #dig method"
    end
  end

  def values_at(*wanted)
    out = []
    wanted.each { |key| out.push(__aref__(key)) }
    out
  end

  def fetch_values(*wanted, &block)
    out = []
    wanted.each { |key| out.push(block.nil? ? __fetch__(key) : __fetch__(key, &block)) }
    out
  end

  # `__index__` rather than `[]`: Ruby uses the regular reader even on a
  # subclass that overrides `[]`, which `slice_spec.rb` pins.
  def slice(*wanted)
    out = __like_self__
    wanted.each do |key|
      at = __index__(key)
      out[key] = __value_at__(at) unless at.nil?
    end
    out
  end

  def except(*unwanted)
    out = __bare__
    unwanted.each { |key| out.__delete__(key) }
    out
  end

  # --- in place --------------------------------------------------------------

  # `reject!`, `select!` and `compact!` answer nil when they changed nothing,
  # while `delete_if` and `keep_if` always answer self. That is the only
  # difference between the two pairs, and it is measured rather than guessed.
  def reject!(&block)
    return __sized_enum__(:reject!) if block.nil?
    __check_frozen__
    __remove_where__(true, &block) ? self : nil
  end

  def delete_if(&block)
    return __sized_enum__(:delete_if) if block.nil?
    __check_frozen__
    __remove_where__(true, &block)
    self
  end

  def select!(&block)
    return __sized_enum__(:filter!.equal?(__callee__) ? :filter! : :select!) if block.nil?
    __check_frozen__
    __remove_where__(false, &block) ? self : nil
  end

  alias filter! select!

  def keep_if(&block)
    return __sized_enum__(:keep_if) if block.nil?
    __check_frozen__
    __remove_where__(false, &block)
    self
  end

  # Whether any pair is gone, one the block deleted itself included. Each goes
  # as it is found, so the block sees the Hash shrink, and a Hash it has frozen
  # keeps the rest. Measured.
  def __remove_where__(when_true)
    size = __count__
    # `__each_pair__`, written out, as `each_pair` has it.
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        if yield(__key_at__(i), __value_at__(i)) ? when_true : !when_true
          __check_frozen__ if __frozen__
          __cut__(i)
        end
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
    size != __count__
  end

  # A copy as `merge` makes one, a subclass's own class included. Measured.
  def compact
    copy = __copy__
    copy.__compact__
    copy
  end

  def compact!
    __check_frozen__
    __compact__ == 0 ? nil : self
  end

  # --- shaping ---------------------------------------------------------------

  def invert
    out = {}
    __each_pair__ { |key, value| out[value] = key }
    out
  end

  # Depth 1 by default, so a value that is an Array stays one: `{a: [1, 2]}
  # .flatten` is `[:a, [1, 2]]`. Depth 0 is the pairs themselves and a negative
  # depth is unbounded. What is left past the pairs is `Array#flatten`'s, as in
  # `rb_hash_flatten`.
  def flatten(*depth)
    level = depth.empty? ? 1 : __to_int__(depth[0])
    return __to_a__ if level == 0
    out = __column__(3) || __columns__(3)
    level == 1 ? out : out.flatten(level < 0 ? level : level - 1)
  end

  def transform_values
    return __sized_enum__(:transform_values) unless block_given?
    # As `select` has it.
    out = __bare__
    count = out.__count__
    i = 0
    while i < count
      out.__put__(i, yield(out.__value_at__(i)))
      i = i + 1
    end
    out
  end

  def transform_values!(&block)
    return __sized_enum__(:transform_values!) if block.nil?
    __check_frozen__
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        value = block.__call__(__value_at__(i))
        __check_frozen__ if __frozen__
        __put__(i, value)
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
    self
  end

  # With a Hash argument, a key it does not hold is left alone rather than
  # dropped: `{a: 1, b: 2}.transform_keys({a: :x})` is `{x: 1, b: 2}`.
  def transform_keys(*mapping, &block)
    return __sized_enum__(:transform_keys) if block.nil? && mapping.empty?
    table = Hash.__mapping__(mapping)
    out = {}
    # `__each_pair__`, written out, as `each_pair` has it.
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        key = __key_at__(i)
        value = __value_at__(i)
        key = table.nil? ? yield(key) : Hash.__mapped__(key, table, block)
        out.__store__(key, value)
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
    out
  end

  # The one Hash `transform_keys` may be given, or nil.
  def self.__mapping__(given)
    return nil if given.empty?
    raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 0..1)" if given.size > 1
    __to_hash__(given[0])
  end

  # What `table` holds for `key`, never its default; else what `block` makes
  # of it; else the key.
  def self.__mapped__(key, table, block)
    at = table.nil? ? nil : table.__index__(key)
    return table.__value_at__(at) unless at.nil?
    block.nil? ? key : block.__call__(key)
  end

  # `h.to_proc` is a lambda, which is observable: `.lambda?` is true.
  def to_proc
    table = self
    ->(key) { table.__aref__(key) }
  end

  # Hash's own in CRuby, and it does not call `each`. A pattern is asked
  # `===` of each pair; with neither, any pair at all will do.
  def any?(*pattern)
    if pattern.size > 1
      raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 0..1)"
    end
    if pattern.size == 1
      __warning__("given block not used") if block_given?
      wanted = pattern[0]
      __each_pair__ { |key, value| return true if wanted === [key, value] }
      return false
    end
    row = __pair_row__
    return __count__ > 0 unless row
    # `__each_pair__`, written out, as `each_pair` has it.
    counted = __iterate__
    begin
      i = 0
      while i = __live__(i)
        return true if yield __pair__(i, row)
        i = i + 1
      end
    ensure
      __iterated__ if counted
    end
    false
  end

  def __check_frozen__
    return unless __frozen__
    raise FrozenError.new("can't modify frozen #{Kernel.__class_of__(self)}: #{inspect}", receiver: self)
  end

  # Keys are matched by the table's own rule — `eql?` and `hash` — while values
  # are compared with `==`. Measured, and the two halves disagree:
  # `{1 => 2} == {1.0 => 2}` is false because `1.0.eql?(1)` is not, while
  # `{a: 1} == {a: 1.0}` is true because `1 == 1.0` is. Order does not matter.
  #
  # `eql?` is the same walk with `eql?` on the values too, which is what makes
  # `{a: 1}.eql?({a: 1.0})` false where `==` is true.
  #
  # What is not a Hash but answers `to_hash` is asked instead, `other == self`,
  # and is not converted. Measured.
  def ==(other)
    return true if __identical__(other)
    if Hash === other
      same = __same__(other, false, 0)
      return Integer === same ? __same_pairs__(other, false, same) : same
    end
    return false unless Hash.__responds__(other, :to_hash)
    other.__equal__(self)
  end

  def eql?(other)
    return true if __identical__(other)
    if Hash === other
      same = __same__(other, true, 0)
      return Integer === same ? __same_pairs__(other, true, same) : same
    end
    return false unless Hash.__responds__(other, :to_hash)
    other.eql?(self) ? true : false
  end

  # Two empty hashes are equal whatever their comparison, and two non-empty
  # ones that differ only in `compare_by_identity` are not. Measured.
  #
  # A pair already being compared is taken as equal, which is how
  # `h = {}; h[:x] = h; h == {x: h}` terminates and answers true, as CRuby's
  # `rb_exec_recursive_paired` does. It shares the stack `Array#==` uses,
  # because the recursion can run through either.
  #
  # `__same__` compares what calls no method of the program's, and says at which
  # pair, `i`, there is one to call. A pair already being compared is one of those: its
  # Hash is a value, or in one.
  def __same_pairs__(other, strict, i)
    comparing = Array.__comparing__
    return true if comparing.__holds__?(self, other)
    comparing.push(self, other)
    counted = __iterate__
    begin
      while i = __live__(i)
        at = other.__index__(__key_at__(i))
        return false if at.nil?
        mine = __value_at__(i)
        value = other.__value_at__(at)
        return false unless strict ? mine.__identical__(value) || mine.eql?(value) : mine.__equal__(value)
        i = __same__(other, strict, i + 1)
        return i unless Integer === i
      end
    ensure
      __iterated__ if counted
      comparing.pop(2)
    end
    true
  end

  def inspect
    return "{}".b.__force_encoding__(2) if __count__ == 0
    Kernel.__inspect_guard__(self, "{...}") do
      out = "{".b.__force_encoding__(2)
      # `rb_inspect`'s `rb_obj_as_string`: a key's or value's `inspect` that
      # answers something else is sent `to_s`. Then its escape of one in
      # neither the default encoding nor ASCII (`String.__inspect_target__`),
      # tested inline so the common one pays for no send.
      target = String.__inspect_target__
      __each_pair__ do |key, value|
        out << ", " unless out.__bytesize__ == 1
        if Symbol === key
          out << Hash.__symbol_key__(key) << " "
        else
          part = key.inspect
          if String === part
            part = String.__escape__(part) if part.__encoding_index__ != target && !part.ascii_only?
          else
            part = Array.__as_string__(part.to_s, part)
            part = String.__escape__(part) unless part.__encoding_index__ == target || part.ascii_only?
          end
          out << part << " => "
        end
        part = value.inspect
        if String === part
          part = String.__escape__(part) if part.__encoding_index__ != target && !part.ascii_only?
        else
          part = Array.__as_string__(part.to_s, part)
          part = String.__escape__(part) unless part.__encoding_index__ == target || part.ascii_only?
        end
        out << part
      end
      out << "}"
    end
  end

  # Ruby 3.4's form for a Symbol key: `name:` when the name is a plain
  # identifier the inspect encoding can show, and a quoted
  # `"name":` otherwise. Measured: the Symbol-key block in
  # `crates/byru-vm/tests/eval.txt` is the table this answers to.
  def self.__symbol_key__(key)
    name = key.to_s
    plain = (name.ascii_only? || String.__inspect_encoding__ == name.encoding) &&
            Symbol.__printable__(name) &&
            Symbol.__probe__(name).match?(/\A[A-Za-z_\u0080-\u{10FFFF}][A-Za-z0-9_\u0080-\u{10FFFF}]*[?!]?\z/)
    plain ? "#{name}:" : "#{name.inspect}:"
  end

  alias to_s inspect

  # An empty Hash that compares keys the way this one does: `select`, `reject`,
  # `slice`, `except` and `transform_values` keep
  # `compare_by_identity`, and `transform_keys` and `invert` drop it. Measured
  # on ruby 4.0.7, one method at a time.
  def __like_self__
    out = {}
    out.__by_identity__ if __identity__
    out
  end

  # A content digest (#22): the same whatever order the pairs were added in —
  # each pair's digest is summed — and the same for two hashes that are `eql?`,
  # a self-containing one included, through `__recursive_hash__`. A key's code
  # and a value's are both taken as a key's is: a String subclass's own `hash`
  # is not called. Measured.
  def hash
    __recursive_hash__(__hash_combine__(:__byru_recursive_hash__, __count__)) do
      sum = 0
      __each_pair__ do |key, value|
        digest = __hash_combine__(__key_hash__(key), __key_hash__(value))
        sum = (sum + digest) & 0x3fffffffffffffff
      end
      __hash_combine__(:__byru_hash__, __count__, sum)
    end
  end

  # The first pair, removed by its position: its key may have changed since it
  # was stored. Nil when there is none — measured, whatever the default says:
  # `Hash.new(5).shift` is nil.
  def shift
    __check_frozen__
    at = __live__(0)
    return nil if at.nil?
    pair = __pair__(at, true)
    __cut__(at)
    pair
  end

  # The subset order: `a <= b` when every pair of `a` is in `b`, by the same
  # rules `==` uses — keys by the table, values by `==`.
  def <=(other)
    __within__(Hash.__to_hash__(other))
  end

  def <(other)
    other = Hash.__to_hash__(other)
    __count__ < other.__count__ && __within__(other)
  end

  def >=(other)
    Hash.__to_hash__(other).__within__(self)
  end

  def >(other)
    other = Hash.__to_hash__(other)
    other.__count__ < __count__ && other.__within__(self)
  end

  def __within__(other)
    return false if __count__ > other.__count__
    __each_pair__ do |key, value|
      at = other.__index__(key)
      return false unless !at.nil? && value.__equal__(other.__value_at__(at))
    end
    true
  end

  # The first key whose value is `==` to `value`; never the default.
  def key(value)
    __each_pair__ { |key, held| return key if held.__equal__(value) }
    nil
  end

  # In place, with CRuby's order: each original pair is removed — unless its
  # key is one this call already produced — and its new key stored, so a new
  # key never collides with an old one still waiting to be renamed. A Hash
  # argument maps what it holds and leaves the rest to the block.
  def transform_keys!(*mapping, &block)
    if mapping.empty? && block.nil?
      return __sized_enum__(:transform_keys!)
    end
    __check_frozen__
    table = Hash.__mapping__(mapping)
    produced = {}
    __to_a__.each do |key, value|
      __delete__(key) unless produced.key?(key)
      new_key = Hash.__mapped__(key, table, block)
      __store__(new_key, value)
      produced[new_key] = nil
    end
    self
  end

  # `rb_check_hash_type`: a Hash as is, what a `to_hash` answers (a private one
  # counts), and nil when there is none or it declines; a `to_hash` that
  # answers something else is a TypeError. Measured.
  def self.try_convert(value)
    return value if Hash === value
    converted = Kernel.__check_funcall__(value, :to_hash) { return nil }
    return converted if nil.equal?(converted) || Hash === converted
    __to_hash_failed__(value, converted)
  end

  # `rb_convert_type` to Hash: like `try_convert`, but there has to be an
  # answer.
  def self.__to_hash__(value)
    return value if Hash === value
    converted = Kernel.__check_funcall__(value, :to_hash) do
      raise TypeError, "no implicit conversion of #{__shown_class__(value)} into Hash"
    end
    return converted if Hash === converted
    __to_hash_failed__(value, converted)
  end

  def self.__to_hash_failed__(value, converted)
    klass = Kernel.__class_of__(value)
    raise TypeError, "can't convert #{klass} to Hash (#{klass}#to_hash gives #{Kernel.__class_of__(converted)})"
  end

  # `rb_respond_to`: whether `object`, which may be a `BasicObject`, has a public
  # `name`. A `respond_to?` or `respond_to_missing?` of its own is asked. Measured.
  def self.__responds__(object, name)
    if Kernel.__overrides__?(__reflect_class_of__(object), :respond_to?, Kernel)
      return object.__send__(:respond_to?, name)
    end
    Kernel.instance_method(:respond_to?).bind_call(object, name)
  end

  # How a TypeError names what it was given: `nil`, `true` and `false`
  # themselves, and the class of anything else.
  def self.__shown_class__(value)
    nil.equal?(value) || true.equal?(value) || false.equal?(value) ? value.inspect : Kernel.__class_of__(value)
  end

  # `to_enum` with the size, for the methods here that take a block and were
  # given none. CRuby's `RETURN_SIZED_ENUMERATOR` calls neither.
  def __sized_enum__(method)
    Enumerator.allocate.__init_for__(self, method, [], -> { __count__ })
  end

  # The public methods the ones above call on a Hash, under names a subclass
  # does not override.
  alias __aref__ []
  alias __store__ []=
  alias __fetch__ fetch
  alias __delete__ delete
  alias __keys__ keys
  alias __values__ values
  alias __to_a__ to_a
end
