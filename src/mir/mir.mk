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
    Copy(local: int)
    ImmInt(ty: int, value: u64, negative: bool)
    ImmBool(value: bool)
}

export enum Rvalue {
    Use(op: Operand)
    Unary(op: UnOp, operand: Operand)
    Binary(op: BinOp, lhs: Operand, rhs: Operand)
}

export enum Stmt {
    Assign(local: int, rvalue: Rvalue, span: load.Span)
    ScopeEnd(local: int, span: load.Span)
}

export enum Terminator {
    Goto(target: int, span: load.Span)
    Branch(cond: Operand, then_block: int, else_block: int, span: load.Span)
    Call(
        callee_sym: int,
        args_start: int,
        args_len: int,
        dest: ?int,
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
    export call_args: List[Operand]
    export span: load.Span
}

export view struct Program {
    export bodies: List[Body]
}

export error Invalid(code: str, block: int, stmt: int)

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
                .Assign(local, rvalue, span) {
                    try CheckSpan(span, bi, si)
                    dest_ty := try CheckLocal(body, local, bi, si)
                    rv_ty := try CheckRvalue(body, rvalue, bi, si)
                    if dest_ty != rv_ty { fail Invalid(code: "M4", block: bi, stmt: si) }
                }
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
                cond_ty := try CheckOperand(body, cond, bi, -1)
                if cond_ty != check.TyBool { fail Invalid(code: "M4", block: bi, stmt: -1) }
                try CheckBlock(body, then_block, bi)
                try CheckBlock(body, else_block, bi)
            }
            .Call(callee_sym, args_start, args_len, dest, next_block, span) {
                try CheckSpan(span, bi, -1)
                try CheckBlock(body, next_block, bi)
                if args_start < 0 || args_len < 0 || args_start + args_len > body.call_args.Len() {
                    fail Invalid(code: "M2", block: bi, stmt: -1)
                }
                if callee_sym < 0 || callee_sym >= sym_types.Len() {
                    fail Invalid(code: "M5", block: bi, stmt: -1)
                }
                match types.Get(sym_types[callee_sym]) {
                    .Func(params_start, params_len, result) {
                        if args_len != params_len { fail Invalid(code: "M5", block: bi, stmt: -1) }
                        for k in 0..args_len {
                            arg_ty := try CheckOperand(body, body.call_args[args_start + k], bi, -1)
                            if arg_ty != types.fn_params[params_start + k] {
                                fail Invalid(code: "M5", block: bi, stmt: -1)
                            }
                        }
                        if d := dest {
                            dest_ty := try CheckLocal(body, d, bi, -1)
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

CheckOperand(body: &Body, op: Operand, block: int, stmt: int): Invalid!int {
    return match op {
        .Copy(local) { try CheckLocal(body, local, block, stmt) }
        .ImmInt(ty, value: _, negative: _) {
            if !check.IsIntegerType(ty) { fail Invalid(code: "M11", block, stmt) }
            ty
        }
        .ImmBool(value: _) { check.TyBool }
    }
}

CheckRvalue(body: &Body, rv: Rvalue, block: int, stmt: int): Invalid!int {
    return match rv {
        .Use(op) { try CheckOperand(body, op, block, stmt) }
        .Unary(op, operand) {
            ty := try CheckOperand(body, operand, block, stmt)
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
            lt := try CheckOperand(body, lhs, block, stmt)
            rt := try CheckOperand(body, rhs, block, stmt)
            if op == .Shl || op == .Shr {
                if !check.IsIntegerType(lt) || !check.IsIntegerType(rt) {
                    fail Invalid(code: "M4", block, stmt)
                }
                lt
            } else {
                if lt != rt { fail Invalid(code: "M4", block, stmt) }
                if op == .Eq || op == .Ne {
                    if lt != check.TyBool && !check.IsIntegerType(lt) {
                        fail Invalid(code: "M4", block, stmt)
                    }
                    check.TyBool
                } else {
                    if !check.IsIntegerType(lt) { fail Invalid(code: "M4", block, stmt) }
                    if op.IsCompare() { check.TyBool } else { lt }
                }
            }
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
                .Assign(local, rvalue, span: _) {
                    try {
                        text.Push("    ")
                        PushLocal(mut text, local)
                        text.Push(" = ")
                        PushRvalue(mut text, rvalue)
                        text.Push("\n")
                    }
                }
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

PushOperand(text: mut Text, op: Operand): OutOfMemory!void {
    match op {
        .Copy(local) { try PushLocal(text, local) }
        .ImmInt(ty: _, value, negative) {
            if negative { try text.Push("-") }
            try PushU64(text, value)
        }
        .ImmBool(value) { try text.Push(if value { "true" } else { "false" }) }
    }
}

PushRvalue(text: mut Text, rv: Rvalue): OutOfMemory!void {
    match rv {
        .Use(op) { try PushOperand(text, op) }
        .Unary(op, operand) {
            try {
                text.Push(UnOpLabel(op))
                text.Push("(")
                PushOperand(text, operand)
                text.Push(")")
            }
        }
        .Binary(op, lhs, rhs) {
            try {
                text.Push(BinOpLabel(op))
                text.Push("(")
                PushOperand(text, lhs)
                text.Push(", ")
                PushOperand(text, rhs)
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
                PushOperand(text, cond)
                text.Push(" ? bb")
                PushInt(text, then_block)
                text.Push(" : bb")
                PushInt(text, else_block)
            }
        }
        .Call(callee_sym, args_start, args_len, dest, next_block, span: _) {
            if d := dest {
                try PushLocal(text, d)
                try text.Push(" = ")
            }
            try {
                text.Push("call sym#")
                PushInt(text, callee_sym)
                text.Push("(")
            }
            for k in 0..args_len {
                if k > 0 { try text.Push(", ") }
                try PushOperand(text, body.call_args[args_start + k])
            }
            try text.Push(") -> bb")
            try PushInt(text, next_block)
        }
        .Return(span: _) { try text.Push("return") }
        .Unreachable(span: _) { try text.Push("unreachable") }
    }
}

test "Validate accepts well-formed MIR and catches M1, M2, M4, M5, and M11 violations" (sys: &System) {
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
        local: 0,
        rvalue: .Binary(
            op: .Add,
            lhs: .Copy(local: 1),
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
        call_args: List[Operand].New(sys.arena),
        span,
    )
    try Validate(&body, &types, sym_types[..])
    printed := try Print(sys.arena, &body, &types)
    Assert(printed == "fn Inc(_1: int): int {\n  _0: int // return var\n  _1: int // param\n  bb0:\n    _0 = Add(_1, 1)\n    return\n}\n")

    // M4: assigning bool into int local.
    body.blocks[0].stmts[0] = .Assign(local: 0, rvalue: .Use(op: .ImmBool(value: true)), span)
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M4", block: 0, stmt: 0)))

    // M2: out-of-range goto target.
    body.blocks[0].stmts[0] = .Assign(local: 0, rvalue: .Use(op: .Copy(local: 1)), span)
    body.blocks[0].term = .Goto(target: 99, span)
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M2", block: 0, stmt: -1)))

    // M5: wrong call argument count.
    body.blocks[0].term = .Call(
        callee_sym: 0,
        args_start: 0,
        args_len: 0,
        dest: some(0),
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
    body.blocks[0].stmts[0] = .Assign(local: 0, rvalue: .Use(op: .Copy(local: 1)), span: bad_span)
    Assert(Validate(&body, &types, sym_types[..]) is err(Invalid(code: "M12", block: 0, stmt: 0)))
}
