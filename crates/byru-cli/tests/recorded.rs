//! Scripts that must print what ruby 4.0 prints with `-W0`, which is the
//! `.out` beside each in `fixtures/recorded/`: what activesupport's own test
//! suite met last in the engine and the core library (#130), and what a default
//! Rails app met (#131).

use std::path::Path;
use std::process::Command;

fn prints_what_ruby_does(name: &str) {
    prints_what_ruby_does_with(name, &[]);
}

/// The same with every body compiled the first time it runs.
fn prints_what_ruby_does_compiled(name: &str) {
    prints_what_ruby_does_with(name, &[("BYRU_JIT", "force")]);
}

fn prints_what_ruby_does_with(name: &str, environment: &[(&str, &str)]) {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/recorded");
    // From the script's own directory: `warn` prints the path it was given.
    let output = Command::new(env!("CARGO_BIN_EXE_byru"))
        .current_dir(&fixtures)
        .arg("run")
        .arg(format!("{name}.rb"))
        .env("LANG", "C.UTF-8")
        // The offset the `.out` files were recorded at, as a POSIX rule, which
        // needs no zone file.
        .env("TZ", "EST5")
        .env_remove("BYRU_JIT")
        .envs(environment.iter().copied())
        .output()
        .expect("byru runs");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(output.status.success(), "{name}.rb failed: {stderr}");
    let expected = std::fs::read(fixtures.join(format!("{name}.out"))).expect("the .out reads");
    let expected = String::from_utf8_lossy(&expected);
    let actual = String::from_utf8_lossy(&output.stdout);
    let differing: Vec<String> = expected
        .lines()
        .zip(actual.lines())
        .enumerate()
        .filter(|(_, (ruby, ours))| ruby != ours)
        .take(20)
        .map(|(at, (ruby, ours))| format!("line {}:\n  ruby: {ruby}\n  byru: {ours}", at + 1))
        .collect();
    assert!(differing.is_empty(), "{name}.rb:\n{}", differing.join("\n"));
    assert_eq!(
        expected.lines().count(),
        actual.lines().count(),
        "{name}.rb: {stderr}"
    );
}

/// A block that takes one Array apart over its parameters: what each parameter
/// list binds, by every way into a block, and what a program can see of it.
#[test]
fn a_block_takes_one_array_apart_over_its_parameters() {
    prints_what_ruby_does("block_spread");
    prints_what_ruby_does_compiled("block_spread");
}

/// The same while every allocation collects.
#[test]
fn a_block_holds_what_it_took_from_an_array() {
    prints_what_ruby_does("block_spread_gc");
    prints_what_ruby_does_compiled("block_spread_gc");
}

/// The same while another thread changes the Array, and in Ractors and fibers.
#[test]
fn a_block_takes_an_array_apart_beside_other_threads() {
    prints_what_ruby_does("block_spread_threads");
    prints_what_ruby_does_compiled("block_spread_threads");
}

