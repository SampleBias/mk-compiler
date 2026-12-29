import src.load

export enum Kind {
    Whitespace
    Newline
    Comment
    DocComment
    Term
    Eof
    Ident
    Underscore
    Int
    Str
    Bad
    LParen
    RParen
    LBracket
    RBracket
    LBrace
    RBrace
    Comma
    Colon
    ColonEq
    Eq
    Semi
    Arrow
    Plus
    Minus
    Star
    Slash
    Percent
    PlusWrap
    MinusWrap
    StarWrap
    Amp
    Pipe
    Caret
    Tilde
    Shl
    Shr
    Bang
    AmpAmp
    PipePipe
    EqEq
    NotEq
    Lt
    LtEq
    Gt
    GtEq
    PlusEq
    MinusEq
    StarEq
    SlashEq
    PercentEq
    PlusWrapEq
    MinusWrapEq
    StarWrapEq
    AmpEq
    PipeEq
    CaretEq
    ShlEq
    ShrEq
    PlusPlus
    MinusMinus
    Dot
    DotDot
    KwAsm
    KwBecome
    KwBreak
    KwConst
    KwContinue
    KwDefer
    KwElse
    KwEnsures
    KwEnum
    KwError
    KwExport
    KwExtern
    KwFail
    KwFn
    KwFor
    KwGen
    KwGo
    KwIf
    KwImpl
    KwImport
    KwIn
    KwInterface
    KwInvariant
    KwIs
    KwLinear
    KwMatch
    KwMut
    KwOnerr
    KwQuote
    KwRequires
    KwReturn
    KwScope
    KwStruct
    KwTest
    KwTry
    KwType
    KwUnsafe
    KwVar
    KwView
}

export struct Token {
    export kind: Kind
    export span: load.Span
}

/// Scans LF-normalized source text into tokens with byte spans referencing the file.
export ScanFile(a: &Arena, file: &load.SourceFile): OutOfMemory!List[Token] from a {
    return try ScanWithFile(a, file.id, file.text)
}

export Scan(a: &Arena, text: str): OutOfMemory!List[Token] from a {
    return try ScanWithFile(a, 0, text)
}

export Text(source: str, tok: Token): str from source {
    return source[tok.span.start..tok.span.end]
}

export Kind.IsTrivia(self): bool {
    return match self {
        .Whitespace { true }
        .Newline { true }
        .Comment { true }
        .DocComment { true }
        _ { false }
    }
}

