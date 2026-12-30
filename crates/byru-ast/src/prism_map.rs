//! Where every Prism node lands in this tree.
//!
//! The issue behind this crate asks that every Prism node kind have a
//! `byru_ast` counterpart *or a documented reason it is folded into another*.
//! This table is that document, in a form a test can check: [`PRISM_NODES`] has
//! one row per node in Prism [`PRISM_VERSION`], and the tests below fail if a
//! row is missing, duplicated, or blank.
//!
//! It is deliberately data and not a `match` on Prism types: `byru-ast` must
//! not depend on `prism` (see `docs/architecture.md`), so the snapshot of
//! upstream's node set lives here as strings. The lowering in `byru-parse`
//! consumes this list to prove it handles every node.
//!
//! ## What the table does not cover
//!
//! Two kinds of Prism field are dropped on purpose, and neither is a fold,
//! because nothing is lost:
//!
//! - **Cached predicates.** `ArgumentsNodeFlags::CONTAINS_SPLAT`,
//!   `ArrayNodeFlags::CONTAINS_SPLAT`, `KeywordHashNodeFlags::SYMBOL_KEYS`,
//!   `ParenthesesNodeFlags::MULTIPLE_STATEMENTS`, and
//!   `ParameterFlags::REPEATED_PARAMETER` each restate something a walk of the
//!   children answers. Prism caches them for its C consumers; storing them here
//!   would be a second copy that can disagree with the tree.
//! - **Derived names.** The write-node families carry both a `read_name` and a
//!   `write_name` (`b` and `b=`, `[]` and `[]=`). `Target` keeps the read name
//!   and the compiler appends `=`, which is the rule Prism itself applies.
//!   `ClassNode` and `ModuleNode` likewise carry a `name` that is the last
//!   segment of their `constant_path`.
//!
//! Source positions beyond [`Span`](crate::Span) — `then`, `do`, the parens in
//! `def foo()` — are dropped too. See the crate docs on what this tree is not.
//!
//! ## Upgrading Prism
//!
//! Diff `config.yml` against [`PRISM_VERSION`], add or remove rows here, then
//! bump the constant. `node_count_matches_prism` fails until you do.

/// The Prism release [`PRISM_NODES`] was taken from.
pub const PRISM_VERSION: &str = "2.3.0";

/// How many node kinds that release defines.
pub const PRISM_NODE_COUNT: usize = 152;

/// One Prism node kind and its home in this tree.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NodeMapping {
    /// The Prism node name, as spelled in upstream's `config.yml`.
    pub prism: &'static str,
    /// The `byru_ast` type, variant, or field it becomes.
    pub byru: &'static str,
    /// Why it is not one-to-one. Empty when it is.
    pub note: &'static str,
}

impl NodeMapping {
    /// Whether this node folded into a shape that also serves other nodes.
    pub const fn is_folded(&self) -> bool {
        !self.note.is_empty()
    }
}

