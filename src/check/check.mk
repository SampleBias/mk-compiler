import src.diag
import src.lex
import src.load
import src.parse
import src.resolve

export enum Primitive {
    Void
    Bool
    Int
    Uint
    I8
    I16
    I32
    I64
    U8
    U16
    U32
    U64
    F32
    F64
    Char
    Str
    Never
}

export enum Type {
    Prim(kind: Primitive)
    Ref(mutable: bool, elem: int)
    Slice(mutable: bool, elem: int)
    Array(elem: int, len: int)
    Optional(elem: int)
    Result(err: int, ok: int)
    Func(params_start: int, params_len: int, result: int)
    Error
}

export const TyVoid = 0
export const TyBool = 1
export const TyInt = 2
export const TyI32 = 3
export const TyI64 = 4
export const TyU8 = 5
export const TyError = 6

export view struct TypeTable {
    export types: List[Type]
    export fn_params: List[int]
}

export TypeTable.New(a: &Arena): OutOfMemory!TypeTable from a {
    var types := List[Type].New(a)
    try {
        types.Push(.Prim(kind: .Void))
        types.Push(.Prim(kind: .Bool))
        types.Push(.Prim(kind: .Int))
        types.Push(.Prim(kind: .I32))
        types.Push(.Prim(kind: .I64))
        types.Push(.Prim(kind: .U8))
        types.Push(.Error)
    }
    return TypeTable(types, fn_params: List[int].New(a))
}

export TypeTable.Get(&self, id: int): Type {
    return self.types[id]
}

export TypeTable.Add(mut self, ty: Type): OutOfMemory!int {
    id := self.types.Len()
    try self.types.Push(ty)
    return id
}

export TypeTable.AddFunc(mut self, params: []int, result: int): OutOfMemory!int {
    start := self.fn_params.Len()
    try self.fn_params.Extend(params)
    return try self.Add(.Func(params_start: start, params_len: params.Len(), result))
}

export view struct TypedFile {
    export types: TypeTable
    export func_results: List[int]
    export sym_types: List[int]
    export expr_types: List[int]
}

error Stop

/// Checks signatures and bodies using an already-resolved symbol table, recording errors in diags.
export File(
    a: &Arena,
    file: &load.SourceFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    diags: mut diag.DiagList,
): OutOfMemory!TypedFile from a {
    var func_results := List[int].New(a)
    try func_results.Resize(ast.functions.Len(), TyError)
    var sym_types := List[int].New(a)
    try sym_types.Resize(res.symbols.Len(), TyError)
    var expr_types := List[int].New(a)
    try expr_types.Resize(ast.exprs.Len(), TyError)

    var out := TypedFile(
        types: try TypeTable.New(a),
        func_results,
        sym_types,
        expr_types,
    )

    for fi in 0..ast.functions.Len() {
        Signature(a, mut out, file.text, tokens, ast, res, fi, diags) else e {
            match e {
                Stop { return out }
                OutOfMemory { fail OutOfMemory }
            }
        }
    }
    for fi in 0..ast.functions.Len() {
        try Body(mut out, tokens, ast, res, fi, diags)
    }
    return out
}

Signature(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    fi: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    f := &ast.functions[fi]
    if lex.Text(source, tokens[f.name_tok]) == "Main" {
        try diags.Push(
            .Types,
            "unsupported",
            "function signature or body outside the G8 slice",
            tokens[f.name_tok].span,
        )
        fail Stop
    }
    var result := TyVoid
    if token := f.result_tok {
        result = ReadType(lex.Text(source, tokens[token])) else {
            try diags.Push(
                .Types,
                "unsupported",
                "function signature or body outside the G8 slice",
                tokens[token].span,
            )
            fail Stop
        }
    }
    if result != TyVoid {
        var has_return := false
        for stmt in ast.FuncStmts(f) {
            if stmt is .Return(keyword_tok: _, value: _, span: _) {
                has_return = true
                break
            }
        }
        if !has_return {
            try diags.Push(
                .Types,
                "unsupported",
                "function signature or body outside the G8 slice",
                tokens[f.name_tok].span,
            )
            fail Stop
        }
    }
    var param_types := List[int].New(a)
    for pi in f.params_start..f.params_start + f.params_len {
        param := &ast.params[pi]
        ty := ReadType(lex.Text(source, tokens[param.type_tok])) else {
            try diags.Push(
                .Types,
                "unsupported",
                "function signature or body outside the G8 slice",
                tokens[param.type_tok].span,
            )
            fail Stop
        }
        if ty == TyVoid {
            try diags.Push(
                .Types,
                "unsupported",
                "function signature or body outside the G8 slice",
                tokens[param.type_tok].span,
            )
            fail Stop
        }
        try param_types.Push(ty)
        sym := res.param_syms[pi]
        if sym >= 0 {
            out.sym_types[sym] = ty
        }
    }
    out.func_results[fi] = result
    fn_ty := try out.types.AddFunc(param_types[..], result)
    fn_sym := res.func_syms[fi]
    if fn_sym >= 0 {
        out.sym_types[fn_sym] = fn_ty
    }
}

