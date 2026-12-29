import src.diag
import src.lex
import src.load
import src.parse
import std.ascii

export enum SymbolKind {
    Function
    Struct
    Enum
    Param
    Local
}

export struct Symbol {
    export id: int
    export kind: SymbolKind
    export decl_index: int
    export name_tok: int
    export mutable: bool
    export span: load.Span
}

export view struct Resolution {
    export symbols: List[Symbol]
    export struct_syms: List[int]
    export enum_syms: List[int]
    export func_syms: List[int]
    export param_syms: List[int]
    export stmt_syms: List[int]
    export type_targets: List[int]
    export expr_targets: List[int]
    export pat_field_syms: List[int]
    export arm_enum_syms: List[int]
    export clause_param_idx: List[int]
    export sym_used: List[bool]
}

struct FoldedEntry {
    sym: int
    count: int
}

struct Scope {
    exact: Map[str, int]
    folded: Map[str, FoldedEntry]
    parent: ?int
}

struct Resolver {
    tokens: []lex.Token
    module_exact: Map[str, int]
    module_folded: Map[str, FoldedEntry]
    scopes: List[Scope]
}

error Stop

const ScalarPrimNames = ["void", "bool", "int", "i32", "i64", "u8"]

const ReservedNames = [
    "true", "false", "some", "none", "fields", "Assert", "Panic", "Cast", "Trunc",
    "SizeOf", "AlignOf", "Target", "Plain", "Send", "Share", "Freeze", "Fields",
    "EvalArena", "Zero", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64",
    "int", "uint", "f32", "f64", "bool", "char", "str", "void", "never",
]

// Stage 0 prelude list separates unsupported prelude items from unbound names.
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

/// Resolves structs, enums, functions, types, flow clauses, places, and patterns into symbol IDs.
export File(
    a: &Arena,
    file: &load.SourceFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    diags: mut diag.DiagList,
): OutOfMemory!Resolution from a {
    var struct_syms := List[int].New(a)
    try struct_syms.Resize(ast.structs.Len(), -1)
    var enum_syms := List[int].New(a)
    try enum_syms.Resize(ast.enums.Len(), -1)
    var func_syms := List[int].New(a)
    try func_syms.Resize(ast.functions.Len(), -1)
    var param_syms := List[int].New(a)
    try param_syms.Resize(ast.params.Len(), -1)
    var stmt_syms := List[int].New(a)
    try stmt_syms.Resize(ast.stmts.Len(), -1)
    var type_targets := List[int].New(a)
    try type_targets.Resize(ast.type_exprs.Len(), -1)
    var expr_targets := List[int].New(a)
    try expr_targets.Resize(ast.exprs.Len(), -1)
    var pat_field_syms := List[int].New(a)
    try pat_field_syms.Resize(ast.pat_fields.Len(), -1)
    var arm_enum_syms := List[int].New(a)
    try arm_enum_syms.Resize(ast.match_arms.Len(), -1)
    var clause_param_idx := List[int].New(a)
    try clause_param_idx.Resize(ast.clause_toks.Len(), -1)

    var res := Resolution(
        symbols: List[Symbol].New(a),
        struct_syms,
        enum_syms,
        func_syms,
        param_syms,
        stmt_syms,
        type_targets,
        expr_targets,
        pat_field_syms,
        arm_enum_syms,
        clause_param_idx,
        sym_used: List[bool].New(a),
    )
    var r := Resolver(
        tokens,
        module_exact: Map[str, int].New(a),
        module_folded: Map[str, FoldedEntry].New(a),
        scopes: List[Scope].New(a),
    )
    r.FileLoop(a, file.text, ast, mut res, diags) else e {
        match e {
            Stop {}
            OutOfMemory { fail OutOfMemory }
        }
    }
    return res
}

