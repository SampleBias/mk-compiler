import src.check
import src.load

export enum LocalKind {
    Return
    Param
    User
    Temp
}

export struct Local {
    export id: int
    export ty: int
    export kind: LocalKind
    export mutable: bool
    export sym: int
    export span: load.Span
}

export enum Proj {
    Deref
    Field(index: int)
    Downcast(variant: int)
}

export struct Place {
    export local: int
    export proj_start: int
    export proj_len: int
}

export LocalPlace(local: int): Place {
    return Place(local, proj_start: 0, proj_len: 0)
}

export enum UnOp {
    Neg
    Not
    BitNot
}

export enum BinOp {
    Add
    Sub
    Mul
    Div
    Rem
    AddWrap
    SubWrap
    MulWrap
    Shl
    Shr
    BitAnd
    BitOr
    BitXor
    Eq
    Ne
    Lt
    Le
    Gt
    Ge
}

export BinOp.IsCompare(self): bool {
    return match self {
        .Eq { true }
        .Ne { true }
        .Lt { true }
        .Le { true }
        .Gt { true }
        .Ge { true }
        _ { false }
    }
}

export enum Operand {
    Copy(place: Place)
    Move(place: Place)
    Extract(place: Place)
    ImmInt(ty: int, value: u64, negative: bool)
    ImmBool(value: bool)
    ImmTag(ty: int, variant: int)
}

export enum AggKind {
    Struct(decl_id: int)
    Enum(decl_id: int, variant: int)
}

export enum Rvalue {
    Use(op: Operand)
    Ref(mutable: bool, place: Place)
    Unary(op: UnOp, operand: Operand)
    Binary(op: BinOp, lhs: Operand, rhs: Operand)
    Aggregate(kind: AggKind, ty: int, ops_start: int, ops_len: int)
    Discriminant(place: Place)
}

export enum Stmt {
    Assign(place: Place, rvalue: Rvalue, span: load.Span)
    Consume(place: Place, span: load.Span)
    DiscardLinear(span: load.Span)
    ScopeEnd(local: int, span: load.Span)
}

export struct SwitchTarget {
    export value: int
    export block: int
}

export struct LoopInfo {
    export header: int
    export exit: int
}

export enum Terminator {
    Goto(target: int, span: load.Span)
    Branch(cond: Operand, then_block: int, else_block: int, span: load.Span)
    SwitchInt(
        discr: Operand,
        targets_start: int,
        targets_len: int,
        otherwise: int,
        span: load.Span,
    )
    Call(
        callee_sym: int,
        args_start: int,
        args_len: int,
        dest: ?Place,
        next_block: int,
        span: load.Span,
    )
    Return(span: load.Span)
    Unreachable(span: load.Span)
}

export view struct Block {
    export id: int
    export stmts: List[Stmt]
    export term: Terminator
}

export view struct Body {
    export func_id: int
    export func_sym: int
    export name: str
    export param_count: int
    export locals: List[Local]
    export blocks: List[Block]
    export projs: List[Proj]
    export operands: List[Operand]
    export switch_targets: List[SwitchTarget]
    export loops: List[LoopInfo]
    export span: load.Span
}

export view struct Program {
    export bodies: List[Body]
}

export error Invalid(code: str, block: int, stmt: int)

export Body.PlaceProjs(&self, place: Place): []Proj from self {
    return self.projs[place.proj_start..place.proj_start + place.proj_len]
}

