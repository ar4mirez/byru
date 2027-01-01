//! [`Ast`] to a program, and the backtracking machine that runs it.
//!
//! Backtracking rather than a Thompson NFA because Ruby's dialect has
//! backreferences and lookaround, neither of which a finite automaton can
//! express. The machine is iterative over an explicit stack, lookaround, atomic
//! and absent groups included ([`Sub`]). Their nesting is a property of the
//! pattern until a recursive call runs back into one, and then it follows the
//! subject: `/(?<p>\((?>[^()]|\g<p>)*\))/` nests once per parenthesis, as deep
//! as the subject does, and none of it is on the native stack.
//!
//! A match that has taken many steps for its subject starts to remember where
//! it has already failed ([`Memo`]), as Onigmo's match cache does, which makes
//! `/(a+)+b/` against a long run of `a`s linear rather than exponential. The
//! patterns it cannot do that for, those with a backreference, a call, a
//! condition or an absent group, stay as slow as they are in Ruby, and
//! [`Limits`] is what stops them.

use crate::fold::{self, Piece};
use crate::grapheme::grapheme_end;
use crate::parse::{Anchor, Ast, Class, ClassItem, Perl, Posix};
use crate::{Charset, Encoding, Error};
use std::collections::HashMap;
use std::rc::Rc;
use std::time::Instant;

#[derive(Debug, Clone)]
enum Inst {
    Char {
        ch: char,
        icase: bool,
    },
    Class(u32),
    Any {
        nl: bool,
    },
    /// Try `prefer` first; on failure resume at `alt`.
    Split {
        prefer: usize,
        alt: usize,
        /// Its place in a [`Memo`], numbered once the program is laid out.
        point: u32,
    },
    Jump(usize),
    Save(usize),
    Anchor(Anchor),
    Backref {
        group: usize,
        icase: bool,
    },
    /// `(?(n)...)`: carry on if group `group` has matched, else go to `no`.
    IfMatched {
        group: usize,
        no: usize,
    },
    /// `\K`: the match now starts here.
    Keep,
    /// Run the sub-program at `start` without consuming input.
    Look {
        behind: Option<Behind>,
        negate: bool,
        start: u32,
        /// Where a [`Memo`] keeps that the body fails here, and after it, for
        /// a body with no capture in it, that it matches.
        point: u32,
        captures: bool,
    },
    /// Step back this many characters, or fail when there are not as many:
    /// a look-behind whose body, which follows, is always that wide, and so
    /// ends where the look-behind sits. Onigmo's `OP_LOOK_BEHIND`.
    StepBack(usize),
    /// Run the sub-program at `start`, keep its first match, discard its
    /// alternatives. `(?>...)` and every possessive quantifier.
    Atomic {
        start: usize,
        point: u32,
    },
    /// Record the state at the top of a loop iteration: position, captures,
    /// and how deep the backtrack stack was.
    Mark(usize),
    /// Onigmo's empty check, at the bottom of a loop iteration.
    ///
    /// An iteration that consumed nothing may still go round again, so long as
    /// it *changed a capture* — that is what lets `/(a|\2b|())*/` cross the
    /// empty iteration in the middle of `"aaabbb"` and carry on matching. When
    /// nothing moved and nothing changed, the loop stops and the match carries
    /// on after it, which is why `/(?:|a)*/` matches `""` against `"aaa"`. The
    /// body's other alternatives are still there to come back to:
    /// `/\A(?:|a)*b/` matches `"aab"`. Measured in `empty_checks_spec.rb`.
    Progress {
        slot: usize,
        exit: usize,
        /// Whether anything in the loop captures.
        captures: bool,
    },
    /// Start the count of a loop that counts, in a mark of its own, whose `sp`
    /// is the count.
    Count(usize),
    /// The top of a loop that counts: round again, on to `exit`, or a choice
    /// of the two, by how many times it has been round.
    Times {
        slot: u32,
        min: u32,
        /// `u32::MAX` for no end.
        max: u32,
        greedy: bool,
        exit: u32,
    },
    /// The bottom of one: once more round, and back to `head`.
    Again {
        slot: usize,
        head: usize,
    },
    /// End of a sub-program.
    Accept,
    Match,
    /// `\g<n>`, and the place a called group is written: run the group's
    /// subroutine at `target` and come back. Onigmo compiles a group any call
    /// names this way at its definition too, which is what puts its capture a
    /// call level down — `/(?<a>.)\g<a>\k<a+0>/` matches nothing, measured.
    Call {
        target: usize,
    },
    /// The end of a called group's subroutine.
    Return,
    /// The close of a called group. Its start is the one opened at the same
    /// depth of this group's own recursion, not the last one written, so
    /// `/\A(?<a>x\g<a>?y)\z/` captures all of `"xxxyyy"`: Onigmo's
    /// `MEMORY_END_PUSH_REC`.
    SaveRec(usize),
    /// `\k<name+n>`: the capture group `group` last took `level` calls away
    /// from here, `-1` being the caller's and `+1` a call that returned.
    LevelBackref {
        group: usize,
        icase: bool,
        level: isize,
    },
    /// Never matches: a level backreference in a pattern with no calls, which
    /// has no level but its own.
    Fail,
    /// `(?~absent)`, with the absent pattern at `start`: as long a stretch
    /// as does not hold a match of it, and shorter ones on backtracking.
    Absent {
        start: usize,
    },
    /// `\X`: one extended grapheme cluster, taken atomically.
    Grapheme,
    /// The subject, folded a character at a time, spells this folded text
    /// exactly: Onigmo's `EXACT*_IC`, for a string under `/i` whose folds are
    /// not one character to one (#788). Only a Unicode subject reaches it.
    Folded(Box<[char]>),
    /// Carry on in a UTF-8, UTF-16 or UTF-32 subject, and go to `otherwise` in
    /// any other. The folds past one character to one are Unicode's alone, so
    /// a string or a class that has them is compiled twice, and this picks the
    /// copy the subject's encoding reads.
    Unicode {
        otherwise: usize,
    },
    /// A greedy `x{min,max}` whose `x` is one character: as many as it can
    /// take, then one fewer at a time on backtracking, down to `min`. Onigmo's
    /// `OP_ANYCHAR_STAR` and its kin, which run a loop of one character
    /// without the loop's machinery — the `Split`, `Mark`, `Progress` and
    /// `Jump` a [`Compiler::star`] goes round per character, which were half
    /// the time the log line in `bench/regex_captures.rs` took, #243. One
    /// character always moves, so the empty check has nothing to stop.
    Run(Run),
}

/// What an [`Inst::Run`] runs.
#[derive(Debug, Clone)]
struct Run {
    one: One,
    min: u32,
    max: Option<u32>,
    /// Whether it is all of an atomic group, `x*+` or `(?>x*)`, and so gives
    /// nothing back.
    possessive: bool,
    /// Where a [`Memo`] keeps that no match goes through the run from here,
    /// and after it, that none goes on from here after the run.
    point: u32,
}

/// Where a look-behind's body is tried from.
///
/// The body is as wide as it is, so there is one place: this many characters
/// back, strings folded and none expanded, as Onigmo counts them. A body that
/// folds a string past one character to one is not as wide in a Unicode
/// subject as in others, and there Onigmo steps back exactly that far and runs
/// the body wherever it then ends: `/(?i)(?<=ß)x/`, whose body is the two
/// characters `ss`, misses `"ßx"` (#788). `None` for a body of no one width,
/// which is tried from every place back to the start.
#[derive(Debug, Clone, Copy)]
struct Behind {
    unicode: Option<u32>,
    other: Option<u32>,
}

/// What [`Inst::Run`] repeats: the instruction it was, matching one character.
#[derive(Debug, Clone, Copy)]
enum One {
    Char { ch: char, icase: bool },
    Class(u32),
    Any { nl: bool },
}

/// A class as a program holds it.
struct ClassInst {
    class: Class,
    /// The native stack a walk down it takes, nought when it nests too little
    /// to matter: a match runs on whatever stack its caller has left.
    stack: usize,
    /// The one character it folds as under `/i`, if any.
    only: Option<char>,
    /// Which ASCII characters it holds, bit `c` for `c`, when that is the
    /// same in every encoding: when nothing in it folds case, because every
    /// encoding reads a byte below `0x80` as that ASCII character and every
    /// class answers an ASCII character by Unicode's rules. The usual subject
    /// is mostly ASCII, and a lookup here is what the walk through the items
    /// and their shorthands cost per character — a quarter of the log line in
    /// `bench/regex_captures.rs`, #243.
    ascii: Option<u128>,
    /// Its characters as sorted ranges, to be searched rather than walked,
    /// when it is spelled with characters and ranges alone and folds no case.
    /// `unicode_normalize`'s classes hold hundreds.
    ranges: Option<Vec<(char, char)>>,
}

/// How many classes there are one inside another in `class`.
fn class_depth(class: &Class) -> usize {
    let is_nested = |item: &ClassItem| matches!(item, ClassItem::Nested(_));
    if class.intersect.is_empty() && !class.items.iter().any(is_nested) {
        return 1;
    }
    let nested = class.items.iter().filter_map(|item| match item {
        ClassItem::Nested(inner) => Some(&**inner),
        _ => None,
    });
    let depths = nested.chain(&class.intersect).map(class_depth);
    1 + depths.max().unwrap_or(0)
}

impl Drop for ClassInst {
    fn drop(&mut self) {
        if self.stack > 0 {
            let items = std::mem::take(&mut self.class.items);
            let intersect = std::mem::take(&mut self.class.intersect);
            crate::on_stack(self.stack, || drop((items, intersect)));
        }
    }
}

impl ClassInst {
    fn new(class: &Class) -> ClassInst {
        let depth = class_depth(class);
        let ascii = (!folds_case(class)).then(|| {
            (0u8..0x80)
                .filter(|&b| class_matches(class, char::from(b), Encoding::Utf8))
                .fold(0u128, |table, b| table | 1 << b)
        });
        ClassInst {
            class: class.clone(),
            stack: if depth > 16 { depth * crate::LEVEL } else { 0 },
            only: folds_as_literal(class),
            ascii,
            ranges: ascii.and_then(|_| char_set(class)),
        }
    }

    #[inline]
    fn holds(&self, c: char, enc: Encoding) -> bool {
        match self.ascii {
            Some(table) if c.is_ascii() => table >> u32::from(c) & 1 == 1,
            _ => match &self.ranges {
                Some(ranges) => {
                    let after = ranges.partition_point(|&(low, _)| low <= c);
                    after > 0 && c <= ranges[after - 1].1
                }
                None if self.stack > 0 => self.holds_deep(c, enc),
                None => class_holds(&self.class, self.only, c, enc),
            },
        }
    }

    /// [`Self::holds`] for a class nested deeply enough to need a stack.
    #[cold]
    #[inline(never)]
    fn holds_deep(&self, c: char, enc: Encoding) -> bool {
        crate::on_stack(self.stack, || class_holds(&self.class, self.only, c, enc))
    }
}

/// Whether anything in `class`, nested and intersected classes too, folds
/// case: under `/i` an ASCII character can match one past ASCII, `k` and
/// the Kelvin sign, in some encodings and not others.
fn folds_case(class: &Class) -> bool {
    class.icase
        || class.intersect.iter().any(folds_case)
        || class.items.iter().any(|item| match item {
            ClassItem::Nested(inner) => folds_case(inner),
            _ => false,
        })
}

/// A compiled pattern.
pub struct Program {
    insts: Vec<Inst>,
    classes: Vec<ClassInst>,
    pub groups: usize,
    marks: usize,
    /// Whether the run keeps a [`Event`] history: a pattern with a call does,
    /// for [`Inst::SaveRec`] and [`Inst::LevelBackref`] to read.
    history: bool,
    /// How many points a [`Memo`] of it has for each place in the subject, if
    /// it can have one.
    points: Option<usize>,
}

/// Where each capture landed, as byte offsets into the subject.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Match {
    pub caps: Vec<Option<(usize, usize)>>,
}

/// The instructions a pattern may take with its repeats written out in full,
/// which is the fastest to match: `(?:ab){3}` as `ababab`. One that takes more
/// is compiled again with its repeats as loops that count, which take no more
/// than the pattern is long. `(?:a{100}){100}{100}` is legal Ruby and would
/// otherwise turn into a program larger than the program that wrote it.
const MAX_PROGRAM: usize = 100_000;

/// The instructions a pattern may take at all.
const MAX_COUNTED: usize = 1 << 24;

/// The steps a match may take when its caller sets no limit of its own.
/// Backtracking is exponential on patterns built to make it so, and a caller
/// with nothing to stop one by is told so rather than left hanging.
const MAX_STEPS: u64 = 5_000_000;

/// What each byte of the subject adds to [`MAX_STEPS`]: a match that walks a
/// long subject once — `/x+tail\z/` over a few megabytes of request body —
/// takes a few steps a byte, which a fixed budget refused past a megabyte or
/// so, while backtracking built to blow up still runs out of a budget that
/// grows only with the subject's length.
const STEPS_PER_BYTE: u64 = 64;

/// How many steps run between two looks at the clock and at whether the caller
/// was asked to stop. A step is a few nanoseconds; a clock read is tens of
/// them.
const LOOK_EVERY: u64 = 1024;

/// The most a [`Memo`] takes, in bits: 32 MiB. A match that would need more,
/// a point for every choice in the pattern at every byte of the subject,
/// remembers nothing. Onigmo has no bound but memory.
const MEMO_BITS: usize = 32 << 23;

/// How many steps for each byte of the subject a match takes, at the least,
/// before it remembers. One that walks its subject takes a few, so it never
/// pays for a [`Memo`].
const MEMO_AFTER: usize = 8;

/// How many times as many steps it takes before it remembers everything.
const MEMO_ALL: u64 = 16;

pub fn compile(ast: &Ast, groups: usize) -> Result<Program, Error> {
    match compile_as(ast, groups, false)? {
        Some(program) => Ok(program),
        None => compile_as(ast, groups, true)?
            .ok_or_else(|| Error::Syntax("pattern is too large".into())),
    }
}

/// [`compile`], with repeats written out in full or `counted`: `None` when
/// that is too large.
fn compile_as(ast: &Ast, groups: usize, counted: bool) -> Result<Option<Program>, Error> {
    let mut bodies = HashMap::new();
    collect_called(ast, &mut bodies);
    let mut called: Vec<usize> = Vec::new();
    collect_calls(ast, &mut called);
    called.sort_unstable();
    called.dedup();
    let mut c = Compiler {
        bodies: bodies.clone(),
        insts: Vec::new(),
        classes: Vec::new(),
        marks: 0,
        called: called.clone(),
        calls: Vec::new(),
        history: !called.is_empty(),
        behind: 0,
        counted,
    };
    if called.contains(&0) {
        // `\g<0>` calls the whole pattern, so the whole pattern is a
        // subroutine too, and the program calls it once to begin.
        c.call(0);
    } else {
        c.emit(Inst::Save(0));
        if c.node(ast).is_err() {
            return Ok(None);
        }
        c.emit(Inst::Save(1));
    }
    c.emit(Inst::Match);
    let mut starts = HashMap::new();
    for &group in &called {
        starts.insert(group, c.here());
        c.emit(Inst::Save(group * 2));
        let body = match group {
            0 => ast,
            _ => bodies.get(&group).copied().unwrap_or(&Ast::Empty),
        };
        if c.node(body).is_err() {
            return Ok(None);
        }
        c.emit(Inst::SaveRec(group));
        c.emit(Inst::Return);
    }
    for (at, group) in std::mem::take(&mut c.calls) {
        c.insts[at] = Inst::Call {
            target: starts[&group],
        };
    }
    let points = number(&mut c.insts);
    Ok(Some(Program {
        insts: c.insts,
        classes: c.classes,
        groups,
        marks: c.marks,
        history: c.history,
        points,
    }))
}