export Kind.Label(self): str {
    return match self {
        .Whitespace { "Whitespace" }
        .Newline { "Newline" }
        .Comment { "Comment" }
        .DocComment { "DocComment" }
        .Term { "Term" }
        .Eof { "EOF" }
        .Ident { "Ident" }
        .Underscore { "Underscore" }
        .Int { "Int" }
        .Str { "Str" }
        .Bad { "Bad" }
        .LParen { "(" }
        .RParen { ")" }
        .LBracket { "[" }
        .RBracket { "]" }
        .LBrace { "{" }
        .RBrace { "}" }
        .Comma { "," }
        .Colon { ":" }
        .ColonEq { ":=" }
        .Eq { "=" }
        .Semi { ";" }
        .Arrow { "->" }
        .Plus { "+" }
        .Minus { "-" }
        .Star { "*" }
        .Slash { "/" }
        .Percent { "%" }
        .PlusWrap { "+%" }
        .MinusWrap { "-%" }
        .StarWrap { "*%" }
        .Amp { "&" }
        .Pipe { "|" }
        .Caret { "^" }
        .Tilde { "~" }
        .Shl { "<<" }
        .Shr { ">>" }
        .Bang { "!" }
        .AmpAmp { "&&" }
        .PipePipe { "||" }
        .EqEq { "==" }
        .NotEq { "!=" }
        .Lt { "<" }
        .LtEq { "<=" }
        .Gt { ">" }
        .GtEq { ">=" }
        .PlusEq { "+=" }
        .MinusEq { "-=" }
        .StarEq { "*=" }
        .SlashEq { "/=" }
        .PercentEq { "%=" }
        .PlusWrapEq { "+%=" }
        .MinusWrapEq { "-%=" }
        .StarWrapEq { "*%=" }
        .AmpEq { "&=" }
        .PipeEq { "|=" }
        .CaretEq { "^=" }
        .ShlEq { "<<=" }
        .ShrEq { ">>=" }
        .PlusPlus { "++" }
        .MinusMinus { "--" }
        .Dot { "." }
        .DotDot { ".." }
        .KwAsm { "asm" }
        .KwBecome { "become" }
        .KwBreak { "break" }
        .KwConst { "const" }
        .KwContinue { "continue" }
        .KwDefer { "defer" }
        .KwElse { "else" }
        .KwEnsures { "ensures" }
        .KwEnum { "enum" }
        .KwError { "error" }
        .KwExport { "export" }
        .KwExtern { "extern" }
        .KwFail { "fail" }
        .KwFn { "fn" }
        .KwFor { "for" }
        .KwGen { "gen" }
        .KwGo { "go" }
        .KwIf { "if" }
        .KwImpl { "impl" }
        .KwImport { "import" }
        .KwIn { "in" }
        .KwInterface { "interface" }
        .KwInvariant { "invariant" }
        .KwIs { "is" }
        .KwLinear { "linear" }
        .KwMatch { "match" }
        .KwMut { "mut" }
        .KwOnerr { "onerr" }
        .KwQuote { "quote" }
        .KwRequires { "requires" }
        .KwReturn { "return" }
        .KwScope { "scope" }
        .KwStruct { "struct" }
        .KwTest { "test" }
        .KwTry { "try" }
        .KwType { "type" }
        .KwUnsafe { "unsafe" }
        .KwVar { "var" }
        .KwView { "view" }
    }
}

ScanWithFile(a: &Arena, file_id: int, text: str): OutOfMemory!List[Token] from a {
    var out := List[Token].New(a)
    var stack := List[u8].New(a)
    var i := 0
    var last: ?Kind = none
    for i < text.Len() {
        b := text.Byte(i)
        if b == b' ' || b == b'\t' {
            var e := i + 1
            for e < text.Len() && (text.Byte(e) == b' ' || text.Byte(e) == b'\t') {
                e += 1
            }
            try Emit(mut out, mut last, .Whitespace, load.Span(file: file_id, start: i, end: e))
            i = e
        } else if b == b'\n' {
            if prev := last, StmtMode(&stack) && EndsStatement(prev) && prev != .Term {
                try Emit(mut out, mut last, .Term, load.Span(file: file_id, start: i, end: i))
            }
            try Emit(mut out, mut last, .Newline, load.Span(file: file_id, start: i, end: i + 1))
            i += 1
        } else if b == b'/' && i + 1 < text.Len() && text.Byte(i + 1) == b'/' {
            var e := i
            for e < text.Len() && text.Byte(e) != b'\n' {
                e += 1
            }
            var kind := Kind.Comment
            if e - i >= 3 && text.Byte(i + 2) == b'/' && (e - i == 3 || text.Byte(i + 3) != b'/') {
                kind = .DocComment
            }
            try Emit(mut out, mut last, kind, load.Span(file: file_id, start: i, end: e))
            i = e
        } else if IsIdentStart(b) {
            var e := i + 1
            for e < text.Len() && IsIdentByte(text.Byte(e)) {
                e += 1
            }
            word := text[i..e]
            kind := if word == "_" {
                Kind.Underscore
            } else if kw := KeywordKind(word) {
                kw
            } else {
                Kind.Ident
            }
            try Emit(mut out, mut last, kind, load.Span(file: file_id, start: i, end: e))
            i = e
        } else if IsDigit(b) {
            e := NumberEnd(text, i)
            try Emit(mut out, mut last, .Int, load.Span(file: file_id, start: i, end: e))
            i = e
        } else if b == b'"' {
            e := StringEnd(text, i)
            try Emit(mut out, mut last, .Str, load.Span(file: file_id, start: i, end: e))
            i = e
        } else {
            p := Punct(text, i)
            var end := i + p.width
            if p.kind == .Bad {
                end = i + 1
                for end < text.Len() && (text.Byte(end) & 0xC0) == 0x80 {
                    end += 1
                }
            }
            match p.kind {
                .LParen { try stack.Push(b'(') }
                .LBracket { try stack.Push(b'[') }
                .LBrace { try stack.Push(b'{') }
                .RParen { Close(mut stack, b'(') }
                .RBracket { Close(mut stack, b'[') }
                .RBrace { Close(mut stack, b'{') }
                _ {}
            }
            try Emit(mut out, mut last, p.kind, load.Span(file: file_id, start: i, end))
            i = end
        }
    }
    eof_span := load.Span(file: file_id, start: text.Len(), end: text.Len())
    if prev := last, prev != .Term {
        try Emit(mut out, mut last, .Term, eof_span)
    }
    try Emit(mut out, mut last, .Eof, eof_span)
    return out
}