/// A Range of Integers is counted, not walked by `succ`: what its methods
/// answer over Integers of any size and every other kind of end, how a walk
/// ends, and which methods of a program's own are asked.
#[test]
fn a_range_of_integers_is_counted() {
    for name in ["range_integers", "range_integers_heard"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// The same while every allocation collects, and in Ractors.
#[test]
fn a_range_of_integers_is_counted_under_gc_and_in_ractors() {
    for name in ["range_integers_gc", "range_integers_ractor"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// `min`, `max` and `minmax` with a count, a block or a key: the answers, which
/// of equal elements wins, every comparison in its order, and a program's own
/// `<=>` on the core classes.
#[test]
fn an_extreme_is_found_in_one_walk() {
    for name in ["extremes", "extremes_heard"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// The same while every allocation collects, and in Ractors.
#[test]
fn an_extreme_is_found_under_gc_and_in_ractors() {
    for name in ["extremes_gc", "extremes_ractor"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// `sort`, `sort_by`, `min`, `max`, `minmax` and `<=>` of numbers, Strings,
/// Symbols and Arrays of them, which the VM orders itself: the answers, which of
/// equal elements they are, what cannot be compared, and a program's own `<=>`.
#[test]
fn a_known_order_is_the_one_ruby_has() {
    for name in ["known_order", "known_order_heard", "known_order_refined"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// The same while every allocation collects, and in Ractors.
#[test]
fn a_known_order_holds_under_gc_and_in_ractors() {
    for name in ["known_order_gc", "known_order_ractor"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// `sum`, `inject` and `reduce` of numbers, which the VM adds up itself: every
/// answer to the last bit, what cannot be added, and what a program hears of
/// its own `+`, `coerce`, `each` and blocks.
#[test]
fn numbers_add_up_to_what_ruby_has() {
    for name in ["number_sums", "number_sums_heard"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// The same with the operators and `Array#each` replaced, and refined.
#[test]
fn numbers_add_up_under_a_programs_own_operators() {
    for name in [
        "number_sums_replaced",
        "number_sums_each",
        "number_sums_refined",
    ] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// The same while every allocation collects, and in Ractors.
#[test]
fn numbers_add_up_under_gc_and_in_ractors() {
    for name in ["number_sums_gc", "number_sums_ractor"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// In a string `eval`, the names a block's parameter list declares are the
/// block's own, and any other assignment is still the caller's variable.
#[test]
fn a_block_in_an_eval_keeps_its_own_variables() {
    for name in ["eval_block_locals", "eval_block_locals_ractor"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// A Fiber whose block cannot be given its arguments raises where it was
/// resumed or transferred to, and is over; a fiber, a thread and a Ractor go on.
#[test]
fn a_fiber_that_cannot_start_raises_in_its_resumer() {
    for name in [
        "fiber_start_errors",
        "fiber_start_errors_ractor",
        "fiber_start_errors_threads",
    ] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// The keywords a Fiber or a Thread is started with reach its block as
/// keywords, by every way of starting one and for every parameter list.
#[test]
fn a_fiber_and_a_thread_start_with_their_keywords() {
    prints_what_ruby_does("start_keywords");
    prints_what_ruby_does_compiled("start_keywords");
}

/// The same while every allocation collects.
#[test]
fn a_start_holds_its_arguments() {
    prints_what_ruby_does("start_keywords_gc");
    prints_what_ruby_does_compiled("start_keywords_gc");
}

/// `&:name` and `Symbol#to_proc`: what they call through every way into a
/// block, and what a program can see of the `Proc`.
#[test]
fn a_symbol_as_a_block_makes_the_call_it_names() {
    prints_what_ruby_does("symbol_to_proc");
    prints_what_ruby_does_compiled("symbol_to_proc");
}

/// The same at one place while the method, its visibility, the receivers, the
/// refinements and `Symbol#to_proc` itself change.
#[test]
fn a_symbol_as_a_block_follows_what_changes() {
    prints_what_ruby_does("symbol_to_proc_changes");
    prints_what_ruby_does_compiled("symbol_to_proc_changes");
}

/// Finalizers run while the program has `Array`'s own methods redefined.
#[test]
fn a_finalizer_asks_no_redefined_method() {
    prints_what_ruby_does("finalizer_overrides");
    prints_what_ruby_does_compiled("finalizer_overrides");
}

/// The same with a collection at every allocation.
#[test]
fn a_symbol_as_a_block_survives_gc_stress() {
    prints_what_ruby_does("symbol_to_proc_gc");
    prints_what_ruby_does_compiled("symbol_to_proc_gc");
}

/// A block with several parameters given one object: which lists spread it, and
/// what the object is asked, through every way into a block.
#[test]
fn a_block_spreads_what_answers_to_ary() {
    prints_what_ruby_does("block_to_ary");
    prints_what_ruby_does_compiled("block_to_ary");
}

/// And a `to_ary` that raises, throws, switches fibers or redefines things.
#[test]
fn a_block_asks_to_ary_before_it_starts() {
    prints_what_ruby_does("block_to_ary_control");
    prints_what_ruby_does_compiled("block_to_ary_control");
}

/// With a collection at every allocation while it does.
#[test]
fn a_block_keeps_what_to_ary_answers() {
    prints_what_ruby_does("block_to_ary_gc");
    prints_what_ruby_does_compiled("block_to_ary_gc");
}

#[test]
fn a_block_asks_to_ary_in_a_ractor() {
    prints_what_ruby_does("block_to_ary_ractor");
    prints_what_ruby_does_compiled("block_to_ary_ractor");
}

/// Statements, nested groups, bracketed parameters and `for` (#131): how many
/// values, the order of what runs, every kind of target, `to_ary`, and an
/// Array its own setter changes.
#[test]
fn a_multiple_assignment_does_what_ruby_does() {
    prints_what_ruby_does("multiple_assignment");
    prints_what_ruby_does_compiled("multiple_assignment");
}

/// It calls no method of `Array`, so redefining them changes nothing.
#[test]
fn a_multiple_assignment_calls_no_method_of_array() {
    prints_what_ruby_does("multiple_assignment_redefined");
    prints_what_ruby_does_compiled("multiple_assignment_redefined");
}

/// With a collection at every allocation while it does.
#[test]
fn a_multiple_assignment_keeps_its_values() {
    prints_what_ruby_does("multiple_assignment_gc");
    prints_what_ruby_does_compiled("multiple_assignment_gc");
}

/// `$~` and what is read off it, in methods, blocks, closures, `eval` strings
/// and bindings, with other methods matching in between.
#[test]
fn the_last_match_is_the_methods_own() {
    prints_what_ruby_does("last_match_scopes");
}

#[test]
fn a_method_that_calls_itself_keeps_its_match() {
    prints_what_ruby_does("last_match_recursion");
}

#[test]
fn the_last_match_through_aliases_threads_and_fibers() {
    prints_what_ruby_does("last_match_aliases");
}

#[test]
fn a_ractor_has_a_last_match_of_its_own() {
    prints_what_ruby_does("last_match_ractor");
}

#[test]
fn constants_are_found_through_what_object_includes() {
    prints_what_ruby_does("constants");
}

#[test]
fn bytesplice_and_append_as_bytes_answer_as_ruby_does() {
    prints_what_ruby_does("bytesplice");
}

#[test]
fn dates_and_times_keep_less_than_a_nanosecond() {
    prints_what_ruby_does("datetime_exact");
}

#[test]
fn warn_is_the_engines_own_beside_rubygems() {
    prints_what_ruby_does("warn");
}

#[test]
fn parameters_have_the_names_ruby_gives_them() {
    prints_what_ruby_does("parameters");
}

/// The default visibility a method defined by name takes, and what sets it, by
/// every route and from every kind of caller (#131).
#[test]
fn a_method_defined_by_name_takes_its_callers_default_visibility() {
    prints_what_ruby_does("default_visibility");
    prints_what_ruby_does_compiled("default_visibility");
}

/// `super` with nothing above it, from every kind of method (#131).
#[test]
fn super_with_nothing_above_it_calls_method_missing() {
    prints_what_ruby_does("super_method_missing");
    prints_what_ruby_does_compiled("super_method_missing");
}

/// `super` from a module an object's ancestors have more than once, which is
/// what `Object` and its subclasses including one module makes (#131).
#[test]
fn super_from_a_module_met_twice_goes_on_from_each_place() {
    prints_what_ruby_does("super_module_twice");
    prints_what_ruby_does_compiled("super_module_twice");
}

/// A constant whose autoload raised is an autoload still (#131).
#[test]
fn an_autoload_that_raises_leaves_the_constant_an_autoload() {
    prints_what_ruby_does("autoload_raise");
    prints_what_ruby_does_compiled("autoload_raise");
}

/// What an autoload is while its file is loaded, loading or neither, however
/// each was named, with `$LOAD_PATH` changed in between (#131).
#[test]
fn an_autoload_asks_whether_its_file_is_loaded_when_it_is_read() {
    prints_what_ruby_does("autoload_provided");
    prints_what_ruby_does_compiled("autoload_provided");
}

/// The same with `$LOADED_FEATURES` edited, files that are missing or raise,
/// several constants on one file, a program's own `require`, and from other
/// threads and a Ractor (#131).
#[test]
fn an_autoload_follows_what_changes_after_it_is_registered() {
    prints_what_ruby_does("autoload_changes");
    prints_what_ruby_does_compiled("autoload_changes");
}

/// A thread waiting for another's load of an autoload's file never holds that
/// load up, whoever registered the autoload and when, and whether or not the
/// load raises (#131).
#[test]
fn a_thread_waiting_for_an_autoload_does_not_hold_up_its_load() {
    prints_what_ruby_does("autoload_waiting");
    prints_what_ruby_does_compiled("autoload_waiting");
}

/// A constant another thread is still autoloading, read by a nested name:
/// `const_get("A::B")` waits for the load at each segment, as `A::B` does, and
/// `const_defined?("A::B")` neither waits nor loads (#131).
#[test]
fn a_nested_name_waits_for_an_autoload_in_another_thread() {
    prints_what_ruby_does("autoload_nested");
    prints_what_ruby_does_compiled("autoload_nested");
}

/// An autoload whose `require` is the program's own, and defines the constant
/// without loading a file, is waited for until that `require` returns (#131).
#[test]
fn an_autoload_is_loading_until_the_programs_own_require_returns() {
    prints_what_ruby_does("autoload_program_require");
    prints_what_ruby_does_compiled("autoload_program_require");
}

/// The same for a namespace Zeitwerk makes of a directory (#131).
#[test]
fn a_namespace_zeitwerk_makes_of_a_directory_is_waited_for() {
    prints_what_ruby_does("autoload_namespace");
    prints_what_ruby_does_compiled("autoload_namespace");
}

/// A file required while an autoload's file of the same base name loads is a
/// plain `require` yet (#131).
#[test]
fn a_file_named_like_the_autoload_under_way_is_required_plainly() {
    prints_what_ruby_does("autoload_same_name");
    prints_what_ruby_does_compiled("autoload_same_name");
}

/// `format` and `String#%` over what the engine writes in one pass and the
/// forms on every side of that (#131).
#[test]
fn format_answers_as_ruby_does() {
    prints_what_ruby_does("format_plain");
}

/// A width, a precision and an argument number past a C int, which are refused
/// before anything is allocated for them (#131).
#[test]
fn a_format_refuses_a_width_too_big() {
    prints_what_ruby_does("format_width");
}

/// The widths `Time#strftime` and `Date#strftime` copy, refuse and pad to, and
/// the first one refused (#131).
#[test]
fn strftime_answers_a_width_too_big_as_ruby_does() {
    prints_what_ruby_does("strftime_width");
}

/// `File.dirname`, `absolute_path`, `expand_path` and `path` over every small
/// path there is, and `require_relative` over what it is given (#131).
#[test]
fn paths_answer_as_ruby_does() {
    prints_what_ruby_does("paths_plain");
}

/// The same in a working directory whose name is not UTF-8, which macOS
/// refuses to make.
#[cfg(target_os = "linux")]
#[test]
fn paths_in_a_directory_that_is_not_utf_8_answer_as_ruby_does() {
    prints_what_ruby_does("paths_directory");
}

/// `sub` and `gsub` where nothing matches, and `$~` after (#131).
#[test]
fn a_substitution_without_a_match_answers_as_ruby_does() {
    prints_what_ruby_does("sub_no_match");
}

/// Which stored key a Hash finds for every kind of key, and what of the
/// program's it calls to find out (#131).
#[test]
fn hash_keys_are_found_as_ruby_finds_them() {
    prints_what_ruby_does("hash_keys");
    prints_what_ruby_does_compiled("hash_keys");
}

/// What a Hash or a Set refuses while it is being iterated, which methods
/// iterate, and that every way out of an iteration ends it (#131).
#[test]
fn an_iterated_hash_takes_no_new_key() {
    prints_what_ruby_does("hash_iteration");
    prints_what_ruby_does_compiled("hash_iteration");
}

/// `index`, `include?`, `split`, `sub` and the rest of a String's calls that
/// answer where they stand, the ones beside them that do not, and `$~` after
/// each (#131).
#[test]
fn string_calls_answer_as_ruby_does() {
    prints_what_ruby_does("string_calls");
    prints_what_ruby_does_compiled("string_calls");
}

/// The same of `strip`, `chars`, `dump`, `force_encoding` and a `gsub` of empty
/// matches, in every kind of encoding, broken Strings among them, and with
/// methods they might ask replaced by the program (#131).
#[test]
fn more_string_calls_answer_as_ruby_does() {
    prints_what_ruby_does("string_calls_more");
    prints_what_ruby_does_compiled("string_calls_more");
}

/// Those collecting at every allocation, over Strings nothing but the call
/// holds; and what their errors, a deep stack, a `Ractor` and threads see.
#[test]
fn more_string_calls_keep_what_they_hold() {
    prints_what_ruby_does("string_calls_more_gc");
    prints_what_ruby_does_compiled("string_calls_more_gc");
}

/// Every way to make a regexp of other regexps and Strings: the encoding it
/// takes, and the mixes that are refused (#131).
#[test]
fn a_regexp_takes_the_encoding_of_its_parts() {
    prints_what_ruby_does("regexp_compose");
    prints_what_ruby_does_compiled("regexp_compose");
}

/// The same for escapes, comments and parts in eight encodings.
#[test]
fn a_part_of_a_regexp_is_read_alone() {
    prints_what_ruby_does("regexp_parts");
    prints_what_ruby_does_compiled("regexp_parts");
}

/// `ErrorHighlight` before a program, where CRuby finds no spot either (#131).
#[test]
fn error_highlight_is_there_before_a_program() {
    prints_what_ruby_does("error_highlight");
    prints_what_ruby_does_compiled("error_highlight");
}

/// Which file a `require` finds: by its name, the load path and
/// `$LOADED_FEATURES` as the program changes them, and what is on disk by then.
/// Every part with a load path of absolute Strings and with an entry that is
/// not one.
#[test]
fn a_require_finds_the_file_ruby_does() {
    prints_what_ruby_does("require_search");
    prints_what_ruby_does_compiled("require_search");
}

/// What a program can see of the steps a load takes beside running the file:
/// what `$LOADED_FEATURES` lists and when, a load that does not finish, one
/// thread waiting for another, an autoload around it, and what `load`,
/// `require_relative` and a `require` of the program's own answer.
#[test]
fn a_load_is_recorded_as_ruby_records_it() {
    prints_what_ruby_does("load_bookkeeping");
    prints_what_ruby_does_compiled("load_bookkeeping");
}

/// `Module#===` where it is called, in a `case`, an `in` and a `rescue`, for
/// every kind of module and object, and with a `===` of the program's own by
/// each way there is to give one, before and after each site has run (#131).
#[test]
fn a_module_matches_what_ruby_says() {
    prints_what_ruby_does("module_case_eq");
    prints_what_ruby_does_compiled("module_case_eq");
}

/// The same collecting at every allocation, over objects and classes nothing
/// else holds.
#[test]
fn a_module_match_keeps_what_it_holds() {
    prints_what_ruby_does("module_case_eq_gc");
    prints_what_ruby_does_compiled("module_case_eq_gc");
}

/// `Hash#[]=` and the look-ups beside it for every kind of key, at a call that
/// runs once and at one that runs again, with a program's own methods in the
/// way.
#[test]
fn hash_store() {
    prints_what_ruby_does("hash_store");
    prints_what_ruby_does_compiled("hash_store");
}

/// The same with a collection at every allocation.
#[test]
fn hash_store_gc() {
    prints_what_ruby_does("hash_store_gc");
    prints_what_ruby_does_compiled("hash_store_gc");
}

/// Copying, merging, comparing and filtering a Hash: what each keeps and what
/// it asks of a key, a block that changes the Hash meanwhile, more pairs than
/// one pass takes, and a program's own methods in the way (#131).
#[test]
fn hash_copies() {
    prints_what_ruby_does("hash_copies");
    prints_what_ruby_does_compiled("hash_copies");
}

/// The same with a collection at every allocation.
#[test]
fn hash_copies_gc() {
    prints_what_ruby_does("hash_copies_gc");
    prints_what_ruby_does_compiled("hash_copies_gc");
}

/// Pairs taken out of a Hash and stored again: alone, as a queue and a cache,
/// while it is iterated, and by its keys' own `hash` and `eql?`; the Arrays it
/// hands its pairs out in; and a Hash frozen midway.
#[test]
fn hash_flat() {
    prints_what_ruby_does("hash_flat");
    prints_what_ruby_does_compiled("hash_flat");
}

/// The same while every allocation collects.
#[test]
fn hash_flat_gc() {
    prints_what_ruby_does("hash_flat_gc");
    prints_what_ruby_does_compiled("hash_flat_gc");
}

/// `allocate` of every kind of class, and of those that have no allocator.
#[test]
fn allocate() {
    prints_what_ruby_does("allocate");
    prints_what_ruby_does_compiled("allocate");
}

/// `new` of every kind of class, however it is called, and after `initialize`,
/// `new` or an ancestor changes under a call site that has run (#131).
#[test]
fn class_new() {
    prints_what_ruby_does("class_new");
    prints_what_ruby_does_compiled("class_new");
}

/// `new` and `raise` of exception classes, and with `Exception` changed (#131).
#[test]
fn exception_new() {
    prints_what_ruby_does("exception_new");
    prints_what_ruby_does_compiled("exception_new");
}

/// `new` of Struct classes, for every form of arguments (#131).
#[test]
fn struct_new() {
    prints_what_ruby_does("struct_new");
    prints_what_ruby_does_compiled("struct_new");
}

/// `instance_of?` for every kind of object and module, and with a program's
/// own method in the way.
#[test]
fn instance_of() {
    prints_what_ruby_does("instance_of");
    prints_what_ruby_does_compiled("instance_of");
}

/// `is_a?` and `kind_of?` for every kind of object and module, and with a
/// method of the program's own by each way there is to give one, before and
/// after each site has run (#131).
#[test]
fn a_kind_is_what_ruby_says() {
    prints_what_ruby_does("is_a");
    prints_what_ruby_does_compiled("is_a");
}

/// The lists of a class's and an object's methods, whatever hides, moves or
/// narrows a method (#131).
#[test]
fn methods_are_listed_as_ruby_lists_them() {
    prints_what_ruby_does("method_lists");
    prints_what_ruby_does_compiled("method_lists");
}

/// Both, collecting at every allocation.
#[test]
fn a_list_and_a_kind_keep_what_they_hold() {
    prints_what_ruby_does("method_lists_gc");
    prints_what_ruby_does_compiled("method_lists_gc");
}

/// `include?`, `join`, `flatten`, `|` and `uniq!`, which answer where they
/// stand for plain elements, for every kind of element there is; and a walk
/// whose block changes the Array, leaves it or asks for its block (#131).
#[test]
fn array_calls_answer_as_ruby_does() {
    prints_what_ruby_does("array_calls");
    prints_what_ruby_does_compiled("array_calls");
}

/// The same methods collecting at every allocation, over elements nothing but
/// the Array holds.
#[test]
fn array_calls_keep_what_they_hold() {
    prints_what_ruby_does("array_calls_gc");
    prints_what_ruby_does_compiled("array_calls_gc");
}

/// Which methods of the program's own they ask, each replaced between two
/// calls from one site.
#[test]
fn array_calls_ask_the_methods_ruby_asks() {
    prints_what_ruby_does("array_calls_redefined");
    prints_what_ruby_does_compiled("array_calls_redefined");
}

/// A String read as a Float: which digits count, how they round, what is
/// refused and what is warned about.
#[test]
fn a_string_reads_as_a_float() {
    prints_what_ruby_does("string_to_float");
    prints_what_ruby_does_compiled("string_to_float");
}

/// `File.fnmatch` with every flag, over patterns and names in several
/// encodings and with broken bytes, with many `*`, and beside a program's own
/// String methods.
#[test]
fn a_name_matches_a_pattern_as_in_ruby() {
    prints_what_ruby_does("fnmatch");
    prints_what_ruby_does_compiled("fnmatch");
}

/// `Dir.glob` over a small tree: every shape of pattern, flag and `base:`, in
/// what order, with links that lead back, and a block that changes the
/// directory.
#[test]
fn a_glob_finds_what_ruby_does() {
    prints_what_ruby_does("dir_glob");
    prints_what_ruby_does_compiled("dir_glob");
}

/// Over names that are not ASCII or not characters, and a directory that
/// cannot be read. Only where a file may have any bytes for a name.
#[cfg(target_os = "linux")]
#[test]
fn a_glob_reads_names_as_ruby_does() {
    prints_what_ruby_does("dir_glob_names");
    prints_what_ruby_does_compiled("dir_glob_names");
}

/// With a collection at every allocation, from threads and from a `Ractor`.
#[test]
fn a_glob_keeps_what_it_holds() {
    prints_what_ruby_does("dir_glob_gc");
    prints_what_ruby_does_compiled("dir_glob_gc");
}

/// A String read as an Integer: bases, prefixes, underscores, what ends a
/// number, what is refused and with which message.
#[test]
fn a_string_reads_as_an_integer() {
    prints_what_ruby_does("string_to_integer");
    prints_what_ruby_does_compiled("string_to_integer");
}

/// What each method of `Enumerable`, `Enumerator` and `Enumerator::Lazy` passes
/// to each kind of block for each way `each` can yield, what `each` gets back,
/// and what the method answers.
#[test]
fn enumerable_passes_elements_as_ruby_does() {
    prints_what_ruby_does("enumerable_elements");
}

#[test]
fn enumerable_passes_elements_as_ruby_does_compiled() {
    prints_what_ruby_does_compiled("enumerable_elements");
}

/// The same by the ways an `each` can call its block, with blocks that leave,
/// Arrays a program keeps and changes, threads, a `Ractor`, and a collection at
/// every allocation.
#[test]
fn enumerable_reaches_a_block_as_ruby_does() {
    prints_what_ruby_does("enumerable_ways");
}

#[test]
fn enumerable_reaches_a_block_as_ruby_does_compiled() {
    prints_what_ruby_does_compiled("enumerable_ways");
}

/// Source and patterns nested as deeply as CRuby takes them, and deeper, in a
/// thread, a fiber and a Ractor as on the main thread. Run off the end of a
/// stack, each of these would end the process instead.
#[test]
fn deeply_nested_source_runs_or_raises() {
    prints_what_ruby_does("nested_source");
}

#[test]
fn deeply_nested_source_runs_or_raises_compiled() {
    prints_what_ruby_does_compiled("nested_source");
}

/// The same through `require`, `load` and each `eval`, and nothing is kept of
/// one that failed.
#[test]
fn every_way_in_refuses_source_nested_too_deeply() {
    prints_what_ruby_does("nested_source_entries");
}

/// A file or a `-e` that is too deep for the compiler ends the run as an
/// exception nothing rescued does, and `-c` does not compile.
#[test]
fn a_program_nested_too_deeply_ends_with_an_error() {
    let run = |arguments: &[&str]| {
        let output = Command::new(env!("CARGO_BIN_EXE_byru"))
            .current_dir(env!("CARGO_TARGET_TMPDIR"))
            .args(arguments)
            .output()
            .expect("byru runs");
        (
            output.status.code(),
            String::from_utf8_lossy(&output.stdout).into_owned(),
            String::from_utf8_lossy(&output.stderr).into_owned(),
        )
    };
    let chain = format!("1{}", ".to_i".repeat(210_000));
    let path = Path::new(env!("CARGO_TARGET_TMPDIR")).join("nested_chain.rb");
    std::fs::write(&path, &chain).expect("the file is written");
    let (status, _, errors) = run(&["nested_chain.rb"]);
    assert_eq!(status, Some(1), "{errors}");
    let expected = "nested_chain.rb: stack level too deep (SystemStackError)\n";
    assert_eq!(errors, expected);
    let (status, output, _) = run(&["-c", "nested_chain.rb"]);
    assert_eq!((status, &*output), (Some(0), "Syntax OK\n"));

    let brackets = format!("{}{}", "[".repeat(10_100), "]".repeat(10_100));
    let (status, _, errors) = run(&["-e", &brackets]);
    assert_eq!(status, Some(1));
    assert!(errors.contains("nesting too deep"), "{errors}");
}

/// Strings by what sorting them looks at: what they begin with alike, where
/// they end, and the encodings of those whose bytes are equal.
#[test]
fn strings_sort_by_their_bytes() {
    prints_what_ruby_does("known_order_texts");
    prints_what_ruby_does_compiled("known_order_texts");
}

/// A long sort met by a raise, a signal, a `Timeout` and a kill while it runs,
/// and what is left of it and of its Array.
#[cfg(unix)]
#[test]
fn a_long_sort_is_interrupted() {
    prints_what_ruby_does("interrupted_sorts");
}

#[cfg(unix)]
#[test]
fn a_long_sort_is_interrupted_compiled() {
    prints_what_ruby_does_compiled("interrupted_sorts");
}

/// `Array#pack`, `String#unpack` and `#unpack1`: every directive, what each
/// refuses and in what order, and a program's own conversions changing the
/// Array, the buffer and the format while they run.
#[test]
fn packing_gives_what_ruby_gives() {
    for name in ["pack_values", "unpack_values", "pack_errors", "pack_heard"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// The same while every allocation collects, and in Ractors.
#[test]
fn packing_holds_under_gc_and_in_ractors() {
    for name in ["pack_gc", "pack_ractor"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// `Random.urandom`: what it answers for each size and refuses for each
/// argument, and what is true of any bytes it gives.
#[test]
fn random_bytes_come_from_the_system() {
    for name in ["urandom", "urandom_gc"] {
        prints_what_ruby_does(name);
        prints_what_ruby_does_compiled(name);
    }
}

/// No two of them the same in threads, forked children and Ractors.
#[test]
fn random_bytes_differ_apart() {
    prints_what_ruby_does("urandom_apart");
    prints_what_ruby_does_compiled("urandom_apart");
}

/// A long request met by a raise, a signal, a `Timeout` and a kill.
#[test]
fn a_long_request_for_random_bytes_is_interrupted() {
    prints_what_ruby_does("urandom_interrupted");
    prints_what_ruby_does_compiled("urandom_interrupted");
}