Resolver.FileLoop(
    mut self,
    a: &Arena,
    source: str,
    ast: &parse.Ast,
    res: mut Resolution,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    for si in 0..ast.structs.Len() {
        sd := &ast.structs[si]
        res.struct_syms[si] = try self.DeclareModule(
            a,
            source,
            res,
            .Struct,
            si,
            sd.name_tok,
            diags,
        )
    }
    for ei in 0..ast.enums.Len() {
        ed := &ast.enums[ei]
        res.enum_syms[ei] = try self.DeclareModule(a, source, res, .Enum, ei, ed.name_tok, diags)
    }
    for fi in 0..ast.functions.Len() {
        f := &ast.functions[fi]
        res.func_syms[fi] = try self.DeclareModule(a, source, res, .Function, fi, f.name_tok, diags)
    }

    for si in 0..ast.structs.Len() {
        sd := &ast.structs[si]
        try self.CheckFieldDecls(a, source, res, ast, sd.fields_start, sd.fields_len, diags)
    }
    for ei in 0..ast.enums.Len() {
        ed := &ast.enums[ei]
        var seen := Map[str, bool].New(a)
        for vi in ed.variants_start..ed.variants_start + ed.variants_len {
            vd := &ast.variants[vi]
            vname := lex.Text(source, self.tokens[vd.name_tok])
            vkey := try Fold(a, vname)
            if seen.Has(&vkey) {
                try diags.Push(
                    .Names,
                    "E0206",
                    "name already declared in this scope",
                    self.tokens[vd.name_tok].span,
                )
            } else {
                try seen.Set(vkey, true)
            }
            if !ValidSpelling(vname, true) {
                try diags.Push(
                    .Names,
                    "E0207",
                    "incorrect spelling or casing for this name",
                    self.tokens[vd.name_tok].span,
                )
            }
            try self.CheckFieldDecls(a, source, res, ast, vd.fields_start, vd.fields_len, diags)
        }
    }

    for fi in 0..ast.functions.Len() {
        f := &ast.functions[fi]
        self.scopes.Clear()
        fn_scope := try self.PushScope(a, none)
        for pi in f.params_start..f.params_start + f.params_len {
            param := &ast.params[pi]
            try self.ResolveType(a, source, res, ast, param.type_id, diags)
            res.param_syms[pi] = try self.DeclareLocal(
                a,
                source,
                res,
                fn_scope,
                .Param,
                pi,
                param.name_tok,
                false,
                diags,
            )
        }
        if rt := f.result_type {
            try self.ResolveType(a, source, res, ast, rt, diags)
        }
        for pi in f.params_start..f.params_start + f.params_len {
            param := &ast.params[pi]
            try self.ResolveClauseParams(
                source,
                res,
                ast,
                f,
                param.into_start,
                param.into_len,
                diags,
            )
        }
        try self.ResolveClauseParams(source, res, ast, f, f.from_start, f.from_len, diags)
        try self.ResolveStmts(a, source, res, fn_scope, ast, f.stmts_start, f.stmts_len, diags)
    }
}

Resolver.CheckFieldDecls(
    &self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    ast: &parse.Ast,
    start: int,
    len: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    var seen := Map[str, bool].New(a)
    for idx in start..start + len {
        fd := &ast.field_decls[idx]
        fname := lex.Text(source, self.tokens[fd.name_tok])
        fkey := try Fold(a, fname)
        if seen.Has(&fkey) {
            try diags.Push(
                .Names,
                "E0206",
                "name already declared in this scope",
                self.tokens[fd.name_tok].span,
            )
        } else {
            try seen.Set(fkey, true)
        }
        if !ValidSpelling(fname, false) {
            try diags.Push(
                .Names,
                "E0207",
                "incorrect spelling or casing for this name",
                self.tokens[fd.name_tok].span,
            )
        }
        try self.ResolveType(a, source, res, ast, fd.type_id, diags)
    }
}

Resolver.ResolveClauseParams(
    &self,
    source: str,
    res: mut Resolution,
    ast: &parse.Ast,
    f: &parse.Function,
    start: int,
    len: int,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    for ci in start..start + len {
        tok := ast.clause_toks[ci]
        name := lex.Text(source, self.tokens[tok])
        var found := -1
        for k in 0..f.params_len {
            p := &ast.params[f.params_start + k]
            if lex.Text(source, self.tokens[p.name_tok]) == name {
                found = k
                break
            }
        }
        if found < 0 {
            try diags.Push(
                .Names,
                "E0201",
                "unknown parameter in flow clause",
                self.tokens[tok].span,
            )
        } else {
            res.clause_param_idx[ci] = found
        }
    }
}

Resolver.ResolveType(
    &self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    ast: &parse.Ast,
    type_id: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    match ast.type_exprs[type_id] {
        .Ref(mutable: _, inner, span: _) {
            try self.ResolveType(a, source, res, ast, inner, diags)
        }
        .Named(tok, span) {
            sym := try self.ResolveTypeName(a, source, res, tok, span, diags)
            res.type_targets[type_id] = sym
        }
    }
}

