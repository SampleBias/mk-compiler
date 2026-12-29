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

export enum ValueKind {
    Plain
    Unique
    Linear
}

export enum Type {
    Prim(kind: Primitive)
    Ref(mutable: bool, elem: int)
    Slice(mutable: bool, elem: int)
    Array(elem: int, len: int)
    Optional(elem: int)
    Result(err: int, ok: int)
    Struct(decl_id: int)
    Enum(decl_id: int)
    Func(params_start: int, params_len: int, result: int)
    Error
}

export struct FieldInfo {
    export name: str
    export exported: bool
    export ty: int
}

export struct StructInfo {
    export name: str
    export exported: bool
    export is_plain: bool
    export is_view: bool
    export is_linear: bool
    export kind: ValueKind
    export carrier: bool
    export fields_start: int
    export fields_len: int
}

export struct VariantInfo {
    export name: str
    export fields_start: int
    export fields_len: int
    export has_payload: bool
}

export struct EnumInfo {
    export name: str
    export exported: bool
    export kind: ValueKind
    export carrier: bool
    export variants_start: int
    export variants_len: int
}

export struct IntoEdge {
    export src_param: int
    export dst_param: int
}

export struct FuncSigInfo {
    export exported: bool
    export has_explicit_clauses: bool
    export from_start: int
    export from_len: int
    export auto_from: ?int
    export into_start: int
    export into_len: int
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
    export structs: List[StructInfo]
    export enums: List[EnumInfo]
    export field_infos: List[FieldInfo]
    export variants: List[VariantInfo]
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
    return TypeTable(
        types,
        fn_params: List[int].New(a),
        structs: List[StructInfo].New(a),
        enums: List[EnumInfo].New(a),
        field_infos: List[FieldInfo].New(a),
        variants: List[VariantInfo].New(a),
    )
}

export TypeTable.Get(&self, id: int): Type {
    return self.types[id]
}

export TypeTable.Add(mut self, ty: Type): OutOfMemory!int {
    id := self.types.Len()
    try self.types.Push(ty)
    return id
}

export TypeTable.InternRef(mut self, mutable: bool, elem: int): OutOfMemory!int {
    for i in 0..self.types.Len() {
        if self.types[i] is .Ref(mutable: m, elem: e), m == mutable && e == elem { return i }
    }
    return try self.Add(.Ref(mutable, elem))
}

export TypeTable.AddFunc(mut self, params: []int, result: int): OutOfMemory!int {
    start := self.fn_params.Len()
    try self.fn_params.Extend(params)
    return try self.Add(.Func(params_start: start, params_len: params.Len(), result))
}

export TypeTable.KindOf(&self, id: int): ValueKind {
    if id < 0 || id >= self.types.Len() { return .Plain }
    return match self.types[id] {
        .Ref(mutable, elem: _) { if mutable { .Unique } else { .Plain } }
        .Struct(decl_id) { self.structs[decl_id].kind }
        .Enum(decl_id) { self.enums[decl_id].kind }
        _ { .Plain }
    }
}

export TypeTable.IsCarrier(&self, id: int): bool {
    if id < 0 || id >= self.types.Len() { return false }
    return match self.types[id] {
        .Ref(mutable: _, elem: _) { true }
        .Struct(decl_id) { self.structs[decl_id].carrier }
        .Enum(decl_id) { self.enums[decl_id].carrier }
        _ { false }
    }
}

export TypeTable.IsPayloadFreeEnum(&self, id: int): bool {
    if id < 0 || id >= self.types.Len() { return false }
    if self.types[id] is .Enum(decl_id) {
        info := &self.enums[decl_id]
        for vi in info.variants_start..info.variants_start + info.variants_len {
            if self.variants[vi].fields_len > 0 { return false }
        }
        return true
    }
    return false
}

export TypeTable.FindStructField(&self, sid: int, name: str): ?(index: int, ty: int) {
    info := &self.structs[sid]
    for k in 0..info.fields_len {
        f := &self.field_infos[info.fields_start + k]
        if f.name == name { return some((index: k, ty: f.ty)) }
    }
    return none
}

TypeTable.ResolveVariant(
    &self,
    a: &Arena,
    eid: int,
    name: str,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!?(index: int, info: VariantInfo) from self {
    einfo := &self.enums[eid]
    for k in 0..einfo.variants_len {
        v := self.variants[einfo.variants_start + k]
        if v.name == name { return some((index: k, info: v)) }
    }
    key := try resolve.Fold(a, name)
    for k in 0..einfo.variants_len {
        v := self.variants[einfo.variants_start + k]
        if try resolve.Fold(a, v.name) == key {
            try diags.Push(.Types, "E0207", "incorrect spelling or casing for this variant", span)
            return some((index: k, info: v))
        }
    }
    try diags.Push(.Types, "E0203", "unknown enum variant", span)
    return none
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
        .Struct(decl_id) { self.structs[decl_id].name }
        .Enum(decl_id) { self.enums[decl_id].name }
        .Func(params_start: _, params_len: _, result: _) { "fn" }
        .Error { "<error>" }
    }
}

export view struct TypedFile {
    export types: TypeTable
    export struct_types: List[int]
    export enum_types: List[int]
    export func_results: List[int]
    export func_sigs: List[FuncSigInfo]
    export from_params: List[int]
    export into_edges: List[IntoEdge]
    export sym_types: List[int]
    export expr_types: List[int]
    export expr_variant: List[int]
    export expr_field_idx: List[int]
    export expr_deref_count: List[int]
    export expr_reborrow: List[bool]
    export call_arg_field: List[int]
    export arm_variant: List[int]
    export pat_field_idx: List[int]
}

struct FlowSummary {
    exits_normally: bool
    can_break: bool
}

error Stop