/// Give every instruction a [`Memo`] has bits for its place in one, and answer
/// how many there are, or `None` for a program that cannot have one: what
/// follows a backreference, a call, a condition or an absent group is not
/// decided by the instruction and the place alone. Onigmo leaves out the same
/// ones.
///
/// It leaves out a capture inside a lookaround or an atomic group, and one of
/// those inside another, too, because its stack mixes their records with
/// those around them. A [`Sub`]'s are its own here, so these are kept.
fn number(insts: &mut [Inst]) -> Option<usize> {
    let mut points = 0;
    for inst in insts {
        let (point, bits) = match inst {
            Inst::Split { point, .. } | Inst::Atomic { point, .. } => (point, 1),
            Inst::Look { point, .. } | Inst::Run(Run { point, .. }) => (point, 2),
            Inst::Backref { .. }
            | Inst::LevelBackref { .. }
            | Inst::Call { .. }
            | Inst::IfMatched { .. }
            // Nor is what follows a loop that counts, by these two alone.
            | Inst::Times { .. }
            | Inst::Absent { .. } => return None,
            _ => continue,
        };
        *point = points;
        points += bits;
    }
    Some(points as usize)
}

/// The body of every capturing group, by index, for the ones a call needs.
fn collect_called<'a>(ast: &'a Ast, bodies: &mut HashMap<usize, &'a Ast>) {
    match ast {
        Ast::Group { index, body, .. } => {
            if let Some(index) = index {
                bodies.insert(*index, body);
            }
            collect_called(body, bodies);
        }
        Ast::Concat(parts) | Ast::Alt(parts) => {
            parts.iter().for_each(|part| collect_called(part, bodies));
        }
        Ast::Cond { yes, no, .. } => {
            collect_called(yes, bodies);
            collect_called(no, bodies);
        }
        Ast::Atomic(body)
        | Ast::Repeat { body, .. }
        | Ast::Look { body, .. }
        | Ast::Absent(body) => collect_called(body, bodies),
        _ => {}
    }
}

/// Every group a call names.
fn collect_calls(ast: &Ast, called: &mut Vec<usize>) {
    match ast {
        Ast::CallGroup(group) => called.push(*group),
        Ast::Concat(parts) | Ast::Alt(parts) => {
            parts.iter().for_each(|part| collect_calls(part, called));
        }
        Ast::Cond { yes, no, .. } => {
            collect_calls(yes, called);
            collect_calls(no, called);
        }
        Ast::Group { body, .. }
        | Ast::Atomic(body)
        | Ast::Repeat { body, .. }
        | Ast::Look { body, .. }
        | Ast::Absent(body) => collect_calls(body, called),
        _ => {}
    }
}

/// The characters of the string Onigmo makes from the start of `items`
/// under `/i`: a character, or a class of one, which Onigmo turns into a
/// string too, and the plain characters after it. A byte escape, `\x73`,
/// is a string of its own, and so is anything after one. Empty when
/// `items` does not start with a character Onigmo folds this way.
fn string_at(items: &[Ast]) -> Vec<char> {
    let mut text = Vec::new();
    match items.first() {
        Some(Ast::Literal {
            ch,
            icase: true,
            raw,
        }) => {
            text.push(*ch);
            if *raw {
                return text;
            }
        }
        Some(Ast::Class(class)) if class.icase => match folds_as_literal(class) {
            Some(only) => text.push(only),
            None => return text,
        },
        _ => return text,
    }
    for item in &items[1..] {
        match item {
            Ast::Literal {
                ch,
                icase: true,
                raw: false,
            } => text.push(*ch),
            _ => break,
        }
    }
    text
}

/// The characters of `ast` when it is one string Onigmo folds under `/i`,
/// seeing through `(?:...)`, which Onigmo does not keep as a node.
fn string_of(ast: &Ast) -> Option<Vec<char>> {
    match ast {
        Ast::Group {
            index: None,
            plain: true,
            body,
        } => string_of(body),
        Ast::Concat(items) => {
            let text = string_at(items);
            (!text.is_empty() && text.len() == items.len()).then_some(text)
        }
        other => {
            let text = string_at(std::slice::from_ref(other));
            (!text.is_empty()).then_some(text)
        }
    }
}

/// The folded strings a class also matches under `/i` in UTF-8, in the order
/// Onigmo's `i_apply_case_fold` adds them: one for each character that folds
/// to two or three and is in the class. A negated class adds none.
///
/// CRuby compiles a pattern of ASCII alone for US-ASCII when the subject is
/// ASCII too, and US-ASCII folds nothing past one character to one, so
/// `/(?i)\A[[:lower:]]\z/ =~ "ss"` is nil there; the VM reads that pair as
/// BINARY and gets the same answer. Compiled for UTF-8, it is 0.
fn longer_strings(class: &Class) -> Vec<Vec<char>> {
    if !class.icase || class.negated {
        return Vec::new();
    }
    let mut out: Vec<Vec<char>> = Vec::new();
    for (folded, source) in fold::multi_folds() {
        let text = folded.as_slice();
        if out.last().is_some_and(|last| last == text) {
            continue;
        }
        if class_matches(class, source, Encoding::Utf8) {
            out.push(text.to_vec());
        }
    }
    out
}

/// A look-behind body's length in characters as Onigmo counts it in UTF-8,
/// strings folded and none expanded, if it has one length; and whether
/// anything in it folds past one character to one.
fn behind_width(ast: &Ast) -> (Option<usize>, bool) {
    let string = |text: &[char]| {
        (
            Some(text.iter().map(|&c| fold::fold(c).as_slice().len()).sum()),
            !fold::one_to_one(text),
        )
    };
    let all = |parts: &mut dyn Iterator<Item = (Option<usize>, bool)>| {
        parts.fold((Some(0), false), |(sum, folds), (len, more)| {
            (sum.zip(len).map(|(a, b)| a + b), folds || more)
        })
    };
    match ast {
        Ast::Empty | Ast::Anchor(_) | Ast::Look { .. } | Ast::Keep => (Some(0), false),
        Ast::Any { .. } => (Some(1), false),
        Ast::Literal {
            ch, icase: true, ..
        } => string(&[*ch]),
        Ast::Literal { .. } => (Some(1), false),
        Ast::Class(class) => match folds_as_literal(class) {
            Some(only) if class.icase => string(&[only]),
            _ if longer_strings(class).is_empty() => (Some(1), false),
            _ => (None, true),
        },
        Ast::Group { body, .. } => behind_width(body),
        Ast::Concat(items) => {
            let mut parts = Vec::new();
            let mut at = 0;
            while at < items.len() {
                let run = string_at(&items[at..]);
                if run.len() > 1 {
                    parts.push(string(&run));
                    at += run.len();
                } else {
                    parts.push(behind_width(&items[at]));
                    at += 1;
                }
            }
            all(&mut parts.into_iter())
        }
        Ast::Alt(branches) => {
            let widths: Vec<_> = branches.iter().map(behind_width).collect();
            let folds = widths.iter().any(|(_, folds)| *folds);
            let first = widths.first().and_then(|(len, _)| *len);
            let same = widths.iter().all(|(len, _)| *len == first);
            (first.filter(|_| same), folds)
        }
        Ast::Repeat { body, min, max, .. } => {
            let (len, folds) = behind_width(body);
            let joined =
                *min > 1 && string_of(body).is_some_and(|text| !fold::one_to_one(&text.repeat(3)));
            let fixed = (Some(*min) == *max).then_some(*min as usize);
            (len.zip(fixed).map(|(len, n)| len * n), folds || joined)
        }
        _ => (None, false),
    }
}

/// A look-behind body's length in characters where every character of the
/// pattern is one of the subject's, if it has one length: in any encoding but
/// Unicode's, and in those for a body that folds nothing past one character to
/// one. `bodies` are the groups a call can name.
fn plain_width(ast: &Ast, bodies: &HashMap<usize, &Ast>) -> Option<usize> {
    match ast {
        Ast::Empty | Ast::Anchor(_) | Ast::Look { .. } | Ast::Keep => Some(0),
        Ast::Any { .. } | Ast::Literal { .. } | Ast::Class(_) => Some(1),
        Ast::Group { body, .. } | Ast::Atomic(body) => plain_width(body, bodies),
        // The parser refuses a group that must call itself, and one that may
        // is of no one length.
        Ast::CallGroup(group) if *group != 0 => {
            let mut called = Vec::new();
            let body = bodies.get(group)?;
            collect_calls(body, &mut called);
            called.is_empty().then(|| plain_width(body, bodies))?
        }
        Ast::Concat(items) => items.iter().map(|item| plain_width(item, bodies)).sum(),
        Ast::Alt(branches) => {
            let mut widths = branches.iter().map(|branch| plain_width(branch, bodies));
            let first = widths.next()??;
            widths.all(|width| width == Some(first)).then_some(first)
        }
        Ast::Repeat { body, min, max, .. } if Some(*min) == *max => {
            Some(plain_width(body, bodies)? * *min as usize)
        }
        _ => None,
    }
}

/// The branches of a look-behind body that is an alternation, seeing through
/// `(?:...)`, which Onigmo does not keep as a node.
fn branches_of(ast: &Ast) -> &[Ast] {
    match ast {
        Ast::Group {
            index: None,
            plain: true,
            body,
        } => branches_of(body),
        Ast::Alt(branches) => branches,
        other => std::slice::from_ref(other),
    }
}

/// Whether anything in `ast` captures, a group it calls included.
fn captures(ast: &Ast) -> bool {
    match ast {
        Ast::Group { index: Some(_), .. } | Ast::CallGroup(_) => true,
        Ast::Concat(parts) | Ast::Alt(parts) => parts.iter().any(captures),
        Ast::Cond { yes, no, .. } => captures(yes) || captures(no),
        Ast::Group { body, .. }
        | Ast::Atomic(body)
        | Ast::Repeat { body, .. }
        | Ast::Look { body, .. }
        | Ast::Absent(body) => captures(body),
        // `\K` writes where the match starts.
        Ast::Keep => true,
        _ => false,
    }
}

/// Whether `ast` compiles to one [`Inst::Char`], [`Inst::Class`] or
/// [`Inst::Any`] and nothing else, which is what [`Inst::Run`] repeats: not a
/// character that folds to several under `/i`, nor a class that also matches
/// such a string, which [`Compiler::string`] and [`Compiler::class`] write as
/// alternatives.
fn one_char(ast: &Ast) -> bool {
    match ast {
        Ast::Literal { ch, icase, .. } => !*icase || fold::one_to_one(&[*ch]),
        Ast::Any { .. } => true,
        Ast::Class(class) => {
            !folds_as_literal(class).is_some_and(|only| !fold::one_to_one(&[only]))
                && longer_strings(class).is_empty()
        }
        Ast::Group {
            index: None, body, ..
        } => one_char(body),
        _ => false,
    }
}

/// Whether `ast` compiles to one [`Inst::Run`] and nothing else.
fn one_run(ast: &Ast) -> bool {
    match ast {
        Ast::Repeat {
            body,
            min,
            max,
            greedy: true,
        } => {
            let string = |text: Vec<char>| *min > 1 && !fold::one_to_one(&text.repeat(3));
            max.is_none_or(|max| max >= *min)
                && one_char(body)
                && !string_of(body).is_some_and(string)
        }
        Ast::Group {
            index: None, body, ..
        } => one_run(body),
        _ => false,
    }
}

struct Compiler<'a> {
    /// The body of every capturing group.
    bodies: HashMap<usize, &'a Ast>,
    insts: Vec<Inst>,
    classes: Vec<ClassInst>,
    marks: usize,
    /// The groups a call names, which compile as subroutines.
    called: Vec<usize>,
    /// Each [`Inst::Call`] written, and the group it calls, to point at the
    /// subroutine once that is laid out.
    calls: Vec<(usize, usize)>,
    /// Whether the program keeps an [`Event`] history.
    history: bool,
    /// How many look-behinds the node being compiled sits in. Onigmo expands
    /// no string inside one.
    behind: usize,
    /// Whether a repeat is a loop that counts rather than written out.
    counted: bool,
}