Resolver.ResolveTypeName(
    &self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    tok: int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    name := lex.Text(source, self.tokens[tok])
    if ScalarPrimNames[..].Has(&name) { return -1 }
    if sym := self.module_exact.Get(&name) {
        res.sym_used[*sym] = true
        return *sym
    }
    if ReservedNames[..].Has(&name) || PreludeNames[..].Has(&name) { return -1 }
    key := try Fold(a, name)
    if d := self.module_folded.Get(&key), d.count == 1 {
        try diags.Push(.Names, "E0207", "incorrect spelling or casing for this name", span)
    } else {
        try diags.Push(.Names, "E0201", "unknown type name", span)
    }
    return -1
}

Resolver.ResolveStmts(
    mut self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    scope_id: int,
    ast: &parse.Ast,
    start: int,
    len: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    for si in ast.StmtSlice(start, len) {
        match ast.stmts[si] {
            .Bind(name_tok, type_id, init, mutable, span: _) {
                if tid := type_id {
                    try self.ResolveType(a, source, res, ast, tid, diags)
                }
                // Check name validity before resolving the initializer, then bind
                // after so `x := x` rejects `x` as unknown rather than self-referential.
                key := try self.CheckLocalDecl(a, source, scope_id, name_tok, diags)
                if init_id := init {
                    try self.BindExpr(a, source, res, scope_id, ast, init_id, false, false, diags)
                }
                sym := try self.BindLocalSymbol(
                    a,
                    source,
                    res,
                    scope_id,
                    .Local,
                    si,
                    name_tok,
                    key,
                    mutable,
                )
                res.stmt_syms[si] = sym
            }
            .Destruct(type_tok, fields_start, fields_len, value, span: _) {
                try self.BindExpr(a, source, res, scope_id, ast, value, false, false, diags)
                tname := lex.Text(source, self.tokens[type_tok])
                res.stmt_syms[si] = try self.ResolveName(
                    a,
                    source,
                    res,
                    scope_id,
                    tname,
                    self.tokens[type_tok].span,
                    true,
                    true,
                    diags,
                )
                for pfi in fields_start..fields_start + fields_len {
                    pf := &ast.pat_fields[pfi]
                    if bt := pf.bind_tok {
                        res.pat_field_syms[pfi] = try self.DeclareLocal(
                            a,
                            source,
                            res,
                            scope_id,
                            .Local,
                            pfi,
                            bt,
                            false,
                            diags,
                        )
                    }
                }
            }
            .Assign(target, op: _, value, span: _) {
                try self.BindExpr(a, source, res, scope_id, ast, value, false, false, diags)
                try self.BindExpr(a, source, res, scope_id, ast, target, false, false, diags)
            }
            .Discard(value, span: _) {
                try self.BindExpr(a, source, res, scope_id, ast, value, false, false, diags)
            }
            .ExprStmt(expr, span: _) {
                try self.BindExpr(a, source, res, scope_id, ast, expr, false, false, diags)
            }
            .If(cond, then_start, then_len, else_start, else_len, span: _) {
                try self.BindExpr(a, source, res, scope_id, ast, cond, false, false, diags)
                then_scope := try self.PushScope(a, some(scope_id))
                try self.ResolveStmts(a, source, res, then_scope, ast, then_start, then_len, diags)
                if else_len > 0 {
                    else_scope := try self.PushScope(a, some(scope_id))
                    try self.ResolveStmts(
                        a,
                        source,
                        res,
                        else_scope,
                        ast,
                        else_start,
                        else_len,
                        diags,
                    )
                }
            }
            .Loop(cond, body_start, body_len, span: _) {
                if cid := cond {
                    try self.BindExpr(a, source, res, scope_id, ast, cid, false, false, diags)
                }
                body_scope := try self.PushScope(a, some(scope_id))
                try self.ResolveStmts(a, source, res, body_scope, ast, body_start, body_len, diags)
            }
            .Match(keyword_tok: _, scrutinee, arms_start, arms_len, span: _) {
                try self.BindExpr(a, source, res, scope_id, ast, scrutinee, false, false, diags)
                for ai in arms_start..arms_start + arms_len {
                    arm := &ast.match_arms[ai]
                    arm_scope := try self.PushScope(a, some(scope_id))
                    if arm.pattern is .Variant(
                        enum_tok,
                        variant_tok: _,
                        has_parens: _,
                        fields_start,
                        fields_len,
                        span: _,
                    ) {
                        if et := enum_tok {
                            name := lex.Text(source, self.tokens[et])
                            if local := self.LookupExact(scope_id, &name) {
                                res.sym_used[local] = true
                                res.arm_enum_syms[ai] = local
                            } else {
                                sym := try self.ResolveTypeName(
                                    a,
                                    source,
                                    res,
                                    et,
                                    self.tokens[et].span,
                                    diags,
                                )
                                res.arm_enum_syms[ai] = sym
                            }
                        }
                        for pfi in fields_start..fields_start + fields_len {
                            pf := &ast.pat_fields[pfi]
                            if bt := pf.bind_tok {
                                res.pat_field_syms[pfi] = try self.DeclareLocal(
                                    a,
                                    source,
                                    res,
                                    arm_scope,
                                    .Local,
                                    pfi,
                                    bt,
                                    false,
                                    diags,
                                )
                            }
                        }
                    }
                    try self.ResolveStmts(
                        a,
                        source,
                        res,
                        arm_scope,
                        ast,
                        arm.body_start,
                        arm.body_len,
                        diags,
                    )
                }
            }
            .Block(stmts_start, stmts_len, span: _) {
                child := try self.PushScope(a, some(scope_id))
                try self.ResolveStmts(a, source, res, child, ast, stmts_start, stmts_len, diags)
            }
            .Break(keyword_tok: _, span: _) {}
            .Continue(keyword_tok: _, span: _) {}
            .Return(keyword_tok: _, value, span: _) {
                if expr_id := value {
                    try self.BindExpr(a, source, res, scope_id, ast, expr_id, false, false, diags)
                }
            }
        }
    }
}