ReadType(name: str): ?int {
    return match name {
        "void" { some(TyVoid) }
        "bool" { some(TyBool) }
        "int" { some(TyInt) }
        "i32" { some(TyI32) }
        "i64" { some(TyI64) }
        "u8" { some(TyU8) }
        _ { none }
    }
}

Body(
    out: mut TypedFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    fi: int,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    f := &ast.functions[fi]
    result := out.func_results[fi]
    for si in f.stmts_start..f.stmts_start + f.stmts_len {
        match ast.stmts[si] {
            .Bind(name_tok, init, mutable: _, span: _) {
                ty := try ExprType(out, ast, res, init, TyInt, diags)
                sym := res.stmt_syms[si]
                if sym >= 0 {
                    out.sym_types[sym] = ty
                    if !res.sym_used[sym] {
                        try diags.Push(.Types, "E0208", "unused local", tokens[name_tok].span)
                    }
                }
            }
            .Return(keyword_tok, value, span: _) {
                if expr_id := value {
                    if result == TyVoid {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "the function returns no value",
                            ast.ExprSpan(expr_id),
                        )
                        continue
                    }
                    ty := try ExprType(out, ast, res, expr_id, result, diags)
                    if ty != TyError && ty != result {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "return value type does not match the function result",
                            ast.ExprSpan(expr_id),
                        )
                    }
                } else if result != TyVoid {
                    try diags.Push(
                        .Types,
                        "E0301",
                        "return needs a value",
                        tokens[keyword_tok].span,
                    )
                }
            }
        }
    }
}

ExprType(
    out: mut TypedFile,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    expr_id: int,
    expected: int,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    ty := match ast.exprs[expr_id] {
        .Boolean(tok: _, value: _, span: _) { TyBool }
        .Name(tok: _, span: _) {
            target := res.expr_targets[expr_id]
            if target >= 0 { out.sym_types[target] } else { TyError }
        }
        .Integer(tok: _, value: integer, span) {
            kind := if expected == TyBool || expected == TyError { TyInt } else { expected }
            limit: u64 = match kind {
                TyU8 { 0xff }
                TyI32 { 0x7fff_ffff }
                _ { 0x7fff_ffff_ffff_ffff }
            }
            if integer > limit {
                try diags.Push(
                    .Types,
                    "E0303",
                    "integer literal is out of range for its type",
                    span,
                )
                TyError
            } else {
                kind
            }
        }
    }
    out.expr_types[expr_id] = ty
    return ty
}

test "the checker records inferred, contextual, and function signature types" (sys: &System) {
    source := "Default(a: i32): int {\n    n := 7\n    return n\n}\nByte(): u8 { return 0x_ff }\n"
    file := try load.SourceFile.New(sys.arena, 0, "t.mk", source)
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)
    ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
    res := try resolve.File(sys.arena, &file, tokens[..], &ast, mut diags)
    typed := try File(sys.arena, &file, tokens[..], &ast, &res, mut diags)
    Assert(!diags.HasErrors())

    f0 := &ast.functions[0]
    f1 := &ast.functions[1]
    f0_ty := typed.types.Get(typed.sym_types[res.func_syms[0]])
    f1_ty := typed.types.Get(typed.sym_types[res.func_syms[1]])
    Assert(f0_ty is .Func(params_start: 0, params_len: 1, result: TyInt))
    Assert(typed.types.fn_params[0] == TyI32)
    Assert(f1_ty is .Func(params_start: 1, params_len: 0, result: TyU8))
    if ast.stmts[f0.stmts_start] is .Bind(name_tok: _, init, mutable: _, span: _),
        ast.stmts[f1.stmts_start] is .Return(keyword_tok: _, value: some(byte_expr), span: _) {
        local_sym := res.stmt_syms[f0.stmts_start]
        Assert(typed.sym_types[local_sym] == TyInt)
        Assert(typed.expr_types[init] == TyInt)
        Assert(typed.expr_types[byte_expr] == TyU8)
        Assert(typed.types.Get(TyU8) is .Prim(kind: .U8))
    } else {
        Assert(false)
    }
}