/// Computes the type of a projected MIR place, checking M2, M4, and M11 invariants.
export PlaceType(
    body: &Body,
    place: Place,
    types: &check.TypeTable,
    block: int,
    stmt: int,
): Invalid!int {
    var cur := try CheckLocal(body, place.local, block, stmt)
    if place.proj_start < 0 || place.proj_len < 0 ||
        place.proj_start + place.proj_len > body.projs.Len() {
        fail Invalid(code: "M2", block, stmt)
    }
    var active_variant: ?int = none
    for p in body.PlaceProjs(place) {
        match p {
            .Deref {
                if active_variant.IsSome() { fail Invalid(code: "M4", block, stmt) }
                if types.Get(cur) is .Ref(mutable: _, elem) {
                    cur = elem
                } else {
                    fail Invalid(code: "M4", block, stmt)
                }
            }
            .Downcast(variant) {
                if active_variant.IsSome() { fail Invalid(code: "M4", block, stmt) }
                if types.Get(cur) is .Enum(decl_id) {
                    if variant < 0 || variant >= types.enums[decl_id].variants_len {
                        fail Invalid(code: "M2", block, stmt)
                    }
                    active_variant = some(variant)
                } else {
                    fail Invalid(code: "M4", block, stmt)
                }
            }
            .Field(index) {
                if v := active_variant {
                    if types.Get(cur) is .Enum(decl_id) {
                        vinfo := &types.variants[types.enums[decl_id].variants_start + v]
                        if index < 0 || index >= vinfo.fields_len {
                            fail Invalid(code: "M2", block, stmt)
                        }
                        cur = types.field_infos[vinfo.fields_start + index].ty
                        active_variant = none
                    } else {
                        fail Invalid(code: "M4", block, stmt)
                    }
                } else if types.Get(cur) is .Struct(decl_id) {
                    sinfo := &types.structs[decl_id]
                    if index < 0 || index >= sinfo.fields_len {
                        fail Invalid(code: "M2", block, stmt)
                    }
                    cur = types.field_infos[sinfo.fields_start + index].ty
                } else {
                    fail Invalid(code: "M4", block, stmt)
                }
            }
        }
    }
    if active_variant.IsSome() { fail Invalid(code: "M4", block, stmt) }
    if cur == check.TyError { fail Invalid(code: "M11", block, stmt) }
    return cur
}

