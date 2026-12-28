# frozen_string_literal: true

# The sqlite3 gem's C extension (`ext/sqlite3/*.c` at 2.10.2), in Ruby, over
# the SQLite calls of `SQLite3::Rosicler`, the gem's `.rosicler` extension
# (`ext/sqlite3_rosicler`). `require "sqlite3"` loads this file where CRuby
# loads `sqlite3_native.so`; the rest of `lib/` is upstream's, unchanged.
#
# Each method does what its C function does: the same checks in the same
# order, the same exception classes and messages, and the same values, with
# the same encodings and frozenness. A connection's and a statement's
# SQLite state are boxes the extension owns, held here by handle in
# instance variables spelled `@__name__`, which `instance_variables` leaves
# out as it leaves out a typed data struct, and freed by a finalizer.
#
# ponytail: what calls back into Ruby from inside SQLite is not here, because
# `rosicler-ext` cannot call a Ruby method: `create_function`,
# `create_aggregate`, `define_aggregator`, `collation`, `trace`, a block
# given to `busy_handler` (so `busy_handler_timeout=`), `authorizer=` with
# an authorizer, and `statement_timeout=`, each a NotImplementedError that
# says so; nor `SQLite3::Backup`, `serialize` and `deserialize`. Upgrade: a
# call-a-method entry in `rosicler-ext`'s API, then each in the C extension's
# shape.

unless RUBY_ENGINE == "rosicler"
  raise LoadError, "sqlite3-rosicler is the sqlite3 gem for Rosicler and loads only there; " \
                   "on #{RUBY_ENGINE}, install the sqlite3 gem"
end

require "sqlite3/sqlite3_rosicler"