Resolver.PushScope(mut self, a: &Arena, parent: ?int): OutOfMemory!int {
    id := self.scopes.Len()
    try self.scopes.Push(Scope(
        exact: Map[str, int].New(a),
        folded: Map[str, FoldedEntry].New(a),
        parent,
    ))
    return id
}

Resolver.LookupExact(&self, scope_id: int, name: &str): ?int {
    var cur: ?int = some(scope_id)
    for {
        id := cur else break
        if found := self.scopes[id].exact.Get(name) { return some(*found) }
        cur = self.scopes[id].parent
    }
    return none
}

Resolver.LookupFolded(&self, scope_id: int, key: &str): (sym: ?int, count: int) {
    var cur: ?int = some(scope_id)
    var first: ?int = none
    var total := 0
    for {
        id := cur else break
        if found := self.scopes[id].folded.Get(key) {
            if first.IsNone() { first = some(found.sym) }
            total += found.count
        }
        cur = self.scopes[id].parent
    }
    return (sym: first, count: total)
}

Resolver.AddSymbol(
    &self,
    res: mut Resolution,
    kind: SymbolKind,
    decl_index: int,
    name_tok: int,
    mutable: bool,
): OutOfMemory!int {
    id := res.symbols.Len()
    try res.symbols.Push(Symbol(
        id,
        kind,
        decl_index,
        name_tok,
        mutable,
        span: self.tokens[name_tok].span,
    ))
    try res.sym_used.Push(false)
    return id
}

Resolver.DeclareModule(
    mut self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    kind: SymbolKind,
    decl_index: int,
    name_tok: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    name := lex.Text(source, self.tokens[name_tok])
    if ReservedNames[..].Has(&name) {
        try diags.Push(
            .Names,
            "unsupported",
            "name outside the G9b slice",
            self.tokens[name_tok].span,
        )
        fail Stop
    }
    key := try Fold(a, name)
    if self.module_folded.Has(&key) {
        try diags.Push(
            .Names,
            "E0206",
            "name already declared in this scope",
            self.tokens[name_tok].span,
        )
    }
    if !ValidSpelling(name, true) {
        try diags.Push(
            .Names,
            "E0207",
            "incorrect spelling or casing for this name",
            self.tokens[name_tok].span,
        )
    }
    sym := try self.AddSymbol(res, kind, decl_index, name_tok, false)
    if !self.module_exact.Has(&name) {
        // Dup keeps temporary map keys arena-owned so File needs no *file into a clause.
        try self.module_exact.Set(try a.Dup(name), sym)
    }
    if prev := self.module_folded.Get(&key) {
        next := FoldedEntry(sym: prev.sym, count: prev.count + 1)
        try self.module_folded.Set(key, next)
    } else {
        try self.module_folded.Set(key, FoldedEntry(sym, count: 1))
    }
    return sym
}

Resolver.DeclareLocal(
    mut self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    scope_id: int,
    kind: SymbolKind,
    decl_index: int,
    name_tok: int,
    mutable: bool,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    key := try self.CheckLocalDecl(a, source, scope_id, name_tok, diags)
    return try self.BindLocalSymbol(
        a,
        source,
        res,
        scope_id,
        kind,
        decl_index,
        name_tok,
        key,
        mutable,
    )
}