/// Validates MIR invariants M1, M2, M4, M5, M11, and M12 on a lowered body.
export Validate(
    body: &Body,
    types: &check.TypeTable,
    sym_types: []int,
): Invalid!void {
    try CheckSpan(body.span, -1, -1)
    if body.blocks.Len() == 0 { fail Invalid(code: "M2", block: -1, stmt: -1) }
    if body.locals.Len() < 1 + body.param_count { fail Invalid(code: "M1", block: -1, stmt: -1) }
    if body.func_sym < 0 || body.func_sym >= sym_types.Len() {
        fail Invalid(code: "M1", block: -1, stmt: -1)
    }
    sig_id := sym_types[body.func_sym]
    match types.Get(sig_id) {
        .Func(params_start, params_len, result) {
            if params_len != body.param_count { fail Invalid(code: "M1", block: -1, stmt: -1) }
            ret_local := &body.locals[0]
            if ret_local.kind != .Return || ret_local.ty != result || ret_local.id != 0 {
                fail Invalid(code: "M1", block: -1, stmt: -1)
            }
            for k in 0..params_len {
                p := &body.locals[1 + k]
                if p.kind != .Param || p.id != 1 + k || p.ty != types.fn_params[params_start + k] {
                    fail Invalid(code: "M1", block: -1, stmt: -1)
                }
            }
        }
        _ { fail Invalid(code: "M1", block: -1, stmt: -1) }
    }

    for i in 0..body.locals.Len() {
        loc := &body.locals[i]
        if loc.id != i { fail Invalid(code: "M2", block: -1, stmt: -1) }
        if i > body.param_count && (loc.kind == .Return || loc.kind == .Param) {
            fail Invalid(code: "M1", block: -1, stmt: -1)
        }
        if loc.ty == check.TyError || loc.ty < 0 || loc.ty >= types.types.Len() {
            fail Invalid(code: "M11", block: -1, stmt: -1)
        }
        try CheckSpan(loc.span, -1, -1)
    }

    for bi in 0..body.blocks.Len() {
        blk := &body.blocks[bi]
        if blk.id != bi { fail Invalid(code: "M2", block: bi, stmt: -1) }
        for si in 0..blk.stmts.Len() {
            match blk.stmts[si] {
                .Assign(place, rvalue, span) {
                    try CheckSpan(span, bi, si)
                    dest_ty := try PlaceType(body, place, types, bi, si)
                    rv_ty := try CheckRvalue(body, types, rvalue, bi, si)
                    if dest_ty != rv_ty { fail Invalid(code: "M4", block: bi, stmt: si) }
                }
                .Consume(place, span) {
                    try CheckSpan(span, bi, si)
                    _ = try PlaceType(body, place, types, bi, si)
                }
                .DiscardLinear(span) { try CheckSpan(span, bi, si) }
                .ScopeEnd(local, span) {
                    try CheckSpan(span, bi, si)
                    _ = try CheckLocal(body, local, bi, si)
                }
            }
        }
        match blk.term {
            .Goto(target, span) {
                try CheckSpan(span, bi, -1)
                try CheckBlock(body, target, bi)
            }
            .Branch(cond, then_block, else_block, span) {
                try CheckSpan(span, bi, -1)
                cond_ty := try CheckOperand(body, types, cond, bi, -1)
                if cond_ty != check.TyBool { fail Invalid(code: "M4", block: bi, stmt: -1) }
                try CheckBlock(body, then_block, bi)
                try CheckBlock(body, else_block, bi)
            }
            .SwitchInt(discr, targets_start, targets_len, otherwise, span) {
                try CheckSpan(span, bi, -1)
                discr_ty := try CheckOperand(body, types, discr, bi, -1)
                if !check.IsIntegerType(discr_ty) { fail Invalid(code: "M4", block: bi, stmt: -1) }
                if targets_start < 0 || targets_len < 0 ||
                    targets_start + targets_len > body.switch_targets.Len() {
                    fail Invalid(code: "M2", block: bi, stmt: -1)
                }
                for ti in targets_start..targets_start + targets_len {
                    try CheckBlock(body, body.switch_targets[ti].block, bi)
                }
                try CheckBlock(body, otherwise, bi)
            }
            .Call(callee_sym, args_start, args_len, dest, next_block, span) {
                try CheckSpan(span, bi, -1)
                try CheckBlock(body, next_block, bi)
                if args_start < 0 || args_len < 0 || args_start + args_len > body.operands.Len() {
                    fail Invalid(code: "M2", block: bi, stmt: -1)
                }
                if callee_sym < 0 || callee_sym >= sym_types.Len() {
                    fail Invalid(code: "M5", block: bi, stmt: -1)
                }
                match types.Get(sym_types[callee_sym]) {
                    .Func(params_start, params_len, result) {
                        if args_len != params_len { fail Invalid(code: "M5", block: bi, stmt: -1) }
                        for k in 0..args_len {
                            arg_ty := try CheckOperand(
                                body,
                                types,
                                body.operands[args_start + k],
                                bi,
                                -1,
                            )
                            if arg_ty != types.fn_params[params_start + k] {
                                fail Invalid(code: "M5", block: bi, stmt: -1)
                            }
                        }
                        if d := dest {
                            dest_ty := try PlaceType(body, d, types, bi, -1)
                            if dest_ty != result { fail Invalid(code: "M5", block: bi, stmt: -1) }
                        } else if result != check.TyVoid {
                            fail Invalid(code: "M5", block: bi, stmt: -1)
                        }
                    }
                    _ { fail Invalid(code: "M5", block: bi, stmt: -1) }
                }
            }
            .Return(span) { try CheckSpan(span, bi, -1) }
            .Unreachable(span) { try CheckSpan(span, bi, -1) }
        }
    }
}

CheckSpan(span: load.Span, block: int, stmt: int): Invalid!void {
    if span.file < 0 || span.start < 0 || span.end < span.start {
        fail Invalid(code: "M12", block, stmt)
    }
}

CheckBlock(body: &Body, target: int, block: int): Invalid!void {
    if target < 0 || target >= body.blocks.Len() { fail Invalid(code: "M2", block, stmt: -1) }
}

CheckLocal(body: &Body, local: int, block: int, stmt: int): Invalid!int {
    if local < 0 || local >= body.locals.Len() { fail Invalid(code: "M2", block, stmt) }
    ty := body.locals[local].ty
    if ty == check.TyError { fail Invalid(code: "M11", block, stmt) }
    return ty
}