impl Compiler<'_> {
    fn emit(&mut self, inst: Inst) -> usize {
        self.insts.push(inst);
        self.insts.len() - 1
    }

    fn here(&self) -> usize {
        self.insts.len()
    }

    /// A call into `group`'s subroutine, pointed at it once it is laid out.
    fn call(&mut self, group: usize) {
        let at = self.emit(Inst::Fail);
        self.calls.push((at, group));
    }

    fn too_large(&self) -> Result<(), Error> {
        let most = if self.counted {
            MAX_COUNTED
        } else {
            MAX_PROGRAM
        };
        if self.insts.len() > most {
            return Err(Error::Syntax("pattern is too large".into()));
        }
        Ok(())
    }

    fn node(&mut self, ast: &Ast) -> Result<(), Error> {
        self.too_large()?;
        match ast {
            Ast::Empty => {}
            // The parser has resolved every call to the group it calls.
            Ast::Call(_) => unreachable!("a subexpression call left unresolved"),
            Ast::CallGroup(group) => self.call(*group),
            Ast::LevelBackref {
                group,
                icase,
                level,
            } => {
                // With no call there is no level but this one, which holds
                // every capture: `/(?<a>.)\k<a+0>/` is `/(?<a>.)\k<a>/` and
                // `\k<a-1>` matches nothing. Measured.
                let inst = match (self.history, *level) {
                    (true, level) => Inst::LevelBackref {
                        group: *group,
                        icase: *icase,
                        level,
                    },
                    (false, 0) => Inst::Backref {
                        group: *group,
                        icase: *icase,
                    },
                    (false, _) => Inst::Fail,
                };
                self.emit(inst);
            }
            Ast::Absent(body) => {
                self.sub_program(body, |start| Inst::Absent { start })?;
            }
            Ast::Grapheme => {
                self.emit(Inst::Grapheme);
            }
            Ast::Literal { ch, icase, .. } => {
                if *icase && !fold::one_to_one(&[*ch]) {
                    self.string(&[*ch])?;
                } else {
                    self.emit(Inst::Char {
                        ch: *ch,
                        icase: *icase,
                    });
                }
            }
            Ast::Class(class) => self.class(class)?,
            Ast::Any { nl } => {
                self.emit(Inst::Any { nl: *nl });
            }
            Ast::Anchor(a) => {
                self.emit(Inst::Anchor(*a));
            }
            Ast::Backref { group, icase } => {
                self.emit(Inst::Backref {
                    group: *group,
                    icase: *icase,
                });
            }
            Ast::Concat(items) => {
                let mut at = 0;
                while at < items.len() {
                    let run = string_at(&items[at..]);
                    if run.len() > 1 {
                        self.string(&run)?;
                        at += run.len();
                    } else {
                        self.node(&items[at])?;
                        at += 1;
                    }
                }
            }
            Ast::Cond { group, yes, no } => {
                let test = self.emit(Inst::Jump(0));
                self.node(yes)?;
                let skip = self.emit(Inst::Jump(0));
                let otherwise = self.here();
                self.node(no)?;
                let end = self.here();
                self.insts[test] = Inst::IfMatched {
                    group: *group,
                    no: otherwise,
                };
                self.insts[skip] = Inst::Jump(end);
            }
            Ast::Keep => {
                self.emit(Inst::Keep);
            }
            Ast::Group { index, body, .. } => match index {
                // A called group is its subroutine, called where it is written.
                Some(n) if self.called.contains(n) => self.call(*n),
                Some(n) => {
                    self.emit(Inst::Save(n * 2));
                    self.node(body)?;
                    self.emit(Inst::Save(n * 2 + 1));
                }
                None => self.node(body)?,
            },
            Ast::Alt(branches) => self.alternation(branches)?,
            Ast::Repeat {
                body,
                min,
                max,
                greedy,
            } => match string_of(body) {
                // `s{2}` under `/i` is the string `ss`, which matches `"ß"`.
                Some(text) if *min > 1 && !fold::one_to_one(&text.repeat(3)) => self.unicode(
                    |c| c.string_repeat(&text, *min, *max, *greedy),
                    |c| c.repeat(&mut |c| c.node(body), *min, *max, *greedy),
                )?,
                _ if one_run(ast) => {
                    self.node(body)?;
                    let one = match self.insts.pop() {
                        Some(Inst::Char { ch, icase }) => One::Char { ch, icase },
                        Some(Inst::Class(index)) => One::Class(index),
                        Some(Inst::Any { nl }) => One::Any { nl },
                        other => unreachable!("one character compiled to {other:?}"),
                    };
                    self.emit(Inst::Run(Run {
                        one,
                        min: *min,
                        max: *max,
                        possessive: false,
                        point: 0,
                    }));
                }
                _ => self.repeat(&mut |c| c.node(body), *min, *max, *greedy)?,
            },
            Ast::Atomic(body) => {
                // A run of one character and nothing else needs no
                // sub-program to keep it from giving any back.
                if one_run(body) {
                    self.node(body)?;
                    if let Some(Inst::Run(Run { possessive, .. })) = self.insts.last_mut() {
                        *possessive = true;
                    }
                    return Ok(());
                }
                self.sub_program(body, |start| Inst::Atomic { start, point: 0 })?;
            }
            Ast::Look {
                behind: true,
                negate,
                body,
            } => {
                self.behind += 1;
                let compiled = self.look_behind(*negate, body);
                self.behind -= 1;
                compiled?;
            }
            Ast::Look { negate, body, .. } => self.look(None, *negate, body)?,
        }
        Ok(())
    }

    /// A look-behind. Onigmo steps back exactly as far as the body is wide,
    /// and makes an alternation of different widths one look-behind for each:
    /// any of them for `(?<=a|bc)`, all of them for `(?<!a|bc)`.
    fn look_behind(&mut self, negate: bool, body: &Ast) -> Result<(), Error> {
        let behind = self.behind_of(body);
        let branches = branches_of(body);
        if branches.len() < 2 || behind.unicode.is_some() && behind.other.is_some() {
            return self.look_behind_one(negate, body, behind);
        }
        let one = |c: &mut Self, branch: &Ast| {
            let behind = c.behind_of(branch);
            c.look_behind_one(negate, branch, behind)
        };
        if negate {
            return branches.iter().try_for_each(|branch| one(self, branch));
        }
        self.alternatives(branches.len(), |c, i| one(c, &branches[i]))
    }

    fn behind_of(&self, body: &Ast) -> Behind {
        let narrow = |width: Option<usize>| width.and_then(|width| u32::try_from(width).ok());
        let other = narrow(plain_width(body, &self.bodies));
        let unicode = match behind_width(body) {
            (width, true) => narrow(width),
            (_, false) => other,
        };
        Behind { unicode, other }
    }

    fn look_behind_one(&mut self, negate: bool, body: &Ast, behind: Behind) -> Result<(), Error> {
        match (behind.other, behind_width(body)) {
            // As wide in every encoding, so it can only end here.
            (Some(width), (_, false)) if !negate => {
                self.emit(Inst::StepBack(width as usize));
                self.node(body)
            }
            _ => self.look(Some(behind), negate, body),
        }
    }

    fn look(&mut self, behind: Option<Behind>, negate: bool, body: &Ast) -> Result<(), Error> {
        let captures = captures(body);
        self.sub_program(body, |start| Inst::Look {
            behind,
            negate,
            start: start as u32,
            point: 0,
            captures,
        })
    }

    /// A sub-program sits inline, right after the instruction that calls it,
    /// with a jump over it on the main path. Laying it out in this order means
    /// no address ever has to move once it is written.
    fn sub_program(&mut self, body: &Ast, make: impl FnOnce(usize) -> Inst) -> Result<(), Error> {
        let call = self.emit(Inst::Jump(0));
        let skip = self.emit(Inst::Jump(0));
        let start = self.here();
        self.node(body)?;
        self.emit(Inst::Accept);
        let after = self.here();
        self.insts[call] = make(start);
        self.insts[skip] = Inst::Jump(after);
        Ok(())
    }

    fn alternation(&mut self, branches: &[Ast]) -> Result<(), Error> {
        self.alternatives(branches.len(), |c, i| c.node(&branches[i]))
    }

    /// `count` branches, each written by `branch`, tried in order.
    fn alternatives(
        &mut self,
        count: usize,
        mut branch: impl FnMut(&mut Self, usize) -> Result<(), Error>,
    ) -> Result<(), Error> {
        let Some(last) = count.checked_sub(1) else {
            return Ok(());
        };
        let mut jumps = Vec::new();
        for i in 0..last {
            let split = self.emit(Inst::Jump(0));
            let prefer = self.here();
            branch(self, i)?;
            jumps.push(self.emit(Inst::Jump(0)));
            let alt = self.here();
            self.insts[split] = split_to(true, prefer, alt);
        }
        branch(self, last)?;
        let end = self.here();
        for jump in jumps {
            self.insts[jump] = Inst::Jump(end);
        }
        Ok(())
    }

    /// `utf8` for a Unicode subject and `other` for any other, behind an
    /// [`Inst::Unicode`].
    fn unicode(
        &mut self,
        utf8: impl FnOnce(&mut Self) -> Result<(), Error>,
        other: impl FnOnce(&mut Self) -> Result<(), Error>,
    ) -> Result<(), Error> {
        let test = self.emit(Inst::Jump(0));
        utf8(self)?;
        let skip = self.emit(Inst::Jump(0));
        let otherwise = self.here();
        other(self)?;
        let end = self.here();
        self.insts[test] = Inst::Unicode { otherwise };
        self.insts[skip] = Inst::Jump(end);
        Ok(())
    }

    /// A string the pattern spells under `/i`: Onigmo's string node, every
    /// character of it. When its folds are one character to one it matches a
    /// character at a time, as in every encoding; otherwise a UTF-8 subject
    /// gets the alternatives Onigmo rewrites it into (#788).
    fn string(&mut self, text: &[char]) -> Result<(), Error> {
        let per_char = |c: &mut Self| {
            for &ch in text {
                c.emit(Inst::Char { ch, icase: true });
            }
            Ok(())
        };
        if fold::one_to_one(text) {
            return per_char(self);
        }
        let piece = fold::expand(text, self.behind > 0);
        self.unicode(|c| c.piece(&piece), per_char)
    }

    fn piece(&mut self, piece: &Piece) -> Result<(), Error> {
        self.too_large()?;
        match piece {
            Piece::Exact(chars) => {
                for &ch in chars {
                    self.emit(Inst::Char { ch, icase: false });
                }
            }
            // Folded text that can only match a character for a character
            // is the same `Char`s any other string compiles to.
            Piece::Folded(text) if fold::one_to_one(text) => {
                for &ch in text {
                    self.emit(Inst::Char { ch, icase: true });
                }
            }
            Piece::Folded(text) => {
                self.emit(Inst::Folded(text.clone().into_boxed_slice()));
            }
            Piece::List(pieces) => {
                for piece in pieces {
                    self.piece(piece)?;
                }
            }
            Piece::Alt(pieces) => self.alternatives(pieces.len(), |c, i| c.piece(&pieces[i]))?,
        }
        Ok(())
    }

    /// `text{min,max}` in UTF-8, for a string `text`. Onigmo writes a string
    /// out `min` times as one string before anything else, so `/(?i)s{2}/`
    /// is `/(?i)ss/` compared folded and matches `"ß"`, where `/(?i)s+/` does
    /// not. Only a string that stays a string once expanded is written out —
    /// one compared folded whole — and only to 100 bytes; the rest of the
    /// count stays a repeat (`regcomp.c`, `EXPAND_STRING_MAX_LENGTH`).
    fn string_repeat(
        &mut self,
        text: &[char],
        min: u32,
        max: Option<u32>,
        greedy: bool,
    ) -> Result<(), Error> {
        const EXPAND_STRING_MAX_LENGTH: usize = 100;
        let piece = fold::expand(text, self.behind > 0);
        let Piece::Folded(folded) = &piece else {
            return self.repeat(&mut |c| c.piece(&piece), min, max, greedy);
        };
        let len: usize = folded.iter().map(|c| c.len_utf8()).sum();
        let mut copies = 1;
        while copies < min && (copies as usize + 1) * len <= EXPAND_STRING_MAX_LENGTH {
            copies += 1;
        }
        self.piece(&Piece::Folded(folded.repeat(copies as usize)))?;
        if max.is_none_or(|max| copies < max) {
            self.repeat(
                &mut |c| c.piece(&piece),
                min - copies,
                max.map(|max| max - copies),
                greedy,
            )?;
        }
        Ok(())
    }

    /// A class, with the strings it also matches under `/i` in UTF-8: `[ß]`
    /// with two characters or more is `(?:[ßa]|ss)`, class first (#788).
    fn class(&mut self, class: &Class) -> Result<(), Error> {
        if let Some(only) = folds_as_literal(class)
            && !fold::one_to_one(&[only])
        {
            // A class of one character is that character's string.
            return self.string(&[only]);
        }
        let index = u32::try_from(self.classes.len())
            .map_err(|_| Error::Syntax("too many character classes".into()))?;
        self.classes.push(ClassInst::new(class));
        let longer = longer_strings(class);
        if longer.is_empty() {
            self.emit(Inst::Class(index));
            return Ok(());
        }
        self.unicode(
            |c| {
                c.alternatives(longer.len() + 1, |c, i| match i {
                    0 => {
                        c.emit(Inst::Class(index));
                        Ok(())
                    }
                    _ => c.piece(&Piece::Folded(longer[i - 1].clone())),
                })
            },
            |c| {
                c.emit(Inst::Class(index));
                Ok(())
            },
        )
    }

    fn repeat(
        &mut self,
        body: &mut dyn FnMut(&mut Self) -> Result<(), Error>,
        min: u32,
        max: Option<u32>,
        greedy: bool,
    ) -> Result<(), Error> {
        if self.counted && (min > 1 || min == 1 && max != Some(1) || max.is_some_and(|m| m > 1)) {
            return self.times(body, min, max, greedy);
        }
        // The mandatory part is written out in full.
        for _ in 0..min {
            body(self)?;
            self.too_large()?;
        }
        match max {
            // `{n,}` — the tail is an unbounded loop.
            None => self.star(body, greedy),
            Some(max) => {
                let optional = max.saturating_sub(min);
                if optional == 0 {
                    return Ok(());
                }
                // `{n,m}` — nested optionals, outermost first, so a greedy
                // repeat takes as many as it can.
                let mut splits = Vec::new();
                for _ in 0..optional {
                    let split = self.emit(Inst::Jump(0));
                    let target = self.here();
                    splits.push((split, target));
                    body(self)?;
                    self.too_large()?;
                }
                let end = self.here();
                for (split, target) in splits {
                    self.insts[split] = split_to(greedy, target, end);
                }
                Ok(())
            }
        }
    }

    /// `x{min,max}`, as a loop that counts.
    fn times(
        &mut self,
        body: &mut dyn FnMut(&mut Self) -> Result<(), Error>,
        min: u32,
        max: Option<u32>,
        greedy: bool,
    ) -> Result<(), Error> {
        let slot = self.marks;
        self.marks += 2;
        self.emit(Inst::Count(slot));
        let head = self.emit(Inst::Jump(0));
        self.emit(Inst::Mark(slot + 1));
        body(self)?;
        let captures = max.is_none() && self.captured_since(head);
        let progress = self.emit(Inst::Jump(0));
        self.emit(Inst::Again { slot, head });
        let exit = self.here();
        self.insts[head] = Inst::Times {
            slot: slot as u32,
            min,
            max: max.unwrap_or(u32::MAX),
            greedy,
            exit: exit as u32,
        };
        // An iteration that moved nothing stops the loop short of its count
        // too: the ones left would do the same again.
        self.insts[progress] = Inst::Progress {
            slot: slot + 1,
            exit,
            captures,
        };
        Ok(())
    }

    /// Whether anything written after `start` captures.
    fn captured_since(&self, start: usize) -> bool {
        self.calls.iter().any(|&(at, _)| at > start)
            || self.insts[start..]
                .iter()
                .any(|inst| matches!(inst, Inst::Save(_) | Inst::Keep))
    }

    /// `x*`, as a loop rather than as unrolled copies.
    fn star(
        &mut self,
        body: &mut dyn FnMut(&mut Self) -> Result<(), Error>,
        greedy: bool,
    ) -> Result<(), Error> {
        let slot = self.marks;
        self.marks += 1;

        let head = self.here();
        let split = self.emit(Inst::Jump(0));
        let body_start = self.here();
        self.emit(Inst::Mark(slot));
        body(self)?;
        let captures = self.captured_since(body_start);
        let progress = self.emit(Inst::Jump(0));
        self.emit(Inst::Jump(head));
        let end = self.here();

        self.insts[split] = split_to(greedy, body_start, end);
        self.insts[progress] = Inst::Progress {
            slot,
            exit: end,
            captures,
        };
        Ok(())
    }
}

/// The [`Inst::Split`] that tries `body` before `skip`, or after it.
fn split_to(greedy: bool, body: usize, skip: usize) -> Inst {
    let (prefer, alt) = if greedy { (body, skip) } else { (skip, body) };
    Inst::Split {
        prefer,
        alt,
        point: 0,
    }
}

/// The state at the top of a loop iteration, for the empty check below it.
///
/// The captures are shared with the path, not copied: a mark costs a
/// reference count, and the empty check compares the two by pointer first.
#[derive(Clone)]
struct Mark {
    sp: usize,
    saves: Saves,
    depth: usize,
}

/// What a [`Backtrack`] is there for.
#[derive(Clone, Copy)]
enum Retry {
    /// Carry on at `pc` from `sp`, once.
    Once,
    /// An [`Inst::Run`]'s: `sp` is the end of the run being tried, and coming
    /// back gives back one character, down to `floor`. The point stays on the
    /// stack until the run is back to it, so a run of `n` characters is one
    /// point rather than `n`.
    Run { floor: usize },
    /// Nothing left to try. It stands under the last alternative of a point,
    /// so that coming back to it says that all of them have failed, for the
    /// [`Memo`] to keep: from `sp`, and from every place up to `upto`.
    Tried { upto: usize },
}

/// One saved point to come back to when the current path fails.
struct Backtrack {
    pc: u32,
    /// Its place in a [`Memo`].
    point: u32,
    sp: usize,
    saves: Saves,
    frames: Frames,
    /// How long the [`Trail`] was, which is as long as it is again.
    trail: u32,
    /// How long the [`Event`] history was, which is as long as it is again.
    history: u32,
    kind: Retry,
    /// Whether what was tried from here got to the end of an iteration of a
    /// loop around it that captures, where [`Inst::Progress`] writes captures
    /// into the points under this one. Failing from here again would write
    /// them again, so a [`Memo`] does not keep it, for as long as it is
    /// [`Memo::exact`].
    leaks: bool,
}

/// One sub-program under way: the body of a lookaround, an atomic group or an
/// absent group. It runs on the same stack as what is around it, from `base`
/// up, and everything it pushed there goes when it is done.
struct Sub {
    /// The instruction that runs it.
    pc: usize,
    /// Where the match had got to.
    sp: usize,
    /// Where a look-behind's body was started from.
    from: usize,
    base: usize,
    trail: usize,
    history: usize,
    saves: Saves,
    frames: Frames,
    walk: Option<Box<Walk>>,
}

/// The places a match has already failed from, one bit for each choice in the
/// program at each byte of the subject: Onigmo's match cache. Whether a match
/// can be reached from an instruction and a place is the same however the
/// match got there, in the programs [`number`] allows, so the second time is
/// no different from the first.
struct Memo {
    bits: Vec<u64>,
    points: usize,
    /// Whether it leaves out a point that [`Backtrack::leaks`]. Without those
    /// a match can still blow up, so one that goes on for [`MEMO_ALL`] times
    /// as long keeps them too, as Onigmo does from the start: what a loop's
    /// captures hold after it was backtracked into can then differ from a
    /// match that remembers nothing.
    exact: bool,
}

impl Memo {
    fn at(&self, point: u32, sp: usize) -> (usize, u64) {
        let bit = sp * self.points + point as usize;
        (bit / 64, 1 << (bit % 64))
    }

    fn has(&self, point: u32, sp: usize) -> bool {
        let (word, bit) = self.at(point, sp);
        self.bits[word] & bit != 0
    }

    fn add(&mut self, point: u32, sp: usize) {
        let (word, bit) = self.at(point, sp);
        self.bits[word] |= bit;
    }
}