/// Every Prism node kind, sorted by name.
pub const PRISM_NODES: &[NodeMapping] = &[
    NodeMapping {
        prism: "AliasGlobalVariableNode",
        byru: "ExprKind::Alias",
        note: "Folded: `global: true` distinguishes it from the method form.",
    },
    NodeMapping {
        prism: "AliasMethodNode",
        byru: "ExprKind::Alias",
        note: "Folded: `global: false`.",
    },
    NodeMapping {
        prism: "AlternationPatternNode",
        byru: "ExprKind::AltPattern",
        note: "",
    },
    NodeMapping {
        prism: "AndNode",
        byru: "ExprKind::Logical",
        note: "Folded: `LogicalOp::And`.",
    },
    NodeMapping {
        prism: "ArgumentsNode",
        byru: "Call::args",
        note: "Folded: a bare `Vec<Expr>`; the wrapper carries nothing the list does not.",
    },
    NodeMapping {
        prism: "ArrayNode",
        byru: "ExprKind::Array",
        note: "",
    },
    NodeMapping {
        prism: "ArrayPatternNode",
        byru: "ExprKind::ArrayPattern",
        note: "",
    },
    NodeMapping {
        prism: "AssocNode",
        byru: "HashEntryKind::Pair",
        note: "",
    },
    NodeMapping {
        prism: "AssocSplatNode",
        byru: "HashEntryKind::Splat",
        note: "",
    },
    NodeMapping {
        prism: "BackReferenceReadNode",
        byru: "VarRef::BackRef",
        note: "",
    },
    NodeMapping {
        prism: "BeginNode",
        byru: "ExprKind::Begin",
        note: "",
    },
    NodeMapping {
        prism: "BlockArgumentNode",
        byru: "BlockArg::Pass",
        note: "",
    },
    NodeMapping {
        prism: "BlockLocalVariableNode",
        byru: "ParamList::locals",
        note: "Folded: carried as a field of its parent, which is the only place it can appear.",
    },
    NodeMapping {
        prism: "BlockNode",
        byru: "BlockArg::Block",
        note: "",
    },
    NodeMapping {
        prism: "BlockParameterNode",
        byru: "BlockParam",
        note: "",
    },
    NodeMapping {
        prism: "BlockParametersNode",
        byru: "ParamList",
        note: "Folded: same shape as `ParametersNode` plus block-locals, which `ParamList` already has.",
    },
    NodeMapping {
        prism: "BreakNode",
        byru: "ExprKind::Break",
        note: "",
    },
    NodeMapping {
        prism: "CallAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Call` + `AssignOp::And`.",
    },
    NodeMapping {
        prism: "CallNode",
        byru: "ExprKind::Call",
        note: "",
    },
    NodeMapping {
        prism: "CallOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Call` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "CallOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Call` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "CallTargetNode",
        byru: "TargetKind::Call",
        note: "",
    },
    NodeMapping {
        prism: "CapturePatternNode",
        byru: "ExprKind::CapturePattern",
        note: "",
    },
    NodeMapping {
        prism: "CaseMatchNode",
        byru: "ExprKind::Case",
        note: "Folded: `CaseBranches::In`.",
    },
    NodeMapping {
        prism: "CaseNode",
        byru: "ExprKind::Case",
        note: "Folded: `CaseBranches::When`.",
    },
    NodeMapping {
        prism: "ClassNode",
        byru: "ExprKind::Class",
        note: "",
    },
    NodeMapping {
        prism: "ClassVariableAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "ClassVariableOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "ClassVariableOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "ClassVariableReadNode",
        byru: "VarRef::Class",
        note: "",
    },
    NodeMapping {
        prism: "ClassVariableTargetNode",
        byru: "TargetKind::Var(VarRef::Class)",
        note: "",
    },
    NodeMapping {
        prism: "ClassVariableWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "ConstantAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "ConstantOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "ConstantOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "ConstantPathAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::And`.",
    },
    NodeMapping {
        prism: "ConstantPathNode",
        byru: "ExprKind::ConstPath",
        note: "",
    },
    NodeMapping {
        prism: "ConstantPathOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "ConstantPathOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "ConstantPathTargetNode",
        byru: "TargetKind::ConstPath",
        note: "",
    },
    NodeMapping {
        prism: "ConstantPathWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "ConstantReadNode",
        byru: "VarRef::Const",
        note: "",
    },
    NodeMapping {
        prism: "ConstantTargetNode",
        byru: "TargetKind::Var(VarRef::Const)",
        note: "",
    },
    NodeMapping {
        prism: "ConstantWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "DefNode",
        byru: "ExprKind::Def",
        note: "",
    },
    NodeMapping {
        prism: "DefinedNode",
        byru: "ExprKind::Defined",
        note: "",
    },
    NodeMapping {
        prism: "ElseNode",
        byru: "If::else_body",
        note: "Folded: an `Option<Vec<Expr>>` on `If`, `Case`, and `Begin`; the keyword adds nothing.",
    },
    NodeMapping {
        prism: "EmbeddedStatementsNode",
        byru: "StrPart::Interp",
        note: "",
    },
    NodeMapping {
        prism: "EmbeddedVariableNode",
        byru: "StrPart::Interp",
        note: "Folded: `#@a` is `#{@a}` with one expression.",
    },
    NodeMapping {
        prism: "EnsureNode",
        byru: "Begin::ensure_body",
        note: "Folded: carried as a field of its parent, which is the only place it can appear.",
    },
    NodeMapping {
        prism: "ErrorRecoveryNode",
        byru: "ExprKind::Missing",
        note: "",
    },
    NodeMapping {
        prism: "FalseNode",
        byru: "ExprKind::False",
        note: "",
    },
    NodeMapping {
        prism: "FindPatternNode",
        byru: "ExprKind::FindPattern",
        note: "",
    },
    NodeMapping {
        prism: "FlipFlopNode",
        byru: "ExprKind::FlipFlop",
        note: "",
    },
    NodeMapping {
        prism: "FloatNode",
        byru: "ExprKind::Float",
        note: "",
    },
    NodeMapping {
        prism: "ForNode",
        byru: "ExprKind::For",
        note: "",
    },
    NodeMapping {
        prism: "ForwardingArgumentsNode",
        byru: "ExprKind::ForwardingArgs",
        note: "",
    },
    NodeMapping {
        prism: "ForwardingParameterNode",
        byru: "KeywordRestKind::Forwarding",
        note: "Folded: Prism puts `...` in the keyword-rest slot; so does this.",
    },
    NodeMapping {
        prism: "ForwardingSuperNode",
        byru: "ExprKind::Super",
        note: "Folded: `args: None` is bare `super`, `Some(vec![])` is `super()`.",
    },
    NodeMapping {
        prism: "GlobalVariableAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "GlobalVariableOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "GlobalVariableOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "GlobalVariableReadNode",
        byru: "VarRef::Global",
        note: "",
    },
    NodeMapping {
        prism: "GlobalVariableTargetNode",
        byru: "TargetKind::Var(VarRef::Global)",
        note: "",
    },
    NodeMapping {
        prism: "GlobalVariableWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "HashNode",
        byru: "ExprKind::Hash",
        note: "Folded: `braces: true`.",
    },
    NodeMapping {
        prism: "HashPatternNode",
        byru: "ExprKind::HashPattern",
        note: "",
    },
    NodeMapping {
        prism: "IfNode",
        byru: "ExprKind::If",
        note: "Folded: `unless: false`. `elsif` is a nested `If` in `else_body`.",
    },
    NodeMapping {
        prism: "ImaginaryNode",
        byru: "ExprKind::Imaginary",
        note: "",
    },
    NodeMapping {
        prism: "ImplicitNode",
        byru: "ExprKind::Implicit",
        note: "",
    },
    NodeMapping {
        prism: "ImplicitRestNode",
        byru: "TargetKind::Splat(None)",
        note: "Folded: `a, = xs` binds exactly as `a, * = xs`.",
    },
    NodeMapping {
        prism: "InNode",
        byru: "InClause",
        note: "",
    },
    NodeMapping {
        prism: "IndexAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Index` + `AssignOp::And`.",
    },
    NodeMapping {
        prism: "IndexOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Index` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "IndexOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Index` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "IndexTargetNode",
        byru: "TargetKind::Index",
        note: "",
    },
    NodeMapping {
        prism: "InstanceVariableAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "InstanceVariableOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "InstanceVariableOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "InstanceVariableReadNode",
        byru: "VarRef::Instance",
        note: "",
    },
    NodeMapping {
        prism: "InstanceVariableTargetNode",
        byru: "TargetKind::Var(VarRef::Instance)",
        note: "",
    },
    NodeMapping {
        prism: "InstanceVariableWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "IntegerNode",
        byru: "ExprKind::Int",
        note: "",
    },
    NodeMapping {
        prism: "InterpolatedMatchLastLineNode",
        byru: "ExprKind::MatchLastLine",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedRegularExpressionNode",
        byru: "ExprKind::Regexp",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedStringNode",
        byru: "ExprKind::Str",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedSymbolNode",
        byru: "ExprKind::Sym",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedXStringNode",
        byru: "ExprKind::XStr",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "ItLocalVariableReadNode",
        byru: "VarRef::It",
        note: "",
    },
    NodeMapping {
        prism: "ItParametersNode",
        byru: "Params::It",
        note: "",
    },
    NodeMapping {
        prism: "KeywordHashNode",
        byru: "ExprKind::Hash",
        note: "Folded: `braces: false`.",
    },
    NodeMapping {
        prism: "KeywordRestParameterNode",
        byru: "KeywordRestKind::Named",
        note: "",
    },
    NodeMapping {
        prism: "LambdaNode",
        byru: "ExprKind::Lambda",
        note: "",
    },
    NodeMapping {
        prism: "LocalVariableAndWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "LocalVariableOperatorWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "LocalVariableOrWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "LocalVariableReadNode",
        byru: "VarRef::Local",
        note: "",
    },
    NodeMapping {
        prism: "LocalVariableTargetNode",
        byru: "TargetKind::Var(VarRef::Local)",
        note: "",
    },
    NodeMapping {
        prism: "LocalVariableWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "MatchLastLineNode",
        byru: "ExprKind::MatchLastLine",
        note: "",
    },
    NodeMapping {
        prism: "MatchPredicateNode",
        byru: "ExprKind::MatchPattern",
        note: "Folded: `raises: false` is `in`.",
    },
    NodeMapping {
        prism: "MatchRequiredNode",
        byru: "ExprKind::MatchPattern",
        note: "Folded: `raises: true` is `=>`.",
    },
    NodeMapping {
        prism: "MatchWriteNode",
        byru: "ExprKind::MatchWrite",
        note: "",
    },
    NodeMapping {
        prism: "ModuleNode",
        byru: "ExprKind::Module",
        note: "",
    },
    NodeMapping {
        prism: "MultiTargetNode",
        byru: "TargetKind::Multi",
        note: "",
    },
    NodeMapping {
        prism: "MultiWriteNode",
        byru: "ExprKind::Assign",
        note: "Folded: `TargetKind::Multi` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "NextNode",
        byru: "ExprKind::Next",
        note: "",
    },
    NodeMapping {
        prism: "NilNode",
        byru: "ExprKind::Nil",
        note: "",
    },
    NodeMapping {
        prism: "NoBlockParameterNode",
        byru: "ExprKind::Missing",
        note: "Not Ruby 4.0: `&nil` in a parameter list is 4.1's, and programs are parsed as 4.0.",
    },
    NodeMapping {
        prism: "NoKeywordsParameterNode",
        byru: "KeywordRestKind::Forbidden",
        note: "Folded: `PatternRest::Forbidden` in a hash pattern, which is the other place `**nil` is legal.",
    },
    NodeMapping {
        prism: "NumberedParametersNode",
        byru: "Params::Numbered",
        note: "",
    },
    NodeMapping {
        prism: "NumberedReferenceReadNode",
        byru: "VarRef::NumberedRef",
        note: "",
    },
    NodeMapping {
        prism: "OptionalKeywordParameterNode",
        byru: "KeywordParam",
        note: "Folded: `default: Some(_)`.",
    },
    NodeMapping {
        prism: "OptionalParameterNode",
        byru: "OptionalParam",
        note: "",
    },
    NodeMapping {
        prism: "OrNode",
        byru: "ExprKind::Logical",
        note: "Folded: `LogicalOp::Or`.",
    },
    NodeMapping {
        prism: "ParametersNode",
        byru: "ParamList",
        note: "",
    },
    NodeMapping {
        prism: "ParenthesesNode",
        byru: "ExprKind::Parens",
        note: "",
    },
    NodeMapping {
        prism: "PinnedExpressionNode",
        byru: "ExprKind::Pin",
        note: "",
    },
    NodeMapping {
        prism: "PinnedVariableNode",
        byru: "ExprKind::Pin",
        note: "Folded: a pinned variable is a pinned expression whose inner node is a read.",
    },
    NodeMapping {
        prism: "PostExecutionNode",
        byru: "ExprKind::Exec",
        note: "Folded: `ExecKind::Post`.",
    },
    NodeMapping {
        prism: "PreExecutionNode",
        byru: "ExprKind::Exec",
        note: "Folded: `ExecKind::Pre`.",
    },
    NodeMapping {
        prism: "ProgramNode",
        byru: "Program",
        note: "",
    },
    NodeMapping {
        prism: "RangeNode",
        byru: "ExprKind::Range",
        note: "",
    },
    NodeMapping {
        prism: "RationalNode",
        byru: "ExprKind::Rational",
        note: "",
    },
    NodeMapping {
        prism: "RedoNode",
        byru: "ExprKind::Redo",
        note: "",
    },
    NodeMapping {
        prism: "RegularExpressionNode",
        byru: "ExprKind::Regexp",
        note: "",
    },
    NodeMapping {
        prism: "RequiredKeywordParameterNode",
        byru: "KeywordParam",
        note: "Folded: `default: None`.",
    },
    NodeMapping {
        prism: "RequiredParameterNode",
        byru: "RequiredParamKind::Named",
        note: "",
    },
    NodeMapping {
        prism: "RescueModifierNode",
        byru: "ExprKind::RescueMod",
        note: "",
    },
    NodeMapping {
        prism: "RescueNode",
        byru: "Rescue",
        note: "Folded: the `subsequent` chain flattens into `Begin::rescues`.",
    },
    NodeMapping {
        prism: "RestParameterNode",
        byru: "RestParam",
        note: "",
    },
    NodeMapping {
        prism: "RetryNode",
        byru: "ExprKind::Retry",
        note: "",
    },
    NodeMapping {
        prism: "ReturnNode",
        byru: "ExprKind::Return",
        note: "",
    },
    NodeMapping {
        prism: "SelfNode",
        byru: "ExprKind::SelfExpr",
        note: "",
    },
    NodeMapping {
        prism: "ShareableConstantNode",
        byru: "ExprKind::ShareableConstant",
        note: "",
    },
    NodeMapping {
        prism: "SingletonClassNode",
        byru: "ExprKind::SingletonClass",
        note: "",
    },
    NodeMapping {
        prism: "SourceEncodingNode",
        byru: "ExprKind::SourceEncoding",
        note: "",
    },
    NodeMapping {
        prism: "SourceFileNode",
        byru: "ExprKind::SourceFile",
        note: "",
    },
    NodeMapping {
        prism: "SourceLineNode",
        byru: "ExprKind::SourceLine",
        note: "",
    },
    NodeMapping {
        prism: "SplatNode",
        byru: "ExprKind::Splat",
        note: "",
    },
    NodeMapping {
        prism: "StatementsNode",
        byru: "Vec<Expr>",
        note: "Folded: statement lists are plain vectors; there is no wrapper node.",
    },
    NodeMapping {
        prism: "StringNode",
        byru: "ExprKind::Str",
        note: "",
    },
    NodeMapping {
        prism: "SuperNode",
        byru: "ExprKind::Super",
        note: "",
    },
    NodeMapping {
        prism: "SymbolNode",
        byru: "ExprKind::Sym",
        note: "",
    },
    NodeMapping {
        prism: "TrueNode",
        byru: "ExprKind::True",
        note: "",
    },
    NodeMapping {
        prism: "UndefNode",
        byru: "ExprKind::Undef",
        note: "",
    },
    NodeMapping {
        prism: "UnlessNode",
        byru: "ExprKind::If",
        note: "Folded: `unless: true`. The flag is kept so `byru fmt` reprints the keyword.",
    },
    NodeMapping {
        prism: "UntilNode",
        byru: "ExprKind::While",
        note: "Folded: `until: true`, not a negated predicate, for the same reason.",
    },
    NodeMapping {
        prism: "WhenNode",
        byru: "WhenClause",
        note: "",
    },
    NodeMapping {
        prism: "WhileNode",
        byru: "ExprKind::While",
        note: "",
    },
    NodeMapping {
        prism: "XStringNode",
        byru: "ExprKind::XStr",
        note: "",
    },
    NodeMapping {
        prism: "YieldNode",
        byru: "ExprKind::Yield",
        note: "",
    },
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn node_count_matches_prism() {
        assert_eq!(
            PRISM_NODES.len(),
            PRISM_NODE_COUNT,
            "table has {} rows but Prism {PRISM_VERSION} defines {PRISM_NODE_COUNT} nodes",
            PRISM_NODES.len()
        );
    }

    #[test]
    fn every_node_has_a_home() {
        for m in PRISM_NODES {
            assert!(!m.prism.is_empty(), "a row has no Prism name");
            assert!(
                !m.byru.is_empty(),
                "{} has no byru_ast counterpart; give it one or document the fold",
                m.prism
            );
            assert!(
                m.prism.ends_with("Node"),
                "{} is not a Prism node name",
                m.prism
            );
        }
    }

    #[test]
    fn names_are_unique_and_sorted() {
        let names: Vec<_> = PRISM_NODES.iter().map(|m| m.prism).collect();
        let mut sorted = names.clone();
        sorted.sort_unstable();
        assert_eq!(
            names, sorted,
            "keep the table sorted so diffs stay readable"
        );
        sorted.dedup();
        assert_eq!(sorted.len(), names.len(), "a Prism node is listed twice");
    }

    #[test]
    fn folds_are_the_minority() {
        // Not a rule, a tripwire: if most of the tree became notes, the fold
        // went too far and the AST stopped resembling Ruby.
        let folded = PRISM_NODES.iter().filter(|m| m.is_folded()).count();
        assert!(
            folded < PRISM_NODES.len() / 2,
            "{folded} of {PRISM_NODE_COUNT} nodes folded"
        );
    }
}