Emit(out: mut List[Token], last: mut ?Kind, kind: Kind, span: load.Span): OutOfMemory!void {
    try out.Push(Token(kind, span))
    if !kind.IsTrivia() {
        *last = some(kind)
    }
}

EndsStatement(last: Kind): bool {
    return match last {
        .Ident { true }
        .Underscore { true }
        .RParen { true }
        .RBracket { true }
        .RBrace { true }
        .KwReturn { true }
        .KwBreak { true }
        .KwContinue { true }
        .Int { true }
        .Str { true }
        _ { false }
    }
}

StmtMode(stack: &List[u8]): bool {
    if stack.Len() == 0 { return true }
    return stack[stack.Len() - 1] == b'{'
}

Close(stack: mut List[u8], want: u8) {
    if stack.Len() > 0 && stack[stack.Len() - 1] == want {
        stack.Truncate(stack.Len() - 1)
    }
}

ByteAt(text: str, i: int): u8 {
    if i < text.Len() { return text.Byte(i) }
    return 0
}

Punct(text: str, i: int): (kind: Kind, width: int) {
    b0 := text.Byte(i)
    b1 := ByteAt(text, i + 1)
    b2 := ByteAt(text, i + 2)
    return match b0 {
        b'(' { (kind: .LParen, width: 1) }
        b')' { (kind: .RParen, width: 1) }
        b'[' { (kind: .LBracket, width: 1) }
        b']' { (kind: .RBracket, width: 1) }
        b'{' { (kind: .LBrace, width: 1) }
        b'}' { (kind: .RBrace, width: 1) }
        b',' { (kind: .Comma, width: 1) }
        b';' { (kind: .Semi, width: 1) }
        b'~' { (kind: .Tilde, width: 1) }
        b'.' {
            if b1 == b'.' { (kind: .DotDot, width: 2) } else { (kind: .Dot, width: 1) }
        }
        b':' {
            if b1 == b'=' { (kind: .ColonEq, width: 2) } else { (kind: .Colon, width: 1) }
        }
        b'=' {
            if b1 == b'=' { (kind: .EqEq, width: 2) } else { (kind: .Eq, width: 1) }
        }
        b'!' {
            if b1 == b'=' { (kind: .NotEq, width: 2) } else { (kind: .Bang, width: 1) }
        }
        b'+' {
            if b1 == b'+' {
                (kind: .PlusPlus, width: 2)
            } else if b1 == b'%' && b2 == b'=' {
                (kind: .PlusWrapEq, width: 3)
            } else if b1 == b'%' {
                (kind: .PlusWrap, width: 2)
            } else if b1 == b'=' {
                (kind: .PlusEq, width: 2)
            } else {
                (kind: .Plus, width: 1)
            }
        }
        b'-' {
            if b1 == b'>' {
                (kind: .Arrow, width: 2)
            } else if b1 == b'-' {
                (kind: .MinusMinus, width: 2)
            } else if b1 == b'%' && b2 == b'=' {
                (kind: .MinusWrapEq, width: 3)
            } else if b1 == b'%' {
                (kind: .MinusWrap, width: 2)
            } else if b1 == b'=' {
                (kind: .MinusEq, width: 2)
            } else {
                (kind: .Minus, width: 1)
            }
        }
        b'*' {
            if b1 == b'%' && b2 == b'=' {
                (kind: .StarWrapEq, width: 3)
            } else if b1 == b'%' {
                (kind: .StarWrap, width: 2)
            } else if b1 == b'=' {
                (kind: .StarEq, width: 2)
            } else {
                (kind: .Star, width: 1)
            }
        }
        b'/' {
            if b1 == b'=' { (kind: .SlashEq, width: 2) } else { (kind: .Slash, width: 1) }
        }
        b'%' {
            if b1 == b'=' { (kind: .PercentEq, width: 2) } else { (kind: .Percent, width: 1) }
        }
        b'&' {
            if b1 == b'&' {
                (kind: .AmpAmp, width: 2)
            } else if b1 == b'=' {
                (kind: .AmpEq, width: 2)
            } else {
                (kind: .Amp, width: 1)
            }
        }
        b'|' {
            if b1 == b'|' {
                (kind: .PipePipe, width: 2)
            } else if b1 == b'=' {
                (kind: .PipeEq, width: 2)
            } else {
                (kind: .Pipe, width: 1)
            }
        }
        b'^' {
            if b1 == b'=' { (kind: .CaretEq, width: 2) } else { (kind: .Caret, width: 1) }
        }
        b'<' {
            if b1 == b'<' && b2 == b'=' {
                (kind: .ShlEq, width: 3)
            } else if b1 == b'<' {
                (kind: .Shl, width: 2)
            } else if b1 == b'=' {
                (kind: .LtEq, width: 2)
            } else {
                (kind: .Lt, width: 1)
            }
        }
        b'>' {
            if b1 == b'>' && b2 == b'=' {
                (kind: .ShrEq, width: 3)
            } else if b1 == b'>' {
                (kind: .Shr, width: 2)
            } else if b1 == b'=' {
                (kind: .GtEq, width: 2)
            } else {
                (kind: .Gt, width: 1)
            }
        }
        _ { (kind: .Bad, width: 1) }
    }
}