/// Each loop mark a path overwrote, with what it held before, newest last.
///
/// A backtrack point notes only how long this was, and coming back to it
/// undoes the writes since, newest first, which leaves every mark as it stood
/// when the point was pushed. A copy of the marks in each point was the same
/// answer at one allocation per `Split`, on every loop iteration, whether or
/// not anything ever came back to it — #243.
type Trail = Vec<(usize, Option<Mark>)>;

/// The calls a path is inside, innermost first. Shared rather than copied,
/// because every backtrack point holds the whole chain.
type Frames = Option<Rc<Frame>>;

/// One call: where it returns to, and the loop marks it found there. A
/// recursive call runs the same loops again, and their marks must be the
/// caller's once it returns.
struct Frame {
    ret: usize,
    marks: Vec<Option<Mark>>,
    next: Frames,
}

/// Unlinks the chain a frame at a time: a deep recursion's chain dropped the
/// default way takes one native frame per call.
impl Drop for Frame {
    fn drop(&mut self) {
        let mut next = self.next.take();
        while let Some(frame) = next {
            match Rc::try_unwrap(frame) {
                Ok(mut frame) => next = frame.next.take(),
                Err(_) => break,
            }
        }
    }
}

/// What happened along the current path, for the questions only the order of
/// it answers: which start a recursive group's end pairs with, and which
/// capture a level backreference names. Onigmo answers both from its
/// backtrack stack, which holds the same records.
#[derive(Clone, Copy)]
enum Event {
    Call,
    Return,
    Save {
        slot: usize,
        at: usize,
    },
    /// A called group's end, and where in the history its start is.
    Close {
        slot: usize,
        at: usize,
        start: usize,
    },
}

/// What stops a match that goes on too long. With none of them it runs until
/// it is done, as Onigmo's does with no `Regexp.timeout`.
#[derive(Clone, Copy, Default)]
pub struct Limits<'a> {
    /// The steps it may take before [`Error::Budget`].
    pub steps: Option<u64>,
    /// When [`Error::Timeout`] is due.
    pub deadline: Option<Instant>,
    /// Whether the caller was asked to stop, which ends it with
    /// [`Error::Interrupted`]. Asked every thousand steps or so.
    pub asked: Option<&'a dyn Fn() -> bool>,
}

impl Limits<'_> {
    /// The limit a caller with none of its own gets, for a subject of `len`
    /// bytes.
    #[must_use]
    pub fn for_subject(len: usize) -> Limits<'static> {
        let len = u64::try_from(len).unwrap_or(u64::MAX);
        Limits {
            steps: Some(MAX_STEPS.saturating_add(len.saturating_mul(STEPS_PER_BYTE))),
            ..Limits::default()
        }
    }

    /// Only a deadline.
    #[must_use]
    pub fn until(deadline: Instant) -> Limits<'static> {
        Limits {
            deadline: Some(deadline),
            ..Limits::default()
        }
    }
}

/// What one search carries through every attempt.
struct Ctx<'a> {
    limits: Limits<'a>,
    /// Steps left before [`Ctx::pause`], which is where anything is checked:
    /// a step itself is one count down.
    left: u64,
    /// Steps taken by the time `left` is 0.
    taken: u64,
    /// When to start remembering, then when to remember everything, and how
    /// large a [`Memo`] that takes: points and bits.
    remember: Option<(u64, usize, usize)>,
    memo: Option<Memo>,
    history: Vec<Event>,
}

impl<'a> Ctx<'a> {
    fn new(limits: Limits<'a>, program: &Program, subject_len: usize) -> Ctx<'a> {
        let remember = program
            .points
            .filter(|&points| points > 0)
            .and_then(|points| {
                let bits = subject_len.checked_add(1)?.checked_mul(points)?;
                let after = subject_len.checked_mul(MEMO_AFTER.max(points * 2))?;
                (bits <= MEMO_BITS).then_some((after as u64 + LOOK_EVERY, points, bits))
            });
        let mut ctx = Ctx {
            limits,
            left: 0,
            taken: 0,
            remember,
            memo: None,
            history: Vec::new(),
        };
        ctx.next_pause();
        ctx
    }

    /// Run on to the next thing there is to check.
    fn next_pause(&mut self) {
        let mut next = u64::MAX;
        if self.limits.deadline.is_some() || self.limits.asked.is_some() {
            next = self.taken.saturating_add(LOOK_EVERY);
        }
        if let Some(steps) = self.limits.steps {
            next = next.min(steps);
        }
        if let Some((after, ..)) = self.remember {
            next = next.min(after);
        }
        self.left = next.saturating_sub(self.taken).max(1);
        self.taken = self.taken.saturating_add(self.left);
    }

    fn step(&mut self) -> Result<(), Error> {
        self.left -= 1;
        if self.left == 0 {
            return self.pause();
        }
        Ok(())
    }

    #[cold]
    #[inline(never)]
    fn pause(&mut self) -> Result<(), Error> {
        if self.limits.steps.is_some_and(|steps| self.taken >= steps) {
            return Err(Error::Budget);
        }
        if self
            .limits
            .deadline
            .is_some_and(|due| Instant::now() >= due)
        {
            return Err(Error::Timeout);
        }
        if self.limits.asked.is_some_and(|asked| asked()) {
            return Err(Error::Interrupted);
        }
        if let Some((after, points, bits)) = self.remember
            && self.taken >= after
        {
            if let Some(memo) = &mut self.memo {
                memo.exact = false;
                self.remember = None;
            } else {
                self.memo = Some(Memo {
                    bits: vec![0; bits.div_ceil(64)],
                    points,
                    exact: true,
                });
                self.remember = Some((after.saturating_mul(MEMO_ALL), points, bits));
            }
        }
        self.next_pause();
        Ok(())
    }

    /// Whether to remember that a point failed, which `leaks` or does not.
    fn keeps(&self, leaks: bool) -> bool {
        self.memo
            .as_ref()
            .is_some_and(|memo| !(memo.exact && leaks))
    }

    /// Whether `point` is known to fail at `sp`.
    fn failed(&self, point: u32, sp: usize) -> bool {
        self.memo.as_ref().is_some_and(|memo| memo.has(point, sp))
    }

    /// Remember that `point` fails at `sp`, if this match remembers.
    fn fails(&mut self, point: u32, sp: usize) {
        if let Some(memo) = &mut self.memo {
            memo.add(point, sp);
        }
    }
}

/// Each capture slot's byte offset, two per group.
///
/// Shared, and copied only when a path writes to it: every backtrack point
/// and every loop mark holds the captures as they stood, and almost none of
/// them is ever written to again. Owned vectors made each `Split` copy the
/// captures once for itself and once more for every loop mark it held, so a
/// pattern with `n` loops and `g` groups paid `O(n * g)` per alternative
/// pushed even on a walk that never backtracks — the nine-group log line in
/// `bench/regex_captures.rs` copied 117KB of captures to take 62 of them,
/// #243. Onigmo pays for a capture only where one is written.
type Saves = Rc<[Option<usize>]>;

impl Program {
    /// The leftmost match at or after `start`, which is what Ruby's `=~` wants.
    pub fn find_at(
        &self,
        haystack: Subject<'_>,
        start: usize,
        limits: Limits<'_>,
    ) -> Result<Option<Match>, Error> {
        Machine::new(self, haystack, start, limits).search()
    }

    /// One attempt at `at` and nowhere else, with `\G` anchored at `anchor`:
    /// what `StringScanner#scan` asks, from the place itself, and a step of a
    /// backward search, which starts at `anchor` and tries each character
    /// before it in turn.
    pub fn match_anchored(
        &self,
        haystack: Subject<'_>,
        at: usize,
        anchor: usize,
        limits: Limits<'_>,
    ) -> Result<Option<Match>, Error> {
        Machine::new(self, haystack, anchor, limits).attempt(at)
    }
}

/// One search: the program, its subject, and everything it can come back to.
struct Machine<'a> {
    program: &'a Program,
    haystack: Subject<'a>,
    /// Where the whole search began, which is what `\G` anchors to — not where
    /// an attempt does: measured, `'hello'.match(/\Go/)` is nil, and anchoring
    /// to the attempt matched the `o`.
    anchor: usize,
    ctx: Ctx<'a>,
    stack: Vec<Backtrack>,
    trail: Trail,
    marks: Vec<Option<Mark>>,
    subs: Vec<Sub>,
    /// The captures of the attempt that failed last, for the next one to write
    /// over: a search makes an attempt at every character.
    spare: Option<Saves>,
}