/// Checks structs, enums, references, flow clauses, expressions, match, and definite return.
export File(
    a: &Arena,
    file: &load.SourceFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    diags: mut diag.DiagList,
): OutOfMemory!TypedFile from a {
    var struct_types := List[int].New(a)
    try struct_types.Resize(ast.structs.Len(), TyError)
    var enum_types := List[int].New(a)
    try enum_types.Resize(ast.enums.Len(), TyError)
    var func_results := List[int].New(a)
    try func_results.Resize(ast.functions.Len(), TyError)
    var func_sigs := List[FuncSigInfo].New(a)
    var sym_types := List[int].New(a)
    try sym_types.Resize(res.symbols.Len(), TyError)
    var expr_types := List[int].New(a)
    try expr_types.Resize(ast.exprs.Len(), TyError)
    var expr_variant := List[int].New(a)
    try expr_variant.Resize(ast.exprs.Len(), -1)
    var expr_field_idx := List[int].New(a)
    try expr_field_idx.Resize(ast.exprs.Len(), -1)
    var expr_deref_count := List[int].New(a)
    try expr_deref_count.Resize(ast.exprs.Len(), 0)
    var expr_reborrow := List[bool].New(a)
    try expr_reborrow.Resize(ast.exprs.Len(), false)
    var call_arg_field := List[int].New(a)
    try call_arg_field.Resize(ast.call_args.Len(), -1)
    var arm_variant := List[int].New(a)
    try arm_variant.Resize(ast.match_arms.Len(), -1)
    var pat_field_idx := List[int].New(a)
    try pat_field_idx.Resize(ast.pat_fields.Len(), -1)

    var out := TypedFile(
        types: try TypeTable.New(a),
        struct_types,
        enum_types,
        func_results,
        func_sigs,
        from_params: List[int].New(a),
        into_edges: List[IntoEdge].New(a),
        sym_types,
        expr_types,
        expr_variant,
        expr_field_idx,
        expr_deref_count,
        expr_reborrow,
        call_arg_field,
        arm_variant,
        pat_field_idx,
    )

    try RegisterNominalTypes(a, mut out, file.text, tokens, ast, res)
    PopulateNominalFields(a, mut out, file.text, tokens, ast, res, diags) else e {
        match e {
            Stop { return out }
            OutOfMemory { fail OutOfMemory }
        }
    }
    ComputeKindsAndCarriers(mut out)
    try CheckValueCycles(a, &out, tokens, ast, diags)
    try CheckExportKindsAndVisibility(&out, tokens, ast, res, diags)

    for fi in 0..ast.functions.Len() {
        Signature(a, mut out, file.text, tokens, ast, res, fi, diags) else e {
            match e {
                Stop { return out }
                OutOfMemory { fail OutOfMemory }
            }
        }
    }
    for fi in 0..ast.functions.Len() {
        Body(a, mut out, file.text, tokens, ast, res, fi, diags) else e {
            match e {
                Stop { return out }
                OutOfMemory { fail OutOfMemory }
            }
        }
    }
    return out
}

RegisterNominalTypes(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
): OutOfMemory!void {
    for si in 0..ast.structs.Len() {
        sd := &ast.structs[si]
        name := try a.Dup(lex.Text(source, tokens[sd.name_tok]))
        ty := try out.types.Add(.Struct(decl_id: si))
        out.struct_types[si] = ty
        sym := res.struct_syms[si]
        if sym >= 0 { out.sym_types[sym] = ty }
        base_kind := if sd.is_linear {
            ValueKind.Linear
        } else if sd.is_view && !sd.is_plain {
            ValueKind.Unique
        } else {
            ValueKind.Plain
        }
        try out.types.structs.Push(StructInfo(
            name,
            exported: sd.exported,
            is_plain: sd.is_plain,
            is_view: sd.is_view,
            is_linear: sd.is_linear,
            kind: base_kind,
            carrier: sd.is_view,
            fields_start: 0,
            fields_len: 0,
        ))
    }
    for ei in 0..ast.enums.Len() {
        ed := &ast.enums[ei]
        name := try a.Dup(lex.Text(source, tokens[ed.name_tok]))
        ty := try out.types.Add(.Enum(decl_id: ei))
        out.enum_types[ei] = ty
        sym := res.enum_syms[ei]
        if sym >= 0 { out.sym_types[sym] = ty }
        try out.types.enums.Push(EnumInfo(
            name,
            exported: ed.exported,
            kind: .Plain,
            carrier: false,
            variants_start: 0,
            variants_len: 0,
        ))
    }
}

