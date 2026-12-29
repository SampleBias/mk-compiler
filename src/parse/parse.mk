import src.diag
import src.lex
import src.load

export enum UnaryOp {
    Neg
    Not
    BitNot
}

export enum BinaryOp {
    Add
    Sub
    Mul
    Div
    Rem
    AddWrap
    SubWrap
    MulWrap
    Shl
    Shr
    BitAnd
    BitOr
    BitXor
    Eq
    Ne
    Lt
    Le
    Gt
    Ge
    And
    Or
}

export enum AssignOp {
    Set
    Add
    Sub
    Mul
    Div
    Rem
    AddWrap
    SubWrap
    MulWrap
    BitAnd
    BitOr
    BitXor
    Shl
    Shr
}

export struct Param {
    export name_tok: int
    export type_tok: int
    export span: load.Span
}

export enum Expr {
    Name(tok: int, span: load.Span)
    Integer(tok: int, value: u64, span: load.Span)
    Boolean(tok: int, value: bool, span: load.Span)
    Group(inner: int, span: load.Span)
    Unary(op: UnaryOp, op_tok: int, operand: int, span: load.Span)
    Binary(op: BinaryOp, op_tok: int, lhs: int, rhs: int, span: load.Span)
    Call(callee: int, args_start: int, args_len: int, span: load.Span)
}

export enum Stmt {
    Bind(name_tok: int, type_tok: ?int, init: ?int, mutable: bool, span: load.Span)
    Assign(target_tok: int, op: AssignOp, value: int, span: load.Span)
    Discard(value: int, span: load.Span)
    ExprStmt(expr: int, span: load.Span)
    If(cond: int, then_start: int, then_len: int, else_start: int, else_len: int, span: load.Span)
    Loop(cond: ?int, body_start: int, body_len: int, span: load.Span)
    Block(stmts_start: int, stmts_len: int, span: load.Span)
    Break(keyword_tok: int, span: load.Span)
    Continue(keyword_tok: int, span: load.Span)
    Return(keyword_tok: int, value: ?int, span: load.Span)
}

export struct Function {
    export name_tok: int
    export exported: bool
    export params_start: int
    export params_len: int
    export result_tok: ?int
    export stmts_start: int
    export stmts_len: int
    export close_brace_tok: int
    export span: load.Span
}

export view struct Ast {
    export functions: List[Function]
    export params: List[Param]
    export stmts: List[Stmt]
    export stmt_lists: List[int]
    export exprs: List[Expr]
    export expr_lists: List[int]
}

export Ast.FuncParams(&self, f: &Function): []Param from self {
    return self.params[f.params_start..f.params_start + f.params_len]
}

export Ast.StmtSlice(&self, start: int, len: int): []int from self {
    return self.stmt_lists[start..start + len]
}

export Ast.ExprSlice(&self, start: int, len: int): []int from self {
    return self.expr_lists[start..start + len]
}

export Ast.ExprSpan(&self, id: int): load.Span {
    return match self.exprs[id] {
        .Name(tok: _, span) { span }
        .Integer(tok: _, value: _, span) { span }
        .Boolean(tok: _, value: _, span) { span }
        .Group(inner: _, span) { span }
        .Unary(op: _, op_tok: _, operand: _, span) { span }
        .Binary(op: _, op_tok: _, lhs: _, rhs: _, span) { span }
        .Call(callee: _, args_start: _, args_len: _, span) { span }
    }
}

error Stop

struct Parser {
    source: str
    tokens: []lex.Token
    at: int
    loop_depth: int
}

const PrecOr = 2
const PrecAnd = 3
const PrecCompare = 4
const PrecAdd = 5
const PrecMul = 6

/// Parses functions, scalar expressions, and control flow into arena-indexed AST pools.
export File(
    a: &Arena,
    file: &load.SourceFile,
    tokens: []lex.Token,
    diags: mut diag.DiagList,
): OutOfMemory!Ast from a {
    var ast := Ast(
        functions: List[Function].New(a),
        params: List[Param].New(a),
        stmts: List[Stmt].New(a),
        stmt_lists: List[int].New(a),
        exprs: List[Expr].New(a),
        expr_lists: List[int].New(a),
    )
    var p := Parser(source: file.text, tokens, at: 0, loop_depth: 0)
    p.FileLoop(a, mut ast, diags) else e {
        match e {
            Stop {}
            OutOfMemory { fail OutOfMemory }
        }
    }
    return ast
}

