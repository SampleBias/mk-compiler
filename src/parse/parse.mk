import src.diag
import src.lex
import src.load

export struct Param {
    export name_tok: int
    export type_tok: int
    export span: load.Span
}

export enum Expr {
    Name(tok: int, span: load.Span)
    Integer(tok: int, value: u64, span: load.Span)
    Boolean(tok: int, value: bool, span: load.Span)
}

export enum Stmt {
    Bind(name_tok: int, init: int, mutable: bool, span: load.Span)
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
    export span: load.Span
}

export view struct Ast {
    export functions: List[Function]
    export params: List[Param]
    export stmts: List[Stmt]
    export exprs: List[Expr]
}

export Ast.FuncParams(&self, f: &Function): []Param from self {
    return self.params[f.params_start..f.params_start + f.params_len]
}

export Ast.FuncStmts(&self, f: &Function): []Stmt from self {
    return self.stmts[f.stmts_start..f.stmts_start + f.stmts_len]
}

export Ast.ExprSpan(&self, id: int): load.Span {
    return match self.exprs[id] {
        .Name(tok: _, span) { span }
        .Integer(tok: _, value: _, span) { span }
        .Boolean(tok: _, value: _, span) { span }
    }
}

error Stop

struct Parser {
    source: str
    tokens: []lex.Token
    at: int
}

/// Parses the fixture grammar into arena-indexed AST pools and records errors in diags.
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
        exprs: List[Expr].New(a),
    )
    var p := Parser(source: file.text, tokens, at: 0)
    p.FileLoop(mut ast, diags) else e {
        match e {
            Stop {}
            OutOfMemory { fail OutOfMemory }
        }
    }
    return ast
}

Parser.FileLoop(mut self, ast: mut Ast, diags: mut diag.DiagList): Stop|OutOfMemory!void {
    self.SkipTrivia()
    for self.Kind() != .Eof {
        if self.Take(.Term) { continue }
        try self.FunctionDecl(ast, diags)
        if self.Kind() != .Eof && !self.Take(.Term) {
            try self.Record(diags, "E0101", "invalid syntax", self.at)
            fail Stop
        }
    }
}

Parser.FunctionDecl(mut self, ast: mut Ast, diags: mut diag.DiagList): Stop|OutOfMemory!void {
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
            try self.Record(diags, "unsupported", "outside the G7 parse slice", param_tok)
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
    try self.Expect(diags, .LBrace)

    stmts_start := ast.stmts.Len()
    var end_span := self.tokens[self.at].span
    for {
        if self.Kind() == .RBrace {
            end_span = self.tokens[self.at].span
            self.Advance()
            break
        }
        try self.StatementDecl(ast, diags)
        if self.Kind() != .RBrace {
            try self.Expect(diags, .Term)
        }
    }
    stmts_len := ast.stmts.Len() - stmts_start
    try ast.functions.Push(Function(
        name_tok,
        exported,
        params_start,
        params_len,
        result_tok,
        stmts_start,
        stmts_len,
        span: JoinSpan(start_span, end_span),
    ))
}

Parser.StatementDecl(mut self, ast: mut Ast, diags: mut diag.DiagList): Stop|OutOfMemory!void {
    keyword_tok := self.at
    if self.Take(.KwReturn) {
        kw_span := self.tokens[keyword_tok].span
        if self.Kind() == .Term || self.Kind() == .RBrace {
            try ast.stmts.Push(.Return(keyword_tok, value: none, span: kw_span))
            return
        }
        expr_id := try self.Atom(ast, diags)
        stmt_span := JoinSpan(kw_span, ast.ExprSpan(expr_id))
        try ast.stmts.Push(.Return(keyword_tok, value: some(expr_id), span: stmt_span))
        return
    }
    start_span := self.tokens[self.at].span
    mutable := self.Take(.KwVar)
    if !mutable && self.TokText(self.at) == "let" && self.NextKind() == .Ident {
        try self.Record(diags, "E1207", "bind with := or var", self.at)
        fail Stop
    }
    name_tok := try self.Name(diags)
    try self.Expect(diags, .ColonEq)
    init := try self.Atom(ast, diags)
    stmt_span := JoinSpan(start_span, ast.ExprSpan(init))
    try ast.stmts.Push(.Bind(name_tok, init, mutable, span: stmt_span))
}

Parser.Atom(mut self, ast: mut Ast, diags: mut diag.DiagList): Stop|OutOfMemory!int {
    index := self.at
    tok := self.tokens[index]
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
        id := ast.exprs.Len()
        try ast.exprs.Push(.Integer(tok: index, value, span: tok.span))
        return id
    }
    if text == "true" || text == "false" {
        self.Advance()
        id := ast.exprs.Len()
        try ast.exprs.Push(.Boolean(tok: index, value: text == "true", span: tok.span))
        return id
    }
    name_tok := try self.Name(diags)
    id := ast.exprs.Len()
    try ast.exprs.Push(.Name(tok: name_tok, span: self.tokens[name_tok].span))
    return id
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
        .Eof { (code: "E0101", message: "invalid syntax") }
        .Term { (code: "E0101", message: "invalid syntax") }
        .RParen { (code: "E0101", message: "invalid syntax") }
        .RBrace { (code: "E0101", message: "invalid syntax") }
        .Comma { (code: "E0101", message: "invalid syntax") }
        .Bad {
            if self.TokText(self.at) == "@" {
                (code: "E0101", message: "invalid syntax")
            } else {
                (code: "unsupported", message: "outside the G7 parse slice")
            }
        }
        _ { (code: "unsupported", message: "outside the G7 parse slice") }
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
    var next := self.at
    if self.tokens[next].kind != .Eof {
        next += 1
        for self.tokens[next].kind.IsTrivia() {
            next += 1
        }
    }
    return self.tokens[next].kind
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
    stmts := ast.FuncStmts(first)
    Assert(stmts.Len() == 2)
    match stmts[0] {
        .Bind(name_tok, init, mutable, span: _) {
            Assert(file.Slice(tokens[name_tok].span) == "value")
            Assert(ast.exprs[init] is .Integer(tok: _, value: 255, span: _))
            Assert(file.Slice(ast.ExprSpan(init)) == "0x_ff")
            Assert(mutable)
        }
        _ { Assert(false) }
    }
    if stmts[1] is .Return(keyword_tok: _, value, span: _), expr_id := value {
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
    second_stmts := ast.FuncStmts(second)
    Assert(second_stmts.Len() == 1)
    Assert(second_stmts[0] is .Return(keyword_tok: _, value: none, span: _))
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

    expr_file := try load.SourceFile.New(sys.arena, 0, "expr.mk", "F(): int { return 1 + 2 }")
    expression := try lex.ScanFile(sys.arena, &expr_file)
    var expr_diags := diag.DiagList.New(sys.arena)
    _ = try File(sys.arena, &expr_file, expression[..], mut expr_diags)
    Assert(expr_diags.Len() == 1 && expr_diags.Items()[0].code == "unsupported")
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