PopulateNominalFields(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!void {
    for si in 0..ast.structs.Len() {
        sd := &ast.structs[si]
        start := out.types.field_infos.Len()
        for fi in sd.fields_start..sd.fields_start + sd.fields_len {
            fd := &ast.field_decls[fi]
            fname := try a.Dup(lex.Text(source, tokens[fd.name_tok]))
            fty := try ResolveTypeExpr(out, source, tokens, ast, res, fd.type_id, false, diags)
            try out.types.field_infos.Push(FieldInfo(name: fname, exported: fd.exported, ty: fty))
        }
        out.types.structs[si].fields_start = start
        out.types.structs[si].fields_len = out.types.field_infos.Len() - start
    }
    for ei in 0..ast.enums.Len() {
        ed := &ast.enums[ei]
        v_start := out.types.variants.Len()
        for vi in ed.variants_start..ed.variants_start + ed.variants_len {
            vd := &ast.variants[vi]
            vname := try a.Dup(lex.Text(source, tokens[vd.name_tok]))
            f_start := out.types.field_infos.Len()
            for fi in vd.fields_start..vd.fields_start + vd.fields_len {
                fd := &ast.field_decls[fi]
                fname := try a.Dup(lex.Text(source, tokens[fd.name_tok]))
                fty := try ResolveTypeExpr(out, source, tokens, ast, res, fd.type_id, false, diags)
                try out.types.field_infos.Push(FieldInfo(name: fname, exported: false, ty: fty))
            }
            try out.types.variants.Push(VariantInfo(
                name: vname,
                fields_start: f_start,
                fields_len: out.types.field_infos.Len() - f_start,
                has_payload: vd.has_payload,
            ))
        }
        out.types.enums[ei].variants_start = v_start
        out.types.enums[ei].variants_len = out.types.variants.Len() - v_start
    }
}

MaxKind(a: ValueKind, b: ValueKind): ValueKind {
    if a == .Linear || b == .Linear { return .Linear }
    if a == .Unique || b == .Unique { return .Unique }
    return .Plain
}

// Checks by-value containment cycles across structs and enums (E0907); refs break cycles.
CheckValueCycles(
    a: &Arena,
    out: &TypedFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    n_structs := out.types.structs.Len()
    n_enums := out.types.enums.Len()
    n_nodes := n_structs + n_enums
    if n_nodes == 0 { return }
    // 0 = unvisited, 1 = on active stack, 2 = finished.
    var color := List[int].New(a)
    try color.Resize(n_nodes, 0)
    var reported := List[bool].New(a)
    try reported.Resize(n_nodes, false)
    for start in 0..n_nodes {
        if color[start] != 0 { continue }
        try VisitValueNode(out, tokens, ast, n_structs, start, mut color, mut reported, diags)
    }
}

NominalNodeSpan(tokens: []lex.Token, ast: &parse.Ast, n_structs: int, node: int): load.Span {
    if node < n_structs { return tokens[ast.structs[node].name_tok].span }
    return tokens[ast.enums[node - n_structs].name_tok].span
}

ValueEdgeTarget(types: &TypeTable, n_structs: int, ty: int): int {
    return match types.Get(ty) {
        .Struct(decl_id) { decl_id }
        .Enum(decl_id) { n_structs + decl_id }
        _ { -1 }
    }
}

VisitValueNode(
    out: &TypedFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    n_structs: int,
    node: int,
    color: mut List[int],
    reported: mut List[bool],
    diags: mut diag.DiagList,
): OutOfMemory!void {
    color[node] = 1
    if node < n_structs {
        sinfo := &out.types.structs[node]
        for fi in sinfo.fields_start..sinfo.fields_start + sinfo.fields_len {
            next := ValueEdgeTarget(&out.types, n_structs, out.types.field_infos[fi].ty)
            if next >= 0 {
                try VisitValueEdge(out, tokens, ast, n_structs, next, color, reported, diags)
            }
        }
    } else {
        einfo := &out.types.enums[node - n_structs]
        for vi in einfo.variants_start..einfo.variants_start + einfo.variants_len {
            vinfo := &out.types.variants[vi]
            for fi in vinfo.fields_start..vinfo.fields_start + vinfo.fields_len {
                next := ValueEdgeTarget(&out.types, n_structs, out.types.field_infos[fi].ty)
                if next >= 0 {
                    try VisitValueEdge(out, tokens, ast, n_structs, next, color, reported, diags)
                }
            }
        }
    }
    color[node] = 2
}

VisitValueEdge(
    out: &TypedFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    n_structs: int,
    next: int,
    color: mut List[int],
    reported: mut List[bool],
    diags: mut diag.DiagList,
): OutOfMemory!void {
    if color[next] == 1 {
        if !reported[next] {
            reported[next] = true
            try diags.Push(
                .Types,
                "E0907",
                "this type contains itself by value, so it has no finite size",
                NominalNodeSpan(tokens, ast, n_structs, next),
            )
        }
        return
    }
    if color[next] == 0 {
        try VisitValueNode(out, tokens, ast, n_structs, next, color, reported, diags)
    }
}

ComputeKindsAndCarriers(out: mut TypedFile) {
    var changed := true
    for changed {
        changed = false
        for si in 0..out.types.structs.Len() {
            var k := out.types.structs[si].kind
            var c := out.types.structs[si].carrier
            start := out.types.structs[si].fields_start
            len := out.types.structs[si].fields_len
            for fi in start..start + len {
                fty := out.types.field_infos[fi].ty
                k = MaxKind(k, out.types.KindOf(fty))
                if out.types.IsCarrier(fty) { c = true }
            }
            if k != out.types.structs[si].kind {
                out.types.structs[si].kind = k
                changed = true
            }
            if c != out.types.structs[si].carrier {
                out.types.structs[si].carrier = c
                changed = true
            }
        }
        for ei in 0..out.types.enums.Len() {
            var k := out.types.enums[ei].kind
            var c := out.types.enums[ei].carrier
            vs := out.types.enums[ei].variants_start
            vl := out.types.enums[ei].variants_len
            for vi in vs..vs + vl {
                fs := out.types.variants[vi].fields_start
                fl := out.types.variants[vi].fields_len
                for fi in fs..fs + fl {
                    fty := out.types.field_infos[fi].ty
                    k = MaxKind(k, out.types.KindOf(fty))
                    if out.types.IsCarrier(fty) { c = true }
                }
            }
            if k != out.types.enums[ei].kind {
                out.types.enums[ei].kind = k
                changed = true
            }
            if c != out.types.enums[ei].carrier {
                out.types.enums[ei].carrier = c
                changed = true
            }
        }
    }
}

CheckExportKindsAndVisibility(
    out: &TypedFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    for si in 0..ast.structs.Len() {
        sd := &ast.structs[si]
        if !sd.exported { continue }
        info := &out.types.structs[si]
        // E0410 fires when private fields make an exported struct linear, unique,
        // or a carrier without the struct header declaring that kind.
        var pub_kind := if sd.is_linear {
            ValueKind.Linear
        } else if sd.is_view && !sd.is_plain {
            ValueKind.Unique
        } else {
            ValueKind.Plain
        }
        var pub_carrier := sd.is_view
        for k in 0..info.fields_len {
            fd := &ast.field_decls[sd.fields_start + k]
            finfo := &out.types.field_infos[info.fields_start + k]
            if fd.exported {
                pub_kind = MaxKind(pub_kind, out.types.KindOf(finfo.ty))
                if out.types.IsCarrier(finfo.ty) { pub_carrier = true }
                try CheckTypeExported(out, ast, res, fd.type_id, diags)
            }
        }
        // Plain view structs with unique/linear fields are rejected with E0408/flow
        // in borrow checking rather than E0410/types.
        if !(sd.is_view && sd.is_plain) &&
            ((info.kind == .Linear && pub_kind != .Linear) ||
                (info.kind == .Unique && pub_kind == .Plain) ||
                (info.carrier && !pub_carrier)) {
            try diags.Push(
                .Types,
                "E0410",
                "exported struct must declare the kind required by its private fields",
                tokens[sd.name_tok].span,
            )
        }
    }
    for ei in 0..ast.enums.Len() {
        ed := &ast.enums[ei]
        if !ed.exported { continue }
        for vi in ed.variants_start..ed.variants_start + ed.variants_len {
            vd := &ast.variants[vi]
            for fi in vd.fields_start..vd.fields_start + vd.fields_len {
                try CheckTypeExported(out, ast, res, ast.field_decls[fi].type_id, diags)
            }
        }
    }
}

CheckTypeExported(
    out: &TypedFile,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    type_id: int,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    match ast.type_exprs[type_id] {
        .Ref(mutable: _, inner, span: _) {
            try CheckTypeExported(out, ast, res, inner, diags)
        }
        .Named(tok: _, span) {
            sym := res.type_targets[type_id]
            if sym < 0 { return }
            s := &res.symbols[sym]
            is_private := match s.kind {
                .Struct { !out.types.structs[s.decl_index].exported }
                .Enum { !out.types.enums[s.decl_index].exported }
                _ { false }
            }
            if is_private {
                try diags.Push(.Types, "E0412", "exported item names a private type", span)
            }
        }
    }
}

ResolveTypeExpr(
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    type_id: int,
    allow_void: bool,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!int {
    return match ast.type_exprs[type_id] {
        .Ref(mutable, inner, span: _) {
            elem := try ResolveTypeExpr(out, source, tokens, ast, res, inner, false, diags)
            if elem == TyError {
                TyError
            } else {
                try out.types.InternRef(mutable, elem)
            }
        }
        .Named(tok, span) {
            sym := res.type_targets[type_id]
            if sym >= 0 && res.symbols[sym].kind == .Function {
                try diags.Push(.Types, "E0301", "function name used as a type", span)
                TyError
            } else if sym >= 0 {
                out.sym_types[sym]
            } else {
                ty := ReadType(lex.Text(source, tokens[tok])) else {
                    try diags.Push(
                        .Types,
                        "unsupported",
                        "function signature or body outside the G9b slice",
                        span,
                    )
                    fail Stop
                }
                if !allow_void && ty == TyVoid {
                    try diags.Push(
                        .Types,
                        "unsupported",
                        "function signature or body outside the G9b slice",
                        span,
                    )
                    fail Stop
                }
                ty
            }
        }
    }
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
            "function signature or body outside the G9b slice",
            tokens[f.name_tok].span,
        )
        fail Stop
    }
    var result := TyVoid
    if rt := f.result_type {
        result = try ResolveTypeExpr(out, source, tokens, ast, res, rt, true, diags)
        if f.exported {
            try CheckTypeExported(&out, ast, res, rt, diags)
        }
    }
    var param_types := List[int].New(a)
    var has_into := false
    into_start := out.into_edges.Len()
    for k in 0..f.params_len {
        pi := f.params_start + k
        param := &ast.params[pi]
        ty := try ResolveTypeExpr(out, source, tokens, ast, res, param.type_id, false, diags)
        if f.exported {
            try CheckTypeExported(&out, ast, res, param.type_id, diags)
        }
        try param_types.Push(ty)
        sym := res.param_syms[pi]
        if sym >= 0 {
            out.sym_types[sym] = ty
        }
        if param.into_len > 0 { has_into = true }
        for ci in param.into_start..param.into_start + param.into_len {
            dst := res.clause_param_idx[ci]
            if dst >= 0 {
                try out.into_edges.Push(IntoEdge(src_param: k, dst_param: dst))
            }
        }
    }
    into_len := out.into_edges.Len() - into_start

    from_start := out.from_params.Len()
    for ci in f.from_start..f.from_start + f.from_len {
        src := res.clause_param_idx[ci]
        if src >= 0 {
            try out.from_params.Push(src)
        }
    }
    from_len := out.from_params.Len() - from_start
    has_explicit := has_into || f.from_len > 0

    var auto_from: ?int = none
    if result != TyError && out.types.IsCarrier(result) && f.from_len == 0 {
        var candidates := 0
        var last_cand := -1
        for k in 0..param_types.Len() {
            if out.types.IsCarrier(param_types[k]) {
                candidates += 1
                last_cand = k
            }
        }
        if candidates == 1 {
            auto_from = some(last_cand)
        } else if candidates >= 2 && (f.exported || has_explicit) {
            try diags.Push(
                .Types,
                "E0601",
                "several parameters could supply this result: say which with from",
                tokens[f.name_tok].span,
            )
        }
    }

    out.func_results[fi] = result
    try out.func_sigs.Push(FuncSigInfo(
        exported: f.exported,
        has_explicit_clauses: has_explicit,
        from_start,
        from_len,
        auto_from,
        into_start,
        into_len,
    ))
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
    result := out.func_results[fi]
    flow := try CheckStmts(
        a,
        out,
        source,
        tokens,
        ast,
        res,
        result,
        f.stmts_start,
        f.stmts_len,
        diags,
    )
    if result != TyVoid && result != TyError && flow.exits_normally {
        try diags.Push(
            .Types,
            "E0805",
            "the body can reach its end without returning a value",
            tokens[f.close_brace_tok].span,
        )
    }
}

