//! Where every Prism node lands in this tree.
//!
//! The issue behind this crate asks that every Prism node kind have a
//! `rosicler_ast` counterpart *or a documented reason it is folded into another*.
//! This table is that document, in a form a test can check: [`PRISM_NODES`] has
//! one row per node in Prism [`PRISM_VERSION`], and the tests below fail if a
//! row is missing, duplicated, or blank.
//!
//! It is deliberately data and not a `match` on Prism types: `rosicler-ast` must
//! not depend on `prism` (see `docs/architecture.md`), so the snapshot of
//! upstream's node set lives here as strings. The lowering in `rosicler-parse`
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
pub const PRISM_VERSION: &str = "1.9.0";

/// How many node kinds that release defines.
pub const PRISM_NODE_COUNT: usize = 151;

/// One Prism node kind and its home in this tree.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NodeMapping {
    /// The Prism node name, as spelled in upstream's `config.yml`.
    pub prism: &'static str,
    /// The `rosicler_ast` type, variant, or field it becomes.
    pub rosicler: &'static str,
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
        rosicler: "ExprKind::Alias",
        note: "Folded: `global: true` distinguishes it from the method form.",
    },
    NodeMapping {
        prism: "AliasMethodNode",
        rosicler: "ExprKind::Alias",
        note: "Folded: `global: false`.",
    },
    NodeMapping {
        prism: "AlternationPatternNode",
        rosicler: "ExprKind::AltPattern",
        note: "",
    },
    NodeMapping {
        prism: "AndNode",
        rosicler: "ExprKind::Logical",
        note: "Folded: `LogicalOp::And`.",
    },
    NodeMapping {
        prism: "ArgumentsNode",
        rosicler: "Call::args",
        note: "Folded: a bare `Vec<Expr>`; the wrapper carries nothing the list does not.",
    },
    NodeMapping {
        prism: "ArrayNode",
        rosicler: "ExprKind::Array",
        note: "",
    },
    NodeMapping {
        prism: "ArrayPatternNode",
        rosicler: "ExprKind::ArrayPattern",
        note: "",
    },
    NodeMapping {
        prism: "AssocNode",
        rosicler: "HashEntryKind::Pair",
        note: "",
    },
    NodeMapping {
        prism: "AssocSplatNode",
        rosicler: "HashEntryKind::Splat",
        note: "",
    },
    NodeMapping {
        prism: "BackReferenceReadNode",
        rosicler: "VarRef::BackRef",
        note: "",
    },
    NodeMapping {
        prism: "BeginNode",
        rosicler: "ExprKind::Begin",
        note: "",
    },
    NodeMapping {
        prism: "BlockArgumentNode",
        rosicler: "BlockArg::Pass",
        note: "",
    },
    NodeMapping {
        prism: "BlockLocalVariableNode",
        rosicler: "ParamList::locals",
        note: "Folded: carried as a field of its parent, which is the only place it can appear.",
    },
    NodeMapping {
        prism: "BlockNode",
        rosicler: "BlockArg::Block",
        note: "",
    },
    NodeMapping {
        prism: "BlockParameterNode",
        rosicler: "BlockParam",
        note: "",
    },
    NodeMapping {
        prism: "BlockParametersNode",
        rosicler: "ParamList",
        note: "Folded: same shape as `ParametersNode` plus block-locals, which `ParamList` already has.",
    },
    NodeMapping {
        prism: "BreakNode",
        rosicler: "ExprKind::Break",
        note: "",
    },
    NodeMapping {
        prism: "CallAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Call` + `AssignOp::And`.",
    },
    NodeMapping {
        prism: "CallNode",
        rosicler: "ExprKind::Call",
        note: "",
    },
    NodeMapping {
        prism: "CallOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Call` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "CallOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Call` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "CallTargetNode",
        rosicler: "TargetKind::Call",
        note: "",
    },
    NodeMapping {
        prism: "CapturePatternNode",
        rosicler: "ExprKind::CapturePattern",
        note: "",
    },
    NodeMapping {
        prism: "CaseMatchNode",
        rosicler: "ExprKind::Case",
        note: "Folded: `CaseBranches::In`.",
    },
    NodeMapping {
        prism: "CaseNode",
        rosicler: "ExprKind::Case",
        note: "Folded: `CaseBranches::When`.",
    },
    NodeMapping {
        prism: "ClassNode",
        rosicler: "ExprKind::Class",
        note: "",
    },
    NodeMapping {
        prism: "ClassVariableAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "ClassVariableOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "ClassVariableOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "ClassVariableReadNode",
        rosicler: "VarRef::Class",
        note: "",
    },
    NodeMapping {
        prism: "ClassVariableTargetNode",
        rosicler: "TargetKind::Var(VarRef::Class)",
        note: "",
    },
    NodeMapping {
        prism: "ClassVariableWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Class)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "ConstantAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "ConstantOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "ConstantOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "ConstantPathAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::And`.",
    },
    NodeMapping {
        prism: "ConstantPathNode",
        rosicler: "ExprKind::ConstPath",
        note: "",
    },
    NodeMapping {
        prism: "ConstantPathOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "ConstantPathOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "ConstantPathTargetNode",
        rosicler: "TargetKind::ConstPath",
        note: "",
    },
    NodeMapping {
        prism: "ConstantPathWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::ConstPath` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "ConstantReadNode",
        rosicler: "VarRef::Const",
        note: "",
    },
    NodeMapping {
        prism: "ConstantTargetNode",
        rosicler: "TargetKind::Var(VarRef::Const)",
        note: "",
    },
    NodeMapping {
        prism: "ConstantWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Const)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "DefNode",
        rosicler: "ExprKind::Def",
        note: "",
    },
    NodeMapping {
        prism: "DefinedNode",
        rosicler: "ExprKind::Defined",
        note: "",
    },
    NodeMapping {
        prism: "ElseNode",
        rosicler: "If::else_body",
        note: "Folded: an `Option<Vec<Expr>>` on `If`, `Case`, and `Begin`; the keyword adds nothing.",
    },
    NodeMapping {
        prism: "EmbeddedStatementsNode",
        rosicler: "StrPart::Interp",
        note: "",
    },
    NodeMapping {
        prism: "EmbeddedVariableNode",
        rosicler: "StrPart::Interp",
        note: "Folded: `#@a` is `#{@a}` with one expression.",
    },
    NodeMapping {
        prism: "EnsureNode",
        rosicler: "Begin::ensure_body",
        note: "Folded: carried as a field of its parent, which is the only place it can appear.",
    },
    NodeMapping {
        prism: "FalseNode",
        rosicler: "ExprKind::False",
        note: "",
    },
    NodeMapping {
        prism: "FindPatternNode",
        rosicler: "ExprKind::FindPattern",
        note: "",
    },
    NodeMapping {
        prism: "FlipFlopNode",
        rosicler: "ExprKind::FlipFlop",
        note: "",
    },
    NodeMapping {
        prism: "FloatNode",
        rosicler: "ExprKind::Float",
        note: "",
    },
    NodeMapping {
        prism: "ForNode",
        rosicler: "ExprKind::For",
        note: "",
    },
    NodeMapping {
        prism: "ForwardingArgumentsNode",
        rosicler: "ExprKind::ForwardingArgs",
        note: "",
    },
    NodeMapping {
        prism: "ForwardingParameterNode",
        rosicler: "KeywordRestKind::Forwarding",
        note: "Folded: Prism puts `...` in the keyword-rest slot; so does this.",
    },
    NodeMapping {
        prism: "ForwardingSuperNode",
        rosicler: "ExprKind::Super",
        note: "Folded: `args: None` is bare `super`, `Some(vec![])` is `super()`.",
    },
    NodeMapping {
        prism: "GlobalVariableAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "GlobalVariableOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "GlobalVariableOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "GlobalVariableReadNode",
        rosicler: "VarRef::Global",
        note: "",
    },
    NodeMapping {
        prism: "GlobalVariableTargetNode",
        rosicler: "TargetKind::Var(VarRef::Global)",
        note: "",
    },
    NodeMapping {
        prism: "GlobalVariableWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Global)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "HashNode",
        rosicler: "ExprKind::Hash",
        note: "Folded: `braces: true`.",
    },
    NodeMapping {
        prism: "HashPatternNode",
        rosicler: "ExprKind::HashPattern",
        note: "",
    },
    NodeMapping {
        prism: "IfNode",
        rosicler: "ExprKind::If",
        note: "Folded: `unless: false`. `elsif` is a nested `If` in `else_body`.",
    },
    NodeMapping {
        prism: "ImaginaryNode",
        rosicler: "ExprKind::Imaginary",
        note: "",
    },
    NodeMapping {
        prism: "ImplicitNode",
        rosicler: "ExprKind::Implicit",
        note: "",
    },
    NodeMapping {
        prism: "ImplicitRestNode",
        rosicler: "TargetKind::Splat(None)",
        note: "Folded: `a, = xs` binds exactly as `a, * = xs`.",
    },
    NodeMapping {
        prism: "InNode",
        rosicler: "InClause",
        note: "",
    },
    NodeMapping {
        prism: "IndexAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Index` + `AssignOp::And`.",
    },
    NodeMapping {
        prism: "IndexOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Index` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "IndexOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Index` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "IndexTargetNode",
        rosicler: "TargetKind::Index",
        note: "",
    },
    NodeMapping {
        prism: "InstanceVariableAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "InstanceVariableOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "InstanceVariableOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "InstanceVariableReadNode",
        rosicler: "VarRef::Instance",
        note: "",
    },
    NodeMapping {
        prism: "InstanceVariableTargetNode",
        rosicler: "TargetKind::Var(VarRef::Instance)",
        note: "",
    },
    NodeMapping {
        prism: "InstanceVariableWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Instance)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "IntegerNode",
        rosicler: "ExprKind::Int",
        note: "",
    },
    NodeMapping {
        prism: "InterpolatedMatchLastLineNode",
        rosicler: "ExprKind::MatchLastLine",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedRegularExpressionNode",
        rosicler: "ExprKind::Regexp",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedStringNode",
        rosicler: "ExprKind::Str",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedSymbolNode",
        rosicler: "ExprKind::Sym",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "InterpolatedXStringNode",
        rosicler: "ExprKind::XStr",
        note: "Folded: a literal with no interpolation is one `StrPart::Bytes`.",
    },
    NodeMapping {
        prism: "ItLocalVariableReadNode",
        rosicler: "VarRef::It",
        note: "",
    },
    NodeMapping {
        prism: "ItParametersNode",
        rosicler: "Params::It",
        note: "",
    },
    NodeMapping {
        prism: "KeywordHashNode",
        rosicler: "ExprKind::Hash",
        note: "Folded: `braces: false`.",
    },
    NodeMapping {
        prism: "KeywordRestParameterNode",
        rosicler: "KeywordRestKind::Named",
        note: "",
    },
    NodeMapping {
        prism: "LambdaNode",
        rosicler: "ExprKind::Lambda",
        note: "",
    },
    NodeMapping {
        prism: "LocalVariableAndWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::And`. Folded: the variable kind lives in `Target`, so every compound assignment shares one path.",
    },
    NodeMapping {
        prism: "LocalVariableOperatorWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::Binary`.",
    },
    NodeMapping {
        prism: "LocalVariableOrWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::Or`.",
    },
    NodeMapping {
        prism: "LocalVariableReadNode",
        rosicler: "VarRef::Local",
        note: "",
    },
    NodeMapping {
        prism: "LocalVariableTargetNode",
        rosicler: "TargetKind::Var(VarRef::Local)",
        note: "",
    },
    NodeMapping {
        prism: "LocalVariableWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Var(VarRef::Local)` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "MatchLastLineNode",
        rosicler: "ExprKind::MatchLastLine",
        note: "",
    },
    NodeMapping {
        prism: "MatchPredicateNode",
        rosicler: "ExprKind::MatchPattern",
        note: "Folded: `raises: false` is `in`.",
    },
    NodeMapping {
        prism: "MatchRequiredNode",
        rosicler: "ExprKind::MatchPattern",
        note: "Folded: `raises: true` is `=>`.",
    },
    NodeMapping {
        prism: "MatchWriteNode",
        rosicler: "ExprKind::MatchWrite",
        note: "",
    },
    NodeMapping {
        prism: "MissingNode",
        rosicler: "ExprKind::Missing",
        note: "",
    },
    NodeMapping {
        prism: "ModuleNode",
        rosicler: "ExprKind::Module",
        note: "",
    },
    NodeMapping {
        prism: "MultiTargetNode",
        rosicler: "TargetKind::Multi",
        note: "",
    },
    NodeMapping {
        prism: "MultiWriteNode",
        rosicler: "ExprKind::Assign",
        note: "Folded: `TargetKind::Multi` + `AssignOp::Assign`.",
    },
    NodeMapping {
        prism: "NextNode",
        rosicler: "ExprKind::Next",
        note: "",
    },
    NodeMapping {
        prism: "NilNode",
        rosicler: "ExprKind::Nil",
        note: "",
    },
    NodeMapping {
        prism: "NoKeywordsParameterNode",
        rosicler: "KeywordRestKind::Forbidden",
        note: "Folded: `PatternRest::Forbidden` in a hash pattern, which is the other place `**nil` is legal.",
    },
    NodeMapping {
        prism: "NumberedParametersNode",
        rosicler: "Params::Numbered",
        note: "",
    },
    NodeMapping {
        prism: "NumberedReferenceReadNode",
        rosicler: "VarRef::NumberedRef",
        note: "",
    },
    NodeMapping {
        prism: "OptionalKeywordParameterNode",
        rosicler: "KeywordParam",
        note: "Folded: `default: Some(_)`.",
    },
    NodeMapping {
        prism: "OptionalParameterNode",
        rosicler: "OptionalParam",
        note: "",
    },
    NodeMapping {
        prism: "OrNode",
        rosicler: "ExprKind::Logical",
        note: "Folded: `LogicalOp::Or`.",
    },
    NodeMapping {
        prism: "ParametersNode",
        rosicler: "ParamList",
        note: "",
    },
    NodeMapping {
        prism: "ParenthesesNode",
        rosicler: "ExprKind::Parens",
        note: "",
    },
    NodeMapping {
        prism: "PinnedExpressionNode",
        rosicler: "ExprKind::Pin",
        note: "",
    },
    NodeMapping {
        prism: "PinnedVariableNode",
        rosicler: "ExprKind::Pin",
        note: "Folded: a pinned variable is a pinned expression whose inner node is a read.",
    },
    NodeMapping {
        prism: "PostExecutionNode",
        rosicler: "ExprKind::Exec",
        note: "Folded: `ExecKind::Post`.",
    },
    NodeMapping {
        prism: "PreExecutionNode",
        rosicler: "ExprKind::Exec",
        note: "Folded: `ExecKind::Pre`.",
    },
    NodeMapping {
        prism: "ProgramNode",
        rosicler: "Program",
        note: "",
    },
    NodeMapping {
        prism: "RangeNode",
        rosicler: "ExprKind::Range",
        note: "",
    },
    NodeMapping {
        prism: "RationalNode",
        rosicler: "ExprKind::Rational",
        note: "",
    },
    NodeMapping {
        prism: "RedoNode",
        rosicler: "ExprKind::Redo",
        note: "",
    },
    NodeMapping {
        prism: "RegularExpressionNode",
        rosicler: "ExprKind::Regexp",
        note: "",
    },
    NodeMapping {
        prism: "RequiredKeywordParameterNode",
        rosicler: "KeywordParam",
        note: "Folded: `default: None`.",
    },
    NodeMapping {
        prism: "RequiredParameterNode",
        rosicler: "RequiredParamKind::Named",
        note: "",
    },
    NodeMapping {
        prism: "RescueModifierNode",
        rosicler: "ExprKind::RescueMod",
        note: "",
    },
    NodeMapping {
        prism: "RescueNode",
        rosicler: "Rescue",
        note: "Folded: the `subsequent` chain flattens into `Begin::rescues`.",
    },
    NodeMapping {
        prism: "RestParameterNode",
        rosicler: "RestParam",
        note: "",
    },
    NodeMapping {
        prism: "RetryNode",
        rosicler: "ExprKind::Retry",
        note: "",
    },
    NodeMapping {
        prism: "ReturnNode",
        rosicler: "ExprKind::Return",
        note: "",
    },
    NodeMapping {
        prism: "SelfNode",
        rosicler: "ExprKind::SelfExpr",
        note: "",
    },
    NodeMapping {
        prism: "ShareableConstantNode",
        rosicler: "ExprKind::ShareableConstant",
        note: "",
    },
    NodeMapping {
        prism: "SingletonClassNode",
        rosicler: "ExprKind::SingletonClass",
        note: "",
    },
    NodeMapping {
        prism: "SourceEncodingNode",
        rosicler: "ExprKind::SourceEncoding",
        note: "",
    },
    NodeMapping {
        prism: "SourceFileNode",
        rosicler: "ExprKind::SourceFile",
        note: "",
    },
    NodeMapping {
        prism: "SourceLineNode",
        rosicler: "ExprKind::SourceLine",
        note: "",
    },
    NodeMapping {
        prism: "SplatNode",
        rosicler: "ExprKind::Splat",
        note: "",
    },
    NodeMapping {
        prism: "StatementsNode",
        rosicler: "Vec<Expr>",
        note: "Folded: statement lists are plain vectors; there is no wrapper node.",
    },
    NodeMapping {
        prism: "StringNode",
        rosicler: "ExprKind::Str",
        note: "",
    },
    NodeMapping {
        prism: "SuperNode",
        rosicler: "ExprKind::Super",
        note: "",
    },
    NodeMapping {
        prism: "SymbolNode",
        rosicler: "ExprKind::Sym",
        note: "",
    },
    NodeMapping {
        prism: "TrueNode",
        rosicler: "ExprKind::True",
        note: "",
    },
    NodeMapping {
        prism: "UndefNode",
        rosicler: "ExprKind::Undef",
        note: "",
    },
    NodeMapping {
        prism: "UnlessNode",
        rosicler: "ExprKind::If",
        note: "Folded: `unless: true`. The flag is kept so `rosicler fmt` reprints the keyword.",
    },
    NodeMapping {
        prism: "UntilNode",
        rosicler: "ExprKind::While",
        note: "Folded: `until: true`, not a negated predicate, for the same reason.",
    },
    NodeMapping {
        prism: "WhenNode",
        rosicler: "WhenClause",
        note: "",
    },
    NodeMapping {
        prism: "WhileNode",
        rosicler: "ExprKind::While",
        note: "",
    },
    NodeMapping {
        prism: "XStringNode",
        rosicler: "ExprKind::XStr",
        note: "",
    },
    NodeMapping {
        prism: "YieldNode",
        rosicler: "ExprKind::Yield",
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
                !m.rosicler.is_empty(),
                "{} has no rosicler_ast counterpart; give it one or document the fold",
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
