import src.lex

export enum Code {
    Syntax
    Async
    FunctionKeyword
    Semicolon
    Let
    Arrow
    Unsupported
}

export error Rejected(code: Code, token: int)
export type Error = Rejected | OutOfMemory

export struct Parameter {
    export name: int
    export type_name: int
}

export enum Atom {
    Name(token: int)
    Integer(token: int, value: u64)
    Boolean(token: int, value: bool)
}

export Atom.Token(self): int {
    return match self {
        .Name(token) { token }
        .Integer(token, value: _) { token }
        .Boolean(token, value: _) { token }
    }
}

export enum Statement {
    Bind(name: int, value: Atom, mutable: bool)
    Return(keyword: int, value: ?Atom)
}

export struct Function {
    export name: int
    export exported: bool
    export parameters: List[Parameter]
    export result: ?int
    export body: List[Statement]
}

struct Cursor {
    tokens: []lex.Token
    at: int
}

/// Parses the fixture grammar. Syntax nodes refer by index to the
/// original tokens, including their trivia. The token stream ends in EOF.
export File(a: &Arena, tokens: []lex.Token): Error!List[Function] from a {
    var p := Cursor(tokens, at: 0)
    p.SkipTrivia()
    var functions := List[Function].New(a)
    for p.Kind() != "EOF" {
        if p.Take("Term") { continue }
        try functions.Push(try p.FunctionDecl(a))
        if p.Kind() != "EOF" && !p.Take("Term") { fail Rejected(code: .Syntax, token: p.at) }
    }
    return functions
}

Cursor.FunctionDecl(mut self, a: &Arena): Error!Function from a {
    exported := self.Take("export")
    kind := self.Kind()
    if (kind == "fn" || kind == "Ident") && self.NextKind() == "Ident" {
        match self.tokens[self.at].text {
            "async" { fail Rejected(code: .Async, token: self.at) }
            "fn" { fail Rejected(code: .FunctionKeyword, token: self.at) }
            "func" { fail Rejected(code: .FunctionKeyword, token: self.at) }
            "def" { fail Rejected(code: .FunctionKeyword, token: self.at) }
            _ {}
        }
    }
    name := try self.Name()
    try self.Expect("(")
    var parameters := List[Parameter].New(a)
    for self.Kind() != ")" {
        param_name := try self.Name()
        if self.tokens[param_name].text == "self" {
            fail Rejected(code: .Unsupported, token: param_name)
        }
        try self.Expect(":")
        type_name := try self.Name()
        try parameters.Push(Parameter(name: param_name, type_name))
        if !self.Take(",") { break }
    }
    try self.Expect(")")

    var result: ?int = none
    if self.Take(":") {
        result = some(try self.Name())
    } else if self.Kind() == "->" {
        fail Rejected(code: .Arrow, token: self.at)
    } else if self.Kind() == "Ident" && self.NextKind() == "{" {
        fail Rejected(code: .Syntax, token: self.at)
    }
    try self.Expect("{")

    var body := List[Statement].New(a)
    for !self.Take("}") {
        try body.Push(try self.StatementDecl())
        if self.Kind() != "}" {
            try self.Expect("Term")
        }
    }
    return Function(name, exported, parameters, result, body)
}

Cursor.StatementDecl(mut self): Rejected!Statement {
    keyword := self.at
    if self.Take("return") {
        if self.Kind() == "Term" || self.Kind() == "}" { return .Return(keyword, value: none) }
        return .Return(keyword, value: some(try self.Atom()))
    }
    mutable := self.Take("var")
    if !mutable && self.tokens[self.at].text == "let" && self.NextKind() == "Ident" {
        fail Rejected(code: .Let, token: self.at)
    }
    name := try self.Name()
    try self.Expect(":=")
    return .Bind(name, value: try self.Atom(), mutable)
}

Cursor.Atom(mut self): Rejected!Atom {
    index := self.at
    tok := self.tokens[index]
    if tok.kind == "Int" {
        value := IntegerValue(tok.text) else fail Rejected(code: .Syntax, token: index)
        self.Advance()
        return .Integer(token: index, value)
    }
    if tok.text == "true" || tok.text == "false" {
        self.Advance()
        return .Boolean(token: index, value: tok.text == "true")
    }
    return .Name(token: try self.Name())
}