Parser.FileLoop(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    self.SkipTrivia()
    for self.Kind() != .Eof {
        if self.Take(.Term) { continue }
        try self.FunctionDecl(a, ast, diags)
        if self.Kind() != .Eof && !self.Take(.Term) {
            try self.Record(diags, "E0101", "invalid syntax", self.at)
            fail Stop
        }
    }
}

Parser.FunctionDecl(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    start_span := self.tokens[self.at].span
    exported := self.Take(.KwExport)
    kind := self.Kind()
    if (kind == .KwFn || kind == .Ident) && self.NextKind() == .Ident {
        match self.TokText(self.at) {
            "async" {
                try self.Record(diags, "E1204", "Mk functions do not use async", self.at)
                fail Stop
            }
            "fn" {
                try self.Record(
                    diags,
                    "E1205",
                    "declare the function by its signature",
                    self.at,
                )
                fail Stop
            }
            "func" {
                try self.Record(
                    diags,
                    "E1205",
                    "declare the function by its signature",
                    self.at,
                )
                fail Stop
            }
            "def" {
                try self.Record(
                    diags,
                    "E1205",
                    "declare the function by its signature",
                    self.at,
                )
                fail Stop
            }
            _ {}
        }
    }
    name_tok := try self.Name(diags)
    try self.Expect(diags, .LParen)
    params_start := ast.params.Len()
    for self.Kind() != .RParen {
        param_tok := try self.Name(diags)
        if self.TokText(param_tok) == "self" {
            try self.Record(diags, "unsupported", "outside the G9a parse slice", param_tok)
            fail Stop
        }
        try self.Expect(diags, .Colon)
        type_tok := try self.Name(diags)
        param_span := JoinSpan(self.tokens[param_tok].span, self.tokens[type_tok].span)
        try ast.params.Push(Param(name_tok: param_tok, type_tok, span: param_span))
        if !self.Take(.Comma) { break }
    }
    try self.Expect(diags, .RParen)
    params_len := ast.params.Len() - params_start

    var result_tok: ?int = none
    if self.Take(.Colon) {
        result_tok = some(try self.Name(diags))
    } else if self.Kind() == .Arrow {
        try self.Record(diags, "E1211", "introduce the result type with :", self.at)
        fail Stop
    } else if self.Kind() == .Ident && self.NextKind() == .LBrace {
        try self.Record(diags, "E0101", "invalid syntax", self.at)
        fail Stop
    }

    body := try self.BlockBody(a, ast, diags)
    try ast.functions.Push(Function(
        name_tok,
        exported,
        params_start,
        params_len,
        result_tok,
        stmts_start: body.start,
        stmts_len: body.len,
        close_brace_tok: body.close_tok,
        span: JoinSpan(start_span, self.tokens[body.close_tok].span),
    ))
}