Resolver.CheckLocalDecl(
    &self,
    a: &Arena,
    source: str,
    scope_id: int,
    name_tok: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!str from a {
    name := lex.Text(source, self.tokens[name_tok])
    if ReservedNames[..].Has(&name) {
        try diags.Push(
            .Names,
            "unsupported",
            "name outside the G9b slice",
            self.tokens[name_tok].span,
        )
        fail Stop
    }
    key := try Fold(a, name)
    if self.LookupFolded(scope_id, &key).count > 0 {
        try diags.Push(
            .Names,
            "E0206",
            "name already declared in this scope",
            self.tokens[name_tok].span,
        )
    }
    if !ValidSpelling(name, false) {
        try diags.Push(
            .Names,
            "E0207",
            "incorrect spelling or casing for this name",
            self.tokens[name_tok].span,
        )
    }
    return key
}

// Registers the exact name even after E0206 or E0207 so uses of either the
// original or shadowed spelling resolve without cascading E0201/E0207 errors.
Resolver.BindLocalSymbol(
    mut self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    scope_id: int,
    kind: SymbolKind,
    decl_index: int,
    name_tok: int,
    key: str,
    mutable: bool,
): OutOfMemory!int {
    name := lex.Text(source, self.tokens[name_tok])
    sym := try self.AddSymbol(res, kind, decl_index, name_tok, mutable)
    try self.scopes[scope_id].exact.Set(try a.Dup(name), sym)
    if prev := self.scopes[scope_id].folded.Get(&key) {
        next := FoldedEntry(sym: prev.sym, count: prev.count + 1)
        try self.scopes[scope_id].folded.Set(key, next)
    } else {
        try self.scopes[scope_id].folded.Set(key, FoldedEntry(sym, count: 1))
    }
    return sym
}

Resolver.BindExpr(
    &self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    scope_id: int,
    ast: &parse.Ast,
    expr_id: int,
    as_callee: bool,
    allow_enum: bool,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    match ast.exprs[expr_id] {
        .Name(tok, span) {
            name := lex.Text(source, self.tokens[tok])
            sym := try self.ResolveName(
                a,
                source,
                res,
                scope_id,
                name,
                span,
                as_callee,
                allow_enum,
                diags,
            )
            res.expr_targets[expr_id] = sym
        }
        .Integer(tok: _, value: _, span: _) {}
        .Boolean(tok: _, value: _, span: _) {}
        .Group(inner, span: _) {
            try self.BindExpr(a, source, res, scope_id, ast, inner, false, false, diags)
        }
        .Unary(op: _, op_tok: _, operand, span: _) {
            try self.BindExpr(a, source, res, scope_id, ast, operand, false, false, diags)
        }
        .Deref(operand, op_tok: _, span: _) {
            try self.BindExpr(a, source, res, scope_id, ast, operand, false, false, diags)
        }
        .Borrow(mutable: _, operand, op_tok: _, span: _) {
            try self.BindExpr(a, source, res, scope_id, ast, operand, false, false, diags)
        }
        .Field(base, field_tok: _, span: _) {
            try self.BindExpr(a, source, res, scope_id, ast, base, false, true, diags)
        }
        .DotVariant(variant_tok: _, has_parens: _, args_start, args_len, span: _) {
            for arg in ast.CallArgSlice(args_start, args_len) {
                try self.BindExpr(a, source, res, scope_id, ast, arg.value, false, false, diags)
            }
        }
        .Binary(op: _, op_tok: _, lhs, rhs, span: _) {
            try self.BindExpr(a, source, res, scope_id, ast, lhs, false, false, diags)
            try self.BindExpr(a, source, res, scope_id, ast, rhs, false, false, diags)
        }
        .Call(callee, args_start, args_len, span: _) {
            try self.BindExpr(a, source, res, scope_id, ast, callee, true, false, diags)
            for arg in ast.CallArgSlice(args_start, args_len) {
                try self.BindExpr(a, source, res, scope_id, ast, arg.value, false, false, diags)
            }
        }
    }
}

Resolver.ResolveName(
    &self,
    a: &Arena,
    source: str,
    res: mut Resolution,
    scope_id: int,
    name: str,
    span: load.Span,
    as_callee: bool,
    allow_enum: bool,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    if sym := self.LookupExact(scope_id, &name) {
        res.sym_used[sym] = true
        return sym
    }
    if mod_sym := self.module_exact.Get(&name) {
        kind := res.symbols[*mod_sym].kind
        if as_callee && (kind == .Function || kind == .Struct) {
            res.sym_used[*mod_sym] = true
            return *mod_sym
        }
        if allow_enum && kind == .Enum {
            res.sym_used[*mod_sym] = true
            return *mod_sym
        }
        try diags.Push(.Names, "unsupported", "name outside the G9b slice", span)
        fail Stop
    }
    key := try Fold(a, name)
    builtin := BuiltinName(name, key)
    if builtin == name {
        try diags.Push(.Names, "unsupported", "name outside the G9b slice", span)
        fail Stop
    }
    local_folded := self.LookupFolded(scope_id, &key)
    decl_count := if d := self.module_folded.Get(&key) { d.count } else { 0 }
    total_folded := local_folded.count + decl_count
    if total_folded > 0 {
        if total_folded == 1 && builtin == "" {
            try diags.Push(
                .Names,
                "E0207",
                "incorrect spelling or casing for this name",
                span,
            )
            return -1
        }
        try diags.Push(.Names, "E0201", "unknown name", span)
        return -1
    }
    if builtin == "true" || builtin == "false" {
        try diags.Push(
            .Names,
            "E0207",
            "incorrect spelling or casing for this name",
            span,
        )
        return -1
    }
    if builtin != "" || name == "nil" || name == "null" {
        try diags.Push(.Names, "unsupported", "name outside the G9b slice", span)
        fail Stop
    }
    try diags.Push(.Names, "E0201", "unknown name", span)
    return -1
}

export Fold(a: &Arena, name: str): OutOfMemory!str from a {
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

test "each function resolves its own parameters, locals, calls, and mutability" (sys: &System) {
    src := "First(n: int): int {\n    var x := n\n    return x\n}\nSecond(n: int): int { return First(n) }\n"
    file := try load.SourceFile.New(sys.arena, 0, "t.mk", src)
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)
    ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
    res := try File(sys.arena, &file, tokens[..], &ast, mut diags)
    Assert(!diags.HasErrors())

    first := &ast.functions[0]
    second := &ast.functions[1]
    f_stmts := ast.StmtSlice(first.stmts_start, first.stmts_len)
    s_stmts := ast.StmtSlice(second.stmts_start, second.stmts_len)
    if ast.stmts[f_stmts[0]] is .Bind(
        name_tok: _,
        type_id: _,
        init: some(init),
        mutable: _,
        span: _,
    ),
        ast.stmts[f_stmts[1]] is .Return(keyword_tok: _, value: some(first_ret), span: _),
        ast.stmts[s_stmts[0]] is .Return(keyword_tok: _, value: some(call_id), span: _),
        ast.exprs[call_id] is .Call(callee, args_start, args_len: 1, span: _) {
        first_param := res.param_syms[first.params_start]
        local_sym := res.stmt_syms[f_stmts[0]]
        second_param := res.param_syms[second.params_start]
        Assert(res.expr_targets[init] == first_param)
        Assert(res.expr_targets[first_ret] == local_sym)
        Assert(res.expr_targets[callee] == res.func_syms[0])
        Assert(res.expr_targets[ast.call_args[args_start].value] == second_param)
        Assert(res.sym_used[local_sym])
        Assert(res.symbols[local_sym].mutable)
        Assert(!res.symbols[first_param].mutable)
    } else {
        Assert(false)
    }
}

test "structs, enums, flow clauses, destructuring, and match bindings resolve cleanly" (sys: &System) {
    src := "linear struct Handle {\n    id: i32\n}\nenum Shape {\n    Dot\n    Circle(r: i32)\n}\nRun(a: &i32, b: mut &i32, v: &i32 into b): &i32 from a {\n    Handle(id) := Handle(id: 1)\n    _ = id\n    match Shape.Circle(r: 2) {\n        .Dot { return a }\n        Shape.Circle(r) {\n            _ = r\n            return a\n        }\n    }\n}\n"
    file := try load.SourceFile.New(sys.arena, 0, "g9b.mk", src)
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)
    ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
    res := try File(sys.arena, &file, tokens[..], &ast, mut diags)
    Assert(!diags.HasErrors())
    Assert(res.symbols[res.struct_syms[0]].kind == .Struct)
    Assert(res.symbols[res.enum_syms[0]].kind == .Enum)
    f := &ast.functions[0]
    Assert(res.clause_param_idx[f.from_start] == 0)
    Assert(res.clause_param_idx[ast.FuncParams(f)[2].into_start] == 1)
    Assert(res.arm_enum_syms[1] == res.enum_syms[0])
}