impl<'a> Machine<'a> {
    fn new(
        program: &'a Program,
        haystack: Subject<'a>,
        anchor: usize,
        limits: Limits<'a>,
    ) -> Machine<'a> {
        Machine {
            program,
            haystack,
            anchor,
            ctx: Ctx::new(limits, program, haystack.len()),
            stack: Vec::new(),
            trail: Vec::new(),
            marks: vec![None; program.marks],
            subs: Vec::new(),
            spare: None,
        }
    }

    /// An attempt at each place from the anchor on, until one matches.
    fn search(&mut self) -> Result<Option<Match>, Error> {
        let mut at = self.anchor;
        loop {
            if let Some(m) = self.attempt(at)? {
                return Ok(Some(m));
            }
            if at >= self.haystack.len() {
                return Ok(None);
            }
            // Advance one character, never one byte: a match can only begin on
            // a character boundary.
            at += self.haystack.next_char(at).map_or(1, |(_, width)| width);
        }
    }

    /// One attempt at `at`.
    fn attempt(&mut self, at: usize) -> Result<Option<Match>, Error> {
        let groups = self.program.groups;
        self.ctx.history.clear();
        let Some(saves) = self.run(at)? else {
            return Ok(None);
        };
        let caps = (0..=groups)
            .map(|g| match (saves[g * 2], saves[g * 2 + 1]) {
                (Some(s), Some(e)) => Some((s.min(e), e)),
                _ => None,
            })
            .collect();
        Ok(Some(Match { caps }))
    }

    /// Run the program from `at`. Answers the captures the first successful
    /// path set, or `None` if every path fails, with nothing left on any stack.
    fn run(&mut self, at: usize) -> Result<Option<Saves>, Error> {
        let program = self.program;
        let haystack = self.haystack;
        let mut pc = 0;
        let mut sp = at;
        let mut saves = self.no_captures();
        let mut frames: Frames = None;
        // Where the sub-program under way starts on the stack.
        let mut base = 0;

        loop {
            let advanced = loop {
                self.ctx.step()?;

                match &program.insts[pc] {
                    Inst::Match => return Ok(Some(saves)),
                    Inst::Accept => {
                        let sub = self.subs.last_mut().expect("a sub-program that accepts");
                        let done = match &program.insts[sub.pc] {
                            Inst::Atomic { .. } => {
                                // Committed: the body's position and captures
                                // stand, and its alternatives are gone for
                                // good.
                                sub.sp = sp;
                                true
                            }
                            Inst::Look {
                                behind,
                                negate,
                                point,
                                captures,
                                ..
                            } => {
                                // A look-behind's body has to end where the
                                // look-behind sits, but for a negative one
                                // that steps back: a body that matches at all,
                                // wherever it ends, is a match it forbids, as
                                // in Onigmo. For a positive one Onigmo would
                                // carry on from where the body ended, and what
                                // it finds then hangs on its search's
                                // optimizations: `/(?i)(?<=ß)x/` finds nothing
                                // in `"ẞßx"`.
                                let ends = match behind {
                                    Some(behind) => {
                                        sp == sub.sp || *negate && behind.width(haystack).is_some()
                                    }
                                    None => true,
                                };
                                if !ends {
                                    // Not from here. What else the body has is
                                    // not asked, only another place to start.
                                    self.stack.truncate(base);
                                    break false;
                                }
                                if !*captures {
                                    self.ctx.fails(*point + 1, sub.sp);
                                }
                                // A lookahead that held keeps its captures:
                                // `/(?=(a))/ =~ "a"` sets `$1`. A negative one
                                // that held matched nothing, so it sets
                                // nothing.
                                if *negate {
                                    saves = Rc::clone(&sub.saves);
                                    self.ctx.history.truncate(sub.history);
                                }
                                !*negate
                            }
                            Inst::Absent { start } => {
                                let walk = sub.walk.as_mut().expect("an absent group's walk");
                                let previous = match sp {
                                    0 => -1,
                                    _ => {
                                        haystack.enc.char_start_before(haystack.bytes, sp) as isize
                                    }
                                };
                                walk.last = walk.last.min(previous);
                                walk.leaked = Some(Rc::clone(&saves));
                                self.stack.truncate(base);
                                self.ctx.history.truncate(sub.history);
                                let start = *start;
                                undo(&mut self.marks, &mut self.trail, sub.trail);
                                match self.stroll(&mut saves, &mut frames) {
                                    Some(next) => {
                                        (pc, sp) = (start, next);
                                        continue;
                                    }
                                    None => {
                                        base = self.base();
                                        break false;
                                    }
                                }
                            }
                            other => unreachable!("{other:?} runs no sub-program"),
                        };
                        // What it pushed goes, and the loops it ran are the
                        // caller's again.
                        self.stack.truncate(base);
                        let sub = self.subs.pop().expect("the same sub-program");
                        undo(&mut self.marks, &mut self.trail, sub.trail);
                        base = self.base();
                        frames = sub.frames;
                        sp = sub.sp;
                        pc = sub.pc;
                        break done;
                    }
                    Inst::Char { ch, icase } => match haystack.next_char(sp) {
                        Some((c, width)) if chars_equal(c, *ch, *icase, haystack.enc) => {
                            sp += width;
                            break true;
                        }
                        _ => break false,
                    },
                    Inst::Any { nl } => match haystack.next_char(sp) {
                        Some((c, width)) if *nl || c != '\n' => {
                            sp += width;
                            break true;
                        }
                        _ => break false,
                    },
                    Inst::Class(index) => {
                        let class = &program.classes[*index as usize];
                        match haystack.next_char(sp) {
                            Some((c, width)) if class.holds(c, haystack.enc) => {
                                sp += width;
                                break true;
                            }
                            _ => break false,
                        }
                    }
                    Inst::Run(run) => match self.take_run(pc, run, sp, &saves, &frames)? {
                        Some(end) => {
                            sp = end;
                            break true;
                        }
                        None => break false,
                    },
                    Inst::Anchor(a) => break anchor_holds(*a, haystack, sp, self.anchor),
                    Inst::StepBack(chars) => match haystack.step_back(sp, *chars) {
                        Some(from) => {
                            sp = from;
                            break true;
                        }
                        None => break false,
                    },
                    Inst::Save(slot) => {
                        set(&mut saves, *slot, Some(sp));
                        if program.history {
                            self.ctx.history.push(Event::Save {
                                slot: *slot,
                                at: sp,
                            });
                        }
                        pc += 1;
                    }
                    Inst::SaveRec(group) => {
                        let start = rec_start(&self.ctx.history, *group);
                        set(&mut saves, group * 2, start.map(|(_, at)| at));
                        set(&mut saves, group * 2 + 1, Some(sp));
                        self.ctx.history.push(Event::Close {
                            slot: group * 2 + 1,
                            at: sp,
                            start: start.map_or(0, |(index, _)| index),
                        });
                        pc += 1;
                    }
                    Inst::Call { target } => {
                        frames = Some(Rc::new(Frame {
                            ret: pc + 1,
                            marks: self.marks.clone(),
                            next: frames.take(),
                        }));
                        self.ctx.history.push(Event::Call);
                        pc = *target;
                    }
                    Inst::Return => {
                        let frame = frames.take().expect("a return with no call to return from");
                        pc = frame.ret;
                        for (slot, mark) in frame.marks.iter().enumerate() {
                            let old = std::mem::replace(&mut self.marks[slot], mark.clone());
                            self.trail.push((slot, old));
                        }
                        frames.clone_from(&frame.next);
                        self.ctx.history.push(Event::Return);
                    }
                    Inst::Fail => break false,
                    Inst::LevelBackref {
                        group,
                        icase,
                        level,
                    } => {
                        let text = level_capture(&self.ctx.history, *group, *level);
                        match backref(haystack, sp, text, *icase) {
                            Some(end) => {
                                sp = end;
                                break true;
                            }
                            None => break false,
                        }
                    }
                    Inst::Backref { group, icase } => {
                        let text = capture(&saves, *group);
                        match backref(haystack, sp, text, *icase) {
                            Some(end) => {
                                sp = end;
                                break true;
                            }
                            None => break false,
                        }
                    }
                    Inst::Folded(text) => {
                        match fold::folded_end(|at| haystack.next_char(at), sp, text) {
                            Some(end) => {
                                sp = end;
                                break true;
                            }
                            None => break false,
                        }
                    }
                    Inst::Unicode { otherwise } => {
                        pc = if haystack.enc.unicode() {
                            pc + 1
                        } else {
                            *otherwise
                        };
                    }
                    Inst::Grapheme => match grapheme_end(haystack, sp) {
                        Some(end) => {
                            sp = end;
                            break true;
                        }
                        None => break false,
                    },
                    Inst::Mark(slot) => {
                        let mark = Some(Mark {
                            sp,
                            saves: Rc::clone(&saves),
                            depth: self.stack.len(),
                        });
                        let old = std::mem::replace(&mut self.marks[*slot], mark);
                        // With nothing to come back to, nothing will undo it.
                        if !(self.stack.is_empty() && self.subs.is_empty()) {
                            self.trail.push((*slot, old));
                        }
                        pc += 1;
                    }
                    Inst::Count(slot) => {
                        self.count(*slot, 0, &saves);
                        pc += 1;
                    }
                    Inst::Again { slot, head } => {
                        let times = self.marks[*slot].as_ref().map_or(0, |count| count.sp);
                        self.count(*slot, times + 1, &saves);
                        pc = *head;
                    }
                    Inst::Times {
                        slot,
                        min,
                        max,
                        greedy,
                        exit,
                    } => {
                        let count = self.marks[*slot as usize].as_ref();
                        let times = count.map_or(0, |count| count.sp);
                        let exit = *exit as usize;
                        pc = if times < *min as usize {
                            pc + 1
                        } else if *max != u32::MAX && times >= *max as usize {
                            exit
                        } else {
                            let (prefer, alt) = if *greedy {
                                (pc + 1, exit)
                            } else {
                                (exit, pc + 1)
                            };
                            self.push(alt, 0, sp, &saves, &frames, Retry::Once);
                            prefer
                        };
                    }
                    Inst::Progress {
                        slot,
                        exit,
                        captures,
                    } => {
                        let mark = self.marks[*slot].as_ref();
                        let stalled =
                            mark.is_some_and(|mark| mark.sp == sp && same(&mark.saves, &saves));
                        // An iteration that did not stop completed. Onigmo does not roll a
                        // *completed* iteration's captures back when the loop
                        // later backtracks out of it — which is why
                        // `/^(()|a)*?$/ =~ "aa"` leaves `$2` as `""` and not
                        // nil, even though the path that set it was abandoned.
                        // Rolling back *within* an iteration still happens:
                        // `/((a)x|a)*/ =~ "aa"` leaves `$2` nil, because
                        // `(a)x` failed before this point was ever reached.
                        //
                        // So the commit is here, at the bottom of the
                        // iteration, and it reaches exactly the alternatives
                        // this iteration opened: everything the mark did not
                        // already see.
                        //
                        // ponytail: visits every surviving alternative, so a
                        // body with many alternatives pays per iteration — a
                        // reference count each, now the captures are shared.
                        // Onigmo instead pushes a restore record only for the
                        // groups that need one; do the same if a real pattern
                        // makes this the hot path.
                        if let Some(mark) = mark.filter(|_| *captures) {
                            for entry in self.stack.iter_mut().skip(mark.depth) {
                                // Even with nothing under it, or a loop that
                                // stops here: reached another way, the same
                                // point would have had something to write to.
                                entry.leaks = true;
                                if !stalled {
                                    entry.saves = Rc::clone(&saves);
                                }
                            }
                        }
                        pc = if stalled { *exit } else { pc + 1 };
                    }
                    Inst::Jump(target) => pc = *target,
                    Inst::IfMatched { group, no } => {
                        pc = match capture(&saves, *group) {
                            Some(_) => pc + 1,
                            None => *no,
                        };
                    }
                    Inst::Keep => {
                        set(&mut saves, 0, Some(sp));
                        if program.history {
                            self.ctx.history.push(Event::Save { slot: 0, at: sp });
                        }
                        pc += 1;
                    }
                    Inst::Split { prefer, alt, point } => {
                        if self.ctx.failed(*point, sp) {
                            break false;
                        }
                        self.push(*alt, *point, sp, &saves, &frames, Retry::Once);
                        pc = *prefer;
                    }
                    Inst::Atomic { start, point } => {
                        if self.ctx.memo.is_some() {
                            if self.ctx.failed(*point, sp) {
                                break false;
                            }
                            let tried = Retry::Tried { upto: sp };
                            self.push(pc, *point, sp, &saves, &frames, tried);
                        }
                        base = self.enter(pc, sp, sp, &saves, &frames, None);
                        pc = *start;
                    }
                    Inst::Look {
                        behind,
                        negate,
                        start,
                        point,
                        ..
                    } => {
                        if self.ctx.failed(*point, sp) {
                            break *negate;
                        }
                        if self.ctx.failed(*point + 1, sp) {
                            break !*negate;
                        }
                        let from = match behind.map(|behind| behind.width(haystack)) {
                            // Too short a subject behind: no match there.
                            Some(Some(chars)) => match haystack.step_back(sp, chars) {
                                Some(from) => from,
                                None => break *negate,
                            },
                            Some(None) | None => sp,
                        };
                        base = self.enter(pc, sp, from, &saves, &frames, None);
                        pc = *start as usize;
                        sp = from;
                    }
                    Inst::Absent { start } => {
                        let walk = Walk {
                            s: sp,
                            last: haystack.len() as isize,
                            points: Vec::new(),
                            leaked: None,
                        };
                        base = self.enter(pc, sp, sp, &saves, &frames, Some(Box::new(walk)));
                        match self.stroll(&mut saves, &mut frames) {
                            Some(next) => (pc, sp) = (*start, next),
                            None => {
                                base = self.base();
                                break false;
                            }
                        }
                    }
                }
            };

            if advanced {
                pc += 1;
                continue;
            }

            // The current path died. Take the most recent alternative.
            loop {
                if self.stack.len() == base {
                    // Nothing is left of the sub-program under way, or of the
                    // attempt when there is none.
                    let Some(sub) = self.subs.last_mut() else {
                        self.trail.clear();
                        self.spare = Some(saves);
                        return Ok(None);
                    };
                    undo(&mut self.marks, &mut self.trail, sub.trail);
                    self.ctx.history.truncate(sub.history);
                    let holds = match &program.insts[sub.pc] {
                        Inst::Look {
                            behind,
                            negate,
                            start,
                            point,
                            ..
                        } => {
                            // A body of no one width is tried from the place
                            // before, back to the start.
                            //
                            // ponytail: a walk back to the start of the
                            // subject from every place, for the bodies Onigmo
                            // refuses and a class that folds to a string under
                            // `/i`. Refuse the first as Onigmo does, and give
                            // the second a look-behind for each width.
                            if sub.from > 0
                                && behind.is_some_and(|behind| behind.width(haystack).is_none())
                            {
                                sub.from = haystack.enc.char_start_before(haystack.bytes, sub.from);
                                saves = Rc::clone(&sub.saves);
                                frames.clone_from(&sub.frames);
                                pc = *start as usize;
                                sp = sub.from;
                                break;
                            }
                            self.ctx.fails(*point, sub.sp);
                            *negate
                        }
                        Inst::Absent { start } => match self.stroll(&mut saves, &mut frames) {
                            Some(next) => {
                                (pc, sp) = (*start, next);
                                break;
                            }
                            None => {
                                base = self.base();
                                continue;
                            }
                        },
                        _ => false,
                    };
                    let sub = self.subs.pop().expect("the same sub-program");
                    base = self.base();
                    if holds {
                        pc = sub.pc + 1;
                        sp = sub.sp;
                        saves = sub.saves;
                        frames = sub.frames;
                        break;
                    }
                    continue;
                }
                let remembers = self.ctx.memo.is_some();
                let mut last = false;
                let top = self.stack.last_mut().expect("more than the base");
                match top.kind {
                    Retry::Once if !remembers => {
                        let entry = self.stack.pop().expect("the entry just seen");
                        pc = entry.pc as usize;
                        sp = entry.sp;
                        saves = entry.saves;
                        frames = entry.frames;
                        undo(&mut self.marks, &mut self.trail, entry.trail as usize);
                        self.ctx.history.truncate(entry.history as usize);
                        break;
                    }
                    Retry::Once => {
                        if self.ctx.failed(top.point, top.sp) {
                            self.stack.pop();
                            continue;
                        }
                        top.kind = Retry::Tried { upto: top.sp };
                    }
                    Retry::Run { floor } if !remembers => {
                        if top.sp <= floor {
                            self.stack.pop();
                            continue;
                        }
                        top.leaks = false;
                        top.sp = run_back(haystack, floor, top.sp);
                        last = top.sp <= floor;
                        self.ctx.step()?;
                    }
                    Retry::Run { floor } => {
                        if self.ctx.keeps(top.leaks) {
                            self.ctx.fails(top.point, top.sp);
                        }
                        top.leaks = false;
                        let mut back = top.sp;
                        while back > floor {
                            back = run_back(haystack, floor, back);
                            if !self.ctx.failed(top.point, back) {
                                break;
                            }
                            self.ctx.step()?;
                        }
                        if back == top.sp || self.ctx.failed(top.point, back) {
                            self.stack.pop();
                            continue;
                        }
                        top.sp = back;
                    }
                    Retry::Tried { upto } => {
                        if self.ctx.keeps(top.leaks) {
                            for at in top.sp..=upto {
                                self.ctx.fails(top.point, at);
                            }
                        }
                        self.stack.pop();
                        continue;
                    }
                }
                // The point stays, unless that was the last of it, and this is
                // what it says to try next.
                pc = top.pc as usize;
                sp = top.sp;
                saves = Rc::clone(&top.saves);
                frames.clone_from(&top.frames);
                let (trail, history) = (top.trail as usize, top.history as usize);
                if last {
                    self.stack.pop();
                }
                undo(&mut self.marks, &mut self.trail, trail);
                self.ctx.history.truncate(history);
                break;
            }
        }
    }

    /// The captures an attempt starts with.
    fn no_captures(&mut self) -> Saves {
        if let Some(mut spare) = self.spare.take()
            && let Some(slots) = Rc::get_mut(&mut spare)
        {
            slots.fill(None);
            return spare;
        }
        std::iter::repeat_n(None, (self.program.groups + 1) * 2).collect()
    }

    /// Where the sub-program under way starts on the stack.
    fn base(&self) -> usize {
        self.subs.last().map_or(0, |sub| sub.base)
    }

    /// Keep `count` in a loop's mark, undone like any other on coming back.
    fn count(&mut self, slot: usize, count: usize, saves: &Saves) {
        let mark = Mark {
            sp: count,
            saves: Rc::clone(saves),
            depth: 0,
        };
        let old = self.marks[slot].replace(mark);
        self.trail.push((slot, old));
    }

    #[inline]
    fn push(
        &mut self,
        pc: usize,
        point: u32,
        sp: usize,
        saves: &Saves,
        frames: &Frames,
        kind: Retry,
    ) {
        self.stack.push(Backtrack {
            pc: pc as u32,
            point,
            sp,
            saves: Rc::clone(saves),
            frames: frames.clone(),
            trail: self.trail.len() as u32,
            history: self.ctx.history.len() as u32,
            kind,
            leaks: false,
        });
    }

    /// Begin the sub-program the instruction at `pc` runs, and answer where it
    /// starts on the stack.
    fn enter(
        &mut self,
        pc: usize,
        sp: usize,
        from: usize,
        saves: &Saves,
        frames: &Frames,
        walk: Option<Box<Walk>>,
    ) -> usize {
        self.subs.push(Sub {
            pc,
            sp,
            from,
            base: self.stack.len(),
            trail: self.trail.len(),
            history: self.ctx.history.len(),
            saves: Rc::clone(saves),
            frames: frames.clone(),
            walk,
        });
        self.stack.len()
    }

    /// Take the [`Inst::Run`] at `pc` from `sp`: where to carry on from, with
    /// the shorter runs left to come back to, or `None` when there is nowhere.
    #[inline(always)]
    fn take_run(
        &mut self,
        pc: usize,
        run: &Run,
        sp: usize,
        saves: &Saves,
        frames: &Frames,
    ) -> Result<Option<usize>, Error> {
        if self.ctx.memo.is_some() {
            return self.take_run_remembering(pc, run, sp, saves, frames);
        }
        let min = run.min as usize;
        let max = run.max.map_or(usize::MAX, |max| max as usize);
        let mut end = sp;
        let mut count = 0;
        let mut floor = sp;
        while count < max {
            let Some(width) = self.one_at(run.one, end) else {
                break;
            };
            self.ctx.step()?;
            end += width;
            count += 1;
            if count == min {
                floor = end;
            }
        }
        if count < min {
            return Ok(None);
        }
        if count > min && !run.possessive {
            self.give_back(pc, run.point + 1, floor, end, saves, frames);
        }
        Ok(Some(end))
    }

    /// [`Machine::take_run`] for a match that remembers, which also answers
    /// `None` when the longest run is known to fail and the shorter ones are
    /// to be come back to at once.
    #[cold]
    #[inline(never)]
    fn take_run_remembering(
        &mut self,
        pc: usize,
        run: &Run,
        sp: usize,
        saves: &Saves,
        frames: &Frames,
    ) -> Result<Option<usize>, Error> {
        let &Run {
            one,
            min,
            max,
            possessive,
            point,
        } = run;
        let after = point + 1;
        let open = max.is_none();
        let min = min as usize;
        let max = max.map_or(usize::MAX, |max| max as usize);
        if self.ctx.failed(point, sp) {
            return Ok(None);
        }
        let start = sp;
        let mut end = sp;
        let mut count = 0;
        let mut floor = sp;
        while count < max {
            let Some(width) = self.one_at(one, end) else {
                break;
            };
            self.ctx.step()?;
            // A run from the next place on that failed went every way this one
            // would past it.
            let known = open && min <= 1 && self.ctx.failed(point, end + width);
            if known && possessive {
                self.ctx.fails(point, start);
                return Ok(None);
            }
            if known && min == 0 {
                break;
            }
            end += width;
            count += 1;
            if count == min {
                floor = end;
            }
            if known {
                break;
            }
        }
        if count < min {
            return Ok(None);
        }
        // Without a bound, a run from any place in this one ends here too.
        let upto = if open { end } else { start };
        self.push(pc, point, start, saves, frames, Retry::Tried { upto });
        if possessive {
            return Ok(Some(end));
        }
        self.give_back(pc, after, floor, end, saves, frames);
        if !self.haystack.enc.multibyte_coded() {
            return Ok((!self.ctx.failed(after, end)).then_some(end));
        }
        self.push(pc + 1, after, end, saves, frames, Retry::Once);
        Ok(None)
    }

    /// The points a run that took `floor..end` comes back to, each one
    /// character shorter: one point that gives a character back each time,
    /// where the encoding steps back cheaply. In the multibyte encodings
    /// stepping back reads forward from the last byte that can only start a
    /// character, which in a long run of them is the run's start, so there
    /// each place gets a point of its own, as a loop's `Split`s would have
    /// pushed.
    fn give_back(
        &mut self,
        pc: usize,
        point: u32,
        floor: usize,
        end: usize,
        saves: &Saves,
        frames: &Frames,
    ) {
        let haystack = self.haystack;
        if !haystack.enc.multibyte_coded() {
            self.push(pc + 1, point, end, saves, frames, Retry::Run { floor });
            return;
        }
        let mut at = floor;
        while at < end {
            self.push(pc + 1, point, at, saves, frames, Retry::Once);
            at += haystack.next_char(at).map_or(1, |(_, width)| width);
        }
    }

    /// The width of the character at `sp`, if `one` matches it.
    #[inline(always)]
    fn one_at(&self, one: One, sp: usize) -> Option<usize> {
        let haystack = self.haystack;
        let (c, width) = haystack.next_char(sp)?;
        let held = match one {
            One::Char { ch, icase } => chars_equal(c, ch, icase, haystack.enc),
            One::Any { nl } => nl || c != '\n',
            One::Class(index) => self.program.classes[index as usize].holds(c, haystack.enc),
        };
        held.then_some(width)
    }

    /// The next place the absent group under way tries its pattern from, with
    /// the captures and calls as they were. When there is none left the group
    /// is done: every place its stretch may end is a point on the stack, the
    /// longest on top, to come back to at once.
    fn stroll(&mut self, saves: &mut Saves, frames: &mut Frames) -> Option<usize> {
        let sub = self.subs.last_mut().expect("the absent group under way");
        let walk = sub.walk.as_mut().expect("an absent group's walk");
        let next = walk.next(self.haystack, sub.sp);
        *saves = Rc::clone(&sub.saves);
        frames.clone_from(&sub.frames);
        if next.is_some() {
            return next;
        }
        let sub = self.subs.pop().expect("the same absent group");
        let walk = sub.walk.expect("the same walk");
        let saves = walk.leaked.as_ref().unwrap_or(&sub.saves);
        for point in walk.points {
            self.push(sub.pc + 1, 0, point, saves, frames, Retry::Once);
        }
        None
    }
}

