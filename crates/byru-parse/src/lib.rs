//! Ruby source in, [`byru_ast`] out.
//!
//! The only crate permitted to import Prism. Nothing here leaks a Prism type
//! through its public API. See `docs/architecture.md`.
//!
//! # Shape
//!
//! [`parse`] always returns a [`Parsed`]: a tree, plus whatever the parser and
//! the lowering had to say about it. It never fails and never panics on bad
//! input, because Prism recovers from syntax errors and hands back a tree with
//! `MissingNode` holes, and callers want both halves — `byru run` wants the
//! errors, an editor wants the tree anyway.
//!
//! # Coverage
//!
//! The lowering matches on Prism's `Node` enum exhaustively, so a Prism upgrade
//! that adds a node kind is a compile error here rather than a surprise at run
//! time. The few Prism nodes that only ever appear in a parent's field — an
//! `ArgumentsNode`, a `WhenNode` — are consumed by that parent; reaching one in
//! expression position means the lowering has a bug, and it is reported as an
//! error on the node rather than panicking. That is the "unhandled node" the
//! sweep in `byru parse <dir>` looks for.

// Safe Rust throughout, but for `serialize`, the calls into Prism's C
// serialization API that `ruby-prism` does not wrap.
#![deny(unsafe_code)]

mod lower;
pub mod serialize;

use byru_ast::{Program, Span, stack};
use ruby_prism::Visit as _;

/// Whose fault a [`Diagnostic`] is.
///
/// Worth separating because the two need opposite responses: a `Syntax` error
/// is reported to the user, a `Lowering` one is a bug in this crate and is what
/// `byru parse <dir>` sweeps a corpus for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Origin {
    /// The source is not valid Ruby.
    Syntax,
    /// The source is fine and Byru could not lower it.
    Lowering,
    /// The source is fine but nests more deeply than Byru compiles: a
    /// `SystemStackError`, and only when it is compiled, as CRuby's compiler
    /// raises one. `ruby -c` says "Syntax OK" of such a file.
    Depth,
}

/// What the `SystemStackError` of [`Origin::Depth`] says.
pub const TOO_DEEP: &str = "stack level too deep";

/// Something the parser or the lowering has to say, aimed at a source span.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Diagnostic {
    /// Byte range in the source this is about.
    pub span: Span,
    /// One line, lowercase, no trailing period — Prism's own style.
    pub message: String,
    /// Whether the source or this crate is at fault.
    pub origin: Origin,
}

/// A parsed file: the tree, and everything said about it.
#[derive(Debug, Clone, PartialEq)]
pub struct Parsed {
    /// The tree. Present even when `errors` is not empty; holes are
    /// [`byru_ast::ExprKind::Missing`].
    pub program: Program,
    /// Syntax errors from Prism, then any lowering bug found on the way down.
    pub errors: Vec<Diagnostic>,
    /// Prism's warnings. Ruby's own `-w` warnings are the compiler's job, not
    /// the parser's; these are the ones the grammar can see.
    pub warnings: Vec<Diagnostic>,
}

impl Parsed {
    /// Whether the source parsed and lowered cleanly.
    #[must_use]
    pub fn is_ok(&self) -> bool {
        self.errors.is_empty()
    }

    /// Errors this crate is responsible for, as opposed to the source being
    /// invalid Ruby. A corpus sweep fails on these and only these.
    pub fn lowering_bugs(&self) -> impl Iterator<Item = &Diagnostic> {
        self.errors.iter().filter(|d| d.origin == Origin::Lowering)
    }

    /// Whether the source nests more deeply than Byru compiles, and has no
    /// error that would be reported before that.
    #[must_use]
    pub fn is_too_deep(&self) -> bool {
        self.errors
            .first()
            .is_some_and(|d| d.origin == Origin::Depth)
    }

    /// Errors that mean the source is not valid Ruby.
    pub fn syntax_errors(&self) -> impl Iterator<Item = &Diagnostic> {
        self.errors.iter().filter(|d| d.origin == Origin::Syntax)
    }
}

/// Parse Ruby source into a [`Program`].
///
/// `source` is bytes, not `&str`: Ruby files are not required to be UTF-8, and
/// a `String` literal in a binary-encoded file is still a valid Ruby String.
#[must_use]
pub fn parse(source: &[u8]) -> Parsed {
    parse_file(EVAL, source)
}

/// What `__FILE__` answers for source that came from no file. CRuby's own
/// answer for `eval`, measured: `eval("__FILE__")` is `"(eval at ...)"`.
const EVAL: &str = "(eval)";

/// Parse source that came from a file, so `__FILE__` can answer its path.
///
/// Prism is never told the path — `ruby-prism` exposes no parse options and
/// `SourceFileNode::filepath()` is always empty — so lowering carries it.
#[must_use]
pub fn parse_file(path: &str, source: &[u8]) -> Parsed {
    parse_at(path, source, 1, &EvalScopes::FILE)
}

/// Parse a string handed to `eval` (#38): `path` and `first_line` are its
/// `file` and `lineno` arguments.
///
/// Prism parses it as a file, because `ruby-prism` takes no options, so it
/// cannot be told the string runs inside a method (`in_method`): a `yield`
/// there is valid and answers the method's block, unless a `class` or
/// `module` body in the string encloses it. Those diagnostics are dropped.
/// The caller's locals are the compiler's business — see `compile::eval`.
///
/// `encoding` is the string's own encoding when it is not UTF-8: CRuby reads
/// an `eval` string in it unless a magic comment names another.
///
/// `forwarding` is what each scope around the string declares of the
/// anonymous `*`, `**`, `&` and `...`, innermost first, as
/// [`byru_ast::forwarding`] flags: the string may pass on what they
/// declare. Prism, told none of it, rejects every such use; see
/// [`EvalScopes`] for how that is put right.
#[must_use]
pub fn parse_eval(
    path: &str,
    source: &[u8],
    first_line: i64,
    in_method: bool,
    encoding: Option<&str>,
    forwarding: &[u8],
) -> Parsed {
    let scopes = EvalScopes {
        yield_allowed: in_method,
        forwarding,
    };
    match encoding {
        // ponytail: Prism is told the encoding by a magic comment put in
        // front of the source, a line earlier, because `ruby-prism` exposes
        // no `pm_options_encoding_set`; the upgrade is that option once the
        // crate takes one. Only source past ASCII needs it: ASCII lexes the
        // same in every ASCII-compatible encoding, and the caller gives its
        // literals the encoding itself.
        Some(name) if !source.is_ascii() && magic_encoding(source).is_none() => {
            let mut framed = format!("# encoding: {name}\n").into_bytes();
            framed.extend_from_slice(source);
            parse_at(path, &framed, first_line - 1, &scopes)
        }
        _ => parse_at(path, source, first_line, &scopes),
    }
}

