# Module — reflection over the class table.
#
# `name` and `ancestors` read tables only the VM has, so they are primitives.
# The predicates below are Ruby on top of them.
class Module
  # An anonymous module has no name, and Ruby answers `#<Class:0x...>` for one
  # — `self.class` rather than a literal, so a `Class` says `Class` and a
  # `Module` says `Module`. The address is `object_id` in hex, which is what
  # CRuby prints too.
  # A singleton class shows what it is attached to: a module by its own
  # `to_s`, any other object the way `Kernel#to_s` would. Measured.
  def to_s
    if singleton_class?
      attached = __reflect_attached__(self)
      shown = if __reflect_module_kind__(attached).nil?
        "#<" + attached.class.to_s + ":0x" + attached.__address__ + ">"
      else
        attached.to_s
      end
      return "#<Class:" + shown + ">"
    end
    n = name
    return n unless n.nil?
    ("#<" + self.class.name + ":0x" + __address__ + ">").__force_encoding__(0)
  end

  # A singleton class is frozen with the object it belongs to.
  def frozen?
    return true if super
    singleton_class? && __reflect_attached__(self).frozen?
  end

  def inspect
    to_s
  end

  # Read from the class table and never asked: nothing is sent to the object,
  # which may be a BasicObject, and an `is_a?` of its own has no say.
  def ===(object)
    __reflect_kind_of__(object, self)
  end

  def include?(mod)
    unless __reflect_module_kind__(mod) == :module
      raise TypeError, "wrong argument type #{mod.class} (expected Module)"
    end
    !equal?(mod) && ancestors.include?(mod)
  end

  # Every module in the ancestors, prepended ones too, but not this one.
  def included_modules
    ancestors.select { |mod| !equal?(mod) && __reflect_module_kind__(mod) == :module }
  end

  # Ancestry as a partial order: true below, false above, nil when the two
  # are unrelated. Measured.
  def <(other)
    return false if equal?(other)
    self <= other
  end

  def <=(other)
    raise TypeError, "compared with non class/module" if __reflect_module_kind__(other).nil?
    return true if equal?(other) || ancestors.include?(other)
    return false if other.ancestors.include?(self)
    nil
  end

  def >(other)
    raise TypeError, "compared with non class/module" if __reflect_module_kind__(other).nil?
    other < self
  end

  def >=(other)
    raise TypeError, "compared with non class/module" if __reflect_module_kind__(other).nil?
    other <= self
  end
end

# `Module#name` is frozen, and the same String every call while the name stays
# the same — measured. The VM's name can change once (an anonymous module
# assigned to a constant), so the memo is checked against it.
class Module
  # Readers only, since Ruby 3 — except the obsolete `attr(name, true)`,
  # which still makes a writer too. Measured.
  # Where a primitive that takes names sends a call holding one that is
  # neither a Symbol nor a String: each such name is converted with `to_str`,
  # once, and the call made again.
  def __names_then__(method, count, *args, &block)
    converted = []
    args.each_with_index do |name, index|
      converted.push(index < count ? Module.__name_arg__(name) : name)
    end
    __send__(method, *converted, &block)
  end

  def self.__name_arg__(name)
    return name if name.is_a?(Symbol) || name.is_a?(String)
    return String.__coerce__(name) if name.respond_to?(:to_str)
    raise TypeError, "#{name.inspect} is not a symbol nor a string"
  end

  def attr(*names)
    if names.size == 2 && (names[1] == true || names[1] == false)
      __warning__("optional boolean argument is obsoleted", true)
      return names[1] ? attr_accessor(names[0]) : attr_reader(names[0])
    end
    attr_reader(*names)
  end

  def name
    return nil if singleton_class?
    current = __name__
    return nil if current.nil?
    cached = @__name__
    return cached if !cached.nil? && cached == current
    return current.freeze if frozen?
    @__name__ = current.freeze
  end
end