impl Behind {
    /// How many characters back the body starts, in this subject.
    fn width(self, haystack: Subject<'_>) -> Option<usize> {
        let width = if haystack.enc.unicode() {
            self.unicode
        } else {
            self.other
        };
        width.map(|width| width as usize)
    }
}

/// `(?~absent)`, under way: every place the stretch from its origin may end,
/// shortest first, and the captures the absent pattern leaked.
///
/// Onigmo's `OP_ABSENT`, step for step. It walks forward a character at a
/// time, and at each place `s` it has not ruled out it notes `s` as an end,
/// then tries the absent pattern from `s` over the whole subject. A match
/// of it that ends at `e` rules out every end from the character before
/// `e` on, so no stretch holds all of it. That is why `"foo".scan(/(?~foo)/)`
/// is `["fo", "o", ""]`. An empty match of it right at the origin rules out
/// everything, the origin too, so `(?~)` matches nowhere — except at the end
/// of the subject, where Onigmo matches `""` without trying it:
/// `"ab".scan(/(?~)/)` is `[""]`, found at 2. Measured.
///
/// The absent pattern's captures are not undone: `/(?~(b))/ =~ "abc"`
/// leaves `$1` as `"b"`, because Onigmo keeps a capture outside the stack
/// it pops. Here the last match of it stands.
///
/// ponytail: tries the absent pattern once per character after the origin,
/// so a long stretch costs its length times the pattern. Onigmo does the
/// same work; a pattern that makes it the hot path wants a literal scan.
struct Walk {
    /// The place to try next.
    s: usize,
    /// The last place a stretch may end, signed because a match right at the
    /// origin puts it before the subject's first byte.
    last: isize,
    points: Vec<usize>,
    leaked: Option<Saves>,
}

impl Walk {
    /// The next place to try the absent pattern from, or `None` when `points`
    /// is all there is.
    fn next(&mut self, haystack: Subject<'_>, origin: usize) -> Option<usize> {
        let s = self.s;
        let here = s as isize;
        if origin >= haystack.len() {
            self.points.push(origin);
            return None;
        }
        if s > origin && origin as isize > self.last {
            self.points.clear();
            return None;
        }
        if s > origin && here >= self.last {
            if here == self.last {
                self.points.push(s);
            }
            return None;
        }
        self.points.push(s);
        self.s = s + haystack.next_char(s).map_or(1, |(_, width)| width);
        Some(s)
    }
}

/// Put the loop marks back as they were when the trail was this long.
fn undo(marks: &mut [Option<Mark>], trail: &mut Trail, len: usize) {
    if trail.len() > len {
        for (slot, old) in trail.drain(len..).rev() {
            marks[slot] = old;
        }
    }
}

/// What `group` last captured.
fn capture(saves: &Saves, group: usize) -> Option<(usize, usize)> {
    let edge = |slot: usize| saves.get(slot).copied().flatten();
    edge(group * 2).zip(edge(group * 2 + 1))
}

/// Where a backreference to `text` ends, if it matches at `sp`. One to a group
/// that never matched fails, rather than matching the empty string, and so
/// does one to a recursive group whose start is newer than its end,
/// mid-recursion: that pair holds no text.
fn backref(
    haystack: Subject<'_>,
    sp: usize,
    text: Option<(usize, usize)>,
    icase: bool,
) -> Option<usize> {
    let (start, end) = text.filter(|(start, end)| start <= end)?;
    text_at(haystack, sp, &haystack.bytes[start..end], icase)
}

/// Where the character before `end` starts, in a run [`Inst::Run`] read
/// forward from `floor`: a step back, checked against the width read forward,
/// because a byte of broken UTF-8 reads forward as one character and a stray
/// continuation byte steps back past it. When they disagree, the run is read
/// forward again from `floor`.
fn run_back(haystack: Subject<'_>, floor: usize, end: usize) -> usize {
    let back = haystack.enc.char_start_before(haystack.bytes, end);
    if back >= floor
        && haystack
            .next_char(back)
            .is_some_and(|(_, width)| back + width == end)
    {
        return back;
    }
    let mut at = floor;
    loop {
        let next = at + haystack.next_char(at).map_or(1, |(_, width)| width);
        if next >= end {
            return at;
        }
        at = next;
    }
}

/// Write one capture slot, copying the captures first only if a backtrack
/// point or a loop mark still holds them, and not at all if the slot already
/// says `at`: a write that changes nothing must not cost a copy.
fn set(saves: &mut Saves, slot: usize, at: Option<usize>) {
    if saves[slot] != at {
        Rc::make_mut(saves)[slot] = at;
    }
}

/// Whether two sets of captures agree: the same allocation always does, which
/// is the usual answer at the bottom of a loop iteration that wrote nothing.
fn same(a: &Saves, b: &Saves) -> bool {
    Rc::ptr_eq(a, b) || a == b
}

/// Where a called group opened, for the close at `group`'s current depth, and
/// where in the history that is: the latest start not already paired with a
/// later end. Onigmo's `STACK_GET_MEM_START`, but for stepping over what a
/// later end holds, which it walks through: a recursion as deep as the subject
/// closes once per level.
fn rec_start(history: &[Event], group: usize) -> Option<(usize, usize)> {
    let mut index = history.len();
    while index > 0 {
        index -= 1;
        match history[index] {
            Event::Close { slot, start, .. } if slot == group * 2 + 1 => index = start,
            Event::Save { slot, at } if slot == group * 2 => return Some((index, at)),
            _ => {}
        }
    }
    None
}

/// The capture `group` last took `level` calls from here: Onigmo's
/// `backref_match_at_nested_level`, which walks back counting a call it
/// leaves as one level out and a return it crosses as one level in.
fn level_capture(history: &[Event], group: usize, level: isize) -> Option<(usize, usize)> {
    let mut here = 0isize;
    let mut end = None;
    for event in history.iter().rev() {
        match *event {
            Event::Call => here -= 1,
            Event::Return => here += 1,
            Event::Save { slot, at } | Event::Close { slot, at, .. } if here == level => {
                if slot == group * 2 + 1 {
                    end = Some(at);
                } else if slot == group * 2
                    && let Some(end) = end
                {
                    return Some((at, end));
                }
            }
            Event::Save { .. } | Event::Close { .. } => {}
        }
    }
    None
}

/// The bytes a pattern runs over, and how to read characters out of them.
#[derive(Clone, Copy)]
pub struct Subject<'a> {
    pub bytes: &'a [u8],
    pub enc: Encoding,
}

impl Subject<'_> {
    fn len(&self) -> usize {
        self.bytes.len()
    }

    /// The character at `sp` and how many bytes it takes. A byte that does
    /// not start a valid character is never handed over by the VM, which
    /// refuses a broken subject before matching; it reads as one character
    /// that matches nothing a pattern can spell.
    pub(crate) fn next_char(&self, sp: usize) -> Option<(char, usize)> {
        self.enc.decode(self.bytes.get(sp..)?)
    }

    /// How wide the newline at `at` is, or `None` when there is none.
    fn newline(&self, at: usize) -> Option<usize> {
        match self.enc {
            Encoding::Wide(_) => self
                .next_char(at)
                .filter(|&(c, _)| c == '\n')
                .map(|(_, width)| width),
            _ => (self.bytes.get(at) == Some(&b'\n')).then_some(1),
        }
    }

    /// Whether the character before `at` is a newline.
    fn after_newline(&self, at: usize) -> bool {
        let unit = match self.enc {
            Encoding::Wide(wide) => wide.unit(),
            _ => 1,
        };
        at >= unit && self.newline(at - unit).is_some()
    }

    /// Where `chars` characters before `sp` start, if there are that many.
    fn step_back(&self, mut sp: usize, chars: usize) -> Option<usize> {
        for _ in 0..chars {
            if sp == 0 {
                return None;
            }
            sp = self.enc.char_start_before(self.bytes, sp);
        }
        Some(sp)
    }

    /// The character that ends at `sp`. In EUC-JP and Shift_JIS that means
    /// reading forward from somewhere known, because a trail byte can also be
    /// a lead, or an `a`.
    fn prev_char(&self, sp: usize) -> Option<char> {
        if sp == 0 {
            return None;
        }
        let from = self.enc.char_start_before(self.bytes, sp);
        self.next_char(from).map(|(c, _)| c)
    }
}

/// What a character past ASCII is to the classes and the case folds, which is
/// a property of the encoding it was read in.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    /// ASCII, in any encoding, or anything in UTF-8, UTF-16 and UTF-32:
    /// Unicode's classes.
    Unicode,
    /// A byte of BINARY: no class, no case — Onigmo's ASCII-8BIT answers
    /// false for every ctype above `0x7f`, even though the `char` it is
    /// carried as here would say otherwise.
    Byte,
    /// A byte of a single-byte encoding with a table: the table's classes.
    Single(Charset, u8),
    /// A character past ASCII of a multibyte encoding other than UTF-8: word,
    /// graph and print, and nothing else; a case only by the encoding's own
    /// arithmetic, in EUC-JP and Shift_JIS.
    Multibyte,
}

fn kind(c: char, enc: Encoding) -> Kind {
    if c.is_ascii() {
        return Kind::Unicode;
    }
    match enc {
        Encoding::Utf8 | Encoding::Wide(_) => Kind::Unicode,
        Encoding::Binary => Kind::Byte,
        Encoding::Single(set) => Kind::Single(set, u8::try_from(u32::from(c)).unwrap_or(0xff)),
        // GBK's and CP949's `80` is a character alone, in no class.
        _ if enc.lone_byte(c) => Kind::Byte,
        _ => Kind::Multibyte,
    }
}

/// A carried character as the byte it is in a single-byte encoding.
fn byte(c: char) -> Option<u8> {
    u8::try_from(u32::from(c)).ok()
}

/// Whether the subject's `a` matches the pattern's `b`.
///
/// In a single-byte encoding with a table the cases are the table's. A
/// literal's are not symmetric — Windows-1251's `/\x80/i` matches `"\x90"`,
/// and `/\x90/i` does not match `"\x80"` — and reach into ASCII: ISO-8859-9's
/// `/i/i` matches `İ`. A class's are fewer: `/[\x80\x81]/i` does not match
/// `"\x90"`, nor `/[h-j]/i` `İ`: that is [`any_other_case`], since Onigmo
/// folds a literal by one map and a class by another (#372). ASCII's own cases
/// are Unicode's.
fn chars_equal(a: char, b: char, icase: bool, enc: Encoding) -> bool {
    if a == b {
        return true;
    }
    if !icase {
        return false;
    }
    if let Encoding::Single(set) = enc
        && !(a.is_ascii() && b.is_ascii())
    {
        let table = set.table();
        return byte(a)
            .zip(byte(b))
            .is_some_and(|(a, b)| table.literal_folds(b, a));
    }
    if kind(a, enc) == Kind::Multibyte || kind(b, enc) == Kind::Multibyte {
        return enc.other_case(a) == Some(b);
    }
    if kind(a, enc) != Kind::Unicode || kind(b, enc) != Kind::Unicode {
        return false;
    }
    // Unicode's full case folding, measured from CRuby (#788): two
    // characters match when they fold alike, which is how Onigmo's tables
    // relate `ß` to `ẞ` and `s` to `ſ`. A fold of several characters
    // matching several characters is the compiler's business, not this one.
    if a.is_ascii() && b.is_ascii() {
        return a.eq_ignore_ascii_case(&b);
    }
    fold::fold(a) == fold::fold(b)
}

/// Whether `test` holds for some other case of the subject's `c`: some
/// character a pattern could spell that matches `c` under `/i`.
fn any_other_case(c: char, enc: Encoding, test: impl FnMut(char) -> bool) -> bool {
    if let Encoding::Single(set) = enc {
        let ascii = c.is_ascii_alphabetic().then(|| {
            if c.is_ascii_lowercase() {
                c.to_ascii_uppercase()
            } else {
                c.to_ascii_lowercase()
            }
        });
        let table = byte(c)
            .into_iter()
            .flat_map(|b| set.table().class_partners(b));
        return ascii.into_iter().chain(table.map(char::from)).any(test);
    }
    match kind(c, enc) {
        Kind::Byte | Kind::Single(..) => false,
        Kind::Multibyte => enc.other_case(c).is_some_and(test),
        // `s` is `ſ`'s other case in Unicode alone: no other encoding here holds
        // the characters past ASCII that Unicode folds to its letters.
        Kind::Unicode => fold::same_fold(fold::fold(c))
            .filter(|&other| other != c && (enc.unicode() || other.is_ascii()))
            .any(test),
    }
}

/// Where a backreference to `text` ends if it matches at `sp`.
///
/// Under `/i` a character and its other case need not be as long, so the
/// match need not be either: `/(?i)(ß)\1/` takes all of `"ßẞ"`. Onigmo still
/// asks for as many bytes after `sp` as the capture holds before it compares
/// anything, so `/(?i)(ẞ)\1/` misses `"ẞß"` and finds `"ẞßx"`, measured.
fn text_at(haystack: Subject<'_>, sp: usize, text: &[u8], icase: bool) -> Option<usize> {
    let rest = &haystack.bytes[sp..];
    if !icase {
        return rest.starts_with(text).then_some(sp + text.len());
    }
    if rest.len() < text.len() {
        return None;
    }
    let want = Subject {
        bytes: text,
        enc: haystack.enc,
    };
    let (mut at, mut got) = (0, sp);
    // Both sides are the subject's, so the fold is taken either way round:
    // Windows-1251's `(.)\1` matches `"\x90\x80"` as well as `"\x80\x90"`.
    while let Some((w, width)) = want.next_char(at) {
        match haystack.next_char(got) {
            Some((c, used))
                if chars_equal(c, w, true, haystack.enc)
                    || chars_equal(w, c, true, haystack.enc) =>
            {
                got += used;
            }
            _ => return None,
        }
        at += width;
    }
    Some(got)
}

/// Whether `\b` takes `c` as a word character: `[[:word:]]`'s answer in UTF-8,
/// where `\w` is ASCII's alone, the encoding's own table in the single-byte
/// encodings that have one, and every multibyte character in the multibyte
/// encodings past UTF-8. Under `(?a)`, `ascii`, only ASCII's word characters
/// are, in every encoding. Measured.
///
/// Onigmo reads a character below U+0100 from ISO-8859-1's table here and from
/// Unicode's in a bracket, and they differ on the superscripts and fractions:
/// `/\b/` finds an edge in `"²"`, and `/[[:word:]]/` nothing.
fn is_word(c: char, enc: Encoding, ascii: bool) -> bool {
    if c.is_ascii() {
        return c.is_ascii_alphanumeric() || c == '_';
    }
    !ascii
        && match kind(c, enc) {
            Kind::Unicode => matches!(c, '²' | '³' | '¹' | '¼' | '½' | '¾') || in_ranges(WORD, c),
            Kind::Single(set, b) => set.table().word(b),
            Kind::Multibyte => true,
            Kind::Byte => false,
        }
}