CheckOperand(
    body: &Body,
    types: &check.TypeTable,
    op: Operand,
    block: int,
    stmt: int,
): Invalid!int {
    return match op {
        .Copy(place) { try PlaceType(body, place, types, block, stmt) }
        .Move(place) { try PlaceType(body, place, types, block, stmt) }
        .Extract(place) { try PlaceType(body, place, types, block, stmt) }
        .ImmInt(ty, value: _, negative: _) {
            if !check.IsIntegerType(ty) { fail Invalid(code: "M11", block, stmt) }
            ty
        }
        .ImmBool(value: _) { check.TyBool }
        .ImmTag(ty, variant) {
            if types.Get(ty) is .Enum(decl_id) {
                if variant < 0 || variant >= types.enums[decl_id].variants_len {
                    fail Invalid(code: "M2", block, stmt)
                }
                ty
            } else {
                fail Invalid(code: "M4", block, stmt)
            }
        }
    }
}

CheckRvalue(
    body: &Body,
    types: &check.TypeTable,
    rv: Rvalue,
    block: int,
    stmt: int,
): Invalid!int {
    return match rv {
        .Use(op) { try CheckOperand(body, types, op, block, stmt) }
        .Ref(mutable, place) {
            elem := try PlaceType(body, place, types, block, stmt)
            var found := -1
            for i in 0..types.types.Len() {
                if types.types[i] is .Ref(mutable: m, elem: e), m == mutable && e == elem {
                    found = i
                    break
                }
            }
            if found < 0 { fail Invalid(code: "M4", block, stmt) }
            found
        }
        .Unary(op, operand) {
            ty := try CheckOperand(body, types, operand, block, stmt)
            match op {
                .Neg {
                    if !check.IsSignedType(ty) { fail Invalid(code: "M4", block, stmt) }
                    ty
                }
                .Not {
                    if ty != check.TyBool { fail Invalid(code: "M4", block, stmt) }
                    check.TyBool
                }
                .BitNot {
                    if !check.IsIntegerType(ty) { fail Invalid(code: "M4", block, stmt) }
                    ty
                }
            }
        }
        .Binary(op, lhs, rhs) {
            lt := try CheckOperand(body, types, lhs, block, stmt)
            rt := try CheckOperand(body, types, rhs, block, stmt)
            if op == .Shl || op == .Shr {
                if !check.IsIntegerType(lt) || !check.IsIntegerType(rt) {
                    fail Invalid(code: "M4", block, stmt)
                }
                lt
            } else {
                if lt != rt { fail Invalid(code: "M4", block, stmt) }
                if op == .Eq || op == .Ne {
                    if lt != check.TyBool && !check.IsIntegerType(lt) && !types.IsPayloadFreeEnum(lt) {
                        fail Invalid(code: "M4", block, stmt)
                    }
                    check.TyBool
                } else {
                    if !check.IsIntegerType(lt) { fail Invalid(code: "M4", block, stmt) }
                    if op.IsCompare() { check.TyBool } else { lt }
                }
            }
        }
        .Aggregate(kind, ty, ops_start, ops_len) {
            if ops_start < 0 || ops_len < 0 || ops_start + ops_len > body.operands.Len() {
                fail Invalid(code: "M2", block, stmt)
            }
            match kind {
                .Struct(decl_id) {
                    if types.Get(ty) is .Struct(decl_id: sid), sid == decl_id {} else {
                        fail Invalid(code: "M4", block, stmt)
                    }
                    sinfo := &types.structs[decl_id]
                    if ops_len != sinfo.fields_len { fail Invalid(code: "M4", block, stmt) }
                    for k in 0..ops_len {
                        op_ty := try CheckOperand(
                            body,
                            types,
                            body.operands[ops_start + k],
                            block,
                            stmt,
                        )
                        if op_ty != types.field_infos[sinfo.fields_start + k].ty {
                            fail Invalid(code: "M4", block, stmt)
                        }
                    }
                    ty
                }
                .Enum(decl_id, variant) {
                    if types.Get(ty) is .Enum(decl_id: eid), eid == decl_id {} else {
                        fail Invalid(code: "M4", block, stmt)
                    }
                    einfo := &types.enums[decl_id]
                    if variant < 0 || variant >= einfo.variants_len {
                        fail Invalid(code: "M2", block, stmt)
                    }
                    vinfo := &types.variants[einfo.variants_start + variant]
                    if ops_len != vinfo.fields_len { fail Invalid(code: "M4", block, stmt) }
                    for k in 0..ops_len {
                        op_ty := try CheckOperand(
                            body,
                            types,
                            body.operands[ops_start + k],
                            block,
                            stmt,
                        )
                        if op_ty != types.field_infos[vinfo.fields_start + k].ty {
                            fail Invalid(code: "M4", block, stmt)
                        }
                    }
                    ty
                }
            }
        }
        .Discriminant(place) {
            pty := try PlaceType(body, place, types, block, stmt)
            if !(types.Get(pty) is .Enum(decl_id: _)) { fail Invalid(code: "M4", block, stmt) }
            check.TyInt
        }
    }
}