// Stage 0 scans uppercase 0X/0O/0B prefixes as one Int token so the parser
// reports a single lowercase-prefix E0101 diagnostic rather than splitting it.
NumberEnd(text: str, i: int): int {
    if text.Byte(i) == b'0' && i + 1 < text.Len() {
        mark := text.Byte(i + 1)
        if mark == b'x' || mark == b'X' || mark == b'o' || mark == b'O' || mark == b'b' || mark == b'B' {
            var e := i + 2
            for e < text.Len() && IsIdentByte(text.Byte(e)) {
                e += 1
            }
            return e
        }
    }
    var e := i
    for e < text.Len() && (IsDigit(text.Byte(e)) || text.Byte(e) == b'_') {
        e += 1
    }
    return e
}

// An unclosed one-line quote ends at the line break and stays Str, matching stage 0.
StringEnd(text: str, i: int): int {
    var e := i + 1
    for e < text.Len() && text.Byte(e) != b'\n' {
        if text.Byte(e) == b'\\' && e + 1 < text.Len() && text.Byte(e + 1) != b'\n' {
            e += 2
        } else if text.Byte(e) == b'"' {
            return e + 1
        } else {
            e += 1
        }
    }
    return e
}

IsIdentStart(b: u8): bool {
    return b == b'_' || (b >= b'a' && b <= b'z') || (b >= b'A' && b <= b'Z')
}

IsIdentByte(b: u8): bool {
    return IsIdentStart(b) || IsDigit(b)
}

IsDigit(b: u8): bool {
    return b >= b'0' && b <= b'9'
}