test "shadowing, invalid spelling, 3-way ambiguity, and multi-error collection match stage 0" (sys: &System) {
    fwd_file := try load.SourceFile.New(
        sys.arena,
        0,
        "fwd.mk",
        "F(): int {\n    x := x\n    return x\n}\n",
    )
    fwd_toks := try lex.ScanFile(sys.arena, &fwd_file)
    var fwd_diags := diag.DiagList.New(sys.arena)
    fwd_ast := try parse.File(sys.arena, &fwd_file, fwd_toks[..], mut fwd_diags)
    _ = try File(sys.arena, &fwd_file, fwd_toks[..], &fwd_ast, mut fwd_diags)
    Assert(fwd_diags.Len() == 1 && fwd_diags.Items()[0].code == "E0201")

    shadow_new := try load.SourceFile.New(
        sys.arena,
        0,
        "snew.mk",
        "F(next_id: int): int {\n    nextid := next_id\n    return nextid\n}\n",
    )
    snew_toks := try lex.ScanFile(sys.arena, &shadow_new)
    var snew_diags := diag.DiagList.New(sys.arena)
    snew_ast := try parse.File(sys.arena, &shadow_new, snew_toks[..], mut snew_diags)
    _ = try File(sys.arena, &shadow_new, snew_toks[..], &snew_ast, mut snew_diags)
    Assert(snew_diags.Len() == 1 && snew_diags.Items()[0].code == "E0206")

    shadow_old := try load.SourceFile.New(
        sys.arena,
        0,
        "sold.mk",
        "F(next_id: int): int {\n    nextid := 1\n    return next_id\n}\n",
    )
    sold_toks := try lex.ScanFile(sys.arena, &shadow_old)
    var sold_diags := diag.DiagList.New(sys.arena)
    sold_ast := try parse.File(sys.arena, &shadow_old, sold_toks[..], mut sold_diags)
    _ = try File(sys.arena, &shadow_old, sold_toks[..], &sold_ast, mut sold_diags)
    Assert(sold_diags.Len() == 1 && sold_diags.Items()[0].code == "E0206")

    three_way := try load.SourceFile.New(
        sys.arena,
        0,
        "amb.mk",
        "F(next_id: int): int {\n    nextid := 1\n    return NEXT_ID\n}\n",
    )
    tw_toks := try lex.ScanFile(sys.arena, &three_way)
    var tw_diags := diag.DiagList.New(sys.arena)
    tw_ast := try parse.File(sys.arena, &three_way, tw_toks[..], mut tw_diags)
    _ = try File(sys.arena, &three_way, tw_toks[..], &tw_ast, mut tw_diags)
    Assert(tw_diags.Len() == 2)
    Assert(tw_diags.Items()[0].code == "E0206" && tw_diags.Items()[1].code == "E0201")

    shadow_bad := try load.SourceFile.New(
        sys.arena,
        0,
        "sbad.mk",
        "F(next_id: int): int {\n    NextId := next_id\n    return NextId\n}\n",
    )
    sbad_toks := try lex.ScanFile(sys.arena, &shadow_bad)
    var sbad_diags := diag.DiagList.New(sys.arena)
    sbad_ast := try parse.File(sys.arena, &shadow_bad, sbad_toks[..], mut sbad_diags)
    _ = try File(sys.arena, &shadow_bad, sbad_toks[..], &sbad_ast, mut sbad_diags)
    Assert(sbad_diags.Len() == 2)
    Assert(sbad_diags.Items()[0].code == "E0206" && sbad_diags.Items()[1].code == "E0207")

    bad_local := try load.SourceFile.New(
        sys.arena,
        0,
        "bl.mk",
        "F(): int {\n    Bad := 1\n    return Bad\n}\n",
    )
    bl_toks := try lex.ScanFile(sys.arena, &bad_local)
    var bl_diags := diag.DiagList.New(sys.arena)
    bl_ast := try parse.File(sys.arena, &bad_local, bl_toks[..], mut bl_diags)
    _ = try File(sys.arena, &bad_local, bl_toks[..], &bl_ast, mut bl_diags)
    Assert(bl_diags.Len() == 1 && bl_diags.Items()[0].code == "E0207")

    bad_param := try load.SourceFile.New(
        sys.arena,
        0,
        "bp.mk",
        "F(Bad: int): int { return Bad }\n",
    )
    bp_toks := try lex.ScanFile(sys.arena, &bad_param)
    var bp_diags := diag.DiagList.New(sys.arena)
    bp_ast := try parse.File(sys.arena, &bad_param, bp_toks[..], mut bp_diags)
    _ = try File(sys.arena, &bad_param, bp_toks[..], &bp_ast, mut bp_diags)
    Assert(bp_diags.Len() == 1 && bp_diags.Items()[0].code == "E0207")

    dup_fn := try load.SourceFile.New(
        sys.arena,
        0,
        "df.mk",
        "F(): int { return 1 }\nf(): int { return 2 }\n",
    )
    df_toks := try lex.ScanFile(sys.arena, &dup_fn)
    var df_diags := diag.DiagList.New(sys.arena)
    df_ast := try parse.File(sys.arena, &dup_fn, df_toks[..], mut df_diags)
    _ = try File(sys.arena, &dup_fn, df_toks[..], &df_ast, mut df_diags)
    Assert(df_diags.Len() == 2)
    Assert(df_diags.Items()[0].code == "E0206" && df_diags.Items()[1].code == "E0207")

    two_file := try load.SourceFile.New(
        sys.arena,
        0,
        "two.mk",
        "F(): int {\n    a := missing1\n    b := missing2\n    return a\n}\n",
    )
    two_toks := try lex.ScanFile(sys.arena, &two_file)
    var two_diags := diag.DiagList.New(sys.arena)
    two_ast := try parse.File(sys.arena, &two_file, two_toks[..], mut two_diags)
    _ = try File(sys.arena, &two_file, two_toks[..], &two_ast, mut two_diags)
    Assert(two_diags.Len() == 2)
    Assert(two_diags.Items()[0].code == "E0201" && two_diags.Items()[1].code == "E0201")
}