Parser.BlockBody(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!(start: int, len: int, close_tok: int) {
    try self.Expect(diags, .LBrace)
    var ids := List[int].New(a)
    var close_tok := self.at
    for {
        if self.Take(.Term) { continue }
        if self.Kind() == .RBrace {
            close_tok = self.at
            self.Advance()
            break
        }
        stmt_id := try self.StatementDecl(a, ast, diags)
        try ids.Push(stmt_id)
        if self.Kind() != .RBrace {
            try self.Expect(diags, .Term)
        }
    }
    start := ast.stmt_lists.Len()
    try ast.stmt_lists.Extend(ids[..])
    return (start, len: ids.Len(), close_tok)
}

Parser.StatementDecl(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    kind := self.Kind()
    if kind == .KwReturn {
        keyword_tok := self.at
        kw_span := self.tokens[keyword_tok].span
        self.Advance()
        if self.Kind() == .Term || self.Kind() == .RBrace {
            return try PushStmt(ast, .Return(keyword_tok, value: none, span: kw_span))
        }
        expr_id := try self.ExprDecl(a, ast, diags)
        stmt_span := JoinSpan(kw_span, ast.ExprSpan(expr_id))
        return try PushStmt(ast, .Return(keyword_tok, value: some(expr_id), span: stmt_span))
    }
    if kind == .KwBreak {
        keyword_tok := self.at
        if self.loop_depth == 0 {
            try self.Record(diags, "E0101", "break outside a loop", keyword_tok)
            fail Stop
        }
        self.Advance()
        return try PushStmt(ast, .Break(keyword_tok, span: self.tokens[keyword_tok].span))
    }
    if kind == .KwContinue {
        keyword_tok := self.at
        if self.loop_depth == 0 {
            try self.Record(diags, "E0101", "continue outside a loop", keyword_tok)
            fail Stop
        }
        self.Advance()
        return try PushStmt(ast, .Continue(keyword_tok, span: self.tokens[keyword_tok].span))
    }
    if kind == .KwIf { return try self.IfStmt(a, ast, diags) }
    if kind == .KwFor { return try self.LoopStmt(a, ast, diags) }
    if kind == .LBrace {
        start_span := self.tokens[self.at].span
        body := try self.BlockBody(a, ast, diags)
        return try PushStmt(ast, .Block(
            stmts_start: body.start,
            stmts_len: body.len,
            span: JoinSpan(start_span, self.tokens[body.close_tok].span),
        ))
    }
    if kind == .KwVar { return try self.BindStmt(a, ast, true, diags) }
    if kind == .Underscore {
        start_span := self.tokens[self.at].span
        self.Advance()
        try self.Expect(diags, .Eq)
        val := try self.ExprDecl(a, ast, diags)
        return try PushStmt(
            ast,
            .Discard(value: val, span: JoinSpan(start_span, ast.ExprSpan(val))),
        )
    }
    if kind == .Ident {
        next := self.NextKind()
        if self.TokText(self.at) == "let" && next == .Ident {
            try self.Record(diags, "E1207", "bind with := or var", self.at)
            fail Stop
        }
        if next == .ColonEq || next == .Colon { return try self.BindStmt(a, ast, false, diags) }
        if op := AssignOpOf(next) {
            target_tok := self.at
            self.Advance()
            self.Advance()
            val := try self.ExprDecl(a, ast, diags)
            span := JoinSpan(self.tokens[target_tok].span, ast.ExprSpan(val))
            return try PushStmt(ast, .Assign(target_tok, op, value: val, span))
        }
    }
    expr_id := try self.ExprDecl(a, ast, diags)
    return try PushStmt(ast, .ExprStmt(expr: expr_id, span: ast.ExprSpan(expr_id)))
}

Parser.BindStmt(
    mut self,
    a: &Arena,
    ast: mut Ast,
    mutable: bool,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    start_span := self.tokens[self.at].span
    if mutable {
        self.Advance()
    }
    name_tok := try self.Name(diags)
    if self.Take(.ColonEq) {
        init := try self.ExprDecl(a, ast, diags)
        span := JoinSpan(start_span, ast.ExprSpan(init))
        return try PushStmt(ast, .Bind(name_tok, type_tok: none, init: some(init), mutable, span))
    }
    try self.Expect(diags, .Colon)
    type_tok := try self.Name(diags)
    if self.Take(.Eq) {
        init := try self.ExprDecl(a, ast, diags)
        span := JoinSpan(start_span, ast.ExprSpan(init))
        return try PushStmt(
            ast,
            .Bind(name_tok, type_tok: some(type_tok), init: some(init), mutable, span),
        )
    }
    span := JoinSpan(start_span, self.tokens[type_tok].span)
    return try PushStmt(ast, .Bind(name_tok, type_tok: some(type_tok), init: none, mutable, span))
}

Parser.IfStmt(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    start_span := self.tokens[self.at].span
    self.Advance()
    if self.Kind() == .Ident && self.NextKind() == .ColonEq {
        try self.Record(diags, "unsupported", "outside the G9a parse slice", self.at)
        fail Stop
    }
    cond := try self.ExprDecl(a, ast, diags)
    then_body := try self.BlockBody(a, ast, diags)
    var else_start := 0
    var else_len := 0
    var end_span := self.tokens[then_body.close_tok].span
    if self.Take(.KwElse) {
        if self.Kind() == .KwIf {
            nested := try self.IfStmt(a, ast, diags)
            else_start = ast.stmt_lists.Len()
            try ast.stmt_lists.Push(nested)
            else_len = 1
            if ast.stmts[nested] is .If(
                cond: _,
                then_start: _,
                then_len: _,
                else_start: _,
                else_len: _,
                span,
            ) {
                end_span = span
            }
        } else {
            else_body := try self.BlockBody(a, ast, diags)
            else_start = else_body.start
            else_len = else_body.len
            end_span = self.tokens[else_body.close_tok].span
        }
    }
    return try PushStmt(ast, .If(
        cond,
        then_start: then_body.start,
        then_len: then_body.len,
        else_start,
        else_len,
        span: JoinSpan(start_span, end_span),
    ))
}

Parser.LoopStmt(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    start_span := self.tokens[self.at].span
    self.Advance()
    var cond: ?int = none
    if self.Kind() != .LBrace {
        if self.Kind() == .Ident && self.NextKind() == .KwIn {
            try self.Record(diags, "unsupported", "outside the G9a parse slice", self.at)
            fail Stop
        }
        cond = some(try self.ExprDecl(a, ast, diags))
    }
    self.loop_depth += 1
    body := self.BlockBody(a, ast, diags) else e {
        self.loop_depth -= 1
        fail e
    }
    self.loop_depth -= 1
    return try PushStmt(ast, .Loop(
        cond,
        body_start: body.start,
        body_len: body.len,
        span: JoinSpan(start_span, self.tokens[body.close_tok].span),
    ))
}

Parser.ExprDecl(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    return try self.BinaryExpr(a, ast, PrecOr, diags)
}

Parser.BinaryExpr(
    mut self,
    a: &Arena,
    ast: mut Ast,
    min_prec: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    var lhs := try self.UnaryExpr(a, ast, diags)
    for {
        prec := BinPrec(self.Kind())
        if prec < min_prec { break }
        op_tok := self.at
        op := BinaryOpOf(self.Kind()) else break
        self.Advance()
        rhs := try self.BinaryExpr(a, ast, prec + 1, diags)
        span := JoinSpan(ast.ExprSpan(lhs), ast.ExprSpan(rhs))
        lhs = try PushExpr(ast, .Binary(op, op_tok, lhs, rhs, span))
        if prec == PrecCompare && BinPrec(self.Kind()) == PrecCompare {
            try self.Record(diags, "E0101", "comparisons do not chain; use &&", self.at)
            fail Stop
        }
    }
    return lhs
}

Parser.UnaryExpr(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    op_tok := self.at
    op_kind := self.Kind()
    if op_kind == .Minus || op_kind == .Bang || op_kind == .Tilde {
        op := match op_kind {
            .Minus { UnaryOp.Neg }
            .Bang { UnaryOp.Not }
            _ { UnaryOp.BitNot }
        }
        self.Advance()
        operand := try self.UnaryExpr(a, ast, diags)
        span := JoinSpan(self.tokens[op_tok].span, ast.ExprSpan(operand))
        return try PushExpr(ast, .Unary(op, op_tok, operand, span))
    }
    return try self.PostfixExpr(a, ast, diags)
}

Parser.PostfixExpr(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    var expr := try self.PrimaryExpr(a, ast, diags)
    for self.Kind() == .LParen {
        self.Advance()
        var args := List[int].New(a)
        for self.Kind() != .RParen {
            arg := try self.ExprDecl(a, ast, diags)
            try args.Push(arg)
            if !self.Take(.Comma) { break }
        }
        close_tok := self.at
        try self.Expect(diags, .RParen)
        args_start := ast.expr_lists.Len()
        try ast.expr_lists.Extend(args[..])
        span := JoinSpan(ast.ExprSpan(expr), self.tokens[close_tok].span)
        expr = try PushExpr(ast, .Call(callee: expr, args_start, args_len: args.Len(), span))
    }
    return expr
}

Parser.PrimaryExpr(
    mut self,
    a: &Arena,
    ast: mut Ast,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    index := self.at
    tok := self.tokens[index]
    if tok.kind == .LParen {
        // Mk 0.16 parses `()`, `(x)`, `(a: 1)`, and `(a, b)` as record literals,
        // which are outside G9a.
        k1 := self.PeekKind(1)
        k2 := self.PeekKind(2)
        if k1 == .RParen || (k1 == .Ident && (k2 == .RParen || k2 == .Colon || k2 == .Comma)) {
            try self.Record(diags, "unsupported", "outside the G9a parse slice", index)
            fail Stop
        }
        self.Advance()
        inner := try self.ExprDecl(a, ast, diags)
        close_tok := self.at
        try self.Expect(diags, .RParen)
        span := JoinSpan(tok.span, self.tokens[close_tok].span)
        return try PushExpr(ast, .Group(inner, span))
    }
    text := self.TokText(index)
    if tok.kind == .Int {
        value := IntegerValue(text) else {
            msg := if HasUppercasePrefix(text) {
                "number prefixes are lowercase"
            } else {
                "invalid syntax"
            }
            try self.Record(diags, "E0101", msg, index)
            fail Stop
        }
        self.Advance()
        return try PushExpr(ast, .Integer(tok: index, value, span: tok.span))
    }
    if tok.kind == .Ident && (text == "true" || text == "false") {
        self.Advance()
        return try PushExpr(ast, .Boolean(tok: index, value: text == "true", span: tok.span))
    }
    name_tok := try self.Name(diags)
    return try PushExpr(ast, .Name(tok: name_tok, span: self.tokens[name_tok].span))
}

Parser.Name(mut self, diags: mut diag.DiagList): Stop|OutOfMemory!int {
    index := self.at
    try self.Expect(diags, .Ident)
    return index
}

Parser.Expect(mut self, diags: mut diag.DiagList, kind: lex.Kind): Stop|OutOfMemory!void {
    if self.Take(kind) { return }
    tok := self.tokens[self.at]
    detail := match tok.kind {
        .Semi { (code: "E1206", message: "end the statement with a newline") }
        .PlusPlus { (code: "E0101", message: "Mk has no ++; write x += 1") }
        .MinusMinus { (code: "E0101", message: "Mk has no --; write x -= 1") }
        .Eof { (code: "E0101", message: "invalid syntax") }
        .Term { (code: "E0101", message: "invalid syntax") }
        .RParen { (code: "E0101", message: "invalid syntax") }
        .RBrace { (code: "E0101", message: "invalid syntax") }
        .Comma { (code: "E0101", message: "invalid syntax") }
        .Bad {
            if self.TokText(self.at) == "@" {
                (code: "E0101", message: "invalid syntax")
            } else {
                (code: "unsupported", message: "outside the G9a parse slice")
            }
        }
        _ { (code: "unsupported", message: "outside the G9a parse slice") }
    }
    try self.Record(diags, detail.code, detail.message, self.at)
    fail Stop
}

Parser.Record(
    &self,
    diags: mut diag.DiagList,
    code: str into diags,
    message: str into diags,
    token: int,
): OutOfMemory!void {
    try diags.Push(.Parse, code, message, self.tokens[token].span)
}

Parser.TokText(&self, index: int): str {
    return lex.Text(self.source, self.tokens[index])
}

Parser.Kind(&self): lex.Kind {
    return self.tokens[self.at].kind
}

Parser.NextKind(&self): lex.Kind {
    return self.PeekKind(1)
}

Parser.PeekKind(&self, offset: int): lex.Kind {
    var pos := self.at
    for _ in 0..offset {
        if self.tokens[pos].kind == .Eof { break }
        pos += 1
        for self.tokens[pos].kind.IsTrivia() {
            pos += 1
        }
    }
    return self.tokens[pos].kind
}

Parser.Take(mut self, kind: lex.Kind): bool {
    if self.Kind() != kind { return false }
    self.Advance()
    return true
}

Parser.Advance(mut self) {
    if self.Kind() != .Eof {
        self.at += 1
        self.SkipTrivia()
    }
}

Parser.SkipTrivia(mut self) {
    for self.Kind().IsTrivia() {
        self.at += 1
    }
}

PushExpr(ast: mut Ast, expr: Expr): OutOfMemory!int {
    id := ast.exprs.Len()
    try ast.exprs.Push(expr)
    return id
}

PushStmt(ast: mut Ast, stmt: Stmt): OutOfMemory!int {
    id := ast.stmts.Len()
    try ast.stmts.Push(stmt)
    return id
}

BinPrec(kind: lex.Kind): int {
    return match kind {
        .PipePipe { PrecOr }
        .AmpAmp { PrecAnd }
        .EqEq { PrecCompare }
        .NotEq { PrecCompare }
        .Lt { PrecCompare }
        .LtEq { PrecCompare }
        .Gt { PrecCompare }
        .GtEq { PrecCompare }
        .Plus { PrecAdd }
        .Minus { PrecAdd }
        .PlusWrap { PrecAdd }
        .MinusWrap { PrecAdd }
        .Pipe { PrecAdd }
        .Caret { PrecAdd }
        .Star { PrecMul }
        .Slash { PrecMul }
        .Percent { PrecMul }
        .StarWrap { PrecMul }
        .Shl { PrecMul }
        .Shr { PrecMul }
        .Amp { PrecMul }
        _ { 0 }
    }
}

BinaryOpOf(kind: lex.Kind): ?BinaryOp {
    return match kind {
        .Plus { some(.Add) }
        .Minus { some(.Sub) }
        .Star { some(.Mul) }
        .Slash { some(.Div) }
        .Percent { some(.Rem) }
        .PlusWrap { some(.AddWrap) }
        .MinusWrap { some(.SubWrap) }
        .StarWrap { some(.MulWrap) }
        .Shl { some(.Shl) }
        .Shr { some(.Shr) }
        .Amp { some(.BitAnd) }
        .Pipe { some(.BitOr) }
        .Caret { some(.BitXor) }
        .EqEq { some(.Eq) }
        .NotEq { some(.Ne) }
        .Lt { some(.Lt) }
        .LtEq { some(.Le) }
        .Gt { some(.Gt) }
        .GtEq { some(.Ge) }
        .AmpAmp { some(.And) }
        .PipePipe { some(.Or) }
        _ { none }
    }
}

AssignOpOf(kind: lex.Kind): ?AssignOp {
    return match kind {
        .Eq { some(.Set) }
        .PlusEq { some(.Add) }
        .MinusEq { some(.Sub) }
        .StarEq { some(.Mul) }
        .SlashEq { some(.Div) }
        .PercentEq { some(.Rem) }
        .PlusWrapEq { some(.AddWrap) }
        .MinusWrapEq { some(.SubWrap) }
        .StarWrapEq { some(.MulWrap) }
        .AmpEq { some(.BitAnd) }
        .PipeEq { some(.BitOr) }
        .CaretEq { some(.BitXor) }
        .ShlEq { some(.Shl) }
        .ShrEq { some(.Shr) }
        _ { none }
    }
}

JoinSpan(a: load.Span, b: load.Span): load.Span {
    return load.Span(file: a.file, start: a.start, end: b.end)
}

HasUppercasePrefix(text: str): bool {
    if text.Len() < 2 || text.Byte(0) != b'0' { return false }
    mark := text.Byte(1)
    return mark == b'X' || mark == b'O' || mark == b'B'
}

IntegerValue(text: str): ?u64 {
    var start := 0
    var base: u64 = 10
    if text.Len() >= 2 && text.Byte(0) == b'0' {
        if HasUppercasePrefix(text) { return none }
        base = match text.Byte(1) {
            b'b' { 2 }
            b'o' { 8 }
            b'x' { 16 }
            _ { 10 }
        }
        if base != 10 { start = 2 }
    }
    var value: u64 = 0
    var digits := 0
    var separator := false
    for i in start..text.Len() {
        b := text.Byte(i)
        if b == b'_' {
            if separator { return none }
            separator = true
            continue
        }
        digit := if b >= b'0' && b <= b'9' {
            u64(b - b'0')
        } else if b >= b'a' && b <= b'f' {
            u64(b - b'a') + 10
        } else if b >= b'A' && b <= b'F' {
            u64(b - b'A') + 10
        } else {
            return none
        }
        if digit >= base || value > (18_446_744_073_709_551_615 - digit) / base { return none }
        value = value * base + digit
        digits += 1
        separator = false
    }
    if digits == 0 || separator || (base == 10 && digits > 1 && text.Byte(0) == b'0') {
        return none
    }
    return some(value)
}

test "function nodes refer to the original tokens" (sys: &System) {
    source := "// note\nexport Answer(n: int,): int {\n    var value := 0x_ff\n    return n\n}\nEmpty() { return }\n"
    file := try load.SourceFile.New(sys.arena, 0, "t.mk", source)
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)
    ast := try File(sys.arena, &file, tokens[..], mut diags)
    Assert(!diags.HasErrors())
    Assert(ast.functions.Len() == 2)

    first := &ast.functions[0]
    Assert(first.exported)
    Assert(file.Slice(tokens[first.name_tok].span) == "Answer")
    Assert(file.Slice(tokens[first.result_tok else { 0 }].span) == "int")
    params := ast.FuncParams(first)
    Assert(params.Len() == 1)
    Assert(file.Slice(tokens[params[0].name_tok].span) == "n")
    Assert(file.Slice(tokens[params[0].type_tok].span) == "int")
    stmts := ast.StmtSlice(first.stmts_start, first.stmts_len)
    Assert(stmts.Len() == 2)
    match ast.stmts[stmts[0]] {
        .Bind(name_tok, type_tok, init, mutable, span: _) {
            Assert(file.Slice(tokens[name_tok].span) == "value")
            Assert(type_tok.IsNone())
            if expr_id := init {
                Assert(ast.exprs[expr_id] is .Integer(tok: _, value: 255, span: _))
                Assert(file.Slice(ast.ExprSpan(expr_id)) == "0x_ff")
            } else {
                Assert(false)
            }
            Assert(mutable)
        }
        _ { Assert(false) }
    }
    if ast.stmts[stmts[1]] is .Return(keyword_tok: _, value, span: _), expr_id := value {
        Assert(ast.exprs[expr_id] is .Name(tok: _, span: _))
        Assert(file.Slice(ast.ExprSpan(expr_id)) == "n")
    } else {
        Assert(false)
    }

    second := &ast.functions[1]
    Assert(!second.exported)
    Assert(file.Slice(tokens[second.name_tok].span) == "Empty")
    Assert(second.result_tok.IsNone())
    Assert(ast.FuncParams(second).Len() == 0)
    second_stmts := ast.StmtSlice(second.stmts_start, second.stmts_len)
    Assert(second_stmts.Len() == 1)
    Assert(ast.stmts[second_stmts[0]] is .Return(keyword_tok: _, value: none, span: _))
}