/// What compiling each regexp literal in a UTF-8 file says: the first that is
/// not a pattern, and every warning.
#[derive(Default)]
struct RegexpLiterals {
    errors: Vec<Diagnostic>,
    warnings: Vec<Diagnostic>,
}

/// The flags and source of a regexp literal the parser compiles: `None` for
/// one it leaves the run-time compile to judge. The two literal-regexp nodes
/// carry the same flags on unrelated types.
macro_rules! regexp_literal {
    ($n:expr) => {{
        let n = &$n;
        // A pattern in another encoding, or BINARY, reads its source
        // differently.
        let checked = !(n.is_euc_jp()
            || n.is_windows_31j()
            || n.is_ascii_8bit()
            || n.is_forced_binary_encoding());
        let flags = byru_regex::Flags {
            icase: n.is_ignore_case(),
            extended: n.is_extended(),
            dotall: n.is_multi_line(),
            range: byru_regex::CharRange::default(),
        };
        std::str::from_utf8(n.unescaped())
            .ok()
            .filter(|_| checked)
            .map(|source| (flags, source))
    }};
}
pub(crate) use regexp_literal;

impl RegexpLiterals {
    fn check(
        &mut self,
        location: &ruby_prism::Location<'_>,
        literal: Option<(byru_regex::Flags, &str)>,
    ) {
        let Some((flags, source)) = literal else {
            return;
        };
        let span = lower::span_of(location);
        match byru_regex::check(source, flags, byru_regex::Encoding::Utf8) {
            Ok(found) => self
                .warnings
                .extend(found.into_iter().map(|message| Diagnostic {
                    span,
                    message: format!("{message}: {}", byru_regex::describe(source)),
                    origin: Origin::Syntax,
                })),
            Err(byru_regex::Error::Syntax(message)) if self.errors.is_empty() => {
                self.errors.push(Diagnostic {
                    span,
                    message: format!("{message}: {}", byru_regex::describe(source)),
                    origin: Origin::Syntax,
                });
            }
            // A construct the engine refuses is the run-time compile's to
            // report, as a blocked example rather than a SyntaxError.
            Err(_) => {}
        }
    }
}

impl<'pr> ruby_prism::Visit<'pr> for RegexpLiterals {
    fn visit_regular_expression_node(&mut self, node: &ruby_prism::RegularExpressionNode<'pr>) {
        self.check(&node.location(), regexp_literal!(node));
    }

    fn visit_match_last_line_node(&mut self, node: &ruby_prism::MatchLastLineNode<'pr>) {
        self.check(&node.location(), regexp_literal!(node));
    }
}

/// What an `eval` string is parsed inside of, which Prism is not told.
#[derive(Default)]
struct EvalScopes<'a> {
    /// The string runs inside a method, so a `yield` at its top level is
    /// valid.
    yield_allowed: bool,
    /// See [`parse_eval`]. Empty for a file, which has nothing around it.
    forwarding: &'a [u8],
}

impl EvalScopes<'_> {
    const FILE: EvalScopes<'static> = EvalScopes {
        yield_allowed: false,
        forwarding: &[],
    };

    /// Prism's verdict on one use of an anonymous parameter, given the
    /// scopes it was not told about. Answers whether the diagnostic stays,
    /// rewriting it when the use conflicts rather than has nothing to pass.
    ///
    /// ponytail: Prism takes these scopes as `pm_options_t::scopes`, which
    /// `ruby-prism` 1.9 does not expose; it parses the string as a file,
    /// whose top scope declares nothing. So each "no anonymous parameter"
    /// error is checked again here, the way Prism's own
    /// `pm_parser_scope_forwarding_param_check` would have with the scopes:
    /// walking outward, a scope that declares the parameter and is closed
    /// passes it, unless an open one nearer did too, which is the "also used
    /// within block" conflict. The string's own top scope is open, as is every
    /// scope given except the outermost. The upgrade is passing the scopes to
    /// Prism once the crate takes options, and deleting this.
    fn recheck_forwarding(&self, nesting: &ForwardingNesting, diagnostic: &mut Diagnostic) -> bool {
        let Some(anonymous) = ANONYMOUS.iter().find(|a| diagnostic.message == a.missing) else {
            return true;
        };
        let at = diagnostic.span.start;
        // A `def` or class body in the string is a closed scope of its own,
        // and Prism already checked the use against it.
        if nesting
            .closed
            .iter()
            .any(|&(start, end)| start <= at && at < end)
        {
            return true;
        }
        let mut conflict = nesting.blocks.iter().any(|&(start, end, declares)| {
            start <= at && at < end && declares & anonymous.flag != 0
        });
        let last = self.forwarding.len().saturating_sub(1);
        for (index, &declares) in self.forwarding.iter().enumerate() {
            if declares & anonymous.flag != 0 {
                if index == last {
                    if !conflict {
                        return false;
                    }
                    let Some(message) = anonymous.conflict else {
                        // `...` cannot be a block's parameter, so Prism has
                        // no conflict to report for it.
                        return false;
                    };
                    message.clone_into(&mut diagnostic.message);
                    return true;
                }
                conflict = true;
            }
        }
        true
    }
}

/// One anonymous parameter, by Prism's two messages about using it.
struct Anonymous {
    flag: u8,
    /// No scope around the use declares the parameter.
    missing: &'static str,
    /// A block nearer the use declares it too.
    conflict: Option<&'static str>,
}

/// Prism's `PM_ERR_ARGUMENT_NO_FORWARDING_*` and `PM_ERR_ARGUMENT_CONFLICT_*`.
const ANONYMOUS: [Anonymous; 4] = [
    Anonymous {
        flag: byru_ast::forwarding::POSITIONALS,
        missing: "unexpected `*`; no anonymous rest parameter",
        conflict: Some("unexpected `*`; anonymous rest parameter is also used within block"),
    },
    Anonymous {
        flag: byru_ast::forwarding::KEYWORDS,
        missing: "unexpected `**`; no anonymous keyword rest parameter",
        conflict: Some(
            "unexpected `**`; anonymous keyword rest parameter is also used within block",
        ),
    },
    Anonymous {
        flag: byru_ast::forwarding::BLOCK,
        missing: "unexpected `&`; no anonymous block parameter",
        conflict: Some("unexpected `&`; anonymous block parameter is also used within block"),
    },
    Anonymous {
        flag: byru_ast::forwarding::ALL,
        missing: "unexpected ... when the parent method is not forwarding",
        conflict: None,
    },
];