fn anchor_holds(anchor: Anchor, haystack: Subject<'_>, sp: usize, start: usize) -> bool {
    match anchor {
        Anchor::TextStart => sp == 0,
        Anchor::TextEnd => sp == haystack.len(),
        Anchor::TextEndNewline => {
            sp == haystack.len()
                || haystack
                    .newline(sp)
                    .is_some_and(|width| sp + width == haystack.len())
        }
        Anchor::MatchStart => sp == start,
        // Always a line anchor, with no flag to say otherwise. The difference
        // from Rust's dialect, and half the reason this engine exists.
        //
        // The end of the subject is not the start of a line even when the
        // subject ends in a newline: "does not match ^ after trailing \n".
        Anchor::LineStart => sp == 0 || (sp < haystack.len() && haystack.after_newline(sp)),
        Anchor::LineEnd => sp == haystack.len() || haystack.newline(sp).is_some(),
        Anchor::WordBoundary { negated, ascii } => {
            let word = |c| is_word(c, haystack.enc, ascii);
            let before = haystack.prev_char(sp).is_some_and(word);
            let after = haystack.next_char(sp).is_some_and(|(c, _)| word(c));
            (before != after) != negated
        }
    }
}

/// Whether a pattern's class matches `c`, given what `folds_as_literal`
/// answered for it when the pattern was compiled.
fn class_holds(class: &Class, only: Option<char>, c: char, enc: Encoding) -> bool {
    match only {
        Some(only) => chars_equal(c, only, true, enc),
        None => class_matches(class, c, enc),
    }
}

/// The character an `/i` class folds as. Onigmo compiles a class whose set
/// is one character, `[\x80]`, `[i-i]`, `[[\x80]]`, `[\x80\x80]` or
/// `[\x80-\x81&&\x80]`, as that character, so it folds as a literal does;
/// a nested class is merged into its parent first, so `[[\x80]\x81]` folds
/// as a class.
fn folds_as_literal(class: &Class) -> Option<char> {
    if !class.icase {
        return None;
    }
    match char_set(class).as_deref() {
        Some(&[(only, high)]) if only == high => Some(only),
        _ => None,
    }
}

/// A class's set before case folding, as sorted, merged inclusive intervals,
/// when it is spelled with characters and ranges alone: `None` for a negated
/// part or one holding a `\w` or `[:alpha:]`.
fn char_set(class: &Class) -> Option<Vec<(char, char)>> {
    if class.negated {
        return None;
    }
    let mut set = Vec::new();
    for item in &class.items {
        match item {
            ClassItem::Char(c) => set.push((*c, *c)),
            ClassItem::Range(low, high) => set.push((*low, *high)),
            ClassItem::Nested(inner) => set.extend(char_set(inner)?),
            ClassItem::Perl(..)
            | ClassItem::Posix(..)
            | ClassItem::AsciiPosix(..)
            | ClassItem::Word(..)
            | ClassItem::Property(..) => return None,
        }
    }
    let mut set = merged(set);
    for other in &class.intersect {
        let other = char_set(other)?;
        set = merged(
            set.iter()
                .flat_map(|&(low, high)| other.iter().map(move |&(l, h)| (low.max(l), high.min(h))))
                .collect(),
        );
    }
    Some(set)
}

fn merged(mut set: Vec<(char, char)>) -> Vec<(char, char)> {
    set.retain(|(low, high)| low <= high);
    set.sort_unstable();
    let mut out: Vec<(char, char)> = Vec::with_capacity(set.len());
    for (low, high) in set {
        match out.last_mut() {
            Some(last) if (low as u32) <= (last.1 as u32).saturating_add(1) => {
                last.1 = last.1.max(high)
            }
            _ => out.push((low, high)),
        }
    }
    out
}

/// Whether a class matches `c`. Under `/i` Onigmo makes the whole class's set
/// first, nested and intersected parts and their `^`s in it, and then adds the
/// other cases of what is there: `/(?i)[A-Z&&[a-z]]/` matches nothing, since
/// no character is in both. The outer `^` comes last.
fn class_matches(class: &Class, c: char, enc: Encoding) -> bool {
    let mut held = class_body(class, c, enc, false);
    if !held && class.icase {
        held = any_other_case(c, enc, |folded| {
            // A fold between ASCII and past it — `s` and `ſ`, `k` and `K` —
            // does not reach through `\w`, `[:word:]`, `[:ascii:]` or a bracket
            // under `(?a)`, which Onigmo leaves out of the class it checks
            // those against (`i_apply_case_fold`'s `asc_cc`): `/(?i)[\W]/`
            // misses `"s"`.
            class_body(class, folded, enc, false)
                && (folded.is_ascii() == c.is_ascii() || class_body(class, folded, enc, true))
        });
    }
    held != class.negated
}

/// Whether `c` is in the set `class` spells, before any case folding and its
/// own `^`; `crossing` leaves out the items [`class_matches`] names.
///
/// `[a-z&&[^b]]`: every intersected branch has to agree, and the `^` negates
/// the *whole* class including the intersection. Onigmo's precedence, and the
/// reason `[a-z&&[^d-i&&[^d-f]]]+` matches "abcdef" rather than "abc" —
/// `regexp_spec.rb`, "supports character class composition".
fn class_body(class: &Class, c: char, enc: Encoding, crossing: bool) -> bool {
    let nested = |inner: &Class| class_body(inner, c, enc, crossing) != inner.negated;
    class.items.iter().any(|item| match item {
        ClassItem::Nested(inner) => nested(inner),
        ClassItem::Perl(Perl::Word, _)
        | ClassItem::Posix(Posix::Word | Posix::Ascii, _)
        | ClassItem::AsciiPosix(..)
            if crossing =>
        {
            false
        }
        item => item_matches(item, c, enc),
    }) && class.intersect.iter().all(nested)
}

fn item_matches(item: &ClassItem, c: char, enc: Encoding) -> bool {
    match item {
        ClassItem::Char(want) => c == *want,
        ClassItem::Range(low, high) => (*low..=*high).contains(&c),
        ClassItem::Perl(perl, negated) => {
            let held = match kind(c, enc) {
                Kind::Single(set, b) => set.table().perl(*perl, b),
                _ => perl_matches(*perl, c),
            };
            held != *negated
        }
        ClassItem::Posix(posix, negated) => {
            let held = match kind(c, enc) {
                Kind::Unicode => posix_matches(*posix, c),
                Kind::Byte => false,
                Kind::Single(set, b) => set.table().posix(*posix, b),
                Kind::Multibyte => matches!(posix, Posix::Word | Posix::Graph | Posix::Print),
            };
            held != *negated
        }
        ClassItem::Word(negated) => is_word(c, enc, false) != *negated,
        // `(?a)` cuts a bracket down to ASCII before its `^`, so `[[:^alpha:]]`
        // still matches `あ`. In a single-byte encoding with a table it does
        // that to three of them only: `/(?a)[[:alpha:]]/` matches ISO-8859-1's
        // `é`, and `/(?a)[[:word:]]/` does not. Measured.
        ClassItem::AsciiPosix(posix, negated) => {
            let cut = !matches!(kind(c, enc), Kind::Single(..))
                || matches!(posix, Posix::Word | Posix::Graph | Posix::Print);
            let held =
                (c.is_ascii() || !cut) && item_matches(&ClassItem::Posix(*posix, false), c, enc);
            held != *negated
        }
        // Only a UTF-8 pattern holds a property, and a character of another
        // encoding has none of them.
        ClassItem::Property(property, negated) => {
            let held = kind(c, enc) == Kind::Unicode && crate::property::contains(*property, c);
            held != *negated
        }
        ClassItem::Nested(inner) => class_body(inner, c, enc, false) != inner.negated,
    }
}

/// `\w`, `\d`, `\s`, `\h` — ASCII, always. Rust's `regex` crate makes these
/// Unicode-aware, which is one of the divergences `scripts/regexp-oracle.rb`
/// measured and this engine exists to avoid.
fn perl_matches(kind: Perl, c: char) -> bool {
    match kind {
        Perl::Word => c.is_ascii_alphanumeric() || c == '_',
        Perl::Digit => c.is_ascii_digit(),
        Perl::Space => matches!(c, ' ' | '\t' | '\n' | '\r' | '\x0b' | '\x0c'),
        Perl::Hex => c.is_ascii_hexdigit(),
    }
}

// The nine brackets whose meaning depends on Unicode data, as sorted range
// tables generated from the measured `tests/posix.txt`.
//
// Six of them `char`'s predicates cannot express: they are unions Rust chose
// for Rust's purposes, and Onigmo's are different ones — `Nd` alone rather than
// `Nd + Nl + No`, `P*` rather than "not anything else", "assigned minus `C*`"
// rather than "not a control" (#180). The other three, `alpha`, `upper` and
// `lower`, are the same properties `char` reads, but of the Unicode version the
// Rust toolchain ships rather than the one CRuby's Onigmo was built against,
// and Rust 1.100 moved past it. See `build.rs` for why this is generated from a
// measurement rather than taken from a Unicode-tables crate.
include!(concat!(env!("OUT_DIR"), "/posix_tables.rs"));

/// Whether a sorted, disjoint range table contains `c`.
pub(crate) fn in_ranges(ranges: &[(u32, u32)], c: char) -> bool {
    let c = c as u32;
    ranges
        .binary_search_by(|&(low, high)| {
            if c < low {
                std::cmp::Ordering::Greater
            } else if c > high {
                std::cmp::Ordering::Less
            } else {
                std::cmp::Ordering::Equal
            }
        })
        .is_ok()
}

/// The POSIX brackets, which unlike the shorthands *are* Unicode-aware — the
/// same divergence in the other direction.
///
/// Five of the fourteen are exact on `char`'s own predicates and stay there:
/// cheaper than a binary search, and #178's audit measured them as agreeing on
/// every one of the 1,114,112 scalar values. The other nine are the tables
/// above: six because the unions Onigmo means are not ones `char` exposes, and
/// three because `char`'s answer follows the toolchain's Unicode version and
/// Onigmo's does not.
fn posix_matches(kind: Posix, c: char) -> bool {
    match kind {
        Posix::Alpha => in_ranges(ALPHA, c),
        Posix::Digit => in_ranges(DIGIT, c),
        Posix::Alnum => in_ranges(ALNUM, c),
        Posix::Upper => in_ranges(UPPER, c),
        Posix::Lower => in_ranges(LOWER, c),
        Posix::Space => c.is_whitespace(),
        // Onigmo's `blank` is horizontal space: tab plus every Zs. Small
        // enough to write out, and measured — `posix.txt`'s `blank` line is
        // this list. `char::is_whitespace` is the near miss it replaces: that
        // is Zs *plus* the line separators, so it says true for `\n`.
        Posix::Blank => {
            c == '\t'
                || matches!(
                    c,
                    '\u{20}' | '\u{a0}' | '\u{1680}' | '\u{2000}'
                        ..='\u{200a}' | '\u{202f}' | '\u{205f}' | '\u{3000}'
                )
        }
        Posix::Print => in_ranges(PRINT, c),
        Posix::Graph => in_ranges(GRAPH, c),
        Posix::Cntrl => c.is_control(),
        Posix::XDigit => c.is_ascii_hexdigit(),
        Posix::Word => in_ranges(WORD, c),
        Posix::Ascii => c.is_ascii(),
        Posix::Punct => in_ranges(PUNCT, c),
    }
}

/// The POSIX brackets, replayed against CRuby over every scalar value.
///
/// A unit test rather than one under `tests/` because the thing being checked
/// is [`posix_matches`] itself: going through the public API would compile a
/// pattern and run the machine 1.1 million times per bracket, which is the same
/// answer two orders of magnitude more slowly.
#[cfg(test)]
mod posix_oracle {
    use super::{Posix, posix_matches};

    /// Measured by `scripts/regexp-oracle.rb --generate`. CI re-checks it.
    const TABLE: &str = include_str!("../tests/posix.txt");

    pub(super) fn kind(name: &str) -> Posix {
        match name {
            "alpha" => Posix::Alpha,
            "digit" => Posix::Digit,
            "alnum" => Posix::Alnum,
            "upper" => Posix::Upper,
            "lower" => Posix::Lower,
            "space" => Posix::Space,
            "blank" => Posix::Blank,
            "print" => Posix::Print,
            "graph" => Posix::Graph,
            "cntrl" => Posix::Cntrl,
            "xdigit" => Posix::XDigit,
            "word" => Posix::Word,
            "ascii" => Posix::Ascii,
            "punct" => Posix::Punct,
            other => panic!("posix.txt names a bracket the engine has no variant for: {other}"),
        }
    }

    /// `LO-HI;LO;...` in hex, as a lookup keyed by codepoint.
    fn ruby_set(fields: &str) -> Vec<bool> {
        let mut set = vec![false; 0x11_0000];
        for field in fields.split(';') {
            let (lo, hi) = match field.split_once('-') {
                Some((lo, hi)) => (lo, hi),
                None => (field, field),
            };
            let lo = u32::from_str_radix(lo, 16).expect("hex low bound");
            let hi = u32::from_str_radix(hi, 16).expect("hex high bound");
            for cp in lo..=hi {
                set[cp as usize] = true;
            }
        }
        set
    }

    /// The brackets that still answer differently from CRuby, with the exact
    /// number of codepoints each is wrong about, and why.
    ///
    /// Empty since #180. All six entries that used to be here were the same
    /// failure — `posix_matches` was built on `char`'s predicates, and Rust's
    /// unions of Unicode general categories are not Onigmo's — and all six were
    /// closed at once by generating range tables from this very file.
    ///
    /// Which makes the replay below partly a tautology, and it is worth saying
    /// so plainly: nine of the fourteen brackets are now checked against the
    /// table they were generated from. The oracle that still bites is
    /// `scripts/regexp-oracle.rb --check`, which CI runs against a live CRuby —
    /// if Ruby's answer moves, `posix.txt` moves, the generated tables move with
    /// it, and this test goes on passing because the engine followed. What this
    /// test still catches on its own is the other five, which are `char`
    /// predicates and could drift with a Rust upgrade — as `alpha`, `upper` and
    /// `lower` did when Rust 1.100's newer Unicode tables accepted letters
    /// Onigmo does not know yet (U+A7DD, U+1DF40), which moved those three onto
    /// tables too.
    ///
    /// Nothing is added here to make a run green. The list is printed on every
    /// run, and the test fails if an entry is stale as well as if a new
    /// disagreement appears: a bracket that has been fixed has to leave.
    const KNOWN_DIVERGENCES: &[(&str, usize)] = &[];

    #[test]
    fn every_bracket_agrees_with_cruby_on_every_codepoint() {
        let mut reports = Vec::new();
        let mut found: Vec<(String, usize)> = Vec::new();

        for line in TABLE.lines() {
            if line.starts_with('#') || line.trim().is_empty() {
                continue;
            }
            let Some((name, fields)) = line.split_once('\t') else {
                continue;
            };
            let want = ruby_set(fields);
            let kind = kind(name);

            let mut wrong = 0usize;
            let mut first = Vec::new();
            for cp in 0..=0x10_FFFFu32 {
                // Not a scalar value: neither engine has an answer to compare.
                let Some(c) = char::from_u32(cp) else {
                    continue;
                };
                let got = posix_matches(kind, c);
                if got != want[cp as usize] {
                    wrong += 1;
                    if first.len() < 8 {
                        first.push(format!(
                            "U+{cp:04X} ruby {} engine {}",
                            want[cp as usize], got
                        ));
                    }
                }
            }
            if wrong > 0 {
                found.push((name.to_owned(), wrong));
                reports.push(format!(
                    "[[:{name}:]] disagrees on {wrong} codepoints\n    {}",
                    first.join("\n    ")
                ));
            }
        }

        for (name, count) in KNOWN_DIVERGENCES {
            println!("known divergence, still open (#180): [[:{name}:]] on {count} codepoints");
        }

        // One assertion covers all three ways this list can rot: a bracket that
        // newly disagrees, a bracket that was fixed and not deleted from the
        // list, and a count that drifted because Unicode moved under it.
        let known: Vec<(String, usize)> = KNOWN_DIVERGENCES
            .iter()
            .map(|(n, c)| ((*n).to_owned(), *c))
            .collect();
        assert_eq!(
            found,
            known,
            "the POSIX brackets that disagree with CRuby are not the ones #180 \
             wrote down. Fix the bracket, or fix the list — do not widen it to \
             make a run green.\n\n{}",
            reports.join("\n\n")
        );
    }
}