test "precedence, nested calls, control flow, and loop errors match stage 0" (sys: &System) {
    // Stage 0 binds & at multiplicative precedence, tighter than | and ==.
    prec_src := "F(a: int, b: int, c: int): bool { return a & b | c == 0 }\n"
    prec_file := try load.SourceFile.New(sys.arena, 0, "p.mk", prec_src)
    prec_toks := try lex.ScanFile(sys.arena, &prec_file)
    var prec_diags := diag.DiagList.New(sys.arena)
    prec_ast := try File(sys.arena, &prec_file, prec_toks[..], mut prec_diags)
    Assert(!prec_diags.HasErrors())
    f0 := &prec_ast.functions[0]
    s0 := prec_ast.StmtSlice(f0.stmts_start, f0.stmts_len)[0]
    if prec_ast.stmts[s0] is .Return(keyword_tok: _, value: some(root), span: _),
        prec_ast.exprs[root] is .Binary(op: .Eq, op_tok: _, lhs: or_id, rhs: _, span: _),
        prec_ast.exprs[or_id] is .Binary(op: .BitOr, op_tok: _, lhs: and_id, rhs: _, span: _) {
        Assert(prec_ast.exprs[and_id] is .Binary(op: .BitAnd, op_tok: _, lhs: _, rhs: _, span: _))
    } else {
        Assert(false)
    }

    chain_file := try load.SourceFile.New(
        sys.arena,
        0,
        "c.mk",
        "F(a: int): bool { return 0 < a < 10 }\n",
    )
    chain_toks := try lex.ScanFile(sys.arena, &chain_file)
    var chain_diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &chain_file, chain_toks[..], mut chain_diags)
    Assert(chain_diags.Len() == 1 && chain_diags.Items()[0].code == "E0101")

    brk_file := try load.SourceFile.New(sys.arena, 0, "b.mk", "F() { break }\n")
    brk_toks := try lex.ScanFile(sys.arena, &brk_file)
    var brk_diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &brk_file, brk_toks[..], mut brk_diags)
    Assert(brk_diags.Len() == 1 && brk_diags.Items()[0].code == "E0101")

    cont_file := try load.SourceFile.New(sys.arena, 0, "ct.mk", "F() { continue }\n")
    cont_toks := try lex.ScanFile(sys.arena, &cont_file)
    var cont_diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &cont_file, cont_toks[..], mut cont_diags)
    Assert(cont_diags.Len() == 1 && cont_diags.Items()[0].code == "E0101")

    for bad in ["F(x: int): int { return ++x }\n", "F(x: int): int { return --x }\n"] {
        f := try load.SourceFile.New(sys.arena, 0, "inc.mk", bad)
        t := try lex.ScanFile(sys.arena, &f)
        var d := diag.DiagList.New(sys.arena)
        _ = try File(sys.arena, &f, t[..], mut d)
        Assert(d.Len() == 1 && d.Items()[0].code == "E0101")
    }
}