/// The scopes inside an `eval` string an anonymous parameter's use is
/// checked through, as byte ranges.
#[derive(Default)]
struct ForwardingNesting {
    /// `def` and class bodies: closed scopes.
    closed: Vec<(u32, u32)>,
    /// Blocks and lambdas: open scopes, with the anonymous parameters each
    /// declares.
    blocks: Vec<(u32, u32, u8)>,
}

impl ForwardingNesting {
    fn close(&mut self, location: &ruby_prism::Location<'_>) {
        let span = lower::span_of(location);
        self.closed.push((span.start, span.end));
    }

    fn open(
        &mut self,
        location: &ruby_prism::Location<'_>,
        parameters: Option<ruby_prism::Node<'_>>,
    ) {
        let span = lower::span_of(location);
        let declares = parameters
            .and_then(|p| p.as_block_parameters_node())
            .and_then(|p| p.parameters())
            .map_or(0, |p| {
                let mut declares = 0;
                if p.rest()
                    .and_then(|r| r.as_rest_parameter_node())
                    .is_some_and(|r| r.name().is_none())
                {
                    declares |= byru_ast::forwarding::POSITIONALS;
                }
                if p.keyword_rest()
                    .and_then(|r| r.as_keyword_rest_parameter_node())
                    .is_some_and(|r| r.name().is_none())
                {
                    declares |= byru_ast::forwarding::KEYWORDS;
                }
                if p.block().is_some_and(|b| b.name().is_none()) {
                    declares |= byru_ast::forwarding::BLOCK;
                }
                declares
            });
        self.blocks.push((span.start, span.end, declares));
    }
}

impl<'pr> ruby_prism::Visit<'pr> for ForwardingNesting {
    fn visit_def_node(&mut self, node: &ruby_prism::DefNode<'pr>) {
        self.close(&node.location());
        ruby_prism::visit_def_node(self, node);
    }

    fn visit_class_node(&mut self, node: &ruby_prism::ClassNode<'pr>) {
        self.close(&node.location());
        ruby_prism::visit_class_node(self, node);
    }

    fn visit_module_node(&mut self, node: &ruby_prism::ModuleNode<'pr>) {
        self.close(&node.location());
        ruby_prism::visit_module_node(self, node);
    }

    fn visit_singleton_class_node(&mut self, node: &ruby_prism::SingletonClassNode<'pr>) {
        self.close(&node.location());
        ruby_prism::visit_singleton_class_node(self, node);
    }

    fn visit_block_node(&mut self, node: &ruby_prism::BlockNode<'pr>) {
        self.open(&node.location(), node.parameters());
        ruby_prism::visit_block_node(self, node);
    }

    fn visit_lambda_node(&mut self, node: &ruby_prism::LambdaNode<'pr>) {
        self.open(&node.location(), node.parameters());
        ruby_prism::visit_lambda_node(self, node);
    }
}

/// The `yield`s outside any `class`, `module` or `class <<` body, by offset.
#[derive(Default)]
struct OpenYields {
    bodies: usize,
    starts: Vec<u32>,
}

impl<'pr> ruby_prism::Visit<'pr> for OpenYields {
    fn visit_class_node(&mut self, node: &ruby_prism::ClassNode<'pr>) {
        self.bodies += 1;
        ruby_prism::visit_class_node(self, node);
        self.bodies -= 1;
    }

    fn visit_module_node(&mut self, node: &ruby_prism::ModuleNode<'pr>) {
        self.bodies += 1;
        ruby_prism::visit_module_node(self, node);
        self.bodies -= 1;
    }

    fn visit_singleton_class_node(&mut self, node: &ruby_prism::SingletonClassNode<'pr>) {
        self.bodies += 1;
        ruby_prism::visit_singleton_class_node(self, node);
        self.bodies -= 1;
    }

    fn visit_yield_node(&mut self, node: &ruby_prism::YieldNode<'pr>) {
        if self.bodies == 0 {
            self.starts.push(lower::span_of(&node.location()).start);
        }
        ruby_prism::visit_yield_node(self, node);
    }
}

/// The native stack a level of nesting takes in Prism's C, which cannot ask
/// for more as it goes: the most measured for any shape on x86-64 is 736 bytes
/// optimised and 2,096 not, half as much again for other compilers and
/// machines.
const PRISM_LEVEL: usize = if cfg!(debug_assertions) { 3200 } else { 1152 };

/// `PRISM_DEPTH_MAXIMUM`: how many expressions deep Prism parses before it
/// answers with "nesting too deep".
const PRISM_DEPTH: usize = 10_000;

/// The native stack parsing `source` can take, however it nests, or `None`
/// when that is more than there is to ask the system for.
///
/// Prism counts expressions inside one another, and each has a byte of the
/// source of its own at the least. It does not count a pattern inside a
/// pattern, nor a parameter list inside a parameter list, but each of those
/// opens with a bracket.
fn parsing_stack(source: &[u8]) -> Option<usize> {
    /// Past this many brackets the ones that close are counted too.
    const MANY: usize = PRISM_DEPTH;
    /// As many brackets open at once as there is a stack for.
    const MOST: usize = 1_000_000;

    // In runs a byte can count, which the compiler turns into vectors: this
    // reads every source there is.
    let opened = |run: &[u8]| run.iter().map(|&b| u8::from(is_opening(b))).sum::<u8>();
    let mut open: usize = source.chunks(255).map(|run| usize::from(opened(run))).sum();
    if open > MANY {
        let brackets = brackets(code(source));
        if brackets.unclosed > MOST {
            return None;
        }
        open = brackets.open;
    }
    Some((source.len().min(PRISM_DEPTH) + open) * PRISM_LEVEL)
}

