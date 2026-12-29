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

export TypeTable.Label(&self, id: int): str {
    return match self.types[id] {
        .Prim(kind) {
            match kind {
                .Void { "void" }
                .Bool { "bool" }
                .Int { "int" }
                .I32 { "i32" }
                .I64 { "i64" }
                .U8 { "u8" }
                _ { "prim" }
            }
        }
        .Ref(mutable, elem: _) { if mutable { "mut" } else { "&" } }
        .Slice(mutable, elem: _) { if mutable { "mut []" } else { "[]" } }
        .Array(elem: _, len: _) { "[N]" }
        .Optional(elem: _) { "?" }
        .Result(err: _, ok: _) { "!" }
        .Func(params_start: _, params_len: _, result: _) { "fn" }
        .Error { "<error>" }
    }
}

export view struct TypedFile {
    export types: TypeTable
    export func_results: List[int]
    export sym_types: List[int]
    export expr_types: List[int]
}

struct FlowSummary {
    exits_normally: bool
    can_break: bool
}

error Stop

/// Checks signatures, scalar expressions, control flow, and definite return into TypedFile.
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
        Body(mut out, file.text, tokens, ast, res, fi, diags) else e {
            match e {
                Stop { return out }
                OutOfMemory { fail OutOfMemory }
            }
        }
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
            "function signature or body outside the G9a slice",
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
                "function signature or body outside the G9a slice",
                tokens[token].span,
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
                "function signature or body outside the G9a slice",
                tokens[param.type_tok].span,
            )
            fail Stop
        }
        if ty == TyVoid {
            try diags.Push(
                .Types,
                "unsupported",
                "function signature or body outside the G9a slice",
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

export IsIntegerType(ty: int): bool {
    return ty == TyInt || ty == TyI32 || ty == TyI64 || ty == TyU8
}

export IsSignedType(ty: int): bool {
    return ty == TyInt || ty == TyI32 || ty == TyI64
}

Body(
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    fi: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    f := &ast.functions[fi]
    result := out.func_results[fi]
    flow := try CheckStmts(out, source, tokens, ast, res, result, f.stmts_start, f.stmts_len, diags)
    if result != TyVoid && flow.exits_normally {
        try diags.Push(
            .Types,
            "E0805",
            "the body can reach its end without returning a value",
            tokens[f.close_brace_tok].span,
        )
    }
}

CheckStmts(
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    result: int,
    start: int,
    len: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!FlowSummary {
    var exits_normally := true
    var can_break := false
    for si in ast.StmtSlice(start, len) {
        step := try CheckStmt(out, source, tokens, ast, res, result, si, diags)
        if step.can_break { can_break = true }
        if exits_normally && !step.exits_normally { exits_normally = false }
    }
    return FlowSummary(exits_normally, can_break)
}

CheckStmt(
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    result: int,
    si: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!FlowSummary {
    match ast.stmts[si] {
        .Bind(name_tok, type_tok, init, mutable: _, span: _) {
            var decl_ty := TyError
            if tt := type_tok {
                decl_ty = ReadType(lex.Text(source, tokens[tt])) else {
                    try diags.Push(
                        .Types,
                        "unsupported",
                        "function signature or body outside the G9a slice",
                        tokens[tt].span,
                    )
                    fail Stop
                }
                if decl_ty == TyVoid {
                    try diags.Push(
                        .Types,
                        "unsupported",
                        "function signature or body outside the G9a slice",
                        tokens[tt].span,
                    )
                    fail Stop
                }
                if eid := init {
                    init_ty := try ExprType(out, ast, res, eid, some(decl_ty), diags)
                    if init_ty != TyError && init_ty != decl_ty {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "initializer type does not match binding type",
                            ast.ExprSpan(eid),
                        )
                    }
                }
            } else if eid := init {
                decl_ty = try ExprType(out, ast, res, eid, none, diags)
            }
            sym := res.stmt_syms[si]
            if sym >= 0 {
                out.sym_types[sym] = decl_ty
                if !res.sym_used[sym] {
                    try diags.Push(.Types, "E0208", "unused local", tokens[name_tok].span)
                }
            }
            return FlowSummary(exits_normally: true, can_break: false)
        }
        .Assign(target_tok: _, op, value, span) {
            target_sym := res.stmt_syms[si]
            target_ty := if target_sym >= 0 { out.sym_types[target_sym] } else { TyError }
            is_shift := op == .Shl || op == .Shr
            expected: ?int = if is_shift || target_ty == TyError { none } else { some(target_ty) }
            val_ty := try ExprType(out, ast, res, value, expected, diags)
            if target_ty != TyError && val_ty != TyError {
                if is_shift {
                    if !IsIntegerType(target_ty) || !IsIntegerType(val_ty) {
                        try diags.Push(
                            .Types,
                            "E0308",
                            "operator is not defined on this type",
                            span,
                        )
                    }
                } else if op != .Set && !IsIntegerType(target_ty) {
                    try diags.Push(.Types, "E0308", "operator is not defined on this type", span)
                } else if val_ty != target_ty {
                    try diags.Push(
                        .Types,
                        "E0301",
                        "assigned value type does not match target",
                        ast.ExprSpan(value),
                    )
                }
            }
            return FlowSummary(exits_normally: true, can_break: false)
        }
        .Discard(value, span: _) {
            _ = try ExprType(out, ast, res, value, none, diags)
            return FlowSummary(exits_normally: true, can_break: false)
        }
        .ExprStmt(expr, span) {
            ty := try ExprType(out, ast, res, expr, none, diags)
            if ty != TyVoid && ty != TyError {
                try diags.Push(.Types, "E0209", "the value of this expression is dropped", span)
            }
            return FlowSummary(exits_normally: true, can_break: false)
        }
        .If(cond, then_start, then_len, else_start, else_len, span: _) {
            cond_ty := try ExprType(out, ast, res, cond, some(TyBool), diags)
            if cond_ty != TyError && cond_ty != TyBool {
                try diags.Push(
                    .Types,
                    "E0301",
                    "condition must have type bool",
                    ast.ExprSpan(cond),
                )
            }
            then_flow := try CheckStmts(
                out,
                source,
                tokens,
                ast,
                res,
                result,
                then_start,
                then_len,
                diags,
            )
            if else_len == 0 {
                return FlowSummary(exits_normally: true, can_break: then_flow.can_break)
            }
            else_flow := try CheckStmts(
                out,
                source,
                tokens,
                ast,
                res,
                result,
                else_start,
                else_len,
                diags,
            )
            return FlowSummary(
                exits_normally: then_flow.exits_normally || else_flow.exits_normally,
                can_break: then_flow.can_break || else_flow.can_break,
            )
        }
        .Loop(cond, body_start, body_len, span: _) {
            if cid := cond {
                cond_ty := try ExprType(out, ast, res, cid, some(TyBool), diags)
                if cond_ty != TyError && cond_ty != TyBool {
                    try diags.Push(
                        .Types,
                        "E0301",
                        "condition must have type bool",
                        ast.ExprSpan(cid),
                    )
                }
            }
            body_flow := try CheckStmts(
                out,
                source,
                tokens,
                ast,
                res,
                result,
                body_start,
                body_len,
                diags,
            )
            exits := cond.IsSome() || body_flow.can_break
            return FlowSummary(exits_normally: exits, can_break: false)
        }
        .Block(stmts_start, stmts_len, span: _) {
            return try CheckStmts(
                out,
                source,
                tokens,
                ast,
                res,
                result,
                stmts_start,
                stmts_len,
                diags,
            )
        }
        .Break(keyword_tok: _, span: _) {
            return FlowSummary(exits_normally: false, can_break: true)
        }
        .Continue(keyword_tok: _, span: _) {
            return FlowSummary(exits_normally: false, can_break: false)
        }
        .Return(keyword_tok, value, span: _) {
            if expr_id := value {
                if result == TyVoid {
                    ty := try ExprType(out, ast, res, expr_id, none, diags)
                    if ty != TyError {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "the function returns no value",
                            ast.ExprSpan(expr_id),
                        )
                    }
                } else {
                    ty := try ExprType(out, ast, res, expr_id, some(result), diags)
                    if ty != TyError && ty != result {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "return value type does not match the function result",
                            ast.ExprSpan(expr_id),
                        )
                    }
                }
            } else if result != TyVoid {
                try diags.Push(
                    .Types,
                    "E0301",
                    "return needs a value",
                    tokens[keyword_tok].span,
                )
            }
            return FlowSummary(exits_normally: false, can_break: false)
        }
    }
}

ExprType(
    out: mut TypedFile,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    expr_id: int,
    expected: ?int,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    ty := match ast.exprs[expr_id] {
        .Boolean(tok: _, value: _, span: _) { TyBool }
        .Name(tok: _, span: _) {
            target := res.expr_targets[expr_id]
            if target >= 0 { out.sym_types[target] } else { TyError }
        }
        .Integer(tok: _, value: integer, span) {
            try CheckIntLiteral(integer, false, expected, span, diags)
        }
        .Group(inner, span: _) {
            try ExprType(out, ast, res, inner, expected, diags)
        }
        .Unary(op, op_tok: _, operand, span) {
            try CheckUnary(out, ast, res, op, operand, expected, span, diags)
        }
        .Binary(op, op_tok: _, lhs, rhs, span) {
            try CheckBinary(out, ast, res, op, lhs, rhs, expected, span, diags)
        }
        .Call(callee, args_start, args_len, span) {
            try CheckCall(out, ast, res, callee, args_start, args_len, span, diags)
        }
    }
    out.expr_types[expr_id] = ty
    return ty
}

CheckIntLiteral(
    magnitude: u64,
    negative: bool,
    expected: ?int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    kind := if exp := expected, IsIntegerType(exp) { exp } else { TyInt }
    if negative {
        if magnitude == 0 { return kind }
        if kind == TyU8 {
            try diags.Push(
                .Types,
                "E0303",
                "negative integer literal is out of range for unsigned type",
                span,
            )
            return TyError
        }
        limit: u64 = match kind {
            TyI32 { 0x8000_0000 }
            _ { 0x8000_0000_0000_0000 }
        }
        if magnitude > limit {
            try diags.Push(
                .Types,
                "E0303",
                "integer literal is out of range for its type",
                span,
            )
            return TyError
        }
        return kind
    }
    limit: u64 = match kind {
        TyU8 { 0xff }
        TyI32 { 0x7fff_ffff }
        _ { 0x7fff_ffff_ffff_ffff }
    }
    if magnitude > limit {
        try diags.Push(
            .Types,
            "E0303",
            "integer literal is out of range for its type",
            span,
        )
        return TyError
    }
    return kind
}

CheckUnary(
    out: mut TypedFile,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    op: parse.UnaryOp,
    operand: int,
    expected: ?int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    match op {
        .Neg {
            if ast.exprs[operand] is .Integer(tok: _, value: magnitude, span: lit_span) {
                lit_ty := try CheckIntLiteral(magnitude, true, expected, lit_span, diags)
                out.expr_types[operand] = lit_ty
                return lit_ty
            }
            inner := try ExprType(out, ast, res, operand, expected, diags)
            if inner == TyError { return TyError }
            if !IsSignedType(inner) {
                try diags.Push(.Types, "E0308", "operator - is not defined on this type", span)
                return TyError
            }
            return inner
        }
        .Not {
            inner := try ExprType(out, ast, res, operand, some(TyBool), diags)
            if inner == TyError { return TyError }
            if inner != TyBool {
                try diags.Push(.Types, "E0308", "operator ! is not defined on this type", span)
                return TyError
            }
            return TyBool
        }
        .BitNot {
            inner := try ExprType(out, ast, res, operand, expected, diags)
            if inner == TyError { return TyError }
            if !IsIntegerType(inner) {
                try diags.Push(.Types, "E0308", "operator ~ is not defined on this type", span)
                return TyError
            }
            return inner
        }
    }
}

IsUntypedInt(ast: &parse.Ast, expr_id: int): bool {
    return match ast.exprs[expr_id] {
        .Integer(tok: _, value: _, span: _) { true }
        .Group(inner, span: _) { IsUntypedInt(ast, inner) }
        .Unary(op: .Neg, op_tok: _, operand, span: _) { IsUntypedInt(ast, operand) }
        _ { false }
    }
}

CheckBinary(
    out: mut TypedFile,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    op: parse.BinaryOp,
    lhs: int,
    rhs: int,
    expected: ?int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    if op == .And || op == .Or {
        lt := try ExprType(out, ast, res, lhs, some(TyBool), diags)
        rt := try ExprType(out, ast, res, rhs, some(TyBool), diags)
        if (lt != TyError && lt != TyBool) || (rt != TyError && rt != TyBool) {
            try diags.Push(.Types, "E0308", "operator is not defined on this type", span)
            return TyError
        }
        if lt == TyError || rt == TyError { return TyError }
        return TyBool
    }

    if op == .Shl || op == .Shr {
        lt := try ExprType(out, ast, res, lhs, expected, diags)
        rt := try ExprType(out, ast, res, rhs, none, diags)
        if lt == TyError || rt == TyError { return TyError }
        if !IsIntegerType(lt) || !IsIntegerType(rt) {
            try diags.Push(.Types, "E0308", "operator is not defined on this type", span)
            return TyError
        }
        return lt
    }

    is_eq := op == .Eq || op == .Ne
    is_cmp := is_eq || op == .Lt || op == .Le || op == .Gt || op == .Ge
    want: ?int = if is_cmp { none } else { expected }
    xu := IsUntypedInt(ast, lhs)
    yu := IsUntypedInt(ast, rhs)
    var lt := TyError
    var rt := TyError
    if xu && !yu {
        rt = try ExprType(out, ast, res, rhs, want, diags)
        l_want: ?int = if rt == TyError { none } else { some(rt) }
        lt = try ExprType(out, ast, res, lhs, l_want, diags)
    } else if xu && yu && want.IsNone() {
        lt = try ExprType(out, ast, res, lhs, some(TyInt), diags)
        r_want: ?int = if lt == TyError { none } else { some(lt) }
        rt = try ExprType(out, ast, res, rhs, r_want, diags)
    } else {
        lt = try ExprType(out, ast, res, lhs, want, diags)
        r_want: ?int = if lt == TyError { none } else { some(lt) }
        rt = try ExprType(out, ast, res, rhs, r_want, diags)
    }
    if lt == TyError || rt == TyError { return TyError }

    if lt != rt {
        try diags.Push(
            .Types,
            "E0301",
            "binary operands must have the same type",
            ast.ExprSpan(rhs),
        )
        return TyError
    }
    if is_eq {
        if lt != TyBool && !IsIntegerType(lt) {
            try diags.Push(.Types, "E0308", "operator is not defined on this type", span)
            return TyError
        }
        return TyBool
    }
    if !IsIntegerType(lt) {
        try diags.Push(.Types, "E0308", "operator is not defined on this type", span)
        return TyError
    }
    if is_cmp { return TyBool }
    return lt
}

CheckCall(
    out: mut TypedFile,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    callee: int,
    args_start: int,
    args_len: int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    callee_ty := try ExprType(out, ast, res, callee, none, diags)
    if callee_ty == TyError {
        for arg_id in ast.ExprSlice(args_start, args_len) {
            _ = try ExprType(out, ast, res, arg_id, none, diags)
        }
        return TyError
    }
    match out.types.Get(callee_ty) {
        .Func(params_start, params_len, result) {
            if args_len != params_len {
                try diags.Push(.Types, "E0304", "wrong number of arguments", span)
                for k in 0..args_len {
                    arg_id := ast.expr_lists[args_start + k]
                    if k < params_len {
                        param_ty := out.types.fn_params[params_start + k]
                        arg_ty := try ExprType(out, ast, res, arg_id, some(param_ty), diags)
                        if arg_ty != TyError && arg_ty != param_ty {
                            try diags.Push(
                                .Types,
                                "E0301",
                                "argument type does not match parameter type",
                                ast.ExprSpan(arg_id),
                            )
                        }
                    } else {
                        _ = try ExprType(out, ast, res, arg_id, none, diags)
                    }
                }
                return TyError
            }
            for k in 0..args_len {
                arg_id := ast.expr_lists[args_start + k]
                param_ty := out.types.fn_params[params_start + k]
                arg_ty := try ExprType(out, ast, res, arg_id, some(param_ty), diags)
                if arg_ty != TyError && arg_ty != param_ty {
                    try diags.Push(
                        .Types,
                        "E0301",
                        "argument type does not match parameter type",
                        ast.ExprSpan(arg_id),
                    )
                }
            }
            return result
        }
        _ {
            try diags.Push(.Types, "E0301", "value is not a function", ast.ExprSpan(callee))
            return TyError
        }
    }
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
    f0_s0 := ast.StmtSlice(f0.stmts_start, f0.stmts_len)[0]
    f1_s0 := ast.StmtSlice(f1.stmts_start, f1.stmts_len)[0]
    if ast.stmts[f0_s0] is .Bind(name_tok: _, type_tok: _, init: some(init), mutable: _, span: _),
        ast.stmts[f1_s0] is .Return(keyword_tok: _, value: some(byte_expr), span: _) {
        local_sym := res.stmt_syms[f0_s0]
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

test "definite return E0805, operators, calls, and negative ranges match stage 0" (sys: &System) {
    fall_file := try load.SourceFile.New(
        sys.arena,
        0,
        "fall.mk",
        "Sign(n: int): int {\n    if n < 0 { return -1 }\n}\n",
    )
    fall_toks := try lex.ScanFile(sys.arena, &fall_file)
    var fall_diags := diag.DiagList.New(sys.arena)
    fall_ast := try parse.File(sys.arena, &fall_file, fall_toks[..], mut fall_diags)
    fall_res := try resolve.File(sys.arena, &fall_file, fall_toks[..], &fall_ast, mut fall_diags)
    _ = try File(sys.arena, &fall_file, fall_toks[..], &fall_ast, &fall_res, mut fall_diags)
    Assert(fall_diags.Len() == 1 && fall_diags.Items()[0].code == "E0805")
    Assert(fall_file.Slice(fall_diags.Items()[0].span) == "}")

    miss_file := try load.SourceFile.New(sys.arena, 0, "miss.mk", "F(): int { x := missing }")
    miss_toks := try lex.ScanFile(sys.arena, &miss_file)
    var miss_diags := diag.DiagList.New(sys.arena)
    miss_ast := try parse.File(sys.arena, &miss_file, miss_toks[..], mut miss_diags)
    _ = try resolve.File(sys.arena, &miss_file, miss_toks[..], &miss_ast, mut miss_diags)
    Assert(miss_diags.Len() == 1 && miss_diags.Items()[0].code == "E0201")
    Assert(miss_diags.EarliestPhase() is some(.Names))

    cases := [
        (src: "Five(): int { return 5 }\nDrop() { Five() }\n", code: "E0209"),
        (src: "Add(a: int, b: int): int { return a + b }\nThree(): int { return Add(1) }\n", code: "E0304"),
        (src: "Both(a: bool, b: bool): bool { return a + b }\n", code: "E0308"),
        (src: "F(a: int): bool { return !a }\n", code: "E0308"),
        (src: "F(a: bool): bool { return -a }\n", code: "E0308"),
        (src: "F(a: int): bool { return a && true }\n", code: "E0308"),
        (src: "F(a: u8, b: bool): u8 { return a << b }\n", code: "E0308"),
        (src: "F(): u8 { return -1 }\n", code: "E0303"),
        (src: "F(x: int): int { return x(1) }\n", code: "E0301"),
    ]
    for c in cases {
        f := try load.SourceFile.New(sys.arena, 0, "c.mk", c.src)
        t := try lex.ScanFile(sys.arena, &f)
        var d := diag.DiagList.New(sys.arena)
        a := try parse.File(sys.arena, &f, t[..], mut d)
        r := try resolve.File(sys.arena, &f, t[..], &a, mut d)
        _ = try File(sys.arena, &f, t[..], &a, &r, mut d)
        Assert(d.Len() == 1 && d.Items()[0].code == c.code)
    }

    for ok_src in [
        "F(): u8 { return -0 }\n",
        "F(x: u8, s: i32): u8 { return x << s }\n",
        "F(s: i32): u8 {\n    var x: u8 = 1\n    x <<= s\n    return x\n}\n",
        "F(x: u8): u8 {\n    y := 1 + x\n    return y\n}\n",
        "F(x: i32): i32 {\n    y := -1 + x\n    return y\n}\n",
        "F(x: u8): bool { return 2 == (x + 1) }\n",
        "F(x: u8): bool { return 1 == (2 + x) }\n",
        "G(): i32 { return 1 }\nF(): i32 {\n    y := 2 + G()\n    return y\n}\n",
    ] {
        f := try load.SourceFile.New(sys.arena, 0, "ok.mk", ok_src)
        t := try lex.ScanFile(sys.arena, &f)
        var d := diag.DiagList.New(sys.arena)
        a := try parse.File(sys.arena, &f, t[..], mut d)
        r := try resolve.File(sys.arena, &f, t[..], &a, mut d)
        _ = try File(sys.arena, &f, t[..], &a, &r, mut d)
        Assert(!d.HasErrors())
    }

    for extra in [
        (src: "F(x: u8): bool { return (1 + 2) == x }\n", code: "E0301"),
        (src: "F(): u8 { return -(1) }\n", code: "E0308"),
        (src: "F(): i64 { return -(9_223_372_036_854_775_808) }\n", code: "E0303"),
        (src: "F(c: bool): int {\n    for {\n        if c { return 1 } else { return 2 }\n        break\n    }\n}\n", code: "E0805"),
    ] {
        f := try load.SourceFile.New(sys.arena, 0, "ex.mk", extra.src)
        t := try lex.ScanFile(sys.arena, &f)
        var d := diag.DiagList.New(sys.arena)
        a := try parse.File(sys.arena, &f, t[..], mut d)
        r := try resolve.File(sys.arena, &f, t[..], &a, mut d)
        _ = try File(sys.arena, &f, t[..], &a, &r, mut d)
        Assert(d.Len() == 1 && d.Items()[0].code == extra.code)
    }

    var tt := try TypeTable.New(sys.arena)
    ref_int := try tt.Add(.Ref(mutable: false, elem: TyInt))
    params := [ref_int, TyU8]
    fn_ty := try tt.AddFunc(params[..], TyBool)
    Assert(tt.Get(ref_int) is .Ref(mutable: false, elem: TyInt))
    Assert(tt.Get(fn_ty) is .Func(params_start: 0, params_len: 2, result: TyBool))
    Assert(tt.fn_params[0] == ref_int && tt.fn_params[1] == TyU8)
}