/// Formats a MIR body as deterministic human-readable text for tests and diagnostics.
export Print(a: &Arena, body: &Body, types: &check.TypeTable): OutOfMemory!str from a {
    var text := Text.New(a)
    try {
        text.Push("fn ")
        text.Push(body.name)
        text.Push("(")
    }
    for k in 0..body.param_count {
        if k > 0 { try text.Push(", ") }
        p := &body.locals[1 + k]
        try {
            PushLocal(mut text, p.id)
            text.Push(": ")
            text.Push(types.Label(p.ty))
        }
    }
    ret_ty := if body.locals.Len() > 0 { types.Label(body.locals[0].ty) } else { "void" }
    try {
        text.Push("): ")
        text.Push(ret_ty)
        text.Push(" {\n")
    }
    for loc in &body.locals {
        try {
            text.Push("  ")
            PushLocal(mut text, loc.id)
            text.Push(": ")
            text.Push(types.Label(loc.ty))
            text.Push(" // ")
            text.Push(LocalKindLabel(loc.kind))
        }
        if loc.mutable { try text.Push(" var") }
        try text.Push("\n")
    }
    for blk in &body.blocks {
        try {
            text.Push("  bb")
            PushInt(mut text, blk.id)
            text.Push(":\n")
        }
        for stmt in &blk.stmts {
            match *stmt {
                .Assign(place, rvalue, span: _) {
                    try {
                        text.Push("    ")
                        PushPlace(mut text, body, place)
                        text.Push(" = ")
                        PushRvalue(mut text, body, types, rvalue)
                        text.Push("\n")
                    }
                }
                .Consume(place, span: _) {
                    try {
                        text.Push("    consume ")
                        PushPlace(mut text, body, place)
                        text.Push("\n")
                    }
                }
                .DiscardLinear(span: _) { try text.Push("    discard_linear\n") }
                .ScopeEnd(local, span: _) {
                    try {
                        text.Push("    scope_end ")
                        PushLocal(mut text, local)
                        text.Push("\n")
                    }
                }
            }
        }
        try {
            text.Push("    ")
            PushTerm(mut text, body, blk.term)
            text.Push("\n")
        }
    }
    try text.Push("}\n")
    return text.Done()
}

LocalKindLabel(kind: LocalKind): str {
    return match kind {
        .Return { "return" }
        .Param { "param" }
        .User { "user" }
        .Temp { "temp" }
    }
}

UnOpLabel(op: UnOp): str {
    return match op {
        .Neg { "Neg" }
        .Not { "Not" }
        .BitNot { "BitNot" }
    }
}

BinOpLabel(op: BinOp): str {
    return match op {
        .Add { "Add" }
        .Sub { "Sub" }
        .Mul { "Mul" }
        .Div { "Div" }
        .Rem { "Rem" }
        .AddWrap { "AddWrap" }
        .SubWrap { "SubWrap" }
        .MulWrap { "MulWrap" }
        .Shl { "Shl" }
        .Shr { "Shr" }
        .BitAnd { "BitAnd" }
        .BitOr { "BitOr" }
        .BitXor { "BitXor" }
        .Eq { "Eq" }
        .Ne { "Ne" }
        .Lt { "Lt" }
        .Le { "Le" }
        .Gt { "Gt" }
        .Ge { "Ge" }
    }
}

PushInt(text: mut Text, value: int): OutOfMemory!void {
    var w := text.Writer()
    value.Format(mut w) else fail OutOfMemory
}