/// `source` without what follows its `__END__`, if it has one.
///
/// Such a line can be in a heredoc, a string or a comment too. It is not when
/// what is before it parses by itself, which each of those would leave without
/// its end.
///
/// ponytail: only the first such line is tried, so what follows a second one
/// still counts when the first is in a heredoc. The upgrade is to ask Prism's
/// lexer.
fn code(source: &[u8]) -> &[u8] {
    let mut at = 0;
    for line in source.split_inclusive(|&b| b == b'\n') {
        if matches!(line, b"__END__" | b"__END__\n" | b"__END__\r\n") {
            let before = &source[..at];
            return if parses(before) { before } else { source };
        }
        at += line.len();
    }
    source
}

/// Whether Prism finds no error in `source`.
fn parses(source: &[u8]) -> bool {
    let Some(bytes) = parsing_stack(source) else {
        return false;
    };
    let result = stack::with(bytes, || ruby_prism::parse(source));
    let valid = result.errors().next().is_none();
    free(result, deepest_tree(source));
    valid
}

/// Free Prism's tree, which has `nodes` one inside another at the most.
fn free(result: ruby_prism::ParseResult<'_>, nodes: usize) {
    let node_bytes = if cfg!(debug_assertions) { 2560 } else { 256 };
    stack::with(nodes * node_bytes, || drop(result));
}

fn is_opening(b: u8) -> bool {
    matches!(b, b'(' | b'[' | b'{')
}

/// The bracket that closes `open`.
fn closing(open: u8) -> u8 {
    match open {
        b'(' => b')',
        b'[' => b']',
        _ => b'}',
    }
}

/// What [`brackets`] counts.
struct Brackets {
    /// No fewer than Prism can have open at once, of those it does not count
    /// itself.
    open: usize,
    /// The most open at once when every closing bracket closes one.
    unclosed: usize,
}

/// The brackets open at once in `source`, of those that may be code. One in a
/// string or a comment is not, where all that is before it is plainly code.
///
/// A bracket closes the last one open only when it must be code if that one
/// is: between the two there is nothing but what is plainly code, and the
/// strings and comments [`aside`] can read. Where there may be anything else,
/// which could have the closing one inside a literal, those open so far are
/// taken to stay open. So are those around a closing bracket that is not
/// theirs, or a `->`, whose `do` body can have brackets Prism skips.
///
/// ponytail: a wide source with such a thing in each of its brackets, as
/// `f(/b/)` has, counts one for each. The upgrade is a Prism that counts
/// patterns.
fn brackets(source: &[u8]) -> Brackets {
    // What closes each open bracket, and how many of them stay open.
    let (mut open, mut staying) = (Vec::new(), 0);
    let mut deepest = 0;
    let (mut depth, mut unclosed) = (0usize, 0);
    // Whether what is read is code for certain.
    let mut sure = true;
    // A heredoc may start at the end of this line.
    let mut heredoc = false;
    let (mut at, mut before) = (0, b'\n');
    while let Some(&b) = source.get(at) {
        sure = sure && is_plain(source, at);
        at += 1;
        if is_opening(b) {
            depth += 1;
            unclosed = unclosed.max(depth);
        } else if matches!(b, b')' | b']' | b'}') {
            depth = depth.saturating_sub(1);
        }
        match b {
            b'(' | b'[' | b'{' => {
                open.push(closing(b));
                deepest = deepest.max(open.len());
            }
            // After a byte past ASCII it can be the second of a character, in
            // an encoding such as Shift_JIS.
            b')' | b']' | b'}'
                if open.len() > staying && open.last() == Some(&b) && before.is_ascii() =>
            {
                open.pop();
            }
            b'"' | b'\'' | b'#' => {
                let rest = &source[at..];
                let (end, skipped) = match b {
                    _ if !sure => (if b == b'#' { b'\n' } else { b }, None),
                    b'#' => (b'\n', Some(comment_end(rest))),
                    _ => (b, string_end(rest, b)),
                };
                if let Some(length) = skipped {
                    at += length;
                } else if let Some(length) = aside(rest, end).filter(|_| !heredoc) {
                    at += length;
                    deepest = deepest.max(open.len() + 1);
                } else {
                    staying = open.len();
                    sure = false;
                }
            }
            b'<' if before == b'<' && !sure => {
                heredoc = true;
                staying = open.len();
            }
            b'\n' if heredoc => {
                heredoc = false;
                staying = open.len();
            }
            b'/' | b'%' | b'?' if is_operator(source, at - 1) => {}
            b')' | b']' | b'}' | b'/' | b'%' | b'?' | b'`' | b'$' | b'\\' => staying = open.len(),
            b'>' if before == b'-' => staying = open.len(),
            b'=' if before == b'\n' => staying = open.len(),
            _ => {}
        }
        before = source[at - 1];
    }
    Brackets {
        open: deepest,
        unclosed,
    }
}

/// How long a string or a comment is, to the `end` of it, when it leaves as
/// many brackets open as there were even if it is code after all: every
/// bracket it opens it closes, around plain words.
fn aside(rest: &[u8], end: u8) -> Option<usize> {
    /// Each quote may look this far, so that no source takes long.
    const LONGEST: usize = 1024;

    let mut closer = None;
    let (mut before, mut escaped) = (0u8, false);
    for (index, &b) in rest.iter().take(LONGEST).enumerate() {
        if b == end && !escaped {
            return closer.is_none().then_some(index + 1);
        }
        escaped = b == b'\\' && !escaped && end != b'\n';
        match closer {
            _ if escaped && !before.is_ascii() => return None,
            None if matches!(b, b'(' | b'[' | b'{') => closer = Some(closing(b)),
            None if b == b'<' && before == b'<' => return None,
            Some(c) if b == c => closer = None,
            Some(_) if !(b.is_ascii_alphanumeric() || b" ,.:;-_".contains(&b)) => return None,
            _ => {}
        }
        before = b;
    }
    None
}

/// No fewer than the nodes there can be one inside another in Prism's tree of
/// `source`. Of what nests, Prism counts at most [`PRISM_DEPTH`], each a few
/// nodes, and not a pattern in its brackets, which is two at the most. The
/// rest is what it reads in a loop: see [`linked`].
///
/// ponytail: no more than four million, a GiB of stack, so eight megabytes of
/// nothing but `.a.a.a` can still be too much to free. The upgrade is a Prism
/// that frees its tree without going down it.
pub(crate) fn deepest_tree(source: &[u8]) -> usize {
    /// What is shorter is not worth reading.
    const SHORT: usize = 32 << 10;

    let most = source.len() * 2;
    if source.len() <= SHORT {
        return most;
    }
    let code = code(source);
    most.min(PRISM_DEPTH * NODES_A_LEVEL + 2 * brackets(code).open + linked(code))
        .min(4 << 20)
}

