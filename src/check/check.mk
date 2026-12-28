import src.lex
import src.parse
import src.resolve

export enum Scalar {
    Void
    Bool
    Int
    I32
    I64
    U8
}

export enum Code {
    Unused
    Mismatch
    MissingValue
    UnexpectedValue
    LiteralRange
    Unsupported
}

export error Rejected(code: Code, token: int)
export type Error = Rejected | resolve.Error

/// Records the type of each function result, binding and value by token index.
export File(
    a: &Arena,
    tokens: []lex.Token,
    functions: []parse.Function,
): Error!Map[int, Scalar] from a {
    var types := Map[int, Scalar].New(a)
    for f in &functions {
        try Signature(mut types, tokens, f)
    }
    bindings := try resolve.File(a, tokens, functions)
    for f in &functions {
        try Body(mut types, &bindings, f)
    }
    return types
}

Signature(
    types: mut Map[int, Scalar],
    tokens: []lex.Token,
    f: &parse.Function,
): Rejected|OutOfMemory!void {
    if tokens[f.name].text == "Main" { fail Rejected(code: .Unsupported, token: f.name) }
    var result := Scalar.Void
    if token := f.result {
        result = try ReadType(tokens[token].text, token)
    }
    if result != .Void {
        var has_return := false
        for stmt in &f.body {
            if *stmt is .Return(keyword: _, value: _) {
                has_return = true
                break
            }
        }
        if !has_return { fail Rejected(code: .Unsupported, token: f.name) }
    }
    try types.Set(f.name, result)
    for param in &f.parameters {
        kind := try ReadType(tokens[param.type_name].text, param.type_name)
        if kind == .Void { fail Rejected(code: .Unsupported, token: param.type_name) }
        try types.Set(param.name, kind)
    }
}

ReadType(name: str, token: int): Rejected!Scalar {
    return match name {
        "void" { .Void }
        "bool" { .Bool }
        "int" { .Int }
        "i32" { .I32 }
        "i64" { .I64 }
        "u8" { .U8 }
        _ { fail Rejected(code: .Unsupported, token) }
    }
}

Body(
    types: mut Map[int, Scalar],
    bindings: &resolve.Bindings,
    f: &parse.Function,
): Rejected|OutOfMemory!void {
    result := *types.Get(&f.name).Must()
    for stmt in &f.body {
        match *stmt {
            .Bind(name, value, mutable: _) {
                kind := try ValueType(&types, bindings, value, .Int)
                if !bindings.used.Has(&name) { fail Rejected(code: .Unused, token: name) }
                try types.Set(value.Token(), kind)
                try types.Set(name, kind)
            }
            .Return(keyword, value) {
                if atom := value {
                    token := atom.Token()
                    if result == .Void { fail Rejected(code: .UnexpectedValue, token) }
                    kind := try ValueType(&types, bindings, atom, result)
                    if kind != result { fail Rejected(code: .Mismatch, token) }
                    try types.Set(token, kind)
                } else if result != .Void {
                    fail Rejected(code: .MissingValue, token: keyword)
                }
            }
        }
    }
}

ValueType(
    types: &Map[int, Scalar],
    bindings: &resolve.Bindings,
    value: parse.Atom,
    expected: Scalar,
): Rejected!Scalar {
    return match value {
        .Boolean(token: _, value: _) { .Bool }
        .Name(token) {
            target := *bindings.targets.Get(&token).Must()
            *types.Get(&target).Must()
        }
        .Integer(token, value: integer) {
            kind := if expected == .Bool { Scalar.Int } else { expected }
            limit: u64 = match kind {
                .U8 { 0xff }
                .I32 { 0x7fff_ffff }
                _ { 0x7fff_ffff_ffff_ffff }
            }
            if integer > limit { fail Rejected(code: .LiteralRange, token) }
            kind
        }
    }
}

test "the checker records inferred and contextual expression types" (sys: &System) {
    source := "Default(): int {\n    n := 7\n    return n\n}\nByte(): u8 { return 0x_ff }\n"
    tokens := try lex.Scan(sys.arena, source)
    tree := try parse.File(sys.arena, tokens[..])
    types := try File(sys.arena, tokens[..], tree[..])
    if tree[0].body[0] is .Bind(name, value, mutable: _),
        tree[1].body[0] is .Return(keyword: _, value: some(byte_value)) {
        int_token := value.Token()
        byte_token := byte_value.Token()
        other := Scalar.Void
        Assert(*(types.Get(&name) else { &other }) == .Int)
        Assert(*(types.Get(&int_token) else { &other }) == .Int)
        Assert(*(types.Get(&byte_token) else { &other }) == .U8)
    } else {
        Assert(false)
    }
}

test "typed locals stay typed and out-of-slice signatures are unsupported" (sys: &System) {
    mismatch := try lex.Scan(sys.arena, "Byte(): u8 {\n    v := 7\n    return v\n}\n")
    mismatch_tree := try parse.File(sys.arena, mismatch[..])
    Assert(File(
        sys.arena,
        mismatch[..],
        mismatch_tree[..],
    ) is err(Rejected(code: .Mismatch, token: _)))

    outside := try lex.Scan(sys.arena, "Wide(n: u64): u64 { return n }\n")
    outside_tree := try parse.File(sys.arena, outside[..])
    Assert(File(
        sys.arena,
        outside[..],
        outside_tree[..],
    ) is err(Rejected(code: .Unsupported, token: _)))
}

test "non-void fall-through is rejected before name and type checking" (sys: &System) {
    cases := [
        "F(): int { x := 1 }",
        "F(): int { x := missing }",
    ]
    for source in cases {
        tokens := try lex.Scan(sys.arena, source)
        tree := try parse.File(sys.arena, tokens[..])
        Assert(File(sys.arena, tokens[..], tree[..]) is err(Rejected(code: .Unsupported, token: 0)))
    }
}
