import src.load

export plain view struct Token {
    export kind: str
    export text: str
}

// Scan tokenizes text that load.Normalize has already turned into LF.
// The slice is the fixtures in this file: whitespace, comments, names,
// the 39 keywords, integers, one-line strings, and fixture punctuation.
// Term is the zero-width statement end
// stage 0 emits before a newline that ends a statement, and before EOF
// when the file does not already end on one. Other scalars are one Bad
// token each. Floats, characters, and the full operator table are not in
// this slice.
export Scan(a: &Arena, text: str): OutOfMemory!List[Token] from a {
    var out := List[Token].New(a)
    var stack := List[u8].New(a)
    var i := 0
    var last := ""
    for i < text.Len() {
        b := text.Byte(i)
        if b == b' ' || b == b'\t' {
            var e := i + 1
            for e < text.Len() && (text.Byte(e) == b' ' || text.Byte(e) == b'\t') {
                e += 1
            }
            try Emit(a, mut out, mut last, "Whitespace", text[i..e])
            i = e
        } else if b == b'\n' {
            if StmtMode(&stack) && EndsStatement(last) && last != "Term" {
                try Emit(a, mut out, mut last, "Term", "")
            }
            try Emit(a, mut out, mut last, "Newline", text[i..i + 1])
            i += 1
        } else if b == b'/' && i + 1 < text.Len() && text.Byte(i + 1) == b'/' {
            var e := i
            for e < text.Len() && text.Byte(e) != b'\n' {
                e += 1
            }
            var kind := "Comment"
            if e - i >= 3 && text.Byte(i + 2) == b'/' && (e - i == 3 || text.Byte(i + 3) != b'/') {
                kind = "DocComment"
            }
            try Emit(a, mut out, mut last, kind, text[i..e])
            i = e
        } else if IsIdentStart(b) {
            var e := i + 1
            for e < text.Len() && IsIdentByte(text.Byte(e)) {
                e += 1
            }
            word := text[i..e]
            kind := if word == "_" {
                "Underscore"
            } else if IsKeyword(word) {
                word
            } else {
                "Ident"
            }
            try Emit(a, mut out, mut last, kind, word)
            i = e
        } else if IsDigit(b) {
            e := NumberEnd(text, i)
            try Emit(a, mut out, mut last, "Int", text[i..e])
            i = e
        } else if b == b'"' {
            e := StringEnd(text, i)
            try Emit(a, mut out, mut last, "Str", text[i..e])
            i = e
        } else {
            kind := Punct(text, i)
            var end := i + kind.Len()
            if kind == "Bad" {
                end = i + 1
                for end < text.Len() && (text.Byte(end) & 0xC0) == 0x80 {
                    end += 1
                }
            }
            if kind == "(" || kind == "[" || kind == "{" {
                try stack.Push(b)
            } else if kind == ")" {
                Close(mut stack, b'(')
            } else if kind == "]" {
                Close(mut stack, b'[')
            } else if kind == "}" {
                Close(mut stack, b'{')
            }
            try Emit(a, mut out, mut last, kind, text[i..end])
            i = end
        }
    }
    if last != "" && last != "Term" {
        try Emit(a, mut out, mut last, "Term", "")
    }
    try Emit(a, mut out, mut last, "EOF", "")
    return out
}

Emit(a: &Arena, out: mut List[Token], last: mut str, kind: str, text: str): OutOfMemory!void {
    // Both strings are copied. A keyword's kind is a slice of the source,
    // and the list must not keep that loan.
    try out.Push(Token(kind: try a.Dup(kind), text: try a.Dup(text)))
    if !IsTrivia(kind) {
        *last = kind
    }
}

export IsTrivia(kind: str): bool {
    return match kind {
        "Whitespace" { true }
        "Newline" { true }
        "Comment" { true }
        "DocComment" { true }
        _ { false }
    }
}

EndsStatement(last: str): bool {
    return match last {
        "Ident" { true }
        ")" { true }
        "]" { true }
        "}" { true }
        "return" { true }
        "break" { true }
        "continue" { true }
        "Int" { true }
        "Str" { true }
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

Punct(text: str, i: int): str {
    b := text.Byte(i)
    if b == b':' && i + 1 < text.Len() && text.Byte(i + 1) == b'=' { return ":=" }
    if b == b'-' && i + 1 < text.Len() && text.Byte(i + 1) == b'>' { return "->" }
    return match b {
        b'(' { "(" }
        b')' { ")" }
        b'[' { "[" }
        b']' { "]" }
        b'{' { "{" }
        b'}' { "}" }
        b',' { "," }
        b':' { ":" }
        b'=' { "=" }
        b';' { ";" }
        _ { "Bad" }
    }
}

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

// StringEnd is the byte after a one-line "..." . An unclosed quote still
// ends at the line, and the token stays Str, as stage 0 does.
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

IsKeyword(word: str): bool {
    return match word {
        "asm" { true }
        "become" { true }
        "break" { true }
        "const" { true }
        "continue" { true }
        "defer" { true }
        "else" { true }
        "ensures" { true }
        "enum" { true }
        "error" { true }
        "export" { true }
        "extern" { true }
        "fail" { true }
        "fn" { true }
        "for" { true }
        "gen" { true }
        "go" { true }
        "if" { true }
        "impl" { true }
        "import" { true }
        "in" { true }
        "interface" { true }
        "invariant" { true }
        "is" { true }
        "linear" { true }
        "match" { true }
        "mut" { true }
        "onerr" { true }
        "quote" { true }
        "requires" { true }
        "return" { true }
        "scope" { true }
        "struct" { true }
        "test" { true }
        "try" { true }
        "type" { true }
        "unsafe" { true }
        "var" { true }
        "view" { true }
        _ { false }
    }
}

At(tok: Token, kind: str, text: str) {
    Assert(tok.kind == kind)
    Assert(tok.text == text)
}

test "empty input is only EOF" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    toks := try Scan(&a, "")
    Assert(toks.Len() == 1)
    At(toks[0], "EOF", "")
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
        At(toks[0], w, w)
        At(toks[1], "Term", "")
        At(toks[2], "EOF", "")
    }
}