# Reflection over the class table (#28). The tables are the VM's and are read
# through `__reflect_*__`; every name check, path walk and message is here.
# Measured against ruby 4.0.7.
class Module
  # A constant name as a Symbol: a Symbol, a String, or anything with
  # `to_str`, spelled as a constant — "wrong constant name" otherwise.
  def __const_name__(name)
    symbol = if name.is_a?(Symbol)
      name
    elsif name.is_a?(String)
      name.to_sym
    elsif name.respond_to?(:to_str)
      String.__coerce__(name).to_sym
    else
      raise TypeError, "no implicit conversion of #{name.nil? ? "nil" : name.class} into String"
    end
    raise NameError.new("wrong constant name #{symbol}", symbol) unless Module.__constant_name__?(symbol.to_s)
    symbol
  end

  # CRuby's `rb_is_const_name`: a capital, then word characters, which past
  # ASCII is any character. A capital is one in any alphabet, so `Ω` is a
  # constant's name and `ω` is not, and a titlecase letter such as `ǅ` is one.
  def self.__constant_name__?(text)
    return true if text.match?(/\A[A-Z](?:[A-Za-z0-9_]|[^\x00-\x7F])*\z/)
    return false if text.ascii_only?
    text = text.encode(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
    text.match?(/\A[[:upper:]\p{Lt}](?:[A-Za-z0-9_]|[^\x00-\x7F])*\z/)
  rescue EncodingError
    false
  end

  # `"A::B"` as `["A", "B"]`, and whether it started at the top level.
  def __const_path__(text)
    top = text.start_with?("::")
    rest = top ? text[2, text.length - 2] : text
    parts = []
    until rest.nil? || rest.empty?
      at = rest.index("::")
      if at.nil?
        parts.push(rest)
        rest = nil
      else
        parts.push(rest[0, at])
        rest = rest[at + 2, rest.length - at - 2]
      end
    end
    [top, parts]
  end

  def __const_path?(name)
    text = name.is_a?(Symbol) ? nil : (name.is_a?(String) ? name : (name.respond_to?(:to_str) ? name.to_str : nil))
    !text.nil? && text.include?("::") ? text : nil
  end

  def const_get(name, inherit = true)
    name = name.to_str if !name.is_a?(Symbol) && !name.is_a?(String) && name.respond_to?(:to_str)
    path = __const_path?(name)
    unless path.nil?
      top, parts = __const_path__(path)
      raise NameError.new("wrong constant name #{path}", path.to_sym) if parts.empty?
      base = top ? Object : self
      i = 0
      while i < parts.size
        part = parts[i]
        unless base.is_a?(Module)
          raise TypeError, "#{base.inspect} does not refer to class/module"
        end
        if i == 0
          base = base.const_get(part, inherit)
        else
          # Past the first segment the walk is a qualified one, `A::B`'s:
          # it does not fall back to `Object`. Measured.
          symbol = __const_name__(part)
          found = __reflect_const_lookup__(base, symbol, inherit ? :qualified : false, true)
          # Unlike `A::B` it sees a private constant, as `const_get` does.
          found = base.__send__(:__const_again__, symbol, :path, []) if found.nil? && inherit
          found = nil if __autoload_named__?(symbol) && base.__send__(:__autoload_awaited__, symbol, inherit ? :path : :own)
          # A miss is an autoload's turn first, then `const_missing`.
          base = found.nil? ? base.__send__(:__const_missing__, symbol, inherit ? :path : :own, []) : found[0]
        end
        i += 1
      end
      return base
    end
    symbol = __const_name__(name)
    found = __reflect_const_lookup__(self, symbol, inherit, true)
    unless found.nil? || (__autoload_named__?(symbol) && __autoload_awaited__(symbol, inherit ? :inherit : :own))
      __const_deprecation__(symbol)
      return found[0]
    end
    __const_missing__(symbol, inherit ? :inherit : :own, [])
  end

  # Whether the constant this look-up finds is one another thread is still
  # autoloading, which this thread waits for (#709). A module further out may
  # be loading one of the same name, which is not this one. What a plain
  # `require` of the file assigned is no autoload's, and is answered as it is.
  # Only asked while some module holds an autoload for `symbol`
  # (`__autoload_named__?`), which it does until the file has loaded.
  def __autoload_awaited__(symbol, how)
    __const_owners__(how, []).each do |owner|
      assigned = !__reflect_const_lookup__(owner, symbol, false).nil?
      return !assigned || owner.__autoload_holding__?(symbol) if owner.__autoloading_elsewhere__(symbol)
      return false if assigned
    end
    false
  end
  private :__autoload_awaited__

  def const_missing(name)
    full = equal?(Object) ? name.to_s : "#{inspect}::#{name}"
    raise NameError.new("uninitialized constant #{full}", name, receiver: self)
  end

  def const_defined?(name, inherit = true)
    name = name.to_str if !name.is_a?(Symbol) && !name.is_a?(String) && name.respond_to?(:to_str)
    path = __const_path?(name)
    unless path.nil?
      top, parts = __const_path__(path)
      base = top ? Object : self
      # The last one is only asked about: reading it would run its autoload,
      # or wait for another thread that is.
      last = parts.pop
      return true if last.nil?
      parts.each do |part|
        return false unless base.is_a?(Module) && base.const_defined?(part, inherit)
        base = base.const_get(part, inherit)
      end
      return base.is_a?(Module) && base.const_defined?(last, inherit)
    end
    symbol = __const_name__(name)
    return true unless __reflect_const_lookup__(self, symbol, inherit).nil?
    # A constant an autoload will define is defined, as CRuby has it.
    owners = inherit ? ancestors : [self]
    owners += [Object] if inherit && instance_of?(Module)
    owners.any? { |owner| !owner.__autoload_pending__(symbol).nil? }
  end

  # Where the constant `const_get` would find was assigned (#128): `[path,
  # line]`, `[]` for one the core library defined, or nil for none. An
  # autoload not yet resolved answers where `autoload` was called; the
  # constant's own place once the file has assigned it, even mid-require.
  def const_source_location(name, inherit = true)
    name = name.to_str if !name.is_a?(Symbol) && !name.is_a?(String) && name.respond_to?(:to_str)
    path = __const_path?(name)
    unless path.nil?
      top, parts = __const_path__(path)
      raise NameError.new("wrong constant name #{path}", path.to_sym) if parts.empty?
      base = top ? Object : self
      last = parts.pop
      parts.each { |part| base = base.const_get(part, inherit) }
      raise TypeError, "#{base.inspect} does not refer to class/module" unless base.is_a?(Module)
      return base.const_source_location(last, inherit)
    end
    symbol = __const_name__(name)
    owners = inherit ? ancestors : [self]
    owners += [Object] if inherit && instance_of?(Module)
    # Another thread still loading it: to this one, it is the autoload yet.
    owners.each do |owner|
      next unless owner.__autoloading_elsewhere__(symbol)
      return owner.__autoload_location__(symbol)
    end
    found = __reflect_const_source__(self, symbol, inherit)
    return found unless found.nil?
    owners.each do |owner|
      next if owner.__autoload_entry__(symbol).nil?
      return owner.__autoload_location__(symbol)
    end
    nil
  end

  def const_set(name, value)
    symbol = __const_name__(name)
    raise FrozenError.new("can't modify frozen #{self.class}: #{inspect}", receiver: self) if frozen?
    redefined = !__reflect_const_lookup__(self, symbol, false).nil?
    __reflect_const_set__(self, symbol, value)
    if redefined && !__autoload_running__(symbol)
      __warning__("already initialized constant #{equal?(Object) ? symbol : "#{inspect}::#{symbol}"}")
    end
    __send__(:const_added, symbol)
    value
  end

  def constants(inherit = true)
    # Not a name only `rb_define_module_under` can give, such as
    # `IO::generic_readable`'s: `rb_const_list` keeps constant names only.
    names = __reflect_const_names__(self, inherit).reject { |name| name.to_s.match?(/\A[a-z_]/) }
    owners = inherit ? ancestors : [self]
    owners.each do |owner|
      entries = owner.instance_variable_get(:@__autoloads__)
      entries&.each_key { |name| names << name unless names.include?(name) }
    end
    names
  end

  # --- autoload (#39) ----------------------------------------------------------
  #
  # A name and the file that defines it, kept on the module until the first
  # reference to the name requires the file. The VM sends a reference it
  # cannot resolve to `__const_missing__`, which is where that happens.

  def autoload(name, path)
    symbol = Symbol === name ? name : IO.__str__(name).to_sym
    unless Module.__constant_name__?(symbol.to_s)
      raise NameError.new("autoload must be constant name: #{symbol}", symbol)
    end
    path = path.respond_to?(:to_path) && !(String === path) ? path.to_path : IO.__str__(path)
    raise ArgumentError, "empty feature name" if path.empty?
    return nil unless __reflect_const_lookup__(self, symbol, false).nil?
    entries = (@__autoloads__ ||= {})
    # Made here, so that a look at a frozen module has nothing to set.
    @__autoload_spent__ ||= {}
    known = entries[symbol]
    if known.nil?
      __mark_autoloads__(symbol, true)
    else
      Kernel.__unfile_autoload__(self, symbol, known[1])
      @__autoload_held__&.delete(symbol)
    end
    path = path.__dup__.freeze
    # By file name too, so a plain `require` of the same file is this autoload
    # running (`Kernel.__autoload_feature__`). Nothing is searched for: as in
    # CRuby, which file it is gets asked when one of that name loads.
    key = Kernel.__autoload_key__(path)
    # And the program's position, which is where CRuby says the constant is
    # until the file defines it.
    here = __backtrace_here__.first
    entries[symbol] = entry = [path, key, here.nil? ? [] : [here[0], here[1]]]
    Kernel.__file_autoload__(self, symbol, key)
    __autoload_provided__(symbol, entry)
    __send__(:const_added, symbol)
    nil
  end

  def autoload?(name, inherit = true)
    symbol = Symbol === name ? name : IO.__str__(name).to_sym
    owners = inherit ? ancestors : [self]
    owners.each do |owner|
      path = owner.__autoload_pending__(symbol)
      return path unless path.nil?
    end
    nil
  end

  # What `autoload` keeps for `symbol`: the path, what its file is called
  # (`Kernel.__autoload_key__`), and where the program registered it.
  def __autoload_entry__(symbol)
    entries = @__autoloads__
    entries && entries[symbol]
  end

  def __autoload_location__(symbol)
    entry = __autoload_entry__(symbol)
    entry && entry[2]
  end

  # The path of an autoload for `symbol` that this thread is not the one
  # loading, or nil: the loading thread sees the name as not yet defined, and
  # so does one whose reference is about to load it.
  # Nor is it pending once `$LOADED_FEATURES` provides its file, or a load
  # under way will, unless a reference in another thread waits for that load.
  # With `reference`, a load in another thread leaves it pending, and the
  # `require` it leads to waits for that load; and one that has `waited` for
  # another thread's autoload, which failed, runs it whatever that loaded.
  def __autoload_pending__(symbol, reference = false, waited = false)
    entry = __autoload_entry__(symbol)
    return nil if entry.nil? || __autoload_referred__?(symbol, __thread_current__)
    path = entry[0]
    loading = @__autoloading__
    unless loading.nil? || !loading.key?(symbol)
      return path unless loading[symbol] == __thread_current__
      return nil if reference || !__autoload_referred_elsewhere__?(symbol)
      return __reflect_const_lookup__(self, symbol, false).nil? ? path : nil
    end
    provided = __autoload_provided__(symbol, entry)
    unless provided.nil?
      return nil unless reference ? (waited && provided[1].nil?) || Kernel.__loading_elsewhere__?(provided[1]) : __autoload_referred_elsewhere__?(symbol)
    end
    # Assigned since, by something other than its file: a constant now.
    __reflect_const_lookup__(self, symbol, false).nil? ? path : nil
  end

  # The path a reference to `symbol` is to require, once no other thread is
  # loading it, or nil. One that waited for a load that failed requires it
  # itself, as in CRuby, though a plain `require` left the constant assigned.
  def __autoload_due__(symbol)
    while true
      waited = __autoloading_elsewhere__(symbol)
      entry = __autoload_entry__(symbol)
      failed = waited && Kernel.__await_autoload__(self, symbol)
      path = __autoload_pending__(symbol, true, waited)
      path = entry[0] if path.nil? && failed && !entry.nil? && !__autoload_referred__?(symbol, __thread_current__)
      return path unless __autoloading_elsewhere__(symbol)
    end
  end

  # Whether the file an autoload names is loaded or loading: CRuby's
  # `rb_feature_provided`, asked afresh each time, since `$LOADED_FEATURES`
  # and `$LOAD_PATH` may have changed. The answer is left in
  # `@__autoload_spent__`, where the VM reads it.
  def __autoload_provided__(symbol, entry)
    spent = @__autoload_spent__
    # A Ractor other than the main one has no list to ask, and these tables
    # are not its own to change.
    return spent.key?(symbol) ? [nil, nil] : nil if $LOADED_FEATURES.nil?
    provided = Kernel.__feature_provided__(entry[0], entry[1])
    if provided
      spent[symbol] = true
    elsif !spent.empty?
      spent.delete(symbol)
    end
    provided
  end

  # --- An autoload's value, until its file has loaded ---
  #
  # What the file assigns to the name is the autoload's until the file has
  # loaded, as CRuby keeps it: a load that raises leaves the name an autoload,
  # which `autoload?` answers, `remove_const` drops and the next reference
  # runs again, and only that run sees the value again, so its `class C` is
  # the same class. `@__autoload_held__[name]` is `true` while a reference's
  # load runs, and `[value, source_location]` between a load that failed and
  # the next.

  def __autoload_holding__?(symbol)
    held = @__autoload_held__
    !held.nil? && true.equal?(held[symbol])
  end

  def __autoload_running__(symbol)
    __autoload_holding__?(symbol) && !__autoloading_elsewhere__(symbol)
  end

  # A load of `symbol` starts: put back what the last one left.
  def __autoload_resume__(symbol)
    held = (@__autoload_held__ ||= {})
    kept = held[symbol]
    return if true.equal?(kept)
    held[symbol] = true
    (@__autoload_kept__ ||= {})[symbol] = kept
    __reflect_const_set__(self, symbol, kept[0], kept[1]) unless kept.nil?
  end

  # Whether `symbol` is no more than what `__autoload_resume__` put back.
  def __autoload_resumed__?(symbol)
    kept = __autoload_kept__(symbol)
    found = kept && __reflect_const_lookup__(self, symbol, false)
    !found.nil? && found[0].equal?(kept[0])
  end

  # What the load of `symbol` under way started from, if one before it failed.
  def __autoload_kept__(symbol)
    held = @__autoload_held__
    @__autoload_kept__[symbol] if !held.nil? && true.equal?(held[symbol])
  end

  # The opposite of `__autoload_resume__`, for a load that ran nothing.
  def __autoload_suspend__(symbol)
    held = @__autoload_held__
    return if held.nil? || !true.equal?(held[symbol])
    kept = __autoload_kept__(symbol)
    resumed = __autoload_resumed__?(symbol)
    held.delete(symbol)
    return unless resumed
    __reflect_const_remove__(self, symbol, true)
    held[symbol] = kept
  end

  # Record this thread as the one loading `symbol`, in place of any other.
  # With `referred`, what it assigns is the autoload's until that has ended.
  def __autoload_take__(symbol, referred)
    __autoload_suspend__(symbol) if __autoloading_elsewhere__(symbol)
    (@__autoloading__ ||= {})[symbol] = __thread_current__
    __autoload_resume__(symbol) if referred
  end

  # The same for a reference to `symbol`, unless another thread is loading it
  # or it is a constant by now.
  def __autoload_claim__(symbol)
    return if __autoload_entry__(symbol).nil? || __autoloading_elsewhere__(symbol)
    __autoload_take__(symbol, true) if __reflect_const_lookup__(self, symbol, false).nil?
  end

  # Record `thread`, which is running its file, as the one loading `symbol` in
  # place of this one, before waiting for that. Answers whether it now is.
  def __autoload_hand__(symbol, thread, referred)
    if __autoloading_here__(symbol)
      __autoload_suspend__(symbol)
    elsif __autoloading_elsewhere__(symbol) || !__reflect_const_lookup__(self, symbol, false).nil?
      return false
    end
    (@__autoloading__ ||= {})[symbol] = thread
    __autoload_resume__(symbol) if referred
    Kernel.__autoload_wake__(self, symbol)
    true
  end

  # A load of `symbol` did not finish. One a plain `require` made defined an
  # ordinary constant, which stays, and is no autoload any more.
  def __autoload_failed__(symbol)
    held = @__autoload_held__
    running = !held.nil? && true.equal?(held[symbol])
    held.delete(symbol) if running
    return if __autoload_entry__(symbol).nil?
    found = __reflect_const_lookup__(self, symbol, false)
    return if found.nil?
    return __autoload_forget__(symbol) unless running
    kept = [found[0], __reflect_const_source__(self, symbol, false)]
    __reflect_const_remove__(self, symbol, true)
    held[symbol] = kept
  end

  def __autoloading_elsewhere__(symbol)
    loading = @__autoloading__
    !loading.nil? && loading.key?(symbol) && loading[symbol] != __thread_current__
  end

  def __autoloading_here__(symbol)
    loading = @__autoloading__
    !loading.nil? && loading[symbol] == __thread_current__
  end

  # Whether `thread` is in a reference to `symbol`, in the `require` that
  # makes. It is the one loading the autoload too, which `@__autoloading__`
  # names, but for while it waits for another thread's load of the file
  # (`Kernel.__await_feature__`).
  def __autoload_referred__?(symbol, thread)
    threads = @__autoload_referred__ && @__autoload_referred__[symbol]
    !threads.nil? && threads.include?(thread)
  end

  def __autoload_referred_elsewhere__?(symbol)
    threads = @__autoload_referred__ && @__autoload_referred__[symbol]
    !threads.nil? && threads.any? { |thread| thread != __thread_current__ }
  end

  # Require what an autoload names, and answer the constant it defined.
  # CRuby sends `require` to `main`, so a program's own `require` is the one
  # that runs. A file this thread is part-way through loading does not get
  # here (`__autoload_pending__`), and so draws no circular-require warning.
  def __autoload__(symbol, path)
    me = __thread_current__
    referred = (@__autoload_referred__ ||= {})
    (referred[symbol] ||= []) << me
    loaded = false
    begin
      __autoload_claim__(symbol)
      TOPLEVEL_BINDING.receiver.__send__(:require, path)
      loaded = true
    ensure
      threads = referred[symbol]
      threads.delete(me)
      referred.delete(symbol) if threads.empty?
      if __autoloading_here__(symbol)
        begin
          loaded ? __autoload_forget__(symbol) : __autoload_failed__(symbol)
        ensure
          Kernel.__autoload_ended__(self, symbol, !loaded)
        end
      end
    end
    __autoload_forget__(symbol) unless __autoloading_elsewhere__(symbol)
    found = __reflect_const_lookup__(self, symbol, false)
    return found[0] unless found.nil?
    nil
  end

  # `class C`/`module C` naming a registered autoload (#709): the VM calls
  # this, then runs the definition again. The entry goes whether or not the
  # file defined the name, so that second run opens a class of its own.
  def __autoload_definee__(symbol)
    path = __autoload_due__(symbol)
    __autoload__(symbol, path) unless path.nil?
    __autoload_forget__(symbol)
    nil
  end

  # Drop the entry for `symbol`, and tell the VM one fewer module holds an
  # autoload by that name: once none does, its constant reads stop checking.
  def __autoload_forget__(symbol)
    instance_variable_get(:@__autoload_held__)&.delete(symbol)
    entries = instance_variable_get(:@__autoloads__)
    return if entries.nil? || !entries.key?(symbol)
    Kernel.__unfile_autoload__(self, symbol, entries.delete(symbol)[1])
    @__autoload_spent__.delete(symbol) unless @__autoload_spent__.empty?
    __mark_autoloads__(symbol, false)
  end

  # A constant the VM did not find (#39): an autoload for the name, where the
  # reference would have looked — the lexical scopes, the ancestors, `Object`
  # — then the program's `const_missing`, then the `NameError` the VM would
  # have raised itself. `A::B` does not look in `Object` unless `A` is it, nor
  # does `const_get("A::B")`, which is `:path`;
  # `const_get(:B)` does, as `const_defined?` has it; `const_get(:B, false)`
  # looks only here.
  def __const_missing__(name, how, nesting)
    settled = false
    __const_owners__(how, nesting).each do |owner|
      waited = owner.__autoloading_elsewhere__(name)
      path = owner.__autoload_due__(name)
      if path.nil?
        # Another thread was loading it, and that load may have defined it.
        found = waited ? __const_again__(name, how, nesting) : nil
        return found[0] unless found.nil?
        # Its file is loaded, which the VM may not have known when it sent the
        # reference here: a constant further out answers.
        settled ||= !owner.__autoload_entry__(name).nil?
        next
      end
      if owner.__autoload__(name, path).nil? && __reflect_const_lookup__(owner, name, false).nil?
        full = Object.equal?(owner) ? name.to_s : "#{owner.inspect}::#{name}"
        __warning__("Expected #{path} to define #{full} but it didn't", true)
      end
      # The original lookup again: what the file defined may be anywhere it
      # would have looked, an outer scope as well as the one it was declared
      # in — and in a module the file included or prepended, so the
      # ancestors are read afresh.
      found = __const_again__(name, how, nesting)
      return found[0] unless found.nil?
    end
    if settled
      found = __const_again__(name, how, nesting)
      return found[0] unless found.nil?
    end
    # Not asked through `method`, which a module may undefine, or forward to
    # another: its own `const_missing`, a private one too.
    found = __reflect_method_lookup__(self, nil, :const_missing, false)
    unless found.nil? || found[3].nil? || found[3].start_with?("<internal:")
      return const_missing(name)
    end
    __const_uninitialized__(self, name, how)
  end
  private :__const_missing__

  # The modules a reference looks in, in order, each once. Told apart by
  # identity, as CRuby tells them: a program may define `hash` or `==` on a
  # module of its own, or undefine `equal?` and `ancestors`, and a constant's
  # lookup calls none of them. A module's own constants come before those of
  # one prepended to it.
  def __const_owners__(how, nesting)
    owners = case how
             when :lexical
               first = nesting.first || self
               nesting + [first] + first.__ancestors__ + [Object] + Object.ancestors
             when :top then [Object] + Object.ancestors
             when :inherit
               own = [self] + __ancestors__
               Class === self ? own : own + [Object] + Object.ancestors
             when :own then [self]
             else
               own = [self] + __ancestors__
               Object.equal?(self) ? own : own.reject { |owner| Object.equal?(owner) }
             end
    seen = {}.compare_by_identity
    owners.each { |owner| seen[owner] = true }
    seen.keys
  end
  private :__const_owners__
  alias __ancestors__ ancestors

  # The reference made again once an autoload has run: `[value]`, or nil. One
  # through a scope, `A::B` or `::B`, does not see a constant the file made
  # private, and goes on to `const_missing` and the `NameError` saying so.
  def __const_again__(name, how, nesting)
    return __reflect_const_lookup__(self, name, :qualified) if how == :qualified || how == :top
    __const_owners__(how, nesting).each do |owner|
      found = __reflect_const_lookup__(owner, name, false)
      return found unless found.nil?
    end
    nil
  end
  private :__const_again__

  def remove_const(name)
    symbol = __const_name__(name)
    __const_deprecation__(symbol)
    removed = __reflect_const_remove__(self, symbol)
    # An autoload goes with the constant. One not yet loaded goes without
    # loading its file, and answers nil, as CRuby's does.
    if @__autoloads__&.key?(symbol)
      __autoload_forget__(symbol)
      return nil if removed.nil?
    end
    if removed.nil?
      raise NameError.new("constant #{inspect}::#{symbol} not defined", symbol)
    end
    removed[0]
  end
  private :remove_const

  # Say so if `symbol`, as `const_get` would find it from here, was marked by
  # `deprecate_constant`.
  def __const_deprecation__(symbol)
    holder = __reflect_const_deprecated__(self, symbol, false)
    return if holder.nil?
    __warning__("constant #{holder.inspect}::#{symbol} is deprecated", false, :deprecated)
  end
  private :__const_deprecation__

  def public_constant(*names)
    names.each do |name|
      symbol = __const_name__(name)
      unless __reflect_const_public__(self, symbol)
        raise NameError.new("constant #{inspect}::#{symbol} not defined", symbol)
      end
    end
    self
  end

  # Deprecation is a warning, and warnings need `$stderr` (#39); the constant
  # itself is unchanged, which is all ruby/spec can observe without one.
  # Deprecation warnings are not shown, but an unknown name is still an error.
  def deprecate_constant(*names)
    names.each do |name|
      symbol = __const_name__(name)
      if __reflect_const_lookup__(self, symbol, false).nil?
        raise NameError.new("constant #{inspect}::#{symbol} not defined", symbol)
      end
      __reflect_const_deprecated__(self, symbol, true)
    end
    self
  end

  def instance_methods(inherit = true)
    __reflect_method_names__(self, inherit, 0)
  end

  def public_instance_methods(inherit = true)
    __reflect_method_names__(self, inherit, 1)
  end

  def protected_instance_methods(inherit = true)
    __reflect_method_names__(self, inherit, 2)
  end

  def private_instance_methods(inherit = true)
    __reflect_method_names__(self, inherit, 3)
  end

  # The names `undef_method` hid here, this module's own and no ancestor's.
  def undefined_instance_methods
    __reflect_method_names__(self, false, 4)
  end

  # A name that holds until a constant path names the module: `nil` takes it
  # away again. Measured on ruby 4.0.7, messages included.
  def set_temporary_name(name)
    raise RuntimeError, "can't change permanent name" unless __reflect_temporary__(self)
    unless name.nil?
      name = String.__coerce__(name) unless String === name
      raise ArgumentError, "empty class/module name" if name.empty?
      if Module.__constant_path__(name)
        raise ArgumentError, "the temporary name must not be a constant path to avoid confusion"
      end
    end
    __reflect_temporary_name__(self, name)
    self
  end

  # `A`, `A::B`, `::A::B`: segments that are each a constant name.
  def self.__constant_path__(text)
    text = text[2, text.length - 2] if text.start_with?("::")
    parts = text.split("::", -1)
    parts.all? { |part| __constant_name__?(part) }
  end

  # The `NameError` a primitive that takes method names raises for one this
  # module does not have. CRuby names the module by `to_s`, quoted, and
  # `undef_method` alone names a module's singleton class by the module:
  # `String.singleton_class` says "class 'String'" there, and
  # "class '#<Class:String>'" for `alias_method` and the visibility methods.
  # Measured on ruby 4.0.9.
  def __undefined_method__(name, undefining)
    owner = self
    if undefining && singleton_class?
      attached = __reflect_attached__(self)
      owner = attached unless __reflect_module_kind__(attached).nil?
    end
    kind = Class === owner ? "class" : "module"
    raise NameError.new("undefined method '#{name}' for #{kind} '#{owner}'", name, receiver: self)
  end

  def remove_method(*names)
    names.each do |name|
      symbol = Module.__name_arg__(name).to_sym
      # After the name, before whether it is defined: CRuby's order, measured.
      Kernel.__check_frozen__(self)
      unless __reflect_remove_method__(self, symbol)
        raise NameError.new("method '#{symbol}' not defined in #{inspect}", symbol, receiver: self)
      end
      # The hook (#28): on the object behind a singleton class, on the
      # module otherwise.
      if singleton_class?
        __reflect_attached__(self).__send__(:singleton_method_removed, symbol)
      else
        __send__(:method_removed, symbol)
      end
    end
    self
  end

  def singleton_class?
    __reflect_is_singleton__(self)
  end

  # `class_variable_defined?` is what checks the name is a class variable's,
  # in other words than this method's — measured. One held by an ancestor is
  # found and still not this module's to remove.
  def remove_class_variable(name)
    symbol = Module.__name_arg__(name).to_sym
    defined = begin
      class_variable_defined?(symbol)
    rescue NameError
      raise NameError.new("wrong class variable name #{symbol}", symbol, receiver: self)
    end
    Kernel.__check_frozen__(self)
    removed = __reflect_cvar_remove__(self, symbol)
    return removed[0] unless removed.nil?
    if defined
      raise NameError.new("cannot remove #{symbol} for #{self}", symbol, receiver: self)
    end
    raise NameError.new("class variable #{symbol} not defined for #{self}", symbol, receiver: self)
  end
end

# The definition hooks' defaults (#28): private no-ops the VM skips. A
# program's own override is what fires.
class Module
  def method_added(name)
  end

  def method_removed(name)
  end

  def method_undefined(name)
  end

  def included(base)
  end

  def extended(base)
  end

  def prepended(base)
  end

  def const_added(name)
  end

  private :method_added, :method_removed, :method_undefined, :included,
          :extended, :prepended, :const_added
end

# What `new` on a subclass of `Module` runs (#28); `Module.new` itself is a
# primitive. The block is the module body, as it is for `Module.new`.
class Module
  def initialize(&block)
    module_exec(self, &block) if block
  end

  private :initialize
end

# `include`, `prepend` and `extend` are Ruby so that what they call is
# overridable (#28): every module is checked first, then, right to left so the
# first ends up nearest, `append_features` splices and `included` observes.
# The splice itself is the `__include__`/`__prepend__`/`__extend__` primitive.
# `while` over `size` and `[]` rather than `each`: the core library includes
# modules before `Array`'s Ruby half is loaded.
class Module
  def include(*modules)
    Module.__check_mixins__(modules, "include", self)
    i = modules.size
    while i > 0
      i -= 1
      modules[i].__send__(:append_features, self)
      modules[i].__send__(:included, self)
    end
    self
  end

  def prepend(*modules)
    Module.__check_mixins__(modules, "prepend", self)
    i = modules.size
    while i > 0
      i -= 1
      modules[i].__send__(:prepend_features, self)
      modules[i].__send__(:prepended, self)
    end
    self
  end

  def append_features(target)
    Module.__check_target__(target)
    Kernel.__check_frozen__(target)
    target.__include__(self)
    self
  end

  def prepend_features(target)
    Module.__check_target__(target)
    Kernel.__check_frozen__(target)
    target.__prepend__(self)
    self
  end

  # CRuby asks for the singleton class before it checks frozen (#383): an
  # Integer, a Symbol or a frozen literal is refused with `TypeError`, and
  # `nil`, `true` and `false`, frozen as they are, extend their own class.
  def extend_object(object)
    __reflect_singleton_class__(object)
    unless nil.equal?(object) || true.equal?(object) || false.equal?(object)
      Kernel.__check_frozen__(object)
    end
    object.__extend__(self)
    object
  end

  private :append_features, :prepend_features, :extend_object,
          :module_function, :private, :protected, :public

  # `Module.constants` with no arguments is every constant reachable from
  # the top level — `Object`'s, through its ancestors.
  def self.constants(*args)
    return super unless args.empty?
    Object.constants
  end

  # `verb` names the caller, for the refinements' errors (#352): a refinement
  # can be neither mixed in nor have anything mixed into it. CRuby's order.
  def self.__check_mixins__(modules, verb, receiver = nil)
    if verb != "extend" && !__reflect_refined_class__(receiver).nil?
      Kernel.raise TypeError, "Refinement##{verb} has been removed"
    end
    Kernel.raise ArgumentError, "wrong number of arguments (given 0, expected 1+)" if modules.size == 0
    i = 0
    while i < modules.size
      mod = modules[i]
      unless __reflect_module_kind__(mod) == :module
        Kernel.raise TypeError, "wrong argument type #{mod.class} (expected Module)"
      end
      unless __reflect_refined_class__(mod).nil?
        Kernel.raise TypeError, verb == "extend" ? "Cannot extend object with refinement" : "Cannot #{verb} refinement"
      end
      i += 1
    end
  end

  def self.__check_target__(target)
    if __reflect_module_kind__(target).nil?
      Kernel.raise TypeError, "wrong argument type #{target.class} (expected Class)"
    end
  end
end

# `BasicObject::BasicObject`, so a blank slate can still name its own root:
# CRuby defines it, and `BasicObject.constants` lists it. The primitive, as
# `Array#each` is not loaded yet for `const_set`'s name check.
__reflect_const_set__(BasicObject, :BasicObject, BasicObject)

class Module
  # Visibility on the singleton: names, or one Array of them. Answers self.
  def private_class_method(*names)
    names = names[0] if names.size == 1 && names[0].is_a?(Array)
    singleton_class.__send__(:private, *names)
    self
  end

  def public_class_method(*names)
    names = names[0] if names.size == 1 && names[0].is_a?(Array)
    singleton_class.__send__(:public, *names)
    self
  end
end

# `Module.nesting` is the primitive itself, aliased rather than wrapped: a
# Ruby wrapper's frame would answer its own scope instead of the caller's.
class << Module
  alias nesting __module_nesting__
end

class Module
  # A module is below what it inherits from or includes and above what
  # inherits from it; two unrelated ones, or a module and anything else, are
  # not comparable.
  def <=>(other)
    return 0 if equal?(other)
    return nil unless other.is_a?(Module)
    return -1 if self < other
    other < self ? 1 : nil
  end
end

# Refinements (#352). `refine` and `using` are primitives: both work on the
# caller's lexical scope, which only its frame holds. CRuby makes both
# private, and takes `refine` off `Class`.
class Module
  private :refine, :using

  def self.used_modules
    __used_modules__
  end

  def self.used_refinements
    __used_refinements__
  end
end

class Class
  undef_method :refine
end

# What `refine` makes: a module of its own class, which knows what it refines
# and which module's `refine` made it.
class Refinement < Module
  # A refinement is mixed into nothing: `include`, `prepend` and `extend`
  # refuse one before these could run, and CRuby removes them.
  undef_method :append_features, :prepend_features, :extend_object

  def target
    @__target__
  end

  # Copies the modules' own methods, written in Ruby, into this refinement,
  # where they see the refinements active here. Not their ancestors'.
  def import_methods(*modules)
    modules.each do |mod|
      unless __reflect_module_kind__(mod) == :module
        raise TypeError, "wrong argument type #{mod.class} (expected Module)"
      end
    end
    modules.each do |mod|
      if mod.ancestors.size > 1
        warn "#{mod} has ancestors, but Refinement#import_methods doesn't import their methods", uplevel: 0
      end
      name = __import_methods__(mod)
      raise ArgumentError, "Can't import method which is not defined with Ruby code: #{mod}##{name}" if name
    end
    self
  end
  private :import_methods

  # A refinement's methods continue into the class it refines, through the
  # superclass CRuby gives it, so its `instance_methods` lists that class's
  # too. Its `ancestors` do not: measured, `[refinement]`.
  def instance_methods(inherit = true)
    own = super(false)
    inherit ? own | @__target__.instance_methods : own
  end

  def inspect
    "#<refinement:#{@__target__.inspect}@#{@__defined_at__.inspect}>"
  end
  alias to_s inspect
end