test "sibling blocks isolate locals while nested blocks inherit and forbid shadowing" (sys: &System) {
    ok_src := "F(c: bool): int {\n    var total := 0\n    if c {\n        step := 2\n        total += step\n    } else {\n        step := 3\n        total += step\n    }\n    return total\n}\n"
    ok_file := try load.SourceFile.New(sys.arena, 0, "blk.mk", ok_src)
    ok_toks := try lex.ScanFile(sys.arena, &ok_file)
    var ok_diags := diag.DiagList.New(sys.arena)
    ok_ast := try parse.File(sys.arena, &ok_file, ok_toks[..], mut ok_diags)
    _ = try File(sys.arena, &ok_file, ok_toks[..], &ok_ast, mut ok_diags)
    Assert(!ok_diags.HasErrors())

    bad_src := "F(c: bool): int {\n    outer := 1\n    if c {\n        outer := 2\n        return outer\n    }\n    return outer\n}\n"
    bad_file := try load.SourceFile.New(sys.arena, 0, "sh.mk", bad_src)
    bad_toks := try lex.ScanFile(sys.arena, &bad_file)
    var bad_diags := diag.DiagList.New(sys.arena)
    bad_ast := try parse.File(sys.arena, &bad_file, bad_toks[..], mut bad_diags)
    _ = try File(sys.arena, &bad_file, bad_toks[..], &bad_ast, mut bad_diags)
    Assert(bad_diags.Len() == 1 && bad_diags.Items()[0].code == "E0206")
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
        file := try load.SourceFile.New(sys.arena, 0, "u.mk", source)
        tokens := try lex.ScanFile(sys.arena, &file)
        var diags := diag.DiagList.New(sys.arena)
        ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
        _ = try File(sys.arena, &file, tokens[..], &ast, mut diags)
        Assert(diags.Len() == 1 && diags.Items()[0].code == "E0201")
    }

    misspelled := [
        "enum Color {\n    Red\n    Blue\n}\nF(c: Color) {\n    match c {\n        color.Red {}\n        _ {}\n    }\n}",
        "F(n_il: int): int { return nil }",
        "F(n_ull: int): int { return null }",
        "F(): bool { return TRUE }",
        "F(): bool { return FALSE }",
    ]
    for source in misspelled {
        file := try load.SourceFile.New(sys.arena, 0, "m.mk", source)
        tokens := try lex.ScanFile(sys.arena, &file)
        var diags := diag.DiagList.New(sys.arena)
        ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
        _ = try File(sys.arena, &file, tokens[..], &ast, mut diags)
        Assert(diags.Len() == 1 && diags.Items()[0].code == "E0207")
    }

    pre_file := try load.SourceFile.New(
        sys.arena,
        0,
        "p.mk",
        "F(arena: int): int { return Arena }",
    )
    pre_toks := try lex.ScanFile(sys.arena, &pre_file)
    var pre_diags := diag.DiagList.New(sys.arena)
    pre_ast := try parse.File(sys.arena, &pre_file, pre_toks[..], mut pre_diags)
    _ = try File(sys.arena, &pre_file, pre_toks[..], &pre_ast, mut pre_diags)
    Assert(pre_diags.Len() == 1 && pre_diags.Items()[0].code == "unsupported")
}