PushU64(text: mut Text, value: u64): OutOfMemory!void {
    var w := text.Writer()
    value.Format(mut w) else fail OutOfMemory
}

PushLocal(text: mut Text, id: int): OutOfMemory!void {
    try text.Push("_")
    try PushInt(text, id)
}

PushPlace(text: mut Text, body: &Body, place: Place): OutOfMemory!void {
    try PushLocal(text, place.local)
    for p in body.PlaceProjs(place) {
        match p {
            .Deref { try text.Push(".*") }
            .Field(index) {
                try text.Push(".")
                try PushInt(text, index)
            }
            .Downcast(variant) {
                try text.Push(" as #")
                try PushInt(text, variant)
            }
        }
    }
}

PushOperand(text: mut Text, body: &Body, op: Operand): OutOfMemory!void {
    match op {
        .Copy(place) { try PushPlace(text, body, place) }
        .Move(place) {
            try text.Push("move ")
            try PushPlace(text, body, place)
        }
        .Extract(place) {
            try text.Push("extract ")
            try PushPlace(text, body, place)
        }
        .ImmInt(ty: _, value, negative) {
            if negative { try text.Push("-") }
            try PushU64(text, value)
        }
        .ImmBool(value) { try text.Push(if value { "true" } else { "false" }) }
        .ImmTag(ty: _, variant) {
            try text.Push("tag#")
            try PushInt(text, variant)
        }
    }
}

PushRvalue(text: mut Text, body: &Body, types: &check.TypeTable, rv: Rvalue): OutOfMemory!void {
    match rv {
        .Use(op) { try PushOperand(text, body, op) }
        .Ref(mutable, place) {
            try text.Push(if mutable { "mut " } else { "&" })
            try PushPlace(text, body, place)
        }
        .Unary(op, operand) {
            try {
                text.Push(UnOpLabel(op))
                text.Push("(")
                PushOperand(text, body, operand)
                text.Push(")")
            }
        }
        .Binary(op, lhs, rhs) {
            try {
                text.Push(BinOpLabel(op))
                text.Push("(")
                PushOperand(text, body, lhs)
                text.Push(", ")
                PushOperand(text, body, rhs)
                text.Push(")")
            }
        }
        .Aggregate(kind, ty: _, ops_start, ops_len) {
            match kind {
                .Struct(decl_id) { try text.Push(types.structs[decl_id].name) }
                .Enum(decl_id, variant) {
                    vinfo := &types.variants[types.enums[decl_id].variants_start + variant]
                    try {
                        text.Push(types.enums[decl_id].name)
                        text.Push(".")
                        text.Push(vinfo.name)
                    }
                }
            }
            try text.Push("(")
            for k in 0..ops_len {
                if k > 0 { try text.Push(", ") }
                try PushOperand(text, body, body.operands[ops_start + k])
            }
            try text.Push(")")
        }
        .Discriminant(place) {
            try {
                text.Push("discr(")
                PushPlace(text, body, place)
                text.Push(")")
            }
        }
    }
}

PushTerm(text: mut Text, body: &Body, term: Terminator): OutOfMemory!void {
    match term {
        .Goto(target, span: _) {
            try text.Push("goto bb")
            try PushInt(text, target)
        }
        .Branch(cond, then_block, else_block, span: _) {
            try {
                text.Push("branch ")
                PushOperand(text, body, cond)
                text.Push(" ? bb")
                PushInt(text, then_block)
                text.Push(" : bb")
                PushInt(text, else_block)
            }
        }
        .SwitchInt(discr, targets_start, targets_len, otherwise, span: _) {
            try {
                text.Push("switch ")
                PushOperand(text, body, discr)
                text.Push(" [")
            }
            for k in 0..targets_len {
                if k > 0 { try text.Push(", ") }
                t := body.switch_targets[targets_start + k]
                try {
                    PushInt(text, t.value)
                    text.Push(": bb")
                    PushInt(text, t.block)
                }
            }
            try {
                text.Push(", _: bb")
                PushInt(text, otherwise)
                text.Push("]")
            }
        }
        .Call(callee_sym, args_start, args_len, dest, next_block, span: _) {
            if d := dest {
                try PushPlace(text, body, d)
                try text.Push(" = ")
            }
            try {
                text.Push("call sym#")
                PushInt(text, callee_sym)
                text.Push("(")
            }
            for k in 0..args_len {
                if k > 0 { try text.Push(", ") }
                try PushOperand(text, body, body.operands[args_start + k])
            }
            try text.Push(") -> bb")
            try PushInt(text, next_block)
        }
        .Return(span: _) { try text.Push("return") }
        .Unreachable(span: _) { try text.Push("unreachable") }
    }
}

