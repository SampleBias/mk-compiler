import std.fs

export struct Span {
    export file: int
    export start: int
    export end: int
}

export struct Position {
    export line: int
    export col: int
    export end_line: int
    export end_col: int
}

export view struct SourceFile {
    export id: int
    export path: str
    export text: str
    line_starts: List[int]
}

// Normalize turns CRLF and a lone CR into LF before lexing or line indexing.
export Normalize(a: &Arena, text: str): OutOfMemory!str from a {
    unix := try text.Replace(a, "\r\n", "\n")
    return try unix.Replace(a, "\r", "\n")
}

export Read(a: &Arena, io: Io, path: str): fs.Error|OutOfMemory!str from a {
    raw := try fs.ReadText(a, io, path)
    return try Normalize(a, raw)
}

/// Wraps already-normalized UTF-8 source text with a byte-offset line table.
export SourceFile.New(
    a: &Arena,
    id: int,
    path: str,
    text: str,
): OutOfMemory!SourceFile from a, path, text {
    var starts := List[int].New(a)
    try starts.Push(0)
    for i in 0..text.Len() {
        if text.Byte(i) == b'\n' {
            try starts.Push(i + 1)
        }
    }
    return SourceFile(id, path, text, line_starts: starts)
}

export SourceFile.Open(
    a: &Arena,
    io: Io,
    id: int,
    path: str,
): fs.Error|OutOfMemory!SourceFile from a, path {
    text := try Read(a, io, path)
    return try SourceFile.New(a, id, path, text)
}

export SourceFile.Slice(&self, span: Span): str {
    lo := ClampOffset(span.start, self.text.Len())
    hi := ClampOffset(span.end, self.text.Len())
    if hi < lo { return self.text[lo..lo] }
    return self.text[lo..hi]
}

/// Maps a byte span to 1-based line numbers and 1-based UTF-8 byte columns.
export SourceFile.Locate(&self, span: Span): Position {
    lo := ClampOffset(span.start, self.text.Len())
    var hi := ClampOffset(span.end, self.text.Len())
    if hi < lo { hi = lo }
    start_pos := self.OffsetLineCol(lo)
    end_pos := self.OffsetLineCol(hi)
    return Position(
        line: start_pos.line,
        col: start_pos.col,
        end_line: end_pos.line,
        end_col: end_pos.col,
    )
}

SourceFile.OffsetLineCol(&self, offset: int): (line: int, col: int) {
    starts := self.line_starts[..]
    next := starts.Search(&offset, fn(start: &int, key: &int): bool {
        return *start <= *key
    })
    idx := if next > 0 { next - 1 } else { 0 }
    return (line: idx + 1, col: offset - starts[idx] + 1)
}

ClampOffset(offset: int, limit: int): int {
    if offset < 0 { return 0 }
    if offset > limit { return limit }
    return offset
}

test "CRLF and a lone CR become LF" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    Assert((try Normalize(&a, "a\r\nb")) == "a\nb")
    Assert((try Normalize(&a, "a\rb")) == "a\nb")
    Assert((try Normalize(&a, "a\nb")) == "a\nb")
    Assert((try Normalize(&a, "\r\n\r")) == "\n\n")
}

test "SourceFile locates multi-line and UTF-8 byte spans" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    src := "F(): int { return \"é\"; }\nG() {}\n"
    file := try SourceFile.New(&a, 0, "sample.mk", src)
    semi := Span(file: 0, start: 22, end: 23)
    Assert(file.Slice(semi) == ";")
    pos := file.Locate(semi)
    Assert(pos.line == 1)
    Assert(pos.col == 23)
    Assert(pos.end_line == 1)
    Assert(pos.end_col == 24)

    g_span := Span(file: 0, start: 26, end: 27)
    Assert(file.Slice(g_span) == "G")
    g_pos := file.Locate(g_span)
    Assert(g_pos.line == 2)
    Assert(g_pos.col == 1)
    Assert(g_pos.end_line == 2)
    Assert(g_pos.end_col == 2)

    eof := file.Locate(Span(file: 0, start: src.Len(), end: src.Len()))
    Assert(eof.line == 3)
    Assert(eof.col == 1)
}