/// What [`linked`] has counted between two brackets.
#[derive(Default)]
struct Linked {
    /// The bracket that closes this.
    closer: u8,
    /// The most in any expression that has ended.
    ended: usize,
    /// The links of the expression that has not, and the most in any bracket
    /// of it.
    links: usize,
    inside: usize,
    /// An `end` or a `}` is in it, so its links may go round what has commas
    /// and statements outside brackets: `a.b 1, 2 { 3 }.c` does.
    after_end: bool,
}

impl Linked {
    fn most(&self) -> usize {
        self.ended.max(self.links + self.inside)
    }

    fn end_expression(&mut self) {
        *self = Linked {
            closer: self.closer,
            ended: self.most(),
            ..Linked::default()
        };
    }
}

/// No fewer than the nodes that what Prism reads in a loop, such as `a.b.c`,
/// puts one inside another.
///
/// Such a node goes round what is to the left of its operator, back to where
/// the expression starts: a comma or the end of a statement is not inside it
/// unless a bracket, an `end` or a block is. So only the longest expression counts, and
/// with it the longest in its brackets. The links that do go round a comma or
/// a statement all count: the keywords, and what follows an `end` or a `}`.
///
/// That takes knowing what is code. From the first byte that leaves it in
/// doubt, every link there is counts.
fn linked(source: &[u8]) -> usize {
    let (mut open, mut here) = (Vec::new(), Linked::default());
    let mut all = 0;
    let mut sure = true;
    // The last byte of code that is not a space, and whether a line ended
    // after it.
    let (mut last, mut new_line) = (b';', false);
    let mut at = 0;
    while let Some(&b) = source.get(at) {
        let start = at;
        let before = start.checked_sub(1).map_or(b'\n', |i| source[i]);
        at += 1;
        if b.is_ascii_whitespace() {
            new_line |= b == b'\n';
            continue;
        }
        if sure && b == b'#' {
            at += comment_end(&source[at..]);
            continue;
        }
        // An operator at the end of a line, or one of these at the start of
        // the next, goes on with the expression.
        if std::mem::take(&mut new_line)
            && sure
            && (is_word(last) || b")]}\"'?!".contains(&last))
            && !matches!(b, b'.' | b'&' | b'|')
        {
            here.end_expression();
        }
        last = b;
        if is_word(b) && !b.is_ascii_digit() {
            at += source[at..].iter().take_while(|&&b| is_word(b)).count();
            let word = &source[start..at];
            last = source[at - 1];
            // `1if` is two words.
            let is = |keyword: &&[u8]| {
                word == *keyword || before.is_ascii_digit() && word.ends_with(keyword)
            };
            if LINKING.iter().any(is) {
                all += 2;
            }
            here.after_end |= is(&&b"end"[..]);
            continue;
        }
        if b.is_ascii_digit() {
            continue;
        }
        sure = sure
            && match b {
                b'"' | b'\'' => match string_end(&source[at..], b) {
                    Some(length) => {
                        at += length;
                        true
                    }
                    None => false,
                },
                b')' | b']' | b'}' => here.closer == b && before.is_ascii(),
                b'[' | b'{' | b'|' | b'^' => before.is_ascii(),
                _ => is_plain(source, start),
            };
        if !sure {
            all += open
                .drain(..)
                .map(|outer: Linked| outer.most())
                .sum::<usize>();
            all += std::mem::take(&mut here).most();
        }
        match b {
            b',' | b';' if sure => here.end_expression(),
            b'(' | b'[' | b'{' => {
                let link = usize::from(b == b'[');
                if !sure || here.after_end {
                    all += link;
                } else {
                    here.links += link;
                }
                if sure {
                    let inner = Linked {
                        closer: closing(b),
                        ..Linked::default()
                    };
                    open.push(std::mem::replace(&mut here, inner));
                }
            }
            b')' | b']' | b'}' if sure => {
                let inside = here.most();
                here = open.pop().unwrap_or_default();
                here.inside = here.inside.max(inside);
                here.after_end |= b == b'}';
            }
            b',' | b';' | b')' | b']' | b'}' | b'"' | b'\'' | b'#' | b'@' | b'$' | b'\\' => {}
            _ if !sure || here.after_end => all += 1,
            _ => here.links += 1,
        }
    }
    all + here.most() + open.iter().map(Linked::most).sum::<usize>()
}

/// The keywords Prism puts round all there is before them, or has the next
/// one of inside the last. Each is two nodes at the most.
const LINKING: [&[u8]; 9] = [
    b"and", b"or", b"if", b"unless", b"while", b"until", b"in", b"rescue", b"elsif",
];

/// The other keywords an expression can start after, or a name that is an
/// operator.
const STARTING: [&[u8]; 17] = [
    b"alias", b"begin", b"break", b"case", b"class", b"def", b"defined", b"do", b"else", b"ensure",
    b"module", b"next", b"not", b"return", b"then", b"undef", b"when",
];

fn is_word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_' || !b.is_ascii()
}

/// Whether the `/`, `%` or `?` at `at` is an operator or the end of a name,
/// and cannot start a literal.
fn is_operator(source: &[u8], at: usize) -> bool {
    let before = source[..at].trim_ascii_end();
    let adjacent = before.len() == at;
    let spaced = source.get(at + 1).is_none_or(u8::is_ascii_whitespace);
    let ends_word = before.last().is_some_and(|&b| is_word(b));
    if source[at] == b'?' {
        return spaced || adjacent && ends_word;
    }
    // A keyword is no longer than these.
    let word = &before[before.len().saturating_sub(8)..];
    let word = word.rsplit(|&b| !is_word(b)).next().unwrap_or_default();
    (adjacent || spaced)
        && (before.ends_with(b"]")
            || ends_word && !LINKING.iter().chain(&STARTING).any(|k| word.ends_with(k)))
}