module SQLite3
  # sqlite3.c: a class for telling blobs from strings when binding them.
  class Blob < String; end

  module Constants
    # sqlite3.c: the `sqlite3_open_v2` flags, in its order.
    module Open
      READONLY = 0x00000001
      READWRITE = 0x00000002
      CREATE = 0x00000004
      DELETEONCLOSE = 0x00000008
      EXCLUSIVE = 0x00000010
      MAIN_DB = 0x00000100
      TEMP_DB = 0x00000200
      TRANSIENT_DB = 0x00000400
      MAIN_JOURNAL = 0x00000800
      TEMP_JOURNAL = 0x00001000
      SUBJOURNAL = 0x00002000
      MASTER_JOURNAL = 0x00004000
      SUPER_JOURNAL = 0x00004000
      NOMUTEX = 0x00008000
      FULLMUTEX = 0x00010000
      AUTOPROXY = 0x00000020
      SHAREDCACHE = 0x00020000
      PRIVATECACHE = 0x00040000
      WAL = 0x00080000
      URI = 0x00000040
      MEMORY = 0x00000080
    end
  end

  # The library is the amalgamation compiled into the extension, so the
  # version it was compiled with is the one loaded.
  SQLITE_VERSION = Rosicler.libversion
  SQLITE_VERSION_NUMBER = Rosicler.libversion_number
  SQLITE_LOADED_VERSION = Rosicler.libversion
  SQLITE_PACKAGED_LIBRARIES = true
  SQLITE_PRECOMPILED_LIBRARIES = true

  class << self
    def sqlcipher?
      false
    end

    def libversion
      Rosicler.libversion_number
    end

    def threadsafe
      Rosicler.threadsafe
    end

    def status(parameter, reset_flag = false)
      current, highwater = Rosicler.status(Rosicler.num2int(parameter), reset_flag).unpack("q<q<")
      {current: current, highwater: highwater}
    end
  end

  # Ruby helpers beside the extension's SQLite calls.
  module Rosicler
    # exception.c's status2klass: the class for a result code's low 8 bits.
    EXCEPTIONS = %w[
      nil SQLException InternalException PermissionException AbortException
      BusyException LockedException MemoryException ReadOnlyException
      InterruptException IOException CorruptException NotFoundException
      FullException CantOpenException ProtocolException EmptyException
      SchemaChangedException TooBigException ConstraintException
      MismatchException MisuseException UnsupportedException
      AuthorizationException FormatException RangeException
      NotADatabaseException
    ].freeze

    ROW = 100
    DONE = 101

    INT64 = (-2**63)..(2**63 - 1)

    class << self
      # `NUM2INT`: an Integer, or a Float truncated, in a C int.
      def num2int(value)
        int = Integer === value ? value : Integer(value.to_int)
        raise RangeError, "integer #{int} too big to convert to 'int'" unless (-2**31...2**31).cover?(int)
        int
      rescue NoMethodError
        raise TypeError, "no implicit conversion from nil to integer" if value.nil?
        raise TypeError, "no implicit conversion of #{value.class} into Integer"
      end

      # `StringValue`.
      def string_value(value)
        return value if String === value
        return value.to_str if value.respond_to?(:to_str)
        raise TypeError, "no implicit conversion of #{value.nil? ? "nil" : value.class} into String"
      end

      # `StringValueCStr`: a String with no NUL in it.
      def c_string(value)
        value = string_value(value)
        raise ArgumentError, "string contains null byte" if value.include?("\0")
        value
      end

      # A C string's bytes as `rb_str_new2` makes them: up to the first NUL.
      def c_bytes(value)
        value.b.split("\0", 2).first || "".b
      end

      def exception_class(status)
        name = EXCEPTIONS[status & 0xff] || "Exception"
        name == "nil" ? nil : SQLite3.const_get(name)
      end

      # exception.c's rb_sqlite3_raise_msg: raise for a failed `status` with
      # `message`, its `code` set; nothing for SQLITE_OK.
      def raise_status(status, message, sql: nil, offset: -1)
        klass = exception_class(status) or return
        exception = klass.new(message)
        exception.instance_variable_set(:@code, status)
        if sql
          exception.instance_variable_set(:@sql, sql)
          exception.instance_variable_set(:@sql_offset, offset)
        end
        raise exception
      end

      # exception.c's rb_sqlite3_raise: `errmsg` is the message, read as the
      # C string `rb_exc_new2` copies.
      def check(db, status)
        return if status & 0xff == 0
        raise_status(status, db_errmsg(db))
      end

      # statement.c's CHECK(sqlite3_db_handle(ctx->st), value).
      def check_stmt(stmt, status)
        return if status & 0xff == 0
        raise_status(status, stmt_errmsg(stmt))
      end

      def db_finalizer(state)
        proc { release(state) }
      end

      def stmt_finalizer(handle)
        proc { stmt_free(handle) }
      end

      # database.c's close_or_discard_db: a connection carried across a
      # fork that can write is discarded rather than closed. `state` is
      # `[handle, owner pid, readonly]`.
      # Answers whether it discarded.
      def close_or_discard(state)
        handle, owner, readonly = state
        if readonly || owner == Process.pid
          db_close(handle)
          false
        else
          db_discard(handle)
          true
        end
      end

      def release(state)
        close_or_discard(state)
        db_free(state[0])
      end

      # The handle of `database`'s connection, as `TypedData_Get_Struct`
      # finds its struct.
      def db_of(database)
        unless SQLite3::Database === database
          raise TypeError, "wrong argument type #{database.class} (expected SQLite3::Database)"
        end
        database.instance_variable_get(:@__sqlite3_state__)&.first
      end
    end
  end
  private_constant :Rosicler

  class Database
    def collation(name, comparator)
      not_on_rosicler("SQLite3::Database#collation")
    end

    def close
      state = @__sqlite3_state__
      if state && Rosicler.db_open?(state[0]) && Rosicler.close_or_discard(state)
        @__sqlite3_discarded__ = true
      end
      self
    end

    def closed?
      !(state = @__sqlite3_state__) || !Rosicler.db_open?(state[0])
    end

    def total_changes
      Rosicler.db_total_changes(open_db)
    end

    def trace(*)
      not_on_rosicler("SQLite3::Database#trace")
    end

    def last_insert_row_id
      Rosicler.db_last_insert_rowid(open_db)
    end

    def define_function(name)
      not_on_rosicler("SQLite3::Database#define_function")
    end

    def define_function_with_flags(name, flags)
      not_on_rosicler("SQLite3::Database#define_function_with_flags")
    end

    def interrupt
      Rosicler.db_interrupt(open_db)
      self
    end

    # `rb_str_new2`: the message as bytes.
    def errmsg
      Rosicler.c_bytes(Rosicler.db_errmsg(open_db))
    end

    def errcode
      Rosicler.db_errcode(open_db)
    end

    def complete?(sql)
      Rosicler.complete(Rosicler.c_bytes(Rosicler.string_value(sql)))
    end

    def changes
      Rosicler.db_changes(open_db)
    end

    def authorizer=(authorizer)
      open_db
      not_on_rosicler("SQLite3::Database#authorizer=") unless authorizer.nil?
      self
    end

    def busy_handler(*args, &block)
      db = open_db
      raise ArgumentError, "wrong number of arguments (given #{args.size}, expected 0..1)" if args.size > 1
      handler = args.first
      handler = block if handler.nil? && block
      not_on_rosicler("SQLite3::Database#busy_handler with a handler") unless handler.nil?
      # No handler is SQLite's own default, which a zero busy timeout puts
      # back: both are the one busy handler slot.
      Rosicler.check(db, Rosicler.db_busy_timeout(db, 0))
      self
    end

    def busy_timeout=(timeout)
      db = open_db
      Rosicler.check(db, Rosicler.db_busy_timeout(db, Rosicler.num2int(timeout)))
      self
    end

    def statement_timeout=(timeout)
      not_on_rosicler("SQLite3::Database#statement_timeout=")
    end

    def extended_result_codes=(enable)
      db = open_db
      Rosicler.check(db, Rosicler.db_extended_result_codes(db, enable))
      self
    end

    def transaction_active?
      !Rosicler.db_autocommit(open_db)
    end

    def enable_load_extension(onoff)
      db = open_db
      flag = case onoff
             when true then 1
             when false then 0
             else Rosicler.num2int(onoff)
             end
      Rosicler.check(db, Rosicler.db_enable_load_extension(db, flag))
      self
    end

    private

    def open_v2(file, mode, zvfs)
      if (state = @__sqlite3_state__) && Rosicler.db_open?(state[0])
        raise SQLite3::Exception, "cannot open a database that is already open"
      end
      flags = Rosicler.num2int(mode)
      file = Rosicler.c_string(file)
      zvfs = Rosicler.c_string(zvfs) unless zvfs.nil?
      state = connection_state
      status = Rosicler.db_open(state[0], file, flags, zvfs)
      if status != 0
        message = Rosicler.db_errmsg(state[0])
        Rosicler.db_close(state[0])
        Rosicler.raise_status(status, message)
      end
      state[2] = flags & Constants::Open::READONLY != 0
      self
    end

    # The UTF-16 open, as `sqlite3_open16` does it: read-write, created if
    # missing, and a new database's text in UTF-16.
    #
    # ponytail: the filename is converted to UTF-8 and opened with
    # `sqlite3_open_v2`, then `PRAGMA encoding` makes a new database UTF-16,
    # which is what `sqlite3_open16` differs by. Upgrade: `sqlite3_open16`
    # in the extension.
    def open16(file)
      file = Rosicler.string_value(file)
      utf16 = file.dup
      unless utf16.encoding == ::Encoding::UTF_16LE || utf16.encoding == ::Encoding::UTF_16BE
        native = [1].pack("S").bytes.first == 1 ? ::Encoding::UTF_16LE : ::Encoding::UTF_16BE
        utf16.force_encoding(native)
      end
      raise ArgumentError, "string contains null char" if utf16.codepoints.include?(0)
      open_v2(utf16.encode(::Encoding::UTF_8), Constants::Open::READWRITE | Constants::Open::CREATE, nil)
      Rosicler.check(open_db, run_pragma_utf16)
      self
    end

    def run_pragma_utf16
      statement = Rosicler.stmt_new
      status = Rosicler.stmt_prepare(statement, open_db, "PRAGMA encoding = 'UTF-16'")
      status = Rosicler.stmt_step(statement) if status == 0
      status == Rosicler::DONE ? 0 : status
    ensure
      Rosicler.stmt_free(statement)
    end

    def discard
      state = connection_state
      Rosicler.db_discard(state[0])
      @__sqlite3_discarded__ = true
      self
    end

    def define_aggregator2(aggregator, name)
      not_on_rosicler("SQLite3::Database#create_aggregate")
    end

    def disable_quirk_mode
      state = @__sqlite3_state__
      return false unless state && Rosicler.db_open?(state[0])
      Rosicler.db_disable_dqs(state[0])
    end

    # database.c's exec_batch, which hands `sqlite3_exec` a callback that
    # keeps each row as its columns' text, nil for NULL: the same loop over
    # the statements in `sql`, each row read as `sqlite3_exec` reads it.
    def exec_batch(sql, results_as_hash)
      db = open_db
      rest = Rosicler.c_bytes(Rosicler.string_value(sql))
      rows = []
      statement = Rosicler.stmt_new
      begin
        until rest.empty?
          status = Rosicler.stmt_prepare(statement, db, rest)
          if status != 0
            Rosicler.raise_status(status, Rosicler.c_bytes(Rosicler.db_errmsg(db)))
          end
          rest = rest.byteslice(Rosicler.stmt_tail(statement)..)
          next unless Rosicler.stmt_open?(statement)
          names = nil
          while (status = Rosicler.stmt_step(statement)) == Rosicler::ROW
            count = Rosicler.stmt_column_count(statement)
            names ||= Array.new(count) { |i| Rosicler.c_bytes(Rosicler.stmt_column_name(statement, i)) }
            values = Array.new(count) do |i|
              Rosicler.stmt_column_type(statement, i) == 5 ? nil : Rosicler.c_bytes(Rosicler.stmt_column_text(statement, i))
            end
            rows << (results_as_hash == true ? names.zip(values).to_h : values)
          end
          if status != Rosicler::DONE
            message = Rosicler.c_bytes(Rosicler.db_errmsg(db))
            Rosicler.stmt_finalize(statement)
            Rosicler.raise_status(status, message)
          end
          Rosicler.stmt_finalize(statement)
        end
      ensure
        Rosicler.stmt_free(statement)
      end
      rows
    end

    def db_filename(db_name)
      name = Rosicler.db_filename(open_db, Rosicler.c_string(db_name))
      name&.force_encoding(::Encoding::UTF_8)
    end

    def load_extension_internal(file)
      db = open_db
      status = Rosicler.db_load_extension(db, Rosicler.c_bytes(Rosicler.string_value(file)))
      message = Rosicler.db_message(db)
      Rosicler.raise_status(status, message) if status & 0xff != 0
      self
    end

    # This connection's state, `[handle, owner pid, readonly]`, made on the
    # first open with the finalizer that frees it.
    def connection_state
      @__sqlite3_state__ ||= begin
        state = [Rosicler.db_new, Process.pid, false]
        ObjectSpace.define_finalizer(self, Rosicler.db_finalizer(state))
        state
      end
    end

    # REQUIRE_OPEN_DB.
    def open_db
      state = @__sqlite3_state__
      unless state && Rosicler.db_open?(state[0])
        raise SQLite3::Exception, "cannot use a closed database"
      end
      state[0]
    end

    def not_on_rosicler(what)
      raise NotImplementedError, "#{what} is not supported by sqlite3-rosicler: " \
                                 "it would call into Ruby from SQLite, which Rosicler's extension API cannot yet do"
    end
  end

  class Statement
    # stmt_stat_internal's keys, with their SQLITE_STMTSTATUS_ values.
    STATS = {
      fullscan_steps: 1,
      sorts: 2,
      autoindexes: 3,
      vm_steps: 4,
      reprepares: 5,
      runs: 6,
      filter_misses: 7,
      filter_hits: 8
    }.freeze
    private_constant :STATS

    def close
      handle = open_stmt
      Rosicler.stmt_finalize(handle)
      self
    end

    def closed?
      !(handle = @__sqlite3_stmt__) || !Rosicler.stmt_open?(handle)
    end

    def bind_param(key, value)
      handle = live_stmt
      index = case key
              when Symbol, String
                key = key.to_s
                key = ":#{key}" unless key.start_with?(":")
                Rosicler.stmt_bind_parameter_index(handle, key)
              else
                Rosicler.num2int(key)
              end
      raise SQLite3::Exception, "no such bind parameter" if index == 0

      status = case value
               when String
                 if value.class == Blob || value.encoding == ::Encoding::ASCII_8BIT
                   Rosicler.stmt_bind_blob(handle, index, value)
                 elsif value.encoding == ::Encoding::UTF_16LE || value.encoding == ::Encoding::UTF_16BE
                   Rosicler.stmt_bind_text16(handle, index, value)
                 else
                   Rosicler.stmt_bind_text(handle, index, value.encode(::Encoding::UTF_8))
                 end
               when Integer
                 if Rosicler::INT64.cover?(value)
                   Rosicler.stmt_bind_int64(handle, index, value)
                 else
                   Rosicler.stmt_bind_double(handle, index, [value.to_f].pack("E"))
                 end
               when Float
                 Rosicler.stmt_bind_double(handle, index, [value].pack("E"))
               when nil
                 Rosicler.stmt_bind_null(handle, index)
               else
                 raise RuntimeError, "can't prepare #{value.class}"
               end
      Rosicler.check_stmt(handle, status)
      self
    end

    def reset!
      Rosicler.stmt_reset(live_stmt)
      @__sqlite3_done__ = false
      self
    end

    def clear_bindings!
      Rosicler.stmt_clear_bindings(live_stmt)
      @__sqlite3_done__ = false
      self
    end

    def step
      handle = live_stmt
      return nil if @__sqlite3_done__

      internal = ::Encoding.default_internal
      value = Rosicler.stmt_step(handle)
      if value == Rosicler::DONE
        @__sqlite3_done__ = true
        return nil
      end

      length = Rosicler.stmt_column_count(handle)
      list = []
      if value == Rosicler::ROW
        length.times do |i|
          list << case Rosicler.stmt_column_type(handle, i)
                  when 1 then Rosicler.stmt_column_int64(handle, i)
                  when 2 then Rosicler.stmt_column_double(handle, i).unpack1("E")
                  when 3
                    text = Rosicler.stmt_column_text(handle, i)
                    text = text.encode(internal) if internal
                    text.freeze
                  when 4 then Rosicler.stmt_column_blob(handle, i).b.freeze
                  when 5 then nil
                  else raise RuntimeError, "bad type"
                  end
        end
      else
        Rosicler.stmt_reset(handle)
        @__sqlite3_done__ = false
        Rosicler.check_stmt(handle, value)
      end
      list.freeze
    end

    def done?
      @__sqlite3_done__ ? true : false
    end

    def column_count
      Rosicler.stmt_column_count(live_stmt)
    end

    def column_name(index)
      name = Rosicler.stmt_column_name(live_stmt, Rosicler.num2int(index))
      name && -name
    end

    def column_decltype(index)
      Rosicler.stmt_column_decltype(live_stmt, Rosicler.num2int(index))
    end

    def bind_parameter_count
      Rosicler.stmt_bind_parameter_count(live_stmt)
    end

    def named_params
      handle = live_stmt
      params = []
      (1..Rosicler.stmt_bind_parameter_count(handle)).each do |i|
        name = Rosicler.stmt_bind_parameter_name(handle, i)
        params << -name.byteslice(1..) if name && !name.start_with?("?")
      end
      params.freeze
    end

    def sql
      Rosicler.stmt_sql(live_stmt).freeze
    end

    def expanded_sql
      Rosicler.stmt_expanded_sql(live_stmt).freeze
    end

    def database_name(index)
      Rosicler.stmt_column_database_name(live_stmt, Rosicler.num2int(index))
    end

    def memused
      Rosicler.stmt_status(live_stmt, 99, false)
    end

    private

    def column_decltype_downcased(index)
      name = Rosicler.stmt_column_decltype(live_stmt, Rosicler.num2int(index))
      name && -name.downcase(:ascii)
    end

    def prepare(db, sql)
      sql = Rosicler.string_value(sql)
      database = Rosicler.db_of(db)
      @__sqlite3_database__ = db
      handle = (@__sqlite3_stmt__ ||= Rosicler.stmt_new.tap do |h|
        ObjectSpace.define_finalizer(self, Rosicler.stmt_finalizer(h))
      end)
      unless database && Rosicler.db_open?(database)
        raise SQLite3::Exception, "cannot use a closed database"
      end
      status = Rosicler.stmt_prepare(handle, database, sql)
      if status & 0xff != 0
        Rosicler.raise_status(status, Rosicler.c_bytes(Rosicler.db_errmsg(database)),
          sql: Rosicler.c_bytes(sql), offset: Rosicler.db_error_offset(database))
      end
      tail = sql.byteslice(Rosicler.stmt_tail(handle)..)
      Rosicler.c_bytes(tail).force_encoding(::Encoding::UTF_8)
    end

    def stats_as_hash
      handle = live_stmt
      STATS.to_h { |key, op| [key, Rosicler.stmt_status(handle, op, false)] }
    end

    def stat_for(key)
      handle = live_stmt
      raise TypeError, "non-symbol given" unless Symbol === key
      op = STATS.fetch(key) { raise ArgumentError, "unknown key: #{key}" }
      Rosicler.stmt_status(handle, op, false)
    end

    # REQUIRE_OPEN_STMT.
    def open_stmt
      handle = @__sqlite3_stmt__
      unless handle && Rosicler.stmt_open?(handle)
        raise SQLite3::Exception, "cannot use a closed statement"
      end
      handle
    end

    # REQUIRE_LIVE_DB, then REQUIRE_OPEN_STMT.
    def live_stmt
      database = @__sqlite3_database__
      if database&.instance_variable_get(:@__sqlite3_discarded__)
        raise SQLite3::Exception, "cannot use a statement associated with a discarded database"
      end
      open_stmt
    end
  end
end
