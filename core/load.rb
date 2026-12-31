# `require`, `require_relative` and `load` (#39), in Ruby over one primitive:
# `__load_file__` parses, compiles and runs a file's top level in a frame of
# its own. Finding the file, `$LOAD_PATH`, and `$LOADED_FEATURES` are here.
#
# The runtime owns these globals, so they are read-only once set.

$LOAD_PATH = []
alias $: $LOAD_PATH
alias $-I $LOAD_PATH
# What CRuby 4.0 has provided before a program starts, recorded as it
# records them: here, the classes Byru defines in `core/`. `pathname.so`
# is only `Pathname`'s core half, so `require "pathname"` still loads
# `pathname.rb` from the standard library.
$LOADED_FEATURES = %w[
  enumerator.so thread.rb fiber.so rational.so complex.so pathname.so ruby2_keywords.rb set.rb
]
alias $" $LOADED_FEATURES
# What `require` would load for a feature, without loading it or asking
# `$LOADED_FEATURES`: `[:rb, path]`, `[:so, path]`, or nil. CRuby defines it
# on this one Array, as RubyGems and `bundled_gems.rb` expect.
def $LOAD_PATH.resolve_feature_path(feature)
  Kernel.__resolve_feature_path__(feature)
end
# The command line's `-a`, `-l` and `-p`, which Byru does not take.
$-a = false
$-l = false
$-p = false
# `$DEBUG`, and `$-d` its other name: `-d` sets it.
$DEBUG = false
alias $-d $DEBUG
# `$?` is the last child's status, nil until `Process` (#43) starts one.
__freeze_global__(:$LOAD_PATH, :$:, :$-I, :$LOADED_FEATURES, :$", :$-a, :$-l, :$-p, :$?)

class LoadError
  def path
    @path
  end
end

module Kernel
  def require(name)
    Kernel.__require__(name)
  end

  # Relative to the file's real path, as CRuby's `rb_current_realfilepath`
  # has it: a file reached through a symlink requires beside its target.
  def require_relative(name)
    name = File.__path__(name)
    file = __caller_file__
    path = __plain_relative__(name, file)
    return Kernel.__require__(path) if path
    if file.nil? || file.start_with?("(eval at ")
      raise LoadError, "cannot infer basepath"
    end
    real = __fs_realpath__(file)
    # A real path's directory is normal as it is.
    known = String === real
    path = File.__expand__(name, nil, File.__dirname__(known ? real : file)) do |dir|
      known ? dir : File.__expand__(dir, nil, nil)
    end
    Kernel.__require__(path)
  end

  def load(name, wrap = false)
    name = File.__path__(name)
    path = Kernel.__find_load__(name)
    module_ = Module === wrap ? wrap : (wrap ? Module.new : nil)
    __load_file__(path, module_, module_ ? Kernel.__wrapped_main__(module_) : nil)
    true
  end

  module_function :require, :require_relative, :load

  # Features CRuby loads from a file of its architecture directory when
  # asked, and Byru defines in `core/` before a program starts: the names
  # `require` takes for each, and the file CRuby records for it.
  def self.__core_features__
    @__core_features__ ||= {
      "rbconfig" => "rbconfig.rb", "rbconfig.rb" => "rbconfig.rb",
      "io/wait" => "io/wait.so", "io/wait.so" => "io/wait.so",
    }.freeze
  end

  def self.__core_feature_path__(file)
    archdir = RbConfig::CONFIG["rubyarchdir"]
    archdir ? File.join(archdir, file) : file
  end

  # What `require` provides before it searches the load path, in the order
  # it looks: a core feature, recorded under the architecture directory as
  # CRuby does (the class is already there); a built-in gem, whose source is
  # in the binary and which is recorded the way CRuby records the extension
  # it stands in for; and `rbconfig/sizeof`, a C extension in CRuby whose
  # whole effect is one constant. Answers the feature recorded, its kind,
  # and a gem's source, or nil.
  def self.__builtin_feature__(name)
    core = __core_features__[name]
    return [__core_feature_path__(core), :core] if core
    size = name.__bytesize__
    shipped = size > 3 && name.__byteslice__(size - 3, 3) == ".so" ? name.__byteslice__(0, size - 3) : name
    source = __library__(shipped)
    return [shipped + ".so", :gem, source] unless source.nil?
    return ["rbconfig/sizeof.so", :sizeof] if name == "rbconfig/sizeof"
    nil
  end

  # CRuby's `rb_resolve_feature_path`: `search_required` with every feature
  # counted as not yet provided, so the answer is the file `require` would
  # load were the feature not loaded, in the order `__require__` looks.
  # Built-in gems answer as CRuby's statically linked extensions do
  # (`RbConfig::CONFIG["EXTSTATIC"]`): the feature's `.so` name, with no
  # directory.
  def self.__resolve_feature_path__(name)
    name = File.__path__(name)
    builtin = __builtin_feature__(name)
    return [builtin[0].end_with?(".so") ? :so : :rb, builtin[0]] if builtin
    ext = __ext_of__(name)
    if ext == ".rb"
      found = __search__(name[0, name.length - ext.length], __ruby_ext__)
    elsif __so_exts__.include?(ext)
      found = __search__(name[0, name.length - ext.length], __native_ext__)
    elsif ext == ".bundle" || ext == ".dll"
      return nil
    else
      found = __search__(name, __loadable_ext__)
    end
    return nil if found.nil?
    [found[0] == ".rb" ? :rb : :so, found[1]]
  end

  def self.__require__(name)
    unless __plain_request__?(name)
      name = File.__path__(name)
      builtin = __builtin_feature__(name)
    end
    if builtin
      feature, kind, source = builtin
      if kind == :sizeof
        return false if RbConfig.const_defined?(:SIZEOF, false)
        RbConfig.__define_sizeof__
        $LOADED_FEATURES.push(feature)
        return true
      end
      return false if __feature_recorded__?(feature)
      $LOADED_FEATURES.push(feature)
      if kind == :gem
        begin
          __load_file__("<internal:" + feature[0, feature.length - 3] + ">", nil, nil, source)
        rescue Exception
          $LOADED_FEATURES.delete(feature)
          raise
        end
      end
      return true
    end
    loaders = (@__loaders__ ||= {})
    me = __thread_current__
    path = nil
    while true
      found, path = __search_required__(name)
      raise LoadError.__cannot_load__(name) if found.nil?
      # Provided already, by a file that finished loading.
      return false if path.nil?
      __native_extension__(path) if found == :s && !path.end_with?(".byru")
      # Another thread is part-way through loading it: wait for it to finish,
      # as CRuby does, rather than answer as if it had (#45). Then look again,
      # since a load that raised leaves the file to load here.
      owner = loaders[path]
      break unless owner && owner != me && __thread_status__(owner) != :dead
      __await_feature__(name, path, owner)
    end
    if loaders.key?(path)
      # Still running in this thread: the file, or one it required, asked for
      # it again.
      __warning__("loading in progress, circular require considered harmful - #{path}", true)
      return false
    end
    # While the file runs it is only in `loaders`, which is how a `require`
    # of it from within answers false rather than recursing. It is recorded
    # once it has loaded, so after the files it required, as CRuby's
    # `rb_provide_feature` does: Zeitwerk reads `$LOADED_FEATURES.last` to
    # learn what a `require` loaded (#130).
    taken = __take_file__(path, me, $LOADED_FEATURES, @__features_snapshot__, @__realpath_map__, @__realpaths__, loaders)
    if false.equal?(taken)
      # The same file by another name, through a symlink: loaded once.
      __sync_features__
      real = @__realpath_map__[path] || __realpath_of__(path)
      return false if __realpath_loaded__?(real)
      key = __feature_key__(path)
      loaders[path] = me
    else
      return false if taken.nil?
      real, key = taken
    end
    autoloads = nil
    loaded = false
    begin
      registered = @__autoload_count__
      filed = @__autoload_features__ && @__autoload_features__[key]
      autoloads = __autoload_feature__(name, path, key, me) unless filed.nil? || filed.empty?
      if found == :s
        __load_extension__(path)
      else
        __load_file__(path, nil)
      end
      # Not reached by a load that did not finish — an exception, or a
      # `throw` out of the file — so the next `require` runs it again.
      __provide_feature__(path, real, key)
      loaded = true
    ensure
      loaders.delete(path)
      handed = @__autoload_handed__&.delete(path)
      unless handed.nil?
        handed = handed.reject { |owner, name| owner.__autoload_referred__?(name, me) }
        autoloads = autoloads.nil? ? handed : autoloads + handed
      end
      begin
        # An autoload registered while the file ran may name it too.
        if autoloads || !registered.equal?(@__autoload_count__)
          __autoload_feature_done__(autoloads, path, key, loaded)
        end
      ensure
        __load_ended__(@__barriers__, path)
        autoloads&.each { |owner, name| __autoload_ended__(owner, name, !loaded) }
      end
    end
    true
  end

  # --- Waiting for another thread's load ---------------------------------------
  #
  # A thread that finds a feature, or an autoload, part-way through loading
  # in another thread waits for that load to end, as CRuby's `load_lock`
  # does: on a `Mutex` and `ConditionVariable` the first thread to wait makes,
  # dropped when the load ends, so a load no thread waits for costs nothing
  # more. The wait is the scheduler's like any other, so threads that wait on
  # each other's loads end in the deadlock `fatal`, not a hang.
  #
  # All of the loader's state is here, on `Kernel` — what is loaded, what is
  # loading and by which thread, who waits — or on the module an autoload is
  # registered on, and none of it is per thread. A `require` in a Ractor that
  # is not the main one can then run on the main Ractor, as CRuby 3.4's does
  # (#39's D3), by one hook at the top of `__require__`.

  # Wait on the barrier `barriers[key]` while the block answers true, or until
  # the load it was made for ends: the next load of `key` has its own. Answers
  # the barrier, whose last item is whether that load failed.
  def self.__await_load__(barriers, key)
    barrier = (barriers[key] ||= [Thread::Mutex.new, Thread::ConditionVariable.new, false])
    mutex, cond = barrier
    mutex.synchronize { cond.wait(mutex) while barrier.equal?(barriers[key]) && yield }
    barrier
  end

  # Wait for the thread `owner` to load the file `path`, found for `name`. It is the one loading
  # the autoloads of that file, so any this thread refers to are handed to it,
  # or its `class C` would wait for this thread in turn. They end with the file.
  def self.__await_feature__(name, path, owner)
    me = __thread_current__
    key = __feature_key__(path)
    referred = __autoloads_running__(name, path, key, me)
    begin
      unless referred.empty? || @__loaders__[path] != owner
        runs = !__autoloads_running__(name, path, key, owner).empty?
        handed = ((@__autoload_handed__ ||= {})[path] ||= [])
        referred.each { |pair| handed << pair if pair[0].__autoload_hand__(pair[1], owner, runs) }
      end
      __await_load__(@__barriers__ ||= {}, path) do
        @__loaders__[path] == owner && __thread_status__(owner) != :dead
      end
    ensure
      referred.each { |module_, symbol| module_.__autoload_claim__(symbol) }
    end
  end

  # The load `key` names has ended: wake every thread waiting on it.
  def self.__load_ended__(barriers, key, failed = false)
    barrier = barriers&.delete(key)
    return if barrier.nil?
    barrier[2] = failed
    mutex, cond = barrier
    mutex.synchronize { cond.broadcast }
  end

  # Wait while another thread is part-way through the autoload of `name` on
  # `owner`, whichever thread that comes to be. Answers whether that failed.
  def self.__await_autoload__(owner, name)
    failed = false
    while owner.__autoloading_elsewhere__(name)
      table = (@__autoload_barriers__ ||= {}.compare_by_identity)
      failed = __await_load__(table[owner] ||= {}, name) { owner.__autoloading_elsewhere__(name) }[2]
    end
    failed
  end

  # The autoload of `name` on `owner` has ended, whether it defined the name
  # or not: the threads waiting on it look again.
  def self.__autoload_ended__(owner, name, failed)
    owner.instance_variable_get(:@__autoloading__)&.delete(name)
    __autoload_wake__(owner, name, failed)
  end

  def self.__autoload_wake__(owner, name, failed = false)
    table = @__autoload_barriers__
    barriers = table && table[owner]
    return if barriers.nil?
    __load_ended__(barriers, name, failed)
    table.delete(owner) if barriers.empty?
  end

  # The autoloads by what their file is called, `[module, name]` under
  # `__feature_key__`: what a load looks through for those that name its file.
  # `Module#__autoload_forget__` takes one out, but a module and its `dup`
  # share their entries, so one may be gone that is still filed here.
  # Kept by the main Ractor, the one that has a list of loaded features.
  # A name with none left keeps its empty list, since `Hash#delete` goes
  # through the whole table.
  def self.__file_autoload__(owner, name, key)
    return if $LOADED_FEATURES.nil?
    files = (@__autoload_features__ ||= {})
    @__autoload_count__ = (@__autoload_count__ || 0) + 1
    filed = files[key]
    if filed.nil?
      files[key] = [[owner, name]]
    else
      filed.push([owner, name])
    end
  end

  def self.__unfile_autoload__(owner, name, key)
    return if $LOADED_FEATURES.nil?
    filed = @__autoload_features__ && @__autoload_features__[key]
    at = filed&.index { |module_, symbol| symbol.equal?(name) && module_.equal?(owner) }
    filed.delete_at(at) unless at.nil?
  end

  # What the file `require` would load for `path` is called, without its
  # extension: only an extension `require` knows is taken off.
  def self.__autoload_key__(path)
    base = __basename_of__(path)
    size = base.__bytesize__
    dot = base.__byte_rindex__(".", size)
    return base if dot.nil?
    ext = base.__byteslice__(dot, size - dot)
    ext == ".rb" || __so_exts__.include?(ext) ? base.__byteslice__(0, dot) : base
  end

  # The autoloads `thread` is in a reference to whose `require` runs the file
  # `path`, which is called `key`, however they spell it. Another file of the
  # same name, required meanwhile, is not theirs. `name` is what `path` was just
  # found for, so an autoload of that very name is not searched for again.
  def self.__autoloads_running__(name, path, key, thread)
    filed = @__autoload_features__ && @__autoload_features__[key]
    return [] if filed.nil?
    filed.select do |owner, symbol|
      next false unless owner.__autoload_referred__?(symbol, thread)
      entry = owner.__autoload_entry__(symbol)
      next false if entry.nil?
      next true if entry[0] == name
      found = __search_required__(entry[0])
      !found.nil? && found[1] == path
    end
  end

  # The live autoloads that name the file `path`, which is called `key`, by
  # the load path as it is now, or nil: CRuby's `rb_feature_p` for each
  # against this one file.
  def self.__autoloads_naming__(path, key)
    filed = @__autoload_features__[key]
    return nil if filed.nil? || filed.empty?
    filed.select do |owner, name|
      entry = owner.__autoload_entry__(name)
      next false if entry.nil?
      first = entry[0].getbyte(0)
      load_path = __expanded_load_path__ unless first == 47 || first == 46
      named = __names_file__?(entry[0], path, load_path)
      next named unless named.nil?
      feature = __provided_name__(entry[0])
      next true if feature == path
      ext = __ext_of__(feature)
      type = ext == ".rb" ? :r : (__so_exts__.include?(ext) ? :s : nil)
      len = feature.__bytesize__
      len -= ext.__bytesize__ if type
      base = feature.__byteslice__(0, len)
      if feature.getbyte(0) == 47
        rest = __ext_of__(path)
        next false unless path.__bytesize__ == len + rest.__bytesize__ && path.__byteslice__(0, len) == base
        next type.nil? || (type == :r) == (rest == ".rb")
      end
      load_path ||= __expanded_load_path__
      !__loaded_feature_path__(path, feature, base, len, type, __load_path_set__(load_path)).nil?
    end
  end

  # A file an autoload names is that autoload running, however it came to be
  # required: while it loads, the loading thread sees the names it registered
  # as not yet defined, and is recorded as loading them. Answers the
  # `[module, name]` pairs that end with the file. A reference to one of them
  # runs them all, and the one it is to ends with its `require`
  # (`Module#__autoload__`), however the autoload spells its file.
  def self.__autoload_feature__(name, path, key, me)
    autoloads = __autoloads_naming__(path, key)
    return nil if autoloads.nil?
    running = __autoloads_running__(name, path, key, me)
    running.each { |pair| autoloads << pair if autoloads.none? { |named| named.equal?(pair) } }
    # One the program has assigned since is a constant already.
    autoloads = autoloads.select do |owner, symbol|
      __reflect_const_lookup__(owner, symbol, false).nil? || owner.__autoload_resumed__?(symbol)
    end
    autoloads.each do |owner, symbol|
      owner.instance_variable_get(:@__autoload_spent__).delete(symbol)
      owner.__autoload_take__(symbol, !running.empty?)
    end
    autoloads.reject { |owner, symbol| owner.__autoload_referred__?(symbol, me) }
  end

  # The file's load has ended. Loaded, its autoloads are spent: a name it
  # defined is a constant, and one it did not stays listed in `constants` but
  # does not autoload while the file stays in `$LOADED_FEATURES` — CRuby's
  # `check_autoload_required`. A file that raised is
  # `Module#__autoload_failed__`. An autoload registered while the file ran is
  # over too if the file defined it.
  def self.__autoload_feature_done__(autoloads, path, key, loaded)
    autoloads&.each do |owner, name|
      unless loaded
        owner.__autoload_failed__(name)
        next
      end
      next if owner.__autoload_entry__(name).nil?
      if __reflect_const_lookup__(owner, name, false).nil?
        owner.instance_variable_get(:@__autoload_spent__)[name] = true
        owner.instance_variable_get(:@__autoload_held__)&.delete(name)
      else
        owner.__autoload_forget__(name)
      end
    end
    # Which of the others name this file matters only if one could be over. An
    # entry of the load path that is not a String is asked either way.
    if loaded && @__load_path_check__ != :non_cache
      filed = @__autoload_features__ && @__autoload_features__[key]
      return if filed.nil?
      over = filed.any? do |owner, name|
        !owner.instance_variable_get(:@__autoloading__)&.key?(name) && !__reflect_const_lookup__(owner, name, false).nil?
      end
      return unless over
    end
    __autoloads_naming__(path, key)&.each do |owner, name|
      owner.instance_variable_get(:@__autoload_spent__).delete(name) unless loaded
      next if owner.instance_variable_get(:@__autoloading__)&.key?(name)
      owner.__autoload_forget__(name) unless __reflect_const_lookup__(owner, name, false).nil?
    end
  end

  # --- Feature lookup: CRuby's `load.c`, in Ruby ------------------------------
  #
  # `require` asks `$LOADED_FEATURES` before it looks on disk, matching the
  # name as given and also as "load path entry/name.ext" for the load path as
  # it is now (`__feature_p__`). Only a name nothing provides is searched for,
  # each extension across the whole load path before the next (`__search__`).
  # The entries a name could match come from an index of the list
  # (`__features_named__`), as CRuby's `features_index` gives them.

  # The extensions a name without one is tried with, in order: Ruby, then a
  # Byru extension, then a CRuby one, which is found only to say so.
  def self.__loadable_ext__
    @__loadable_ext__ ||= [".rb", *__native_ext__].freeze
  end

  # A shared object's extensions, in the order they are looked for: a name
  # that asks for `foo.so` is answered by `foo.byru` first.
  def self.__native_ext__
    @__native_ext__ ||= [".byru", __dlext__].freeze
  end

  # A shared object `require` found and cannot load: a CRuby C extension.
  # Like CRuby's failed `dlopen`, the `LoadError` has no `path`, since the
  # file is there. A `.byru` one is loaded (#104), by `__load_extension__`
  # where a Ruby file is run, so it is recorded and waited for alike.
  def self.__native_extension__(path)
    raise LoadError, "#{path} is a CRuby C extension, which Byru cannot load; " \
                     "the gem needs a Byru version - #{path}"
  end

  # A name a shared object provides is searched for as Ruby only.
  def self.__ruby_ext__
    @__ruby_ext__ ||= [".rb"].freeze
  end

  # CRuby's `IS_DLEXT`, and `IS_SOEXT` or `IS_DLEXT`, for matching recorded
  # features. Worked out on first use: `RUBY_PLATFORM` comes after this file.
  def self.__dlext__
    @__dlext__ ||= RUBY_PLATFORM.include?("darwin") ? ".bundle" : ".so"
  end

  # `.byru` is one too, so `foo.so` and `foo.byru` each answer for the
  # other when `require` asks whether a feature is loaded.
  def self.__so_exts__
    @__so_exts__ ||= [".so", ".o", __dlext__, ".byru"].uniq.freeze
  end

  # CRuby's `search_required`: what kind of file `name` is (`:r` for Ruby,
  # `:s` for a shared object, `:u` for a feature recorded without an
  # extension) and the path to load, or `[kind, nil]` when a feature already
  # provides it, or nil when nothing does. The path is also answered when
  # the feature providing it is still loading, so `require` waits for it.
  def self.__search_required__(name)
    found = __plain_name__(true, name)
    return found unless false.equal?(found)
    ext = __ext_of__(name)
    ft = loading = nil
    if ext
      if ext == ".rb"
        ft, loading = __feature_p__(name, ext, true, false)
        return [:r, loading] if ft
        found = __search__(name)
        return nil if found.nil?
        path = found[1]
        ft, loading = __feature_p__(path, ".rb", true, true)
        return [:r, ft.nil? || loading ? path : nil]
      elsif __so_exts__.include?(ext)
        ft, loading = __feature_p__(name, ext, false, false)
        return [:s, loading] if ft
        found = __search__(name[0, name.length - ext.length], __native_ext__)
        return nil if found.nil?
        path = found[1]
        ft, loading = __feature_p__(path, found[0], false, true)
        return [:s, ft.nil? || loading ? path : nil]
      elsif ext == ".bundle" || ext == ".dll"
        # Another platform's shared object: never one Byru loads.
        return nil
      end
    else
      ft, loading = __feature_p__(name, nil, false, false)
      return [:r, loading] if ft == :r
    end
    found = __search__(name, ft == :s ? __ruby_ext__ : __loadable_ext__)
    if found.nil?
      return [ft, loading] if ft
      ft, = __feature_p__(name, nil, false, true)
      return ft ? [ft, nil] : nil
    end
    found_ext, path = found
    rb = found_ext == ".rb"
    return [ft, loading] if ft && !rb
    provided, loading = __feature_p__(path, found_ext, rb, true)
    [rb ? :r : :s, provided && !loading ? nil : path]
  end

  # The same for a plain name, which nearly every one is, in one step
  # (`feature.rs`), or without `searching` `__feature_p__` of it. False when
  # the name or an entry of the load path is not plain: the code below then
  # answers.
  def self.__plain_name__(searching, name)
    changed = nil
    while true
      found = __plain_feature__(
        searching, name, $LOADED_FEATURES, @__features_snapshot__, @__features_index__, @__realpath_map__,
        @__loaders__, $LOAD_PATH, @__load_path_snapshot__, @__expanded_load_path__, @__load_path_check__
      )
      return found unless Symbol === found
      # One of the lists has changed, and has to be looked at. Once: a program
      # that redefines `Array#dup` may keep it from ever being up to date.
      return false if found.equal?(changed)
      changed = found
      :features.equal?(found) ? __sync_features__ : __expanded_load_path__
    end
  end

  # CRuby's `rb_feature_p`: whether `$LOADED_FEATURES` provides `feature`, as
  # `[kind, nil]`, or a file still loading will, as `[kind, path]`
  # (`__loading_p__`). `ext` is the extension `feature` ends in, if it is one
  # `require` knows, and `rb` whether that is `.rb`. Unless `expanded`, an
  # entry also matches as "load path entry/feature.ext", for the load path
  # as it is now, so `require "foo"` finds the `foo.rb` an entry gave.
  def self.__feature_p__(feature, ext, rb, expanded)
    len = feature.__bytesize__
    type = nil
    if ext
      len -= ext.__bytesize__
      type = rb ? :r : :s
    end
    # A name with its extension, matched only as given, is provided exactly
    # when an entry is that name: what the look below comes to, in one step.
    if expanded && ext
      return [type, nil] if __feature_recorded__?(feature)
      return __loading_p__(feature, feature.__byteslice__(0, len), ext, len, type, expanded)
    end
    base = ext ? feature.__byteslice__(0, len) : feature
    __sync_features__
    # The entries CRuby's index lists under `feature`, in its order: for a
    # name without an extension, those ending in `.rb` come first.
    candidates = __features_named__(feature)
    if ext.nil? && candidates.length > 1
      candidates = candidates.partition { |entry| __ext_of__(entry) == ".rb" }.flatten(1)
    end
    load_path = nil
    candidates.each do |entry|
      size = entry.__bytesize__
      next if size < len
      at = 0
      unless entry.__byteslice__(0, len) == base
        next if expanded
        load_path ||= __load_path_set__
        prefix = __loaded_feature_path__(entry, feature, base, len, type, load_path)
        next if prefix.nil?
        # After one entry matches through the load path, only the name as
        # given does: CRuby's "distractor" rule.
        expanded = true
        at = prefix.__bytesize__ + 1
      end
      rest = entry.__byteslice__(at + len, size - at - len)
      if rest.empty?
        next if ext
        return [:u, nil]
      end
      return [:r, nil] if (rb || !ext) && rest == ".rb"
      return [:s, nil] if (!rb || !ext) && __so_exts__.include?(rest)
    end
    __loading_p__(feature, base, ext, len, type, expanded)
  end

  # The rest of `rb_feature_p`, for a feature `$LOADED_FEATURES` does not
  # provide: whether a file some thread is part-way through loading will, as
  # `[kind, path]`. The keys are copied, since another thread may start or
  # end a load while they are looked at.
  def self.__loading_p__(feature, base, ext, len, type, expanded)
    loaders = @__loaders__
    return nil if loaders.nil? || loaders.empty?
    unless expanded
      load_path = __load_path_set__
      loaders.keys.each do |path|
        next if __loaded_feature_path__(path, feature, base, len, type, load_path).nil?
        return [type || :u, path]
      end
    end
    return [type || :u, feature] if loaders.key?(feature)
    return nil if ext
    __loadable_ext__.each do |tried|
      path = feature + tried
      return [tried == ".rb" ? :r : :s, path] if loaders.key?(path)
    end
    nil
  end

  # Names are matched by their bytes from here on, as `load.c` matches them:
  # a "/" or a "." is one byte in any encoding a path may have.

  # Whether CRuby's `features_index` lists `entry` under `key`: `key` is
  # `entry`, or what follows one of its separators, with or without the
  # extension `entry` ends in.
  def self.__feature_candidate__(entry, key)
    size = entry.__bytesize__
    len = key.__bytesize__
    return false if size < len
    return true if __path_ends_in__(entry, size, key, len)
    dot = entry.__byte_rindex__(".", size)
    return false if dot.nil? || dot == 0 || dot < len || entry.__byte_index__("/", dot)
    __path_ends_in__(entry, dot, key, len)
  end

  # Whether the first `size` bytes of `path` are `name`, `len` bytes long, or
  # end in it after a separator.
  def self.__path_ends_in__(path, size, name, len)
    at = size - len
    (at == 0 || (at > 0 && path.getbyte(at - 1) == 47)) && path.__byteslice__(at, len) == name
  end

  # CRuby's `loaded_feature_path`: the load path entry `name` is
  # "entry/feature.ext" under, with an extension `type` accepts, or nil.
  # `base` is `feature` without its own extension, `len` bytes long, and
  # `load_path` the set `__load_path_set__` answers.
  def self.__loaded_feature_path__(name, feature, base, len, type, load_path)
    size = name.__bytesize__
    return nil if size < len + 1
    at = size - len
    unless feature.__byte_index__(".", 0) && name.__byteslice__(at, len) == base
      dot = name.__byte_rindex__(".", size)
      return nil if dot.nil? || dot == 0 || dot < len || name.__byte_index__("/", dot)
      at = dot - len
      return nil unless name.__byteslice__(at, len) == base
    end
    return nil if at > 0 && name.getbyte(at - 1) != 47
    unless type.nil?
      rest = name.__byteslice__(at + len, size - at - len)
      return nil if type == :s && rest != __dlext__ && rest != ".byru"
      return nil if type == :r && rest != ".rb"
    end
    prefix = name.__byteslice__(0, at > 0 ? at - 1 : 0)
    load_path.key?(prefix) ? prefix : nil
  end

  # The extension `name` ends in: from its last `.`, unless a separator
  # follows it.
  def self.__ext_of__(name)
    size = name.__bytesize__
    dot = name.__byte_rindex__(".", size)
    return nil if dot.nil? || name.__byte_index__("/", dot)
    name.__byteslice__(dot, size - dot)
  end

  # CRuby's expanded load path: each `$LOAD_PATH` entry made absolute and
  # resolved through its symlinks, kept until `$LOAD_PATH` changes. Relative
  # entries are expanded again when the working directory changes, `~` ones
  # every time, and entries that are not Strings (a `to_path`) every time too;
  # String entries are frozen, as CRuby freezes them.
  def self.__expanded_load_path__
    load_path = $LOAD_PATH
    expanded = @__expanded_load_path__
    # Compared by identity: a String entry is frozen, and any other is
    # expanded again below.
    snapshot = @__load_path_snapshot__
    if expanded.nil? || snapshot.length != load_path.length ||
       load_path.__shared_prefix__(snapshot) != snapshot.length
      relative = non_cache = false
      expanded = load_path.map do |entry|
        if String === entry
          entry.freeze
        else
          non_cache = true
        end
        relative = true unless File.__path__(entry).start_with?("/")
        __expand_load_path_entry__(entry)
      end
      @__load_path_check__ = relative ? Dir.pwd : (non_cache ? :non_cache : nil)
      @__load_path_snapshot__ = load_path.dup
    elsif (check = @__load_path_check__) == :non_cache
      expanded = __reexpand_load_path__(load_path, expanded) { false }
    elsif check
      cwd = Dir.pwd
      if check == cwd
        expanded = __reexpand_load_path__(load_path, expanded) { |path| path.start_with?("~") }
      else
        @__load_path_check__ = cwd
        expanded = __reexpand_load_path__(load_path, expanded) { |path| !path.start_with?("/") }
      end
    end
    @__expanded_load_path__ = expanded.freeze
  end

  # The expanded load path as a set, made again when it is.
  def self.__load_path_set__(expanded = __expanded_load_path__)
    unless expanded.equal?(@__load_path_set_of__)
      set = {}
      expanded.each { |dir| set[dir] = true }
      @__load_path_set__ = set
      @__load_path_set_of__ = expanded
    end
    @__load_path_set__
  end

  # The cached expansion, with the String entries the block picks and every
  # other entry expanded again.
  def self.__reexpand_load_path__(load_path, expanded)
    changed = false
    fresh = load_path.each_with_index.map do |entry, i|
      next expanded[i] if String === entry && !yield(entry)
      changed = true
      __expand_load_path_entry__(entry)
    end
    changed ? fresh : expanded
  end

  def self.__expand_load_path_entry__(entry)
    plain = __plain_directory__(entry)
    return plain unless false.equal?(plain)
    path = File.expand_path(File.__path__(entry))
    real = __fs_realpath__(path)
    return path unless String === real
    File.__in_path_encoding__(File.__fs_string__(real), path.encoding)
  end

  # --- The index of `$LOADED_FEATURES` ---
  #
  # What `require` keeps beside the list, brought up to date by
  # `__sync_features__` before each look:
  #
  # - `@__features_snapshot__`, the entries the rest was made from;
  # - `@__features_index__`, the entries by what their last component is
  #   without its extension: one String, or an Array of them in the list's
  #   order;
  # - `@__realpath_map__`, each entry's realpath, which is also the set of
  #   entries, and `@__realpaths__`, the realpaths that are not the entry's
  #   own name, which few are. Between them they are CRuby's set of
  #   realpaths, so one file required under two names through symlinks loads
  #   once (`__realpath_loaded__?`).
  #
  # CRuby's `features_index` lists an entry under every name that could ask
  # for it, two for each directory it is in. One name an entry is enough
  # here, since what a look-up finds is matched whole
  # (`__feature_candidate__`), and keeps the index to one key a file.

  # The `$LOADED_FEATURES` entries CRuby's index lists under `feature`, in
  # their order. `__sync_features__` has run.
  def self.__features_named__(feature)
    base = __basename_of__(feature)
    index = @__features_index__
    found = __candidates__(index[base], feature)
    # An entry whose own name is `base` is under what `base` is without its
    # extension.
    dot = base.__byte_rindex__(".", base.__bytesize__)
    return found if dot.nil?
    whole = __candidates__(index[base.__byteslice__(0, dot)], feature)
    return found if whole.empty?
    return whole if found.empty?
    found.concat(whole)
    @__features_snapshot__.select { |entry| String === entry && found.include?(entry) }
  end

  def self.__candidates__(entries, feature)
    return [] if entries.nil?
    return __feature_candidate__(entries, feature) ? [entries] : [] if String === entries
    entries.select { |entry| __feature_candidate__(entry, feature) }
  end

  # What follows the last separator of `name`, as bytes.
  def self.__basename_of__(name)
    size = name.__bytesize__
    slash = name.__byte_rindex__("/", size)
    slash.nil? ? name.b : name.__byteslice__(slash + 1, size - slash - 1).b
  end

  # What the index lists `entry` under: its last component without its
  # extension.
  def self.__feature_key__(entry)
    base = __basename_of__(entry)
    dot = base.__byte_rindex__(".", base.__bytesize__)
    # A dot that starts the entry starts a name, not an extension.
    return base if dot.nil? || (dot == 0 && base.__bytesize__ == entry.__bytesize__)
    base.__byteslice__(0, dot)
  end

  # Bring the index up to the list as it is. The list is a plain Array the
  # program may change, so each look compares it with the snapshot, entry by
  # entry and by identity (`__shared_prefix__`). That is enough because an
  # entry cannot change: as CRuby does, one that is not frozen is replaced
  # in the list by a frozen copy. Entries added at the end are added to the
  # index; any other change makes it again, with the realpaths of the last
  # one, as CRuby's rebuild keeps them.
  #
  # Like the rest of the core library it runs whole, with no other thread
  # between its steps, so the four are always of one list.
  def self.__sync_features__
    features = $LOADED_FEATURES
    snapshot = @__features_snapshot__
    known = 0
    unless snapshot.nil?
      known = features.__shared_prefix__(snapshot)
      if known == snapshot.length
        return if known == features.length
      else
        known = 0
      end
    end
    reals = @__realpath_map__ || {}
    if known == 0
      @__features_snapshot__ = []
      @__features_index__ = {}
      @__realpath_map__ = {}
      @__realpaths__ = {}
    end
    while known < features.length
      entry = features[known]
      if String === entry
        features[known] = entry = entry.__dup__.freeze unless entry.frozen?
        __index_feature__(entry, reals[entry] || __realpath_of__(entry))
      else
        @__features_snapshot__.push(entry)
      end
      known += 1
    end
  end

  # Add `entry`, a frozen String and the next in `$LOADED_FEATURES`, to the
  # index.
  def self.__index_feature__(entry, real, base = __feature_key__(entry))
    index = @__features_index__
    under = index[base]
    if under.nil?
      index[base] = entry
    elsif String === under
      index[base] = [under, entry]
    else
      under.push(entry)
    end
    if real == entry
      @__realpath_map__[entry] = entry
    else
      @__realpath_map__[entry] = real
      @__realpaths__[real] = true
    end
    @__features_snapshot__.push(entry)
  end

  # Whether `$LOADED_FEATURES` has `path` itself.
  def self.__feature_recorded__?(path)
    __sync_features__
    @__realpath_map__.key?(path)
  end

  # Whether some entry of `$LOADED_FEATURES` is the file `real`, by any name.
  # `__sync_features__` has run.
  def self.__realpath_loaded__?(real)
    @__realpaths__.key?(real) || @__realpath_map__[real] == real
  end

  # CRuby's `rb_provide_feature`: record `path`, which `require` has loaded
  # and nothing else holds.
  def self.__provide_feature__(path, real, key)
    return if __record_file__(
      path, real, key, $LOADED_FEATURES, @__features_snapshot__, @__features_index__, @__realpath_map__, @__realpaths__
    )
    raise "$LOADED_FEATURES is frozen; cannot append feature" if $LOADED_FEATURES.frozen?
    __sync_features__
    $LOADED_FEATURES.push(path.freeze)
    __index_feature__(path, real, key)
  end

  # A feature recorded without a directory, as the provided ones are, is not
  # a file in the working directory.
  def self.__realpath_of__(path)
    return path unless path.start_with?("/")
    real = __fs_realpath__(path)
    String === real ? real : path
  end

  # CRuby's `rb_feature_provided`: whether `$LOADED_FEATURES` provides `name`,
  # whose `__autoload_key__` is `key`,
  # as `[kind, nil]`, or a load under way will, as `[kind, path]`. Nothing is
  # looked for on disk, and most names are answered by no file of that name
  # being loaded or loading.
  def self.__feature_provided__(name, key)
    provided = __plain_name__(false, name)
    return provided unless false.equal?(provided)
    __sync_features__
    unless @__features_index__.key?(key) || __loading_name__?(key)
      # An entry recorded without an extension `require` knows.
      dot = key.__byte_rindex__(".", key.__bytesize__)
      return nil if dot.nil? || !@__features_index__.key?(key.__byteslice__(0, dot))
    end
    name = __provided_name__(name)
    ext = __ext_of__(name)
    return __feature_p__(name, ext, true, false) if ext == ".rb"
    return __feature_p__(name, ext, false, false) if __so_exts__.include?(ext)
    __feature_p__(name, nil, true, false)
  end

  # Whether `key` is anywhere in the path of a load under way: enough to
  # tell most names from what is loading, which is a few files at a time.
  def self.__loading_name__?(key)
    loaders = @__loaders__
    return false if loaders.nil? || loaders.empty?
    loaders.each_key { |path| return true if path.__byte_index__(key, 0) }
    false
  end

  # `name` as `rb_feature_provided` compares it: made absolute if it is
  # relative to the working directory on purpose, and otherwise as written.
  def self.__provided_name__(name)
    name.getbyte(0) == 46 && __explicit__(name) ? File.expand_path(name) : name
  end

  # Whether a thread other than this one is loading `path`.
  def self.__loading_elsewhere__?(path)
    return false if path.nil?
    owner = @__loaders__[path]
    !owner.nil? && owner != __thread_current__
  end

  # `load` takes the name as written, then tries it against the working
  # directory when no load path entry has it.
  def self.__find_load__(name)
    found = __search__(name)&.last
    found ||= File.expand_path(name) if File.file?(name)
    raise LoadError.__cannot_load__(name) if found.nil?
    found
  end

  # CRuby's `rb_find_file_ext`: `name` with each of `exts` in turn, across
  # the whole expanded load path before the next, as `[ext, path]`, or nil.
  # A path relative to the working directory on purpose is looked for there.
  def self.__search__(name, exts = [""])
    if __explicit__(name)
      path = name.getbyte(0) == 47 && __plain_path__?(name) ? name : File.expand_path(name)
      exts.each do |ext|
        return [ext, path + ext] if File.file?(path + ext)
      end
      return nil
    end
    dirs = __expanded_load_path__
    found = __walk_load_path__(dirs, name, exts)
    return found unless false.equal?(found)
    exts.each do |ext|
      file = name + ext
      # The require map (#66) passes over the entries it lists that do not
      # have the file, and answers for one that does; the rest are looked at
      # on disk. Without a map, every entry is.
      at = __require_map_scan__(dirs, file, 0)
      until at.nil?
        return [ext, __in_directory__(file, dirs[-at - 1])] if at < 0
        path = __in_directory__(file, dirs[at])
        return [ext, path] if File.file?(path)
        at = __require_map_scan__(dirs, file, at + 1)
      end
    end
    nil
  end

  # `File.expand_path(file, dir)` for `dir` in the expanded load path. The path
  # of a plain name is the two put together, and no more than that is done for
  # one. Few come here: `__walk_load_path__` answers for a plain name unless
  # its encoding and an entry's have to be reconciled.
  def self.__in_directory__(file, dir)
    return File.expand_path(file, dir) unless dir.encoding.equal?(file.encoding) && __plain_path__?(file)
    dir == "/" ? dir + file : dir + "/" + file
  end

  # Whether `File.expand_path` has nothing to do to `path` but put a
  # directory in front of a relative one: no empty, `.` or `..` component
  # and no separator at the end. A component that only starts with a `.` is
  # left to it too.
  def self.__plain_path__?(path)
    size = path.__bytesize__
    size > 0 && path.getbyte(0) != 46 && path.getbyte(size - 1) != 47 &&
      path.__byte_index__("//", 0).nil? && path.__byte_index__("/.", 0).nil?
  end

  # The `self` of a wrapped `load`: a stand-in for `main`, with the wrapper
  # extended into it, so a top-level `include` lands in the wrapper rather
  # than in `Object`.
  def self.__wrapped_main__(wrapper)
    main = Object.new
    # What the real `main` was extended with comes along, behind the wrapper.
    real = __main__
    extended = real.singleton_class.ancestors.drop(1).take_while { |ancestor| !ancestor.equal?(Object) }
    extended.reverse_each { |mod| main.extend(mod) }
    main.extend(wrapper)
    main.define_singleton_method(:to_s) { "main" }
    main.define_singleton_method(:inspect) { "main" }
    main.define_singleton_method(:include) { |*modules| wrapper.include(*modules) }
    main.singleton_class.__send__(:alias_method, :using, :__main_using__)
    main.singleton_class.__send__(:private, :using)
    main
  end

  # An absolute path, or one relative to the working directory on purpose.
  def self.__explicit__(name)
    case name.getbyte(0)
    when 47, 126 then true # "/", "~"
    when 46 # "."
      second = name.getbyte(1)
      second.nil? || second == 47 || (second == 46 && ((third = name.getbyte(2)).nil? || third == 47))
    else false
    end
  end
end

class LoadError
  def self.__cannot_load__(name)
    error = new("cannot load such file -- #{name}")
    error.instance_variable_set(:@path, name)
    error
  end
end