CheckStmts(
    a: &Arena,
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
        step := try CheckStmt(a, out, source, tokens, ast, res, result, si, diags)
        if step.can_break { can_break = true }
        if exits_normally && !step.exits_normally { exits_normally = false }
    }
    return FlowSummary(exits_normally, can_break)
}

CheckStmt(
    a: &Arena,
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
        .Bind(name_tok, type_id, init, mutable: _, span: _) {
            var decl_ty := TyError
            if tid := type_id {
                decl_ty = try ResolveTypeExpr(out, source, tokens, ast, res, tid, false, diags)
                if eid := init {
                    init_ty := try ExprType(
                        a,
                        out,
                        source,
                        tokens,
                        ast,
                        res,
                        eid,
                        some(decl_ty),
                        diags,
                    )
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
                decl_ty = try ExprType(a, out, source, tokens, ast, res, eid, none, diags)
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
        .Destruct(type_tok, fields_start, fields_len, value, span) {
            struct_sym := res.stmt_syms[si]
            if struct_sym < 0 {
                _ = try ExprType(a, out, source, tokens, ast, res, value, none, diags)
                return FlowSummary(exits_normally: true, can_break: false)
            }
            if res.symbols[struct_sym].kind != .Struct {
                try diags.Push(
                    .Types,
                    "E0301",
                    "destructuring requires a struct type",
                    tokens[type_tok].span,
                )
                _ = try ExprType(a, out, source, tokens, ast, res, value, none, diags)
                return FlowSummary(exits_normally: true, can_break: false)
            }
            sid := res.symbols[struct_sym].decl_index
            sty := out.struct_types[sid]
            val_ty := try ExprType(a, out, source, tokens, ast, res, value, some(sty), diags)
            if val_ty != TyError && val_ty != sty {
                try diags.Push(
                    .Types,
                    "E0301",
                    "destructured value type does not match struct type",
                    ast.ExprSpan(value),
                )
            }
            info := out.types.structs[sid]
            try CheckPatFields(
                a,
                out,
                source,
                tokens,
                ast,
                res,
                info.fields_start,
                info.fields_len,
                fields_start,
                fields_len,
                none,
                span,
                diags,
            )
            return FlowSummary(exits_normally: true, can_break: false)
        }
        .Assign(target, op, value, span) {
            target_ty := try ExprType(a, out, source, tokens, ast, res, target, none, diags)
            if !IsAssignablePlace(ast, target) {
                try diags.Push(
                    .Types,
                    "E0301",
                    "cannot assign to this expression",
                    ast.ExprSpan(target),
                )
            }
            is_shift := op == .Shl || op == .Shr
            expected: ?int = if is_shift || target_ty == TyError { none } else { some(target_ty) }
            val_ty := try ExprType(a, out, source, tokens, ast, res, value, expected, diags)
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
            _ = try ExprType(a, out, source, tokens, ast, res, value, none, diags)
            return FlowSummary(exits_normally: true, can_break: false)
        }
        .ExprStmt(expr, span) {
            ty := try ExprType(a, out, source, tokens, ast, res, expr, none, diags)
            if ty != TyVoid && ty != TyError && out.types.KindOf(ty) != .Linear {
                try diags.Push(.Types, "E0209", "the value of this expression is dropped", span)
            }
            return FlowSummary(exits_normally: true, can_break: false)
        }
        .If(cond, then_start, then_len, else_start, else_len, span: _) {
            cond_ty := try ExprType(a, out, source, tokens, ast, res, cond, some(TyBool), diags)
            if cond_ty != TyError && cond_ty != TyBool {
                try diags.Push(
                    .Types,
                    "E0301",
                    "condition must have type bool",
                    ast.ExprSpan(cond),
                )
            }
            then_flow := try CheckStmts(
                a,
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
                a,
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
                cond_ty := try ExprType(a, out, source, tokens, ast, res, cid, some(TyBool), diags)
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
                a,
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
        .Match(keyword_tok, scrutinee, arms_start, arms_len, span: _) {
            return try CheckMatch(
                a,
                out,
                source,
                tokens,
                ast,
                res,
                result,
                keyword_tok,
                scrutinee,
                arms_start,
                arms_len,
                diags,
            )
        }
        .Block(stmts_start, stmts_len, span: _) {
            return try CheckStmts(
                a,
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
                    ty := try ExprType(a, out, source, tokens, ast, res, expr_id, none, diags)
                    if ty != TyError {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "the function returns no value",
                            ast.ExprSpan(expr_id),
                        )
                    }
                } else {
                    ty := try ExprType(
                        a,
                        out,
                        source,
                        tokens,
                        ast,
                        res,
                        expr_id,
                        some(result),
                        diags,
                    )
                    if result != TyError && ty != TyError && ty != result {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "return value type does not match the function result",
                            ast.ExprSpan(expr_id),
                        )
                    }
                }
            } else if result != TyVoid && result != TyError {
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

IsAssignablePlace(ast: &parse.Ast, expr_id: int): bool {
    return match ast.exprs[expr_id] {
        .Name(tok: _, span: _) { true }
        .Deref(operand: _, op_tok: _, span: _) { true }
        .Field(base, field_tok: _, span: _) { IsAssignablePlace(ast, base) }
        .Group(inner, span: _) { IsAssignablePlace(ast, inner) }
        _ { false }
    }
}

CheckPatFields(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    decl_fields_start: int,
    decl_fields_len: int,
    pat_start: int,
    pat_len: int,
    bind_ref: ?bool,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    var seen := List[bool].New(a)
    try seen.Resize(decl_fields_len, false)
    var unknown_or_dup := false
    var missing := false
    for pfi in pat_start..pat_start + pat_len {
        pf := &ast.pat_fields[pfi]
        fname := lex.Text(source, tokens[pf.field_tok])
        var found := -1
        for k in 0..decl_fields_len {
            if out.types.field_infos[decl_fields_start + k].name == fname {
                found = k
                break
            }
        }
        if found < 0 || seen[found] {
            unknown_or_dup = true
        } else {
            seen[found] = true
            out.pat_field_idx[pfi] = found
            raw_ty := out.types.field_infos[decl_fields_start + found].ty
            fty := if is_mut := bind_ref {
                try out.types.InternRef(is_mut, raw_ty)
            } else {
                raw_ty
            }
            sym := res.pat_field_syms[pfi]
            if sym >= 0 {
                out.sym_types[sym] = fty
                if !res.sym_used[sym] {
                    try diags.Push(.Types, "E0208", "unused local", res.symbols[sym].span)
                }
            }
        }
    }
    for k in 0..decl_fields_len {
        if !seen[k] { missing = true }
    }
    if unknown_or_dup {
        try diags.Push(.Types, "E0309", "unknown or duplicate field in pattern", span)
    } else if missing {
        try diags.Push(.Types, "E0305", "pattern must name every field", span)
    }
}

CheckMatch(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    result: int,
    keyword_tok: int,
    scrutinee: int,
    arms_start: int,
    arms_len: int,
    diags: mut diag.DiagList,
): Stop|OutOfMemory!FlowSummary {
    scrut_ty := try ExprType(a, out, source, tokens, ast, res, scrutinee, none, diags)
    var enum_ty := scrut_ty
    var bind_ref: ?bool = none
    for {
        if enum_ty == TyError { break }
        if out.types.Get(enum_ty) is .Ref(mutable, elem) {
            if bind_ref.IsNone() { bind_ref = some(mutable) }
            enum_ty = elem
        } else {
            break
        }
    }
    var eid := -1
    if enum_ty != TyError, out.types.Get(enum_ty) is .Enum(decl_id) {
        eid = decl_id
    }
    var covered := List[bool].New(a)
    if eid >= 0 {
        try covered.Resize(out.types.enums[eid].variants_len, false)
    }
    var invalid_pattern := false
    var has_wildcard := false
    var any_exits := false
    var any_break := false
    for ai in arms_start..arms_start + arms_len {
        arm := &ast.match_arms[ai]
        match arm.pattern {
            .Wildcard(tok: _, span: _) {
                has_wildcard = true
                out.arm_variant[ai] = -1
            }
            .Variant(enum_tok, variant_tok, has_parens, fields_start, fields_len, span: pspan) {
                esym := res.arm_enum_syms[ai]
                if eid < 0 || (enum_tok.IsSome() &&
                    (esym < 0 || res.symbols[esym].kind != .Enum || res.symbols[esym].decl_index != eid)) {
                    invalid_pattern = true
                    if enum_ty != TyError {
                        try diags.Push(
                            .Types,
                            "E0301",
                            "pattern enum does not match scrutinee",
                            pspan,
                        )
                    }
                } else {
                    vname := lex.Text(source, tokens[variant_tok])
                    if found := try out.types.ResolveVariant(
                        a,
                        eid,
                        vname,
                        tokens[variant_tok].span,
                        diags,
                    ) {
                        out.arm_variant[ai] = found.index
                        covered[found.index] = true
                        if found.info.fields_len == 0 {
                            if has_parens {
                                try diags.Push(
                                    .Types,
                                    "E0305",
                                    "payload-free variant pattern takes no parentheses",
                                    pspan,
                                )
                            }
                        } else if !has_parens {
                            try diags.Push(
                                .Types,
                                "E0305",
                                "payload variant pattern must name its fields",
                                pspan,
                            )
                        } else {
                            try CheckPatFields(
                                a,
                                out,
                                source,
                                tokens,
                                ast,
                                res,
                                found.info.fields_start,
                                found.info.fields_len,
                                fields_start,
                                fields_len,
                                bind_ref,
                                pspan,
                                diags,
                            )
                        }
                    } else {
                        invalid_pattern = true
                    }
                }
            }
        }
        arm_flow := try CheckStmts(
            a,
            out,
            source,
            tokens,
            ast,
            res,
            result,
            arm.body_start,
            arm.body_len,
            diags,
        )
        if arm_flow.exits_normally { any_exits = true }
        if arm_flow.can_break { any_break = true }
    }
    var missing := false
    if !has_wildcard && !invalid_pattern {
        if eid >= 0 {
            if arms_len == 0 { missing = true }
            for c in &covered {
                if !*c { missing = true }
            }
        } else if enum_ty != TyError {
            missing = true
        }
        if missing {
            try diags.Push(
                .Types,
                "E0306",
                "match does not cover every case",
                tokens[keyword_tok].span,
            )
        }
    }
    return FlowSummary(exits_normally: any_exits || missing || arms_len == 0, can_break: any_break)
}

ExprType(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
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
            try ExprType(a, out, source, tokens, ast, res, inner, expected, diags)
        }
        .Unary(op, op_tok: _, operand, span) {
            try CheckUnary(a, out, source, tokens, ast, res, op, operand, expected, span, diags)
        }
        .Deref(operand, op_tok: _, span) {
            op_ty := try ExprType(a, out, source, tokens, ast, res, operand, none, diags)
            if op_ty == TyError {
                TyError
            } else if out.types.Get(op_ty) is .Ref(mutable: _, elem) {
                elem
            } else {
                try diags.Push(.Types, "E0308", "cannot dereference non-reference type", span)
                TyError
            }
        }
        .Borrow(mutable, operand, op_tok: _, span: _) {
            try CheckBorrow(
                a,
                out,
                source,
                tokens,
                ast,
                res,
                expr_id,
                mutable,
                operand,
                expected,
                diags,
            )
        }
        .Field(base, field_tok, span) {
            try CheckField(a, out, source, tokens, ast, res, expr_id, base, field_tok, span, diags)
        }
        .DotVariant(variant_tok, has_parens, args_start, args_len, span) {
            try CheckDotVariant(
                a,
                out,
                source,
                tokens,
                ast,
                res,
                expr_id,
                variant_tok,
                has_parens,
                args_start,
                args_len,
                expected,
                span,
                diags,
            )
        }
        .Binary(op, op_tok: _, lhs, rhs, span) {
            try CheckBinary(a, out, source, tokens, ast, res, op, lhs, rhs, expected, span, diags)
        }
        .Call(callee, args_start, args_len, span) {
            try CheckCall(
                a,
                out,
                source,
                tokens,
                ast,
                res,
                expr_id,
                callee,
                args_start,
                args_len,
                span,
                diags,
            )
        }
    }
    out.expr_types[expr_id] = ty
    return ty
}

CheckBorrow(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    expr_id: int,
    mutable: bool,
    operand: int,
    expected: ?int,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    inner_exp: ?int = if exp := expected, out.types.Get(exp) is .Ref(mutable: _, elem) {
        some(elem)
    } else {
        none
    }
    op_ty := try ExprType(a, out, source, tokens, ast, res, operand, inner_exp, diags)
    if op_ty == TyError { return TyError }
    // R12 explicit reborrow: `&w` reborrows `&U`/`mut U` and `mut w` reborrows `mut U`
    // when a matching concrete reference type is expected; `mut` cannot reborrow `&U`.
    if exp := expected,
        out.types.Get(exp) is .Ref(mutable: exp_mut, elem: exp_elem),
        out.types.Get(op_ty) is .Ref(mutable: op_mut, elem: op_elem),
        exp_mut == mutable && op_elem == exp_elem && (!exp_mut || op_mut) {
        out.expr_reborrow[expr_id] = true
        return exp
    }
    return try out.types.InternRef(mutable, op_ty)
}

CheckField(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    expr_id: int,
    base: int,
    field_tok: int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    if ast.exprs[base] is .Name(tok: _, span: _) {
        target := res.expr_targets[base]
        if target >= 0 && res.symbols[target].kind == .Enum {
            eid := res.symbols[target].decl_index
            out.expr_types[base] = out.enum_types[eid]
            vname := lex.Text(source, tokens[field_tok])
            found := try out.types.ResolveVariant(
                a,
                eid,
                vname,
                tokens[field_tok].span,
                diags,
            ) else return TyError
            out.expr_variant[expr_id] = found.index
            if found.info.fields_len > 0 {
                try diags.Push(
                    .Types,
                    "E0305",
                    "variant carries fields; construct it with them",
                    span,
                )
                return TyError
            }
            return out.enum_types[eid]
        }
    }
    base_ty := try ExprType(a, out, source, tokens, ast, res, base, none, diags)
    if base_ty == TyError { return TyError }
    var cur_ty := base_ty
    var derefs := 0
    for {
        if out.types.Get(cur_ty) is .Ref(mutable: _, elem) {
            cur_ty = elem
            derefs += 1
        } else {
            break
        }
    }
    fname := lex.Text(source, tokens[field_tok])
    if out.types.Get(cur_ty) is .Struct(decl_id) {
        found := out.types.FindStructField(decl_id, fname) else {
            if fname == "await" {
                try diags.Push(.Types, "E1204", "Mk has no .await", tokens[field_tok].span)
            } else {
                try diags.Push(.Types, "E0203", "unknown struct field", tokens[field_tok].span)
            }
            return TyError
        }
        out.expr_field_idx[expr_id] = found.index
        out.expr_deref_count[expr_id] = derefs
        return found.ty
    }
    if fname == "await" {
        try diags.Push(.Types, "E1204", "Mk has no .await", tokens[field_tok].span)
        return TyError
    }
    try diags.Push(.Types, "E0203", "field access requires a struct value", span)
    return TyError
}

CheckDotVariant(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    expr_id: int,
    variant_tok: int,
    has_parens: bool,
    args_start: int,
    args_len: int,
    expected: ?int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    exp := expected else {
        try diags.Push(.Types, "E0711", "variant literal needs an expected enum type", span)
        return TyError
    }
    eid := if out.types.Get(exp) is .Enum(decl_id) {
        decl_id
    } else {
        try diags.Push(.Types, "E0301", "expected type is not an enum", span)
        return TyError
    }
    vname := lex.Text(source, tokens[variant_tok])
    found := try out.types.ResolveVariant(a, eid, vname, tokens[variant_tok].span, diags) else {
        return TyError
    }
    out.expr_variant[expr_id] = found.index
    if found.info.fields_len == 0 {
        if has_parens {
            try diags.Push(
                .Types,
                "E0305",
                "payload-free variant is written without parentheses",
                span,
            )
            for arg in ast.CallArgSlice(args_start, args_len) {
                _ = try ExprType(a, out, source, tokens, ast, res, arg.value, none, diags)
            }
            return TyError
        }
        return exp
    }
    if !has_parens {
        try diags.Push(.Types, "E0305", "variant carries fields; construct it with them", span)
        return TyError
    }
    try CheckConstructArgs(
        a,
        out,
        source,
        tokens,
        ast,
        res,
        found.info.fields_start,
        found.info.fields_len,
        args_start,
        args_len,
        span,
        diags,
    )
    return exp
}

CheckConstructArgs(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    decl_fields_start: int,
    decl_fields_len: int,
    args_start: int,
    args_len: int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    var seen := List[bool].New(a)
    try seen.Resize(decl_fields_len, false)
    var field_err := false
    for ai in args_start..args_start + args_len {
        arg := &ast.call_args[ai]
        var fname := ""
        var named := false
        if nt := arg.name_tok {
            fname = lex.Text(source, tokens[nt])
            named = true
        } else if ast.exprs[arg.value] is .Name(tok, span: _) {
            fname = lex.Text(source, tokens[tok])
            named = true
        }
        if !named {
            field_err = true
            _ = try ExprType(a, out, source, tokens, ast, res, arg.value, none, diags)
            continue
        }
        var found := -1
        for k in 0..decl_fields_len {
            if out.types.field_infos[decl_fields_start + k].name == fname {
                found = k
                break
            }
        }
        if found < 0 || seen[found] {
            field_err = true
            _ = try ExprType(a, out, source, tokens, ast, res, arg.value, none, diags)
        } else {
            seen[found] = true
            out.call_arg_field[ai] = found
            fty := out.types.field_infos[decl_fields_start + found].ty
            vty := try ExprType(a, out, source, tokens, ast, res, arg.value, some(fty), diags)
            if vty != TyError && vty != fty {
                try diags.Push(
                    .Types,
                    "E0301",
                    "field initializer type does not match field type",
                    ast.ExprSpan(arg.value),
                )
            }
        }
    }
    for k in 0..decl_fields_len {
        if !seen[k] { field_err = true }
    }
    if field_err {
        try diags.Push(.Types, "E0305", "construction must name every field exactly once", span)
    }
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
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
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
            inner := try ExprType(a, out, source, tokens, ast, res, operand, expected, diags)
            if inner == TyError { return TyError }
            if !IsSignedType(inner) {
                try diags.Push(.Types, "E0308", "operator - is not defined on this type", span)
                return TyError
            }
            return inner
        }
        .Not {
            inner := try ExprType(a, out, source, tokens, ast, res, operand, some(TyBool), diags)
            if inner == TyError { return TyError }
            if inner != TyBool {
                try diags.Push(.Types, "E0308", "operator ! is not defined on this type", span)
                return TyError
            }
            return TyBool
        }
        .BitNot {
            inner := try ExprType(a, out, source, tokens, ast, res, operand, expected, diags)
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

IsDotVariant(ast: &parse.Ast, expr_id: int): bool {
    return match ast.exprs[expr_id] {
        .DotVariant(variant_tok: _, has_parens: _, args_start: _, args_len: _, span: _) { true }
        .Group(inner, span: _) { IsDotVariant(ast, inner) }
        _ { false }
    }
}

CheckBinary(
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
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
        lt := try ExprType(a, out, source, tokens, ast, res, lhs, some(TyBool), diags)
        rt := try ExprType(a, out, source, tokens, ast, res, rhs, some(TyBool), diags)
        if (lt != TyError && lt != TyBool) || (rt != TyError && rt != TyBool) {
            try diags.Push(.Types, "E0308", "operator is not defined on this type", span)
            return TyError
        }
        if lt == TyError || rt == TyError { return TyError }
        return TyBool
    }

    if op == .Shl || op == .Shr {
        lt := try ExprType(a, out, source, tokens, ast, res, lhs, expected, diags)
        rt := try ExprType(a, out, source, tokens, ast, res, rhs, none, diags)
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
    xu := IsUntypedInt(ast, lhs) || IsDotVariant(ast, lhs)
    yu := IsUntypedInt(ast, rhs) || IsDotVariant(ast, rhs)
    var lt := TyError
    var rt := TyError
    if xu && !yu {
        rt = try ExprType(a, out, source, tokens, ast, res, rhs, want, diags)
        l_want: ?int = if rt == TyError { none } else { some(rt) }
        lt = try ExprType(a, out, source, tokens, ast, res, lhs, l_want, diags)
    } else if xu && yu && want.IsNone() {
        lt = try ExprType(a, out, source, tokens, ast, res, lhs, some(TyInt), diags)
        r_want: ?int = if lt == TyError { none } else { some(lt) }
        rt = try ExprType(a, out, source, tokens, ast, res, rhs, r_want, diags)
    } else {
        lt = try ExprType(a, out, source, tokens, ast, res, lhs, want, diags)
        r_want: ?int = if lt == TyError { none } else { some(lt) }
        rt = try ExprType(a, out, source, tokens, ast, res, rhs, r_want, diags)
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
        if lt != TyBool && !IsIntegerType(lt) && !out.types.IsPayloadFreeEnum(lt) {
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
    a: &Arena,
    out: mut TypedFile,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    expr_id: int,
    callee: int,
    args_start: int,
    args_len: int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!int {
    if ast.exprs[callee] is .Name(tok: _, span: _) {
        target := res.expr_targets[callee]
        if target >= 0 && res.symbols[target].kind == .Struct {
            sid := res.symbols[target].decl_index
            sty := out.struct_types[sid]
            out.expr_types[callee] = sty
            info := out.types.structs[sid]
            try CheckConstructArgs(
                a,
                out,
                source,
                tokens,
                ast,
                res,
                info.fields_start,
                info.fields_len,
                args_start,
                args_len,
                span,
                diags,
            )
            return sty
        }
    }
    if ast.exprs[callee] is .Field(base, field_tok, span: _),
        ast.exprs[base] is .Name(tok: _, span: _) {
        target := res.expr_targets[base]
        if target >= 0 && res.symbols[target].kind == .Enum {
            eid := res.symbols[target].decl_index
            ety := out.enum_types[eid]
            out.expr_types[base] = ety
            out.expr_types[callee] = ety
            vname := lex.Text(source, tokens[field_tok])
            found := try out.types.ResolveVariant(
                a,
                eid,
                vname,
                tokens[field_tok].span,
                diags,
            ) else return TyError
            out.expr_variant[expr_id] = found.index
            if found.info.fields_len == 0 {
                try diags.Push(
                    .Types,
                    "E0305",
                    "payload-free variant is written without parentheses",
                    span,
                )
                for arg in ast.CallArgSlice(args_start, args_len) {
                    _ = try ExprType(a, out, source, tokens, ast, res, arg.value, none, diags)
                }
                return TyError
            }
            try CheckConstructArgs(
                a,
                out,
                source,
                tokens,
                ast,
                res,
                found.info.fields_start,
                found.info.fields_len,
                args_start,
                args_len,
                span,
                diags,
            )
            return ety
        }
    }

    callee_ty := try ExprType(a, out, source, tokens, ast, res, callee, none, diags)
    if callee_ty == TyError {
        for arg in ast.CallArgSlice(args_start, args_len) {
            _ = try ExprType(a, out, source, tokens, ast, res, arg.value, none, diags)
        }
        return TyError
    }
    match out.types.Get(callee_ty) {
        .Func(params_start, params_len, result) {
            for k in 0..args_len {
                arg := &ast.call_args[args_start + k]
                if arg.name_tok.IsSome() {
                    try diags.Push(
                        .Types,
                        "E0305",
                        "a function takes its arguments by position, not by name",
                        arg.span,
                    )
                    break
                }
            }
            if args_len != params_len {
                try diags.Push(.Types, "E0304", "wrong number of arguments", span)
                for k in 0..args_len {
                    arg := &ast.call_args[args_start + k]
                    if k < params_len {
                        param_ty := out.types.fn_params[params_start + k]
                        arg_ty := try ExprType(
                            a,
                            out,
                            source,
                            tokens,
                            ast,
                            res,
                            arg.value,
                            some(param_ty),
                            diags,
                        )
                        if arg_ty != TyError && arg_ty != param_ty {
                            try diags.Push(
                                .Types,
                                "E0301",
                                "argument type does not match parameter type",
                                ast.ExprSpan(arg.value),
                            )
                        }
                    } else {
                        _ = try ExprType(a, out, source, tokens, ast, res, arg.value, none, diags)
                    }
                }
                return TyError
            }
            for k in 0..args_len {
                arg := &ast.call_args[args_start + k]
                param_ty := out.types.fn_params[params_start + k]
                arg_ty := try ExprType(
                    a,
                    out,
                    source,
                    tokens,
                    ast,
                    res,
                    arg.value,
                    some(param_ty),
                    diags,
                )
                if arg_ty != TyError && arg_ty != param_ty {
                    try diags.Push(
                        .Types,
                        "E0301",
                        "argument type does not match parameter type",
                        ast.ExprSpan(arg.value),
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
    if ast.stmts[f0_s0] is .Bind(name_tok: _, type_id: _, init: some(init), mutable: _, span: _),
        ast.stmts[f1_s0] is .Return(keyword_tok: _, value: some(byte_expr), span: _) {
        local_sym := res.stmt_syms[f0_s0]
        Assert(typed.sym_types[local_sym] == TyInt)
        Assert(typed.expr_types[init] == TyInt)
        Assert(typed.expr_types[byte_expr] == TyU8)
        Assert(typed.types.Get(TyU8) is .Prim(kind: .U8))
    } else {
        Assert(false)
    }

    var tbl := try TypeTable.New(sys.arena)
    ref_ty := try tbl.InternRef(false, TyInt)
    Assert(tbl.Get(ref_ty) is .Ref(mutable: false, elem: TyInt))
    fn_params := [ref_ty, TyU8]
    fn_ty := try tbl.AddFunc(fn_params[..], TyBool)
    Assert(tbl.Get(fn_ty) is .Func(params_start: 0, params_len: 2, result: TyBool))
    Assert(tbl.fn_params[0] == ref_ty && tbl.fn_params[1] == TyU8)

    miss_file := try load.SourceFile.New(sys.arena, 0, "miss.mk", "F(): int { return missing }\n")
    miss_toks := try lex.ScanFile(sys.arena, &miss_file)
    var miss_diags := diag.DiagList.New(sys.arena)
    miss_ast := try parse.File(sys.arena, &miss_file, miss_toks[..], mut miss_diags)
    miss_res := try resolve.File(sys.arena, &miss_file, miss_toks[..], &miss_ast, mut miss_diags)
    _ = try File(sys.arena, &miss_file, miss_toks[..], &miss_ast, &miss_res, mut miss_diags)
    Assert(miss_diags.Len() == 1 && miss_diags.Items()[0].code == "E0201")
    Assert(miss_diags.EarliestPhase() is some(.Names))

    init_file := try load.SourceFile.New(sys.arena, 0, "init.mk", "F(): int { x := missing }")
    init_toks := try lex.ScanFile(sys.arena, &init_file)
    var init_diags := diag.DiagList.New(sys.arena)
    init_ast := try parse.File(sys.arena, &init_file, init_toks[..], mut init_diags)
    _ = try resolve.File(sys.arena, &init_file, init_toks[..], &init_ast, mut init_diags)
    Assert(init_diags.Len() == 1 && init_diags.Items()[0].code == "E0201")
    Assert(init_diags.EarliestPhase() is some(.Names))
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
        (src: "F(x: u8): bool { return (1 + 2) == x }\n", code: "E0301"),
        (src: "F(): u8 { return -(1) }\n", code: "E0308"),
        (src: "F(): i64 { return -(9_223_372_036_854_775_808) }\n", code: "E0303"),
        (src: "F(c: bool): int {\n    for {\n        if c { return 1 } else { return 2 }\n        break\n    }\n}\n", code: "E0805"),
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
}

test "struct fields, match exhaustiveness, export kinds, visibility, and E0601 match stage 0" (sys: &System) {
    g9b_cases := [
        (src: "Foo() {}\nF(): Foo { return 1 }\n", code: "E0301"),
        (src: "enum E {\n    A\n}\nF(e: E) { match e { e.A {} } }\n", code: "E0301"),
        (src: "enum E {\n    A\n}\nF(e: E) { match e { E.Unknown {} } }\n", code: "E0203"),
        (src: "enum E {\n    A\n}\nF(e: E) { match e { .a {} } }\n", code: "E0207"),
        (src: "Foo() {}\nBar(x: Foo) { _ = x }\n", code: "E0301"),
        (src: "enum E {\n    A\n}\nF(e: E) { match e { F.A {} } }\n", code: "E0301"),
        (src: "struct Pos {\n    x: i32\n    y: i32\n}\nShort(): Pos { return Pos(x: 1) }\n", code: "E0305"),
        (src: "enum Light {\n    Red\n    Green\n}\nCode(l: Light): int {\n    var n := 0\n    match l {\n        .Red { n = 1 }\n    }\n    return n\n}\n", code: "E0306"),
        (src: "linear struct Token {\n    id: int\n}\nexport struct Holder {\n    t: Token\n}\n", code: "E0410"),
        (src: "struct Secret {\n    n: int\n}\nexport Make(): Secret { return Secret(n: 1) }\n", code: "E0412"),
        (src: "export Pick(a: &i32, b: &i32, first: bool): &i32 {\n    if first { return a }\n    return b\n}\n", code: "E0601"),
        (src: "struct Node {\n    v: int\n}\nRead(n: &Node): int { return n.v }\nBump(n: mut Node): int { return Read(n) }\n", code: "E0301"),
        (src: "struct Node {\n    value: int\n    next: Node\n}\n", code: "E0907"),
        (src: "struct P {\n    x: i32\n}\nF(p: P): i32 { return p.y }\n", code: "E0203"),
        (src: "struct P {\n    x: i32\n}\nF(p: P): i32 {\n    P(z) := p\n    return z\n}\n", code: "E0309"),
        (src: "Wait(n: int): int { return n.await }\n", code: "E1204"),
    ]
    for c in g9b_cases {
        f := try load.SourceFile.New(sys.arena, 0, "g9b.mk", c.src)
        t := try lex.ScanFile(sys.arena, &f)
        var d := diag.DiagList.New(sys.arena)
        a := try parse.File(sys.arena, &f, t[..], mut d)
        r := try resolve.File(sys.arena, &f, t[..], &a, mut d)
        _ = try File(sys.arena, &f, t[..], &a, &r, mut d)
        Assert(d.Len() == 1 && d.Items()[0].code == c.code)
    }

    for ok_src in [
        "struct P {\n    x: i32\n}\nF(p: &&P): i32 { return p.x }\n",
        "enum S {\n    Dot\n    Circ(r: i32)\n}\nF(s: &S): i32 {\n    match s {\n        .Dot { return 0 }\n        .Circ(r) { return *r }\n    }\n}\n",
        "enum S {\n    Dot\n    Circ(r: i32)\n}\nF(s: mut S) {\n    match s {\n        .Dot {}\n        .Circ(r) { *r += 1 }\n    }\n}\n",
    ] {
        f := try load.SourceFile.New(sys.arena, 0, "g9b_ok.mk", ok_src)
        t := try lex.ScanFile(sys.arena, &f)
        var d := diag.DiagList.New(sys.arena)
        a := try parse.File(sys.arena, &f, t[..], mut d)
        r := try resolve.File(sys.arena, &f, t[..], &a, mut d)
        _ = try File(sys.arena, &f, t[..], &a, &r, mut d)
        Assert(!d.HasErrors())
    }
}