Cursor.Name(mut self): Rejected!int {
    index := self.at
    try self.Expect("Ident")
    return index
}

Cursor.Expect(mut self, kind: str): Rejected!void {
    if self.Take(kind) { return }
    tok := self.tokens[self.at]
    code := match tok.kind {
        ";" { Code.Semicolon }
        "EOF" { Code.Syntax }
        "Term" { Code.Syntax }
        ")" { Code.Syntax }
        "}" { Code.Syntax }
        "," { Code.Syntax }
        "Bad" { if tok.text == "@" { Code.Syntax } else { Code.Unsupported } }
        _ { Code.Unsupported }
    }
    fail Rejected(code, token: self.at)
}

Cursor.Kind(&self): str { return self.tokens[self.at].kind }

Cursor.NextKind(&self): str {
    var next := *self
    next.Advance()
    return next.Kind()
}

Cursor.Take(mut self, kind: str): bool {
    if self.Kind() != kind { return false }
    self.Advance()
    return true
}

Cursor.Advance(mut self) {
    if self.Kind() != "EOF" {
        self.at += 1
        self.SkipTrivia()
    }
}

Cursor.SkipTrivia(mut self) {
    for lex.IsTrivia(self.Kind()) {
        self.at += 1
    }
}

IntegerValue(text: str): ?u64 {
    var start := 0
    var base: u64 = 10
    if text.Len() >= 2 && text.Byte(0) == b'0' {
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
    tokens := try lex.Scan(sys.arena, source)
    functions := try File(sys.arena, tokens[..])
    Assert(functions.Len() == 2)
    first := &functions[0]
    Assert(first.exported)
    Assert(tokens[first.name].text == "Answer")
    Assert(tokens[first.result else { -1 }].text == "int")
    Assert(first.parameters.Len() == 1)
    Assert(tokens[first.parameters[0].name].text == "n")
    Assert(tokens[first.parameters[0].type_name].text == "int")
    Assert(first.body.Len() == 2)
    match first.body[0] {
        .Bind(name, value, mutable) {
            Assert(tokens[name].text == "value")
            Assert(value is .Integer(token: _, value: 255))
            Assert(tokens[value.Token()].text == "0x_ff")
            Assert(mutable)
        }
        _ { Assert(false) }
    }
    if first.body[1] is .Return(keyword: _, value), atom := value {
        Assert(atom is .Name(token: _))
        Assert(tokens[atom.Token()].text == "n")
    } else {
        Assert(false)
    }
    second := &functions[1]
    Assert(!second.exported)
    Assert(tokens[second.name].text == "Empty")
    Assert(second.result.IsNone())
    Assert(second.parameters.Len() == 0)
    Assert(second.body.Len() == 1)
    Assert(second.body[0] is .Return(keyword: _, value: none))
}

test "empty file, truncated body, and syntax outside the slice" (sys: &System) {
    empty := try lex.Scan(sys.arena, "/// comment\n")
    Assert((try File(sys.arena, empty[..])).Len() == 0)
    truncated := try lex.Scan(sys.arena, "F() { return 1")
    Assert(File(sys.arena, truncated[..]) is err(Rejected(code: .Syntax, token: _)))
    import_decl := try lex.Scan(sys.arena, "import std.fs\n")
    Assert(File(sys.arena, import_decl[..]) is err(Rejected(code: .Unsupported, token: 0)))
    expression := try lex.Scan(sys.arena, "F(): int { return 1 + 2 }")
    Assert(File(sys.arena, expression[..]) is err(Rejected(code: .Unsupported, token: _)))
}

test "receiver syntax is outside the parameter grammar" (sys: &System) {
    tokens := try lex.Scan(sys.arena, "F(self: int): int { return self }")
    Assert(File(sys.arena, tokens[..]) is err(Rejected(code: .Unsupported, token: _)))
}

test "integer spelling is checked without overflow" {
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
}