test "typed locals stay typed, out-of-slice signatures are unsupported, and multiple unused locals report" (sys: &System) {
    mm_file := try load.SourceFile.New(
        sys.arena,
        0,
        "mm.mk",
        "Byte(): u8 {\n    v := 7\n    return v\n}\n",
    )
    mm_toks := try lex.ScanFile(sys.arena, &mm_file)
    var mm_diags := diag.DiagList.New(sys.arena)
    mm_ast := try parse.File(sys.arena, &mm_file, mm_toks[..], mut mm_diags)
    mm_res := try resolve.File(sys.arena, &mm_file, mm_toks[..], &mm_ast, mut mm_diags)
    _ = try File(sys.arena, &mm_file, mm_toks[..], &mm_ast, &mm_res, mut mm_diags)
    Assert(mm_diags.Len() == 1 && mm_diags.Items()[0].code == "E0301")

    out_file := try load.SourceFile.New(sys.arena, 0, "out.mk", "Wide(n: u64): u64 { return n }\n")
    out_toks := try lex.ScanFile(sys.arena, &out_file)
    var out_diags := diag.DiagList.New(sys.arena)
    out_ast := try parse.File(sys.arena, &out_file, out_toks[..], mut out_diags)
    out_res := try resolve.File(sys.arena, &out_file, out_toks[..], &out_ast, mut out_diags)
    _ = try File(sys.arena, &out_file, out_toks[..], &out_ast, &out_res, mut out_diags)
    Assert(out_diags.Len() == 1 && out_diags.Items()[0].code == "unsupported")

    unused_file := try load.SourceFile.New(
        sys.arena,
        0,
        "unused.mk",
        "F(): int {\n    x := 1\n    y := 2\n    return 0\n}\n",
    )
    unused_toks := try lex.ScanFile(sys.arena, &unused_file)
    var unused_diags := diag.DiagList.New(sys.arena)
    unused_ast := try parse.File(sys.arena, &unused_file, unused_toks[..], mut unused_diags)
    unused_res := try resolve.File(
        sys.arena,
        &unused_file,
        unused_toks[..],
        &unused_ast,
        mut unused_diags,
    )
    _ = try File(
        sys.arena,
        &unused_file,
        unused_toks[..],
        &unused_ast,
        &unused_res,
        mut unused_diags,
    )
    Assert(unused_diags.Len() == 2)
    Assert(unused_diags.Items()[0].code == "E0208" && unused_diags.Items()[1].code == "E0208")
}

test "resolve runs before check on fall-through bodies and TypeTable builds compound types" (sys: &System) {
    fall_file := try load.SourceFile.New(sys.arena, 0, "fall.mk", "F(): int { x := 1 }")
    fall_toks := try lex.ScanFile(sys.arena, &fall_file)
    var fall_diags := diag.DiagList.New(sys.arena)
    fall_ast := try parse.File(sys.arena, &fall_file, fall_toks[..], mut fall_diags)
    fall_res := try resolve.File(sys.arena, &fall_file, fall_toks[..], &fall_ast, mut fall_diags)
    Assert(!fall_diags.HasErrors())
    _ = try File(sys.arena, &fall_file, fall_toks[..], &fall_ast, &fall_res, mut fall_diags)
    Assert(fall_diags.Len() == 1 && fall_diags.Items()[0].code == "unsupported")

    miss_file := try load.SourceFile.New(sys.arena, 0, "miss.mk", "F(): int { x := missing }")
    miss_toks := try lex.ScanFile(sys.arena, &miss_file)
    var miss_diags := diag.DiagList.New(sys.arena)
    miss_ast := try parse.File(sys.arena, &miss_file, miss_toks[..], mut miss_diags)
    _ = try resolve.File(sys.arena, &miss_file, miss_toks[..], &miss_ast, mut miss_diags)
    Assert(miss_diags.Len() == 1 && miss_diags.Items()[0].code == "E0201")
    Assert(miss_diags.EarliestPhase() is some(.Names))

    var tt := try TypeTable.New(sys.arena)
    ref_int := try tt.Add(.Ref(mutable: false, elem: TyInt))
    params := [ref_int, TyU8]
    fn_ty := try tt.AddFunc(params[..], TyBool)
    Assert(tt.Get(ref_int) is .Ref(mutable: false, elem: TyInt))
    Assert(tt.Get(fn_ty) is .Func(params_start: 0, params_len: 2, result: TyBool))
    Assert(tt.fn_params[0] == ref_int && tt.fn_params[1] == TyU8)
}