KeywordKind(word: str): ?Kind {
    return match word {
        "asm" { some(.KwAsm) }
        "become" { some(.KwBecome) }
        "break" { some(.KwBreak) }
        "const" { some(.KwConst) }
        "continue" { some(.KwContinue) }
        "defer" { some(.KwDefer) }
        "else" { some(.KwElse) }
        "ensures" { some(.KwEnsures) }
        "enum" { some(.KwEnum) }
        "error" { some(.KwError) }
        "export" { some(.KwExport) }
        "extern" { some(.KwExtern) }
        "fail" { some(.KwFail) }
        "fn" { some(.KwFn) }
        "for" { some(.KwFor) }
        "gen" { some(.KwGen) }
        "go" { some(.KwGo) }
        "if" { some(.KwIf) }
        "impl" { some(.KwImpl) }
        "import" { some(.KwImport) }
        "in" { some(.KwIn) }
        "interface" { some(.KwInterface) }
        "invariant" { some(.KwInvariant) }
        "is" { some(.KwIs) }
        "linear" { some(.KwLinear) }
        "match" { some(.KwMatch) }
        "mut" { some(.KwMut) }
        "onerr" { some(.KwOnerr) }
        "quote" { some(.KwQuote) }
        "requires" { some(.KwRequires) }
        "return" { some(.KwReturn) }
        "scope" { some(.KwScope) }
        "struct" { some(.KwStruct) }
        "test" { some(.KwTest) }
        "try" { some(.KwTry) }
        "type" { some(.KwType) }
        "unsafe" { some(.KwUnsafe) }
        "var" { some(.KwVar) }
        "view" { some(.KwView) }
        _ { none }
    }
}

At(source: str, tok: Token, kind: Kind, text: str) {
    Assert(tok.kind == kind)
    Assert(Text(source, tok) == text)
}

test "empty input is only EOF" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    toks := try Scan(&a, "")
    Assert(toks.Len() == 1)
    At("", toks[0], .Eof, "")
}

test "a keyword is itself, then Term, then EOF" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    words := [
        "asm", "become", "break", "const", "continue", "defer", "else", "ensures", "enum", "error",
        "export", "extern", "fail", "fn", "for", "gen", "go", "if", "impl", "import", "in",
        "interface", "invariant", "is", "linear", "match", "mut", "onerr", "quote", "requires",
        "return", "scope", "struct", "test", "try", "type", "unsafe", "var", "view",
    ]
    for w in words {
        toks := try Scan(&a, w)
        Assert(toks.Len() == 3)
        Assert(toks[0].kind.Label() == w)
        Assert(Text(w, toks[0]) == w)
        At(w, toks[1], .Term, "")
        At(w, toks[2], .Eof, "")
    }
}

test "names, underscore, integers, string, colon" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    plain := try Scan(&a, "int")
    At("int", plain[0], .Ident, "int")
    under := try Scan(&a, "_")
    At("_", under[0], .Underscore, "_")
    dec := try Scan(&a, "1_000")
    At("1_000", dec[0], .Int, "1_000")
    hex := try Scan(&a, "0xFF")
    At("0xFF", hex[0], .Int, "0xFF")
    oct := try Scan(&a, "0o17")
    At("0o17", oct[0], .Int, "0o17")
    bin := try Scan(&a, "0b101")
    At("0b101", bin[0], .Int, "0b101")
    s := try Scan(&a, "\"hi\"")
    At("\"hi\"", s[0], .Str, "\"hi\"")
    open := try Scan(&a, "\"hi")
    At("\"hi", open[0], .Str, "\"hi")
    bind_src := "n := 1"
    bind := try Scan(&a, bind_src)
    At(bind_src, bind[0], .Ident, "n")
    At(bind_src, bind[1], .Whitespace, " ")
    At(bind_src, bind[2], .ColonEq, ":=")
    At(bind_src, bind[3], .Whitespace, " ")
    At(bind_src, bind[4], .Int, "1")
    At(bind_src, bind[5], .Term, "")
    At(bind_src, bind[6], .Eof, "")
}