test "Validate accepts well-formed MIR and catches M1, M2, M4, M5, M11, and M12 violations" (sys: &System) {
    var types := try check.TypeTable.New(sys.arena)
    params := [check.TyInt]
    fn_ty := try types.AddFunc(params[..], check.TyInt)
    sym_types := [fn_ty]
    span := load.Span(file: 0, start: 0, end: 1)

    var locals := List[Local].New(sys.arena)
    try locals.Push(Local(id: 0, ty: check.TyInt, kind: .Return, mutable: true, sym: -1, span))
    try locals.Push(Local(id: 1, ty: check.TyInt, kind: .Param, mutable: false, sym: 1, span))
    var stmts := List[Stmt].New(sys.arena)
    try stmts.Push(.Assign(
        place: LocalPlace(0),
        rvalue: .Binary(
            op: .Add,
            lhs: .Copy(place: LocalPlace(1)),
            rhs: .ImmInt(ty: check.TyInt, value: 1, negative: false),
        ),
        span,
    ))
    var blocks := List[Block].New(sys.arena)
    try blocks.Push(Block(id: 0, stmts, term: .Return(span)))
    var body := Body(
        func_id: 0,
        func_sym: 0,
        name: "Inc",
        param_count: 1,
        locals,
        blocks,
        projs: List[Proj].New(sys.arena),
        operands: List[Operand].New(sys.arena),
        switch_targets: List[SwitchTarget].New(sys.arena),
        loops: List[LoopInfo].New(sys.arena),
        span,
    )
    try Validate(&body, &types, sym_types[..])
    printed := try Print(sys.arena, &body, &types)
    Assert(printed == "fn Inc(_1: int): int {\n  _0: int // return var\n  _1: int // param\n  bb0:\n    _0 = Add(_1, 1)\n    return\n}\n")

    // M4: assigning bool into int local.
    body.blocks[0].stmts[0] = .Assign(
        place: LocalPlace(0),
        rvalue: .Use(op: .ImmBool(value: true)),
        span,
    )
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M4", block: 0, stmt: 0)))

    // M2: out-of-range goto target.
    body.blocks[0].stmts[0] = .Assign(
        place: LocalPlace(0),
        rvalue: .Use(op: .Copy(place: LocalPlace(1))),
        span,
    )
    body.blocks[0].term = .Goto(target: 99, span)
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M2", block: 0, stmt: -1)))

    // M5: wrong call argument count.
    body.blocks[0].term = .Call(
        callee_sym: 0,
        args_start: 0,
        args_len: 0,
        dest: some(LocalPlace(0)),
        next_block: 0,
        span,
    )
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M5", block: 0, stmt: -1)))

    // M11: TyError in local.
    body.blocks[0].term = .Return(span)
    try body.locals.Push(Local(
        id: 2,
        ty: check.TyError,
        kind: .Temp,
        mutable: true,
        sym: -1,
        span,
    ))
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M11", block: -1, stmt: -1)))

    // M1: return local type mismatch.
    body.locals.Truncate(2)
    body.locals[0] = Local(id: 0, ty: check.TyBool, kind: .Return, mutable: true, sym: -1, span)
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M1", block: -1, stmt: -1)))

    // M12: invalid span (end < start).
    body.locals[0] = Local(id: 0, ty: check.TyInt, kind: .Return, mutable: true, sym: -1, span)
    bad_span := load.Span(file: 0, start: 5, end: 2)
    body.blocks[0].stmts[0] = .Assign(
        place: LocalPlace(0),
        rvalue: .Use(op: .Copy(place: LocalPlace(1))),
        span: bad_span,
    )
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M12", block: 0, stmt: 0)))
}
