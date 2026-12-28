import src.lex
import src.parse
import std.ascii

export enum Code {
    Unknown
    Duplicate
    Spelling
    Unsupported
}

export error Rejected(code: Code, token: int)
export type Error = Rejected | OutOfMemory

export struct Bindings {
    export targets: Map[int, int]
    export used: Set[int]
}

const ReservedNames = [
    "true", "false", "some", "none", "fields", "Assert", "Panic", "Cast", "Trunc",
    "SizeOf", "AlignOf", "Target", "Plain", "Send", "Share", "Freeze", "Fields",
    "EvalArena", "Zero", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64",
    "int", "uint", "f32", "f64", "bool", "char", "str", "void", "never",
]

// The stage 0 prelude list distinguishes unsupported prelude values from unbound names.
const PreludeNames = [
    "Alloc", "Arch", "Arena", "ArenaMark", "Block", "Box", "Canceled", "Cell", "Chan",
    "Chunks", "ChunksMut", "Closed", "Code", "Eq", "Field", "Flow", "FlowKind", "Format",
    "Free", "Gen", "Guard", "Hash", "HashKey", "Hasher", "Heap", "HeapList", "HeapMap",
    "HeapMapEntry", "HeapText", "Io", "Limits", "Lines", "List", "Map", "MapEntry",
    "MapIter", "MapIterMut", "Method", "Mutex", "Ord", "Os", "OutOfMemory", "Param",
    "ParseError", "Path", "Print", "ReadError", "Reader", "Receiver", "Replace", "Scalars",
    "Scope", "Set", "SetIter", "Slice", "SliceIterMut", "Split", "StackSize", "Swap",
    "System", "TargetInfo", "Text", "TextMap", "TextMapEntry", "TextMapIter", "TextMapIterMut",
    "Type", "TypeKind", "Utf8Error", "Variant", "Words", "WriteError", "Writer",
]

/// Maps a value's token index to the token index of its declaration.
export File(a: &Arena, tokens: []lex.Token, functions: []parse.Function): Error!Bindings from a {
    var declarations := Map[str, int].New(a)
    for f in &functions {
        key := try DeclareKey(a, &declarations, tokens[f.name].text, f.name, true)
        try declarations.Set(key, f.name)
    }

    var bindings := Bindings(targets: Map[int, int].New(a), used: Set[int].New(a))
    var locals := Map[str, int].New(a)
    for f in &functions {
        locals.Clear()
        for param in &f.parameters {
            key := try DeclareKey(a, &locals, tokens[param.name].text, param.name, false)
            try locals.Set(key, param.name)
        }
        for stmt in &f.body {
            match *stmt {
                .Bind(name, value, mutable: _) {
                    key := try DeclareKey(a, &locals, tokens[name].text, name, false)
                    try BindValue(a, mut bindings, &locals, &declarations, tokens, value)
                    try locals.Set(key, name)
                }
                .Return(keyword: _, value) {
                    if atom := value {
                        try BindValue(a, mut bindings, &locals, &declarations, tokens, atom)
                    }
                }
            }
        }
    }
    return bindings
}

DeclareKey(a: &Arena, names: &Map[str, int], name: str, at: int, item: bool): Error!str from a {
    for reserved in ReservedNames {
        if name == reserved { fail Rejected(code: .Unsupported, token: at) }
    }
    key := try Fold(a, name)
    if names.Has(&key) { fail Rejected(code: .Duplicate, token: at) }
    if !ValidSpelling(name, item) { fail Rejected(code: .Spelling, token: at) }
    return key
}

BindValue(a: &Arena, bindings: mut Bindings, locals: &Map[str, int], declarations: &Map[str, int],
    tokens: []lex.Token, value: parse.Atom): Error!void {
    if value is .Name(token) {
        name := tokens[token].text
        key := try Fold(a, name)
        local := locals.Get(&key)
        if exact := local, tokens[*exact].text == name {
            target := *exact
            try bindings.targets.Set(token, target)
            _ = try bindings.used.Add(target)
            return
        }
        declaration := declarations.Get(&key)
        if exact := declaration, tokens[*exact].text == name {
            fail Rejected(code: .Unsupported, token)
        }
        builtin := BuiltinName(name, key)
        if builtin == name { fail Rejected(code: .Unsupported, token) }
        if local.IsSome() || declaration.IsSome() {
            if local.IsSome() != declaration.IsSome() && builtin == "" {
                fail Rejected(code: .Spelling, token)
            }
            fail Rejected(code: .Unknown, token)
        }
        if builtin == "true" || builtin == "false" { fail Rejected(code: .Spelling, token) }
        if builtin != "" || name == "nil" || name == "null" {
            fail Rejected(code: .Unsupported, token)
        }
        fail Rejected(code: .Unknown, token)
    }
}