/// The classes, word boundary and case folds of the characters past ASCII in
/// every single-byte encoding, EUC-JP and Shift_JIS, replayed against CRuby
/// (#339, #372).
///
/// A unit test for the reason [`posix_oracle`] is one: the predicates are what
/// is checked, over every character each encoding has.
#[cfg(test)]
mod encoding_oracle {
    use super::{chars_equal, class_holds, class_matches, folds_as_literal, is_word, item_matches};
    use crate::Encoding;
    use crate::parse::{Class, ClassItem, Perl};
    use std::collections::{BTreeSet, HashMap};

    /// Measured by `scripts/regexp-oracle.rb --generate`. CI re-checks it.
    const TABLE: &str = include_str!("../tests/encodings.txt");

    fn encoding(name: &str) -> Encoding {
        Encoding::single_byte(name)
            .or_else(|| Encoding::multibyte(name))
            .unwrap_or_else(|| {
                panic!("encodings.txt names an encoding the engine does not read: {name}")
            })
    }

    fn single(enc: Encoding) -> bool {
        matches!(enc, Encoding::Binary | Encoding::Single(_))
    }

    /// What a byte does from a state of a `bytes` line.
    #[derive(Clone, Copy, PartialEq, Eq, Debug)]
    enum Move {
        End,
        To(usize),
        Nothing,
    }

    /// A `bytes` line's states: `0: 00-7F A1-FE>1; 1: 40-7E,A1-FE`.
    fn states(field: &str) -> Vec<[Move; 256]> {
        field
            .split("; ")
            .map(|state| {
                let mut row = [Move::Nothing; 256];
                let (_, moves) = state.split_once(": ").expect("a numbered state");
                for group in moves.split(' ') {
                    let (spans, to) = match group.split_once('>') {
                        Some((spans, to)) => (spans, Move::To(to.parse().expect("a state"))),
                        None => (group, Move::End),
                    };
                    for span in spans.split(',') {
                        let (lo, hi) = span.split_once('-').unwrap_or((span, span));
                        for b in hex(lo)..=hex(hi) {
                            row[b as usize] = to;
                        }
                    }
                }
                row
            })
            .collect()
    }

    /// Every byte after every prefix the states reach, checked against the
    /// engine's `char_len` and `is_cut_short`; and every character past ASCII, by its bytes.
    fn walk(
        enc: Encoding,
        states: &[[Move; 256]],
        name: &str,
        wrong: &mut Vec<String>,
    ) -> Vec<Vec<u8>> {
        let mut found = Vec::new();
        let mut prefixes = vec![(Vec::new(), 0)];
        while let Some((mut bytes, state)) = prefixes.pop() {
            for b in 0..=0xff_u8 {
                bytes.push(b);
                let want = match states[state][b as usize] {
                    Move::End => Some(bytes.len()),
                    Move::To(next) => {
                        prefixes.push((bytes.clone(), next));
                        None
                    }
                    Move::Nothing => None,
                };
                let got = enc.char_len(&bytes);
                if got != want {
                    wrong.push(format!(
                        "{name} {bytes:02X?}: ruby {want:?}, engine {got:?}"
                    ));
                }
                let cut = matches!(states[state][b as usize], Move::To(_));
                if enc.is_cut_short(&bytes) != cut {
                    wrong.push(format!("{name} {bytes:02X?}: cut short is {cut}"));
                }
                if want.is_some() && (bytes.len() > 1 || b >= 0x80) {
                    found.push(bytes.clone());
                }
                bytes.pop();
            }
        }
        found.sort();
        found
    }

    /// Every character past ASCII, by its code, read the way a subject is.
    /// GB18030's four-byte codes that no character is assigned are refused
    /// rather than read, so they are not replayed.
    fn characters(enc: Encoding, sequences: Vec<Vec<u8>>) -> Vec<(u32, char)> {
        let sequences = if single(enc) {
            (0x80..=0xff_u8).map(|b| vec![b]).collect()
        } else {
            sequences
        };
        sequences
            .into_iter()
            .filter(|bytes| !enc.uncarried(bytes))
            .map(|bytes| {
                let (c, len) = enc.decode(&bytes).expect("a character");
                assert_eq!(len, bytes.len(), "{bytes:02X?} is one character");
                let code = bytes.iter().fold(0u32, |code, &b| code << 8 | u32::from(b));
                assert_eq!(enc.code(c), code, "{bytes:02X?} keeps its code");
                assert_eq!(enc.char_bytes(c), bytes, "{bytes:02X?} writes back");
                (code, c)
            })
            .collect()
    }

    fn holds(label: &str, c: char, enc: Encoding) -> bool {
        let perl = |kind| item_matches(&ClassItem::Perl(kind, false), c, enc);
        match label {
            "\\b" => is_word(c, enc, false),
            "\\w" => perl(Perl::Word),
            "\\d" => perl(Perl::Digit),
            "\\s" => perl(Perl::Space),
            "\\h" => perl(Perl::Hex),
            name => item_matches(
                &ClassItem::Posix(super::posix_oracle::kind(name), false),
                c,
                enc,
            ),
        }
    }

    fn hex(text: &str) -> u32 {
        u32::from_str_radix(text, 16).expect("a hex code")
    }

    /// `LO-HI;LO;...`, or `all` or `none` of `codes`.
    fn wanted(field: &str, codes: &[u32]) -> Vec<u32> {
        match field {
            "all" => codes.to_vec(),
            "none" | "" => Vec::new(),
            ranges => ranges
                .split(';')
                .flat_map(|range| {
                    let (lo, hi) = range.split_once('-').unwrap_or((range, range));
                    hex(lo)..=hex(hi)
                })
                .collect(),
        }
    }

    /// `LO-HI+D;...` as the pairs `(x, y)` that `/x/i` matches.
    fn folds(field: &str) -> BTreeSet<(u32, u32)> {
        let mut pairs = BTreeSet::new();
        for block in field.split(';').filter(|b| !b.is_empty()) {
            let at = block.rfind(['+', '-']).expect("a distance");
            let (range, distance) = block.split_at(at);
            let (lo, hi) = range.split_once('-').expect("a range");
            let distance = hex(&distance[1..]);
            for code in hex(lo)..=hex(hi) {
                let other = if block.as_bytes()[at] == b'+' {
                    code + distance
                } else {
                    code - distance
                };
                pairs.insert((code, other));
            }
        }
        pairs
    }

    /// The pairs the engine folds as a literal, `fold`, or as a class of
    /// more than one character, `class-fold`. A single-byte encoding's are
    /// every pair with a side past ASCII, the literal asked both as itself
    /// and as a class of one; the others' are each character's other case by
    /// the encoding's arithmetic, and only as a literal.
    fn engine_folds(
        enc: Encoding,
        label: &str,
        chars: &[(u32, char)],
        wrong: &mut Vec<String>,
    ) -> BTreeSet<(u32, u32)> {
        if !single(enc) {
            // Each character's other case, by the encoding's arithmetic, is
            // all the engine folds, as a literal and in a class.
            return chars
                .iter()
                .filter_map(|&(code, c)| {
                    let other = enc.other_case(c)?;
                    let holds = if label == "fold" {
                        chars_equal(other, c, true, enc)
                    } else {
                        let two = Class {
                            negated: false,
                            icase: true,
                            items: vec![ClassItem::Char(c), ClassItem::Char('\x01')],
                            intersect: Vec::new(),
                        };
                        class_matches(&two, other, enc)
                    };
                    holds.then(|| (code, enc.code(other)))
                })
                .collect();
        }
        let class = |items: Vec<ClassItem>| Class {
            negated: false,
            icase: true,
            items,
            intersect: Vec::new(),
        };
        let mut pairs = BTreeSet::new();
        for x in 0..=0xff_u8 {
            for y in 0..=0xff_u8 {
                if x == y || (x.is_ascii() && y.is_ascii()) {
                    continue;
                }
                let (cx, cy) = (char::from(x), char::from(y));
                let (held, other) = if label == "fold" {
                    (chars_equal(cy, cx, true, enc), {
                        let one = class(vec![ClassItem::Range(cx, cx)]);
                        class_holds(&one, folds_as_literal(&one), cy, enc)
                    })
                } else {
                    (
                        class_matches(&class(vec![ClassItem::Char(cx)]), cy, enc),
                        class_matches(&class(vec![ClassItem::Range(cx, cx)]), cy, enc),
                    )
                };
                if held != other {
                    wrong.push(format!(
                        "{enc:?} {label} {x:02X}->{y:02X}: {held} and {other}"
                    ));
                }
                if held {
                    pairs.insert((u32::from(x), u32::from(y)));
                }
            }
        }
        pairs
    }

    #[test]
    fn every_class_and_fold_agrees_with_cruby() {
        let mut wrong = Vec::new();
        let mut lines: HashMap<&str, usize> = HashMap::new();
        // Each encoding's characters, read once.
        let mut read: HashMap<&str, Vec<(u32, char)>> = HashMap::new();
        for line in TABLE.lines() {
            if line.starts_with('#') || line.trim().is_empty() {
                continue;
            }
            let fields: Vec<&str> = line.split('\t').collect();
            let (name, label, field) = (fields[0], fields[1], fields.get(2).copied().unwrap_or(""));
            let enc = encoding(name);
            if label == "same" {
                // Read exactly as the encoding it measures the same as.
                if enc != encoding(field) {
                    wrong.push(format!("{name} is not read as {field}"));
                }
                continue;
            }
            *lines.entry(name).or_default() += 1;
            if label == "bytes" {
                let found = walk(enc, &states(field), name, &mut wrong);
                read.insert(name, characters(enc, found));
                continue;
            }
            let chars = read
                .entry(name)
                .or_insert_with(|| characters(enc, Vec::new()));
            if label == "fold" || label == "class-fold" {
                let want = folds(field);
                let got = engine_folds(enc, label, chars, &mut wrong);
                for pair in want.symmetric_difference(&got) {
                    wrong.push(format!(
                        "{name} fold {:X}->{:X}: ruby {}, engine {}",
                        pair.0,
                        pair.1,
                        want.contains(pair),
                        got.contains(pair)
                    ));
                }
                continue;
            }
            let codes: Vec<u32> = chars.iter().map(|&(code, _)| code).collect();
            let want = wanted(field, &codes);
            let got: Vec<u32> = chars
                .iter()
                .filter(|&&(_, c)| holds(label, c, enc))
                .map(|&(code, _)| code)
                .collect();
            if got != want {
                wrong.push(format!(
                    "{name} {label}: ruby {} codes, engine {}",
                    want.len(),
                    got.len()
                ));
            }
        }
        for name in [
            "ASCII-8BIT",
            "ISO-8859-1",
            "ISO-8859-2",
            "KOI8-R",
            "EUC-JP",
            "Windows-31J",
            "Big5",
            "CP949",
            "EUC-KR",
            "GBK",
            "GB18030",
            "EUC-TW",
            "Emacs-Mule",
        ] {
            assert!(lines.contains_key(name), "encodings.txt measures {name}");
        }
        for (name, count) in &lines {
            // A multibyte encoding's bytes have a line of their own.
            let want = if single(encoding(name)) { 21 } else { 22 };
            assert_eq!(*count, want, "{name} has a line per class and its folds");
        }
        assert!(
            wrong.is_empty(),
            "disagreements with CRuby:\n{}",
            wrong.join("\n")
        );
    }
}

#[cfg(test)]
mod remembering {
    use super::{Limits, Machine, Match, Memo, Subject};
    use crate::{Encoding, Error, Flags, Regex};

    enum How {
        Never,
        /// From the first step, but for what would change a capture.
        Exact,
        All,
    }

    fn search(
        re: &Regex,
        haystack: Subject<'_>,
        how: How,
        steps: u64,
    ) -> Result<Option<Match>, Error> {
        let limits = Limits {
            steps: Some(steps),
            ..Limits::default()
        };
        let mut machine = Machine::new(&re.program, haystack, 0, limits);
        if let Some((_, points, bits)) = machine.ctx.remember.take()
            && !matches!(how, How::Never)
        {
            machine.ctx.memo = Some(Memo {
                bits: vec![0; bits.div_ceil(64)],
                points,
                exact: matches!(how, How::Exact),
            });
        }
        (machine.ctx.left, machine.ctx.taken) = (steps, steps);
        machine.search()
    }

    /// Xorshift: the same patterns on every run.
    struct Dice(u64);

    impl Dice {
        fn roll(&mut self, sides: u64) -> u64 {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            self.0 % sides
        }

        fn pattern(&mut self, depth: u32) -> String {
            let atom = [
                "a", "b", "ab", ".", "[ab]", "[^a]", "^", "$", "\\b", "", "あ", "c",
            ];
            if depth == 0 {
                return atom[self.roll(12) as usize].to_owned();
            }
            let inner = self.pattern(depth - 1);
            match self.roll(18) {
                0..=2 => format!("({inner})"),
                3 => format!("(?:{inner})"),
                4..=6 => {
                    let count = [
                        "*", "+", "?", "*?", "+?", "??", "{2}", "{1,3}", "{2,}", "*+",
                    ];
                    format!("(?:{inner}){}", count[self.roll(10) as usize])
                }
                7 => format!("({inner})*"),
                8..=10 => format!("(?:{inner}|{})", self.pattern(depth - 1)),
                11 => format!("(?={inner})"),
                12 => format!("(?!{inner})"),
                13 => format!("(?>{inner})"),
                14 => {
                    ["(?<=a)", "(?<!b|ab)", "(?<=b|あa)", "\\K"][self.roll(4) as usize].to_owned()
                }
                _ => format!("{inner}{}", self.pattern(depth - 1)),
            }
        }
    }

    /// What is remembered changes how long a match takes and never what it
    /// answers, its captures included.
    #[test]
    fn it_answers_as_without() {
        let mut dice = Dice(0x9e37_79b9_7f4a_7c15);
        let (mut compared, mut matched) = (0, 0);
        for _ in 0..rounds() {
            let depth = 2 + dice.roll(4) as u32;
            let pattern = dice.pattern(depth);
            let Ok(re) = Regex::new(&pattern, Flags::default()) else {
                continue;
            };
            for _ in 0..4 {
                let text: String = (0..dice.roll(12))
                    .map(|_| ['a', 'a', 'b', 'b', 'c', 'あ', '\n'][dice.roll(7) as usize])
                    .collect();
                let utf16: Vec<u8> = text.encode_utf16().flat_map(u16::to_le_bytes).collect();
                let euc: Vec<u8> = text
                    .chars()
                    .flat_map(|c| {
                        if c == 'あ' {
                            vec![0xa4, 0xa2]
                        } else {
                            vec![c as u8]
                        }
                    })
                    .collect();
                for (bytes, enc) in [
                    (text.as_bytes(), Encoding::Utf8),
                    (&utf16, Encoding::Wide(crate::Wide::Utf16Le)),
                    (&euc, Encoding::EucJp),
                ] {
                    let subject = Subject { bytes, enc };
                    let Ok(plain) = search(&re, subject, How::Never, 100_000) else {
                        continue;
                    };
                    let place = format!("/{pattern}/ on {text:?} in {enc:?}");
                    let exact = search(&re, subject, How::Exact, 10_000_000);
                    assert_eq!(exact, Ok(plain.clone()), "{place}");
                    let whole = |found: &Option<Match>| found.as_ref().map(|m| m.caps[0]);
                    let all = search(&re, subject, How::All, 10_000_000).expect("in time");
                    assert_eq!(whole(&all), whole(&plain), "{place}");
                    compared += 1;
                    matched += usize::from(plain.is_some());
                }
            }
        }
        assert!(
            matched > compared / 10 && matched < compared,
            "{matched} of {compared}"
        );
    }

    /// Enough to find a wrong answer in; `REMEMBERING_ROUNDS` asks for more.
    fn rounds() -> usize {
        std::env::var("REMEMBERING_ROUNDS")
            .ok()
            .and_then(|rounds| rounds.parse().ok())
            .unwrap_or(3_000)
    }
}
