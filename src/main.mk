import src.check
import src.lex
import src.load
import src.parse
import src.resolve
import std.json

struct Location {
    file: str
    line: int
    col: int
}

struct Diagnostic {
    phase: str
    code: str
    message: str
    at: Location
}

export Main(sys: &System): OutOfMemory|WriteError!int {
    if sys.args.Len() == 1 {
        try sys.Print("source-language=mk stage0=b8fe652fa915\n")
        return 0
    }
    if sys.args[1] == "check" {
        if sys.args.Len() == 3 && sys.args[2] != "--json" {
            return try Check(sys, sys.args[2], false)
        }
        if sys.args.Len() == 4 && sys.args[2] == "--json" {
            return try Check(sys, sys.args[3], true)
        }
    }
    try sys.PrintErr("usage: mk check [--json] FILE\n")
    return 2
}

Check(sys: &System, path: str, json_output: bool): OutOfMemory|WriteError!int {
    text := load.Read(sys.arena, sys.io, path) else e {
        try sys.PrintErr("{path}: {e}\n")
        return 2
    }
    tokens := try lex.Scan(sys.arena, text)
    tree := parse.File(sys.arena, tokens[..]) else e {
        match e {
            parse.Rejected(code, token) {
                return try ReportFailure(
                    sys,
                    json_output,
                    DescribeParse(code, Locate(path, tokens[..], token)),
                )
            }
            OutOfMemory { fail OutOfMemory }
        }
    }
    types := check.File(sys.arena, tokens[..], tree[..]) else e {
        match e {
            resolve.Rejected(code, token) {
                return try ReportFailure(
                    sys,
                    json_output,
                    DescribeName(code, Locate(path, tokens[..], token)),
                )
            }
            check.Rejected(code, token) {
                return try ReportFailure(
                    sys,
                    json_output,
                    DescribeType(code, Locate(path, tokens[..], token)),
                )
            }
            OutOfMemory { fail OutOfMemory }
        }
    }
    _ = types
    if json_output {
        var out := sys.Stdout()
        try out.Str("{\"version\":1,\"phase\":null,\"diagnostics\":[],\"omitted\":0}\n")
    }
    return 0
}

ReportFailure(sys: &System, json_output: bool, d: Diagnostic): WriteError!int {
    if json_output {
        try PrintJsonDiagnostic(sys, d)
    } else {
        at := d.at
        try sys.PrintErr("{at.file}:{at.line}:{at.col}: {d.code} {d.message}\n")
    }
    return 1
}

PrintJsonDiagnostic(sys: &System, d: Diagnostic): WriteError!void {
    var out := sys.Stdout()
    try {
        out.Str("{\"version\":1,\"phase\":")
        json.WriteStr(mut out, d.phase)
        out.Str(",\"diagnostics\":[{\"code\":")
        json.WriteStr(mut out, d.code)
        out.Str(",\"message\":")
        json.WriteStr(mut out, d.message)
        out.Str(",\"at\":{\"file\":")
        json.WriteStr(mut out, d.at.file)
        out.Str(",\"line\":")
        d.at.line.Format(mut out)
        out.Str(",\"col\":")
        d.at.col.Format(mut out)
        out.Str("}}],\"omitted\":0}\n")
    }
}

Locate(path: str, tokens: []lex.Token, at: int): Location from path {
    var line := 1
    var col := 1
    for i in 0..at {
        if tokens[i].kind == "Newline" {
            line += 1
            col = 1
        } else {
            col += tokens[i].text.Len()
        }
    }
    return Location(file: path, line, col)
}

DescribeParse(code: parse.Code, at: Location): Diagnostic from at {
    detail := match code {
        .Syntax { (code: "E0101", message: "invalid syntax") }
        .Async { (code: "E1204", message: "Mk functions do not use async") }
        .FunctionKeyword { (code: "E1205", message: "declare the function by its signature") }
        .Semicolon { (code: "E1206", message: "end the statement with a newline") }
        .Let { (code: "E1207", message: "bind with := or var") }
        .Arrow { (code: "E1211", message: "introduce the result type with :") }
        .Unsupported { (code: "unsupported", message: "outside the G7 parse slice") }
    }
    return Diagnostic(phase: "parse", code: detail.code, message: detail.message, at)
}

DescribeName(code: resolve.Code, at: Location): Diagnostic from at {
    detail := match code {
        .Unknown { (code: "E0201", message: "unknown name") }
        .Duplicate { (code: "E0206", message: "name already declared in this scope") }
        .Spelling { (code: "E0207", message: "incorrect spelling or casing for this name") }
        .Unsupported { (code: "unsupported", message: "name outside the G8 slice") }
    }
    return Diagnostic(phase: "names", code: detail.code, message: detail.message, at)
}

DescribeType(code: check.Code, at: Location): Diagnostic from at {
    detail := match code {
        .Unused { (code: "E0208", message: "unused local") }
        .Mismatch { (
            code: "E0301",
            message: "return value type does not match the function result",
        ) }
        .MissingValue { (code: "E0301", message: "return needs a value") }
        .UnexpectedValue { (code: "E0301", message: "the function returns no value") }
        .LiteralRange { (code: "E0303", message: "integer literal is out of range for its type") }
        .Unsupported { (
            code: "unsupported",
            message: "function signature or body outside the G8 slice",
        ) }
    }
    return Diagnostic(phase: "types", code: detail.code, message: detail.message, at)
}