/// Whether the byte of code at `at` starts nothing that could hide what
/// follows it, which a quote or a `#` does too: a literal, a heredoc, a
/// `=begin` or the name of a global such as `$"`.
fn is_plain(source: &[u8], at: usize) -> bool {
    let before = at.checked_sub(1).map_or(b'\n', |i| source[i]);
    let next = source.get(at + 1);
    match source[at] {
        b'/' | b'%' | b'?' => is_operator(source, at),
        b'`' | b'\\' => false,
        b'$' => next.is_some_and(|&b| is_word(b)),
        b'<' if before == b'<' => {
            next.is_some_and(|&b| b.is_ascii_whitespace() || b.is_ascii_digit() || b == b'=')
        }
        b'=' => before != b'\n',
        _ => true,
    }
}

/// How long a comment is, without the end of its line.
fn comment_end(rest: &[u8]) -> usize {
    rest.iter().take_while(|&&b| b != b'\n').count()
}

/// How long a string is, to its `end`, when it has no code in it.
fn string_end(rest: &[u8], end: u8) -> Option<usize> {
    let mut at = 0;
    loop {
        match *rest.get(at)? {
            b if b == end => return Some(at + 1),
            b'\\' if at > 0 && !rest[at - 1].is_ascii() => return None,
            b'\\' => at += 1,
            b'#' if end == b'"' && rest.get(at + 1) == Some(&b'{') => return None,
            _ => {}
        }
        at += 1;
    }
}

/// The most of Prism's nodes between two levels of [`lower`]'s: a parameter's
/// default is in its call's block's parameter list's list's parameter.
const NODES_A_LEVEL: usize = 6;

fn parse_at(path: &str, source: &[u8], first_line: i64, scopes: &EvalScopes<'_>) -> Parsed {
    let Some(bytes) = parsing_stack(source) else {
        return too_deep_to_read(path, source, first_line);
    };
    let result = stack::with(bytes, || ruby_prism::parse(source));
    let parsed = read(&result, path, source, first_line, scopes);
    // Prism frees its tree one node inside another. How deep that is was
    // counted on the way down it, unless that stopped short or left out what
    // has no place in the tree, as it does after a syntax error.
    let nodes = if parsed.is_ok() {
        parsed.program.depth as usize * NODES_A_LEVEL
    } else {
        deepest_tree(source)
    };
    free(result, nodes);
    parsed
}

/// The answer for a source with a million brackets open at once, which is not
/// worth reading to find what else is the matter with it.
fn too_deep_to_read(path: &str, source: &[u8], first_line: i64) -> Parsed {
    let mut parsed = parse_at(path, b"", first_line, &EvalScopes::default());
    parsed.program.span = Span::new(0, source.len() as u32);
    parsed.errors.push(too_deep_at(parsed.program.span));
    parsed
}

fn too_deep_at(span: Span) -> Diagnostic {
    Diagnostic {
        span,
        message: TOO_DEEP.to_owned(),
        origin: Origin::Depth,
    }
}

/// What Prism's `result` says.
fn read(
    result: &ruby_prism::ParseResult<'_>,
    path: &str,
    source: &[u8],
    first_line: i64,
    scopes: &EvalScopes<'_>,
) -> Parsed {
    let to_diagnostic = |d: ruby_prism::Diagnostic<'_>| Diagnostic {
        span: lower::span_of(&d.location()),
        message: d.message().to_owned(),
        origin: Origin::Syntax,
    };
    let mut errors: Vec<Diagnostic> = result.errors().map(to_diagnostic).collect();
    let mut warnings: Vec<Diagnostic> = result.warnings().map(to_diagnostic).collect();

    let node = result.node();
    // Prism roots every parse at a ProgramNode, including a parse that failed
    // outright; there is no input for which this is None.
    let root = node
        .as_program_node()
        .expect("prism roots every parse at a ProgramNode");

    // Prism is not told whether the source is a script or an `eval` string, and
    // treats the last statement as one whose value nothing reads. Ruby reads
    // it — it is what `eval` and `require` answer — and does not warn.
    if let Some(last) = root.statements().body().iter().last() {
        let start = lower::span_of(&last.location()).start;
        warnings
            .retain(|d| d.span.start < start || !d.message.starts_with("possibly useless use of "));
    }

    let utf8_source = magic_encoding(source).is_none_or(|name| name.eq_ignore_ascii_case("utf-8"));
    let lower::Lowered {
        mut program,
        errors: lowering_errors,
        too_deep,
        regexps,
    } = lower::program(
        &root,
        lower::SourceOrigin {
            path,
            line_starts: &line_starts(source),
            first_line,
            checks_regexps: utf8_source,
        },
    );
    if let Some(map) = std::sync::Arc::get_mut(&mut program.source) {
        map.encoding = magic_encoding(source).map(String::into_boxed_str);
    }

    // These go down Prism's tree by its own `Visit`, which cannot ask for
    // stack, so they wait until its depth is known. After an error, parts of
    // the tree are not in what was counted.
    let counted = errors.is_empty() && lowering_errors.is_empty();
    let on_stack = |visit: &mut dyn FnMut()| {
        let visit_bytes = if cfg!(debug_assertions) { 4096 } else { 768 };
        let nodes = if counted {
            program.depth as usize * NODES_A_LEVEL
        } else {
            deepest_tree(source)
        };
        stack::with(nodes * visit_bytes, visit);
    };
    if scopes.yield_allowed && errors.iter().any(|d| d.message == "Invalid yield") {
        let mut open = OpenYields::default();
        if !too_deep {
            on_stack(&mut || open.visit_program_node(&root));
        }
        errors.retain(|d| {
            d.message != "Invalid yield" || !(too_deep || open.starts.contains(&d.span.start))
        });
    }
    if !scopes.forwarding.is_empty()
        && errors
            .iter()
            .any(|d| ANONYMOUS.iter().any(|a| d.message == a.missing))
    {
        let mut nesting = ForwardingNesting::default();
        if !too_deep {
            on_stack(&mut || nesting.visit_program_node(&root));
        }
        errors.retain_mut(|d| scopes.recheck_forwarding(&nesting, d));
    }

    // CRuby compiles a regexp literal as it parses it: a pattern that is not
    // valid Ruby is a `SyntaxError` before anything runs, and what Onigmo
    // warns about one is said once, here, however often it is evaluated.
    if errors.is_empty() && utf8_source && regexps && !too_deep {
        let mut literals = RegexpLiterals::default();
        on_stack(&mut || literals.visit_program_node(&root));
        errors.append(&mut literals.errors);
        warnings.append(&mut literals.warnings);
    }

    errors.extend(lowering_errors);
    if too_deep {
        errors.push(too_deep_at(program.span));
    }
    Parsed {
        program,
        errors,
        warnings,
    }
}