test "empty file, truncated body, and syntax outside the slice" (sys: &System) {
    empty_file := try load.SourceFile.New(sys.arena, 0, "empty.mk", "/// comment\n")
    empty := try lex.ScanFile(sys.arena, &empty_file)
    var empty_diags := diag.DiagList.New(sys.arena)
    empty_ast := try File(sys.arena, &empty_file, empty[..], mut empty_diags)
    Assert(!empty_diags.HasErrors())
    Assert(empty_ast.functions.Len() == 0)

    trunc_file := try load.SourceFile.New(sys.arena, 0, "trunc.mk", "F() { return 1")
    truncated := try lex.ScanFile(sys.arena, &trunc_file)
    var trunc_diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &trunc_file, truncated[..], mut trunc_diags)
    Assert(trunc_diags.Len() == 1 && trunc_diags.Items()[0].code == "E0101")

    imp_file := try load.SourceFile.New(sys.arena, 0, "imp.mk", "import std.fs\n")
    import_decl := try lex.ScanFile(sys.arena, &imp_file)
    var imp_diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &imp_file, import_decl[..], mut imp_diags)
    Assert(imp_diags.Len() == 1 && imp_diags.Items()[0].code == "unsupported")

    str_file := try load.SourceFile.New(sys.arena, 0, "str.mk", "F(): int { return \"hi\" }")
    str_toks := try lex.ScanFile(sys.arena, &str_file)
    var str_diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &str_file, str_toks[..], mut str_diags)
    Assert(str_diags.Len() == 1 && str_diags.Items()[0].code == "unsupported")

    for rec in [
        "F(x: int): int { return (x) }\n",
        "F(): bool { return (true) }\n",
        "F(): int { return () }\n",
        "F(): int { return (a: 1) }\n",
    ] {
        f := try load.SourceFile.New(sys.arena, 0, "rec.mk", rec)
        t := try lex.ScanFile(sys.arena, &f)
        var d := diag.DiagList.New(sys.arena)
        _ = try File(sys.arena, &f, t[..], mut d)
        Assert(d.Len() == 1 && d.Items()[0].code == "unsupported")
    }
}