test "comments stop before the newline" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    line_src := "// note\n"
    line := try Scan(&a, line_src)
    At(line_src, line[0], .Comment, "// note")
    At(line_src, line[1], .Newline, "\n")
    At(line_src, line[2], .Eof, "")
    doc_src := "/// doc\n"
    doc := try Scan(&a, doc_src)
    At(doc_src, doc[0], .DocComment, "/// doc")
    four_src := "//// x\n"
    four := try Scan(&a, four_src)
    At(four_src, four[0], .Comment, "//// x")
}

test "slice punctuation and one bad byte" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    marks := ["(", ")", "[", "]", "{", "}", ",", ":"]
    for m in marks {
        toks := try Scan(&a, m)
        Assert(toks[0].kind.Label() == m)
        Assert(Text(m, toks[0]) == m)
    }
    bad := try Scan(&a, "@")
    At("@", bad[0], .Bad, "@")
    pair := try Scan(&a, "@@")
    At("@@", pair[0], .Bad, "@")
    At("@@", pair[1], .Bad, "@")
    dollar := try Scan(&a, "$")
    At("$", dollar[0], .Bad, "$")
}

test "operator table tokens scan with maximal munch" (sys: &System) {
    ops := [
        "+", "-", "*", "/", "%", "+%", "-%", "*%", "&", "|", "^", "~", "<<", ">>", "!", "&&", "||",
        "==", "!=", "<", "<=", ">", ">=", "+=", "-=", "*=", "/=", "%=", "+%=", "-%=", "*%=", "&=",
        "|=", "^=", "<<=", ">>=",
    ]
    for op in ops {
        toks := try Scan(sys.arena, op)
        Assert(toks.Len() == 3)
        Assert(toks[0].kind.Label() == op)
        Assert(Text(op, toks[0]) == op)
    }
}

test "parse punctuation and a complete unknown UTF-8 scalar" (sys: &System) {
    src := "->;=é"
    toks := try Scan(sys.arena, src)
    Assert(toks.Len() == 6)
    At(src, toks[0], .Arrow, "->")
    At(src, toks[1], .Semi, ";")
    At(src, toks[2], .Eq, "=")
    At(src, toks[3], .Bad, "é")
    At(src, toks[4], .Term, "")
    At(src, toks[5], .Eof, "")
}

test "a normalized line break ends the statement" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    text := try load.Normalize(&a, "a\r\nb")
    toks := try Scan(&a, text)
    At(text, toks[0], .Ident, "a")
    At(text, toks[1], .Term, "")
    At(text, toks[2], .Newline, "\n")
    At(text, toks[3], .Ident, "b")
    At(text, toks[4], .Term, "")
    At(text, toks[5], .Eof, "")
}

test "the answer fixture keeps every byte and the statement ends" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    file := try load.SourceFile.Open(&a, sys.io, 0, ".lexfix/answer.mk")
    toks := try ScanFile(&a, &file)
    Assert(toks.Len() == 21)
    At(file.text, toks[0], .KwExport, "export")
    At(file.text, toks[1], .Whitespace, " ")
    At(file.text, toks[2], .Ident, "Answer")
    At(file.text, toks[3], .LParen, "(")
    At(file.text, toks[4], .RParen, ")")
    At(file.text, toks[5], .Colon, ":")
    At(file.text, toks[6], .Whitespace, " ")
    At(file.text, toks[7], .Ident, "int")
    At(file.text, toks[8], .Whitespace, " ")
    At(file.text, toks[9], .LBrace, "{")
    At(file.text, toks[10], .Newline, "\n")
    At(file.text, toks[11], .Whitespace, "    ")
    At(file.text, toks[12], .KwReturn, "return")
    At(file.text, toks[13], .Whitespace, " ")
    At(file.text, toks[14], .Int, "1_000")
    At(file.text, toks[15], .Term, "")
    At(file.text, toks[16], .Newline, "\n")
    At(file.text, toks[17], .RBrace, "}")
    At(file.text, toks[18], .Term, "")
    At(file.text, toks[19], .Newline, "\n")
    At(file.text, toks[20], .Eof, "")
    var back := ""
    for i in 0..toks.Len() {
        back = try a.Fmt("{back}{piece}", (piece: file.Slice(toks[i].span)))
    }
    Assert(back == file.text)
}