/// The file's source encoding from its magic comment, CRuby's rule: only the
/// first line, or the second after a `#!` line, and only a comment that is
/// the line's first token. Anywhere in it, `coding` followed by `:` or `=`
/// names the encoding — which is what makes the emacs (`-*- coding: x -*-`)
/// and vim (`fileencoding=x`) styles work as well as `# encoding: x`.
fn magic_encoding(source: &[u8]) -> Option<String> {
    let mut lines = source.split(|&b| b == b'\n');
    let first = lines.next()?;
    let line = if first.starts_with(b"#!") {
        lines.next()?
    } else {
        first
    };
    let text = line.trim_ascii_start();
    if !text.starts_with(b"#") {
        return None;
    }
    let lower = text.to_ascii_lowercase();
    let mut at = 0;
    while let Some(found) = lower[at..].windows(6).position(|w| w == b"coding") {
        let mut i = at + found + 6;
        at = i;
        if !matches!(text.get(i), Some(b':' | b'=')) {
            continue;
        }
        i += 1;
        while text.get(i).is_some_and(|b| b.is_ascii_whitespace()) {
            i += 1;
        }
        let start = i;
        while text
            .get(i)
            .is_some_and(|&b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
        {
            i += 1;
        }
        if i > start {
            return Some(String::from_utf8_lossy(&text[start..i]).into_owned());
        }
    }
    None
}

/// The byte offset each line starts at, line 1 first.
///
/// One pass per file rather than a scan per `__LINE__`, which matters because
/// the corpus reaches for the keyword in backtrace assertions across many
/// files.
fn line_starts(source: &[u8]) -> Vec<u32> {
    let mut starts = vec![0u32];
    for (index, &byte) in source.iter().enumerate() {
        if byte == b'\n' {
            starts.push(u32::try_from(index + 1).unwrap_or(u32::MAX));
        }
    }
    starts
}

/// Whether Ruby prints a parser warning only under `-w`.
///
/// Prism gives every warning a level, and the Rust binding does not expose
/// it, so this is `PM_WARNING_LEVEL_DEFAULT`'s list from Prism's
/// `diagnostic.c` by message: the ones `ruby -c` prints with no flags. Every
/// other warning is verbose.
#[must_use]
pub fn is_verbose_warning(message: &str) -> bool {
    const DEFAULT: &[&str] = &[
        "... at EOL, should be parenthesized?",
        "END in method; use at_exit",
        "integer literal in flip-flop",
        "shebang line ending with \\r may cause problems",
        "encountered \\r in middle of line, treated as a mere space",
    ];
    let default = DEFAULT.contains(&message)
        || (message.starts_with("key ")
            && message.contains(" is duplicated and overwritten on line "))
        || message.starts_with("found '= literal' in conditional")
        || message.starts_with("found `= literal' in conditional")
        || message.starts_with("invalid character syntax; use ")
        || message.ends_with(" is too big for a number variable, always nil")
        || message.starts_with("string literal in ")
        || message.starts_with("regular expression has redundant nested repeat operator ")
        || message.starts_with("nested repeat operator ")
        || message.starts_with("regex literal in ");
    !default
}

#[cfg(test)]
mod tests {
    use super::*;

    fn open_at_once(source: &[u8]) -> usize {
        brackets(source).open
    }

    /// Every bracket here is open at once, whatever hides the closing ones
    /// from a count: fewer would be too little stack for Prism.
    #[test]
    fn a_hidden_closing_bracket_closes_nothing() {
        for level in [
            "[",
            "[\")]\", ",
            "[ # ]\n ",
            "[/]/, ",
            "[?], ",
            "[%q(]), ",
            "[<<A, [\n]\nA\n",
            "[\"#{\"]\"}\", ",
            "[a\u{95}], ",
            "[\"\\\"]\", ",
            "[\n=begin\n]\n=end\n",
            "[{a: [1]}, ",
        ] {
            let source = format!("case 1; in {}", level.repeat(1000));
            assert!(open_at_once(source.as_bytes()) >= 1000, "{level}");
        }
        // Prism skips each of these that close, inside the `do`.
        let (open, close) = ("[".repeat(1000), "]".repeat(1000));
        let source = format!("case 1; in {open}-> do\n{close}\ncase 1; in {open}");
        assert_eq!(open_at_once(source.as_bytes()), 2000);
    }

    /// A wide source asks for no more stack than a narrow one.
    #[test]
    fn a_wide_source_asks_for_little_stack() {
        for element in [
            "[1, 2, {a: (3)}],\n",
            "[\"a (b)\", 'c]', {\"k\" => \"it's\"}], # x)\n",
            "%w[a b], [1, [2]],\n",
            "(a / b), (c ? d : e),\n",
        ] {
            let source = format!("x = [{}]", element.repeat(150_000));
            let bytes = parsing_stack(source.as_bytes()).expect("a stack");
            assert!(bytes < 2 * PRISM_DEPTH * PRISM_LEVEL, "{element}: {bytes}");
        }
    }

    /// Nor does one that is not code, however many there are.
    #[test]
    fn brackets_that_are_not_code_ask_for_little_stack() {
        let many = "(".repeat(900_000);
        for source in [
            format!("x = [\"{many}\"]"),
            format!("$stdout << '{many}'"),
            format!("x = \"#{{y}}\"\n# {many}\n42"),
            format!("x = <<A\n\"\nA\n__END__\n{many}"),
            format!("x = /\"/\r\n__END__\r\n{many}"),
        ] {
            let bytes = parsing_stack(source.as_bytes()).expect("a stack");
            assert!(bytes < 2 * PRISM_DEPTH * PRISM_LEVEL, "{bytes}");
            let nodes = deepest_tree(source.as_bytes());
            assert!(nodes < 2 * PRISM_DEPTH * NODES_A_LEVEL, "{nodes}");
        }
    }

    /// A quote or an `__END__` that is itself in a literal hides nothing.
    #[test]
    fn a_bracket_that_may_be_code_counts() {
        let many = "[".repeat(20_000);
        for before in [
            "x = <<A\n__END__\nA\n",
            "x = '\n__END__\n'\n",
            "=begin\n__END__\n=end\n",
            "x = /\"/; ",
            "x = ?\"; ",
            "x = %q(\"); ",
            "x = $\"; ",
            "x = `\"`; ",
            "x = <<A\n\"\nA\n",
            "=begin\n\"\n=end\n",
            "x = \"#{'\"'}\"; ",
        ] {
            let source = format!("{before}case 1; in {many}\"");
            let bytes = parsing_stack(source.as_bytes()).expect("a stack");
            assert!(bytes >= many.len() * PRISM_LEVEL, "{before}: {bytes}");
        }
    }

    /// How many of Prism's nodes are one inside another.
    fn depth(source: &str) -> usize {
        #[derive(Default)]
        struct Depth(usize, usize);
        impl<'pr> ruby_prism::Visit<'pr> for Depth {
            fn visit_branch_node_enter(&mut self, _: ruby_prism::Node<'pr>) {
                self.0 += 1;
                self.1 = self.1.max(self.0);
            }
            fn visit_branch_node_leave(&mut self) {
                self.0 -= 1;
            }
            fn visit_rescue_node(&mut self, node: &ruby_prism::RescueNode<'pr>) {
                self.0 += 1;
                self.1 = self.1.max(self.0);
                ruby_prism::visit_rescue_node(self, node);
                self.0 -= 1;
            }
        }
        stack::with(256 << 20, || {
            let result = ruby_prism::parse(source.as_bytes());
            let mut depth = Depth::default();
            depth.visit(&result.node());
            depth.1
        })
    }

    /// Prism's own tree is what the count is held to, for each way it links
    /// one node to the last, with what could pass for the end of it between.
    #[test]
    fn a_link_that_goes_round_the_last_is_counted() {
        const TIMES: usize = 400;
        for (start, link, end) in [
            ("1", ".a", ""),
            ("1", "&.a(1, 2)", ""),
            ("1", "\n  .a # b, c", "\n"),
            ("1", "\n  # b, c\n\n  .a", "\n"),
            ("A", "::A", ""),
            ("a", "[0, 1]", ""),
            ("a", " [0]", ""),
            ("1", " + 1", ""),
            ("1", " +\n1", ""),
            ("1", " + # a, b\n1", ""),
            ("1", " / 2", ""),
            ("1", "/2", ""),
            ("a", " % b", ""),
            ("a", " && b", ""),
            ("a", "\n || b", ""),
            ("1", " << 2", ""),
            ("a", " << b", ""),
            ("a", " <<b", ""),
            ("'a'", " + 'b,\n;'", ""),
            ("'a'", " + \"b, \\\", \"", ""),
            ("a", " + \"#{b, c}\"", ""),
            ("a", " + %q(b, c)", ""),
            ("a", " + ?,", ""),
            ("a", " + $,", ""),
            ("a", " + /,/", ""),
            ("a", " + `a, b`", ""),
            ("a", " + \\\n b", ""),
            ("a", " + <<A\nb, c\nd\nA\n.b", ""),
            ("a", " if b", ""),
            ("a", " if 1", ""),
            ("1", "if 1", ""),
            ("f a, b", " while c", ""),
            ("a", " rescue b", ""),
            ("a", " and b", ""),
            ("a", " or\nb", ""),
            ("begin; 1\n", "rescue A, B\n1\n", "end"),
            ("if a\n1\n", "elsif b\n1, 2\n", "end"),
            ("case 1; in a", "|1", " then 1 end"),
            ("f do; 1, 2; end", ".a(1)", ""),
            ("f do\n1\nend", "\n.a {\n1\n}", ""),
            ("->(a, b) { 1; 2 }", ".a", ""),
            ("-> a, b { 1; 2 }", ".a", ""),
            ("a.a 1, 2 { 3 }", ".a 1, 2 { 3 }", ""),
            ("a \u{e9}", ".\u{e9}", ""),
        ] {
            for trailing in ["", "\n1 +"] {
                let source = format!("{start}{}{end}{trailing}", link.repeat(TIMES));
                let (real, counted) = (depth(&source), linked(source.as_bytes()));
                assert!(real <= counted + 60, "{start}{link}: {real} {counted}");
            }
        }
        // A few links at each of many levels, which are Prism's to count.
        for (open, close) in [
            ("(1, ", ").a.a.a.a.a.a.a.a.a.a"),
            ("(", ")\n.a.a.a.a.a.a.a.a.a.a"),
            ("[1, 2, ", "][0][0][0][0][0][0][0]"),
            ("begin\n", "\nend.a.a.a.a.a.a.a.a.a.a\n"),
            ("if a\n1\nelse\n", "\nend.a.a.a.a.a.a.a.a.a.a\n"),
            ("f(1) { |a, b|\n", "\n}.a.a.a.a.a.a.a.a.a.a\n"),
            ("->a=(", "), b { 1 }.a.a.a.a.a.a.a.a.a.a\n"),
            ("\"#{", "}\".a.a.a.a.a.a.a.a.a.a"),
        ] {
            let source = open.repeat(200) + "1" + &close.repeat(200);
            let (real, counted) = (depth(&source), linked(source.as_bytes()));
            let levels = 200 * NODES_A_LEVEL;
            assert!(real <= counted + levels, "{open}{close}: {real} {counted}");
        }
    }

    /// Both for freeing the tree and for writing it out, and the source that
    /// has an error at its end.
    #[test]
    fn a_source_that_does_not_nest_has_a_shallow_tree() {
        for element in [
            "1, ",
            "1.5, -2,\n",
            "[1, 2], ",
            "{\"a, b\" => 'c', d: [1, nil]},\n",
            "a.b(1, c: 2)[0], # d.e\n",
            "(a / b), (c ? d : e), f.nil?,\n",
        ] {
            let source = format!("x = [{}1]", element.repeat(1_000_000 / element.len()));
            for source in [format!("{source}\n1 +"), source] {
                let nodes = deepest_tree(source.as_bytes());
                assert!(
                    nodes < 2 * PRISM_DEPTH * NODES_A_LEVEL,
                    "{element}: {nodes}"
                );
            }
        }
        for statement in ["a.b(1)\n", "x = y + 1; z << 2\n", "@a = b.c { |d| d.e }\n"] {
            let source = statement.repeat(100_000) + "1 +";
            let nodes = deepest_tree(source.as_bytes());
            assert!(
                nodes < 2 * PRISM_DEPTH * NODES_A_LEVEL,
                "{statement}: {nodes}"
            );
        }
    }
}