test "names, underscore, integers, string, colon" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    plain := try Scan(&a, "int")
    At(plain[0], "Ident", "int")
    under := try Scan(&a, "_")
    At(under[0], "Underscore", "_")
    dec := try Scan(&a, "1_000")
    At(dec[0], "Int", "1_000")
    hex := try Scan(&a, "0xFF")
    At(hex[0], "Int", "0xFF")
    oct := try Scan(&a, "0o17")
    At(oct[0], "Int", "0o17")
    bin := try Scan(&a, "0b101")
    At(bin[0], "Int", "0b101")
    s := try Scan(&a, "\"hi\"")
    At(s[0], "Str", "\"hi\"")
    open := try Scan(&a, "\"hi")
    At(open[0], "Str", "\"hi")
    bind := try Scan(&a, "n := 1")
    At(bind[0], "Ident", "n")
    At(bind[1], "Whitespace", " ")
    At(bind[2], ":=", ":=")
    At(bind[3], "Whitespace", " ")
    At(bind[4], "Int", "1")
    At(bind[5], "Term", "")
    At(bind[6], "EOF", "")
}

test "comments stop before the newline" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    line := try Scan(&a, "// note\n")
    At(line[0], "Comment", "// note")
    At(line[1], "Newline", "\n")
    At(line[2], "EOF", "")
    doc := try Scan(&a, "/// doc\n")
    At(doc[0], "DocComment", "/// doc")
    four := try Scan(&a, "//// x\n")
    At(four[0], "Comment", "//// x")
}

test "slice punctuation and one bad byte" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    marks := ["(", ")", "[", "]", "{", "}", ",", ":"]
    for m in marks {
        toks := try Scan(&a, m)
        At(toks[0], m, m)
    }
    bad := try Scan(&a, "@")
    At(bad[0], "Bad", "@")
    pair := try Scan(&a, "@@")
    At(pair[0], "Bad", "@")
    At(pair[1], "Bad", "@")
    slash := try Scan(&a, "/")
    At(slash[0], "Bad", "/")
}

test "parse punctuation and a complete unknown UTF-8 scalar" (sys: &System) {
    toks := try Scan(sys.arena, "->;=é")
    Assert(toks.Len() == 6)
    At(toks[0], "->", "->")
    At(toks[1], ";", ";")
    At(toks[2], "=", "=")
    At(toks[3], "Bad", "é")
    At(toks[4], "Term", "")
    At(toks[5], "EOF", "")
}

test "a normalized line break ends the statement" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    text := try load.Normalize(&a, "a\r\nb")
    toks := try Scan(&a, text)
    At(toks[0], "Ident", "a")
    At(toks[1], "Term", "")
    At(toks[2], "Newline", "\n")
    At(toks[3], "Ident", "b")
    At(toks[4], "Term", "")
    At(toks[5], "EOF", "")
}

test "the answer fixture keeps every byte and the statement ends" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    text := try load.Read(&a, sys.io, ".lexfix/answer.mk")
    toks := try Scan(&a, text)
    Assert(toks.Len() == 21)
    At(toks[0], "export", "export")
    At(toks[1], "Whitespace", " ")
    At(toks[2], "Ident", "Answer")
    At(toks[3], "(", "(")
    At(toks[4], ")", ")")
    At(toks[5], ":", ":")
    At(toks[6], "Whitespace", " ")
    At(toks[7], "Ident", "int")
    At(toks[8], "Whitespace", " ")
    At(toks[9], "{", "{")
    At(toks[10], "Newline", "\n")
    At(toks[11], "Whitespace", "    ")
    At(toks[12], "return", "return")
    At(toks[13], "Whitespace", " ")
    At(toks[14], "Int", "1_000")
    At(toks[15], "Term", "")
    At(toks[16], "Newline", "\n")
    At(toks[17], "}", "}")
    At(toks[18], "Term", "")
    At(toks[19], "Newline", "\n")
    At(toks[20], "EOF", "")
    var back := ""
    for i in 0..toks.Len() {
        back = try a.Fmt("{back}{piece}", (piece: toks[i].text))
    }
    Assert(back == text)
}
