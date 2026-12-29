import src.borrow
import src.check
import src.diag
import src.lex
import src.load
import src.lower
import src.mir
import src.parse
import src.resolve
import std.json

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
    file := load.SourceFile.Open(sys.arena, sys.io, 0, path) else e {
        try sys.PrintErr("{path}: {e}\n")
        return 2
    }
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)

    ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
    if diags.HasErrors() { return try ReportFailure(sys, json_output, &file, mut diags) }

    res := try resolve.File(sys.arena, &file, tokens[..], &ast, mut diags)
    if diags.HasErrors() { return try ReportFailure(sys, json_output, &file, mut diags) }

    typed := try check.File(sys.arena, &file, tokens[..], &ast, &res, mut diags)
    if diags.HasErrors() { return try ReportFailure(sys, json_output, &file, mut diags) }

    prog := lower.File(sys.arena, &file, tokens[..], &ast, &res, &typed) else e {
        match e {
            OutOfMemory { fail OutOfMemory }
            mir.Invalid(code, block, stmt) {
                try sys.PrintErr("internal MIR invariant {code} at block {block} stmt {stmt}\n")
                return 2
            }
        }
    }
    try borrow.File(sys.arena, &ast, &res, &typed, &prog, mut diags)
    if diags.HasErrors() { return try ReportFailure(sys, json_output, &file, mut diags) }

    if json_output {
        var out := sys.Stdout()
        try out.Str("{\"version\":1,\"phase\":null,\"diagnostics\":[],\"omitted\":0}\n")
    }
    return 0
}

ReportFailure(
    sys: &System,
    json_output: bool,
    file: &load.SourceFile,
    diags: mut diag.DiagList,
): WriteError!int {
    diags.Sort()
    phase := diags.EarliestPhase() else { diag.Phase.Parse }
    if json_output {
        try PrintJsonReport(sys, file, &diags, phase)
    } else {
        for d in diags.Items() {
            if d.phase != phase { continue }
            pos := file.Locate(d.span)
            try sys.PrintErr("{file.path}:{pos.line}:{pos.col}: {d.code} {d.message}\n")
        }
    }
    return 1
}

PrintJsonReport(
    sys: &System,
    file: &load.SourceFile,
    diags: &diag.DiagList,
    phase: diag.Phase,
): WriteError!void {
    var out := sys.Stdout()
    try {
        out.Str("{\"version\":1,\"phase\":")
        json.WriteStr(mut out, phase.Name())
        out.Str(",\"diagnostics\":[")
    }
    var count := 0
    for d in diags.Items() {
        if d.phase != phase { continue }
        if count > 0 {
            try out.Str(",")
        }
        count += 1
        pos := file.Locate(d.span)
        try {
            out.Str("{\"code\":")
            json.WriteStr(mut out, d.code)
            out.Str(",\"phase\":")
            json.WriteStr(mut out, d.phase.Name())
            out.Str(",\"root\":")
            count.Format(mut out)
            out.Str(",\"message\":")
            json.WriteStr(mut out, d.message)
            out.Str(",\"at\":{\"file\":")
            json.WriteStr(mut out, file.path)
            out.Str(",\"line\":")
            pos.line.Format(mut out)
            out.Str(",\"col\":")
            pos.col.Format(mut out)
            out.Str(",\"end_line\":")
            pos.end_line.Format(mut out)
            out.Str(",\"end_col\":")
            pos.end_col.Format(mut out)
            out.Str("}}")
        }
    }
    try out.Str("],\"omitted\":0}\n")
}
