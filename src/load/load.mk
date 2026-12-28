import std.fs

// Normalize turns CRLF and a lone CR into LF. Stage 0's loader does this
// before the lexer, so a token fixture is lexed only after Normalize.
export Normalize(a: &Arena, text: str): OutOfMemory!str from a {
    unix := try text.Replace(a, "\r\n", "\n")
    return try unix.Replace(a, "\r", "\n")
}

export Read(a: &Arena, io: Io, path: str): fs.Error|OutOfMemory!str from a {
    raw := try fs.ReadText(a, io, path)
    return try Normalize(a, raw)
}

test "CRLF and a lone CR become LF" (sys: &System) {
    var a := try Arena.New(sys.heap)
    defer a.Free()
    Assert((try Normalize(&a, "a\r\nb")) == "a\nb")
    Assert((try Normalize(&a, "a\rb")) == "a\nb")
    Assert((try Normalize(&a, "a\nb")) == "a\nb")
    Assert((try Normalize(&a, "\r\n\r")) == "\n\n")
}