test "receiver syntax is outside the parameter grammar" (sys: &System) {
    file := try load.SourceFile.New(sys.arena, 0, "recv.mk", "F(self: int): int { return self }")
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &file, tokens[..], mut diags)
    Assert(diags.Len() == 1 && diags.Items()[0].code == "unsupported")
}

test "integer spelling and uppercase radix prefixes match stage 0" (sys: &System) {
    Assert(IntegerValue("1_000") is some(1000))
    Assert(IntegerValue("0b1_0") is some(2))
    Assert(IntegerValue("0o_7") is some(7))
    Assert(IntegerValue("0xffff_ffff_ffff_ffff") is some(18_446_744_073_709_551_615))
    Assert(IntegerValue("18_446_744_073_709_551_615") is some(18_446_744_073_709_551_615))
    Assert(IntegerValue("18_446_744_073_709_551_616").IsNone())
    Assert(IntegerValue("007").IsNone())
    Assert(IntegerValue("1__0").IsNone())
    Assert(IntegerValue("1_").IsNone())
    Assert(IntegerValue("0b2").IsNone())
    Assert(IntegerValue("0x_").IsNone())

    for bad in ["0XFF", "0O17", "0B101", "0X_FF"] {
        Assert(IntegerValue(bad).IsNone())
        src := try sys.arena.Fmt("F(): int {{ return {bad} }}\n")
        file := try load.SourceFile.New(sys.arena, 0, "radix.mk", src)
        tokens := try lex.ScanFile(sys.arena, &file)
        var diags := diag.DiagList.New(sys.arena)
        _ = try File(sys.arena, &file, tokens[..], mut diags)
        Assert(diags.Len() == 1 && diags.Items()[0].code == "E0101")
    }
}