Fold(a: &Arena, name: str): OutOfMemory!str from a {
    lower := try name.ToLower(a)
    return try lower.Replace(a, "_", "")
}

ValidSpelling(name: str, item: bool): bool {
    first := name.Byte(0)
    if item {
        if first < b'A' || first > b'Z' { return false }
        for b in name.AsBytes() {
            if !ascii.IsAlpha(b) && !ascii.IsDigit(b) { return false }
        }
    } else {
        if first < b'a' || first > b'z' { return false }
        for b in name.AsBytes() {
            if (b < b'a' || b > b'z') && !ascii.IsDigit(b) && b != b'_' { return false }
        }
    }
    return true
}

BuiltinName(name: str, key: str): str {
    var folded := ""
    for reserved in ReservedNames {
        if name == reserved { return reserved }
        if ascii.EqualFold(key.AsBytes(), reserved.AsBytes()) { folded = reserved }
    }
    for prelude in PreludeNames {
        if name == prelude { return prelude }
        if ascii.EqualFold(key.AsBytes(), prelude.AsBytes()) { folded = prelude }
    }
    return folded
}

test "each function resolves its own parameters and locals" (sys: &System) {
    tokens := try lex.Scan(
        sys.arena,
        "First(n: int): int {\n    x := n\n    return x\n}\nSecond(n: int): int { return n }\n",
    )
    functions := try parse.File(sys.arena, tokens[..])
    bindings := try File(sys.arena, tokens[..], functions[..])
    Assert(bindings.targets.Len() == 3)
    first := &functions[0]
    second := &functions[1]
    if first.body[0] is .Bind(name, value, mutable: _),
        first.body[1] is .Return(keyword: _, value: some(first_use)),
        second.body[0] is .Return(keyword: _, value: some(second_use)) {
        first_init := value.Token()
        first_ret := first_use.Token()
        second_ret := second_use.Token()
        missing := -1
        Assert(*(bindings.targets.Get(&first_init) else { &missing }) == first.parameters[0].name)
        Assert(*(bindings.targets.Get(&first_ret) else { &missing }) == name)
        Assert(*(bindings.targets.Get(&second_ret) else { &missing }) == second.parameters[0].name)
        Assert(bindings.used.Has(&name))
    } else {
        Assert(false)
    }
}

test "local declarations follow their initializers and cannot shadow parameters" (sys: &System) {
    forward := try lex.Scan(sys.arena, "F(): int {\n    x := x\n    return x\n}\n")
    forward_tree := try parse.File(sys.arena, forward[..])
    Assert(File(
        sys.arena,
        forward[..],
        forward_tree[..],
    ) is err(Rejected(code: .Unknown, token: _)))

    duplicate := try lex.Scan(
        sys.arena,
        "F(next_id: int): int {\n    nextid := next_id\n    return nextid\n}\n",
    )
    duplicate_tree := try parse.File(sys.arena, duplicate[..])
    Assert(File(
        sys.arena,
        duplicate[..],
        duplicate_tree[..],
    ) is err(Rejected(code: .Duplicate, token: _)))
}

test "unbound names, misspellings, and prelude references have distinct diagnostics" (sys: &System) {
    sources := [
        "F(): int { return Unknown }",
        "F(): int { return aBc }",
        "F(): int { return _abc }",
        "F(): int { return ok }",
        "F(): int { return err }",
        "F(): int { return self }",
    ]
    for source in sources {
        tokens := try lex.Scan(sys.arena, source)
        tree := try parse.File(sys.arena, tokens[..])
        Assert(File(sys.arena, tokens[..], tree[..]) is err(Rejected(code: .Unknown, token: _)))
    }

    misspelled := [
        "F(n_il: int): int { return nil }",
        "F(n_ull: int): int { return null }",
        "F(): bool { return TRUE }",
        "F(): bool { return FALSE }",
    ]
    for source in misspelled {
        tokens := try lex.Scan(sys.arena, source)
        tree := try parse.File(sys.arena, tokens[..])
        Assert(File(sys.arena, tokens[..], tree[..]) is err(Rejected(code: .Spelling, token: _)))
    }

    prelude := try lex.Scan(sys.arena, "F(arena: int): int { return Arena }")
    prelude_tree := try parse.File(sys.arena, prelude[..])
    Assert(File(
        sys.arena,
        prelude[..],
        prelude_tree[..],
    ) is err(Rejected(code: .Unsupported, token: _)))
}
