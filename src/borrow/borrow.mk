import src.check
import src.diag
import src.lex
import src.load
import src.lower
import src.mir
import src.parse
import src.resolve

/// Checks MIR definite initialization (E0403) and binding immutability (E0404) over reachable CFG paths.
export File(
    a: &Arena,
    prog: &mir.Program,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    for body in &prog.bodies {
        try CheckBody(a, body, diags)
    }
}

CheckBody(a: &Arena, body: &mir.Body, diags: mut diag.DiagList): OutOfMemory!void {
    n_blocks := body.blocks.Len()
    n_locals := body.locals.Len()
    if n_blocks == 0 { return }

    // Dead blocks are skipped so unreachable code cannot trigger E0403/E0404.
    var reachable := List[bool].New(a)
    try reachable.Resize(n_blocks, false)
    var queue := List[int].New(a)
    reachable[0] = true
    try queue.Push(0)
    var head := 0
    for head < queue.Len() {
        bi := queue[head]
        head += 1
        match body.blocks[bi].term {
            .Goto(target, span: _) {
                if !reachable[target] {
                    reachable[target] = true
                    try queue.Push(target)
                }
            }
            .Branch(cond: _, then_block, else_block, span: _) {
                if !reachable[then_block] {
                    reachable[then_block] = true
                    try queue.Push(then_block)
                }
                if !reachable[else_block] {
                    reachable[else_block] = true
                    try queue.Push(else_block)
                }
            }
            .Call(callee_sym: _, args_start: _, args_len: _, dest: _, next_block, span: _) {
                if !reachable[next_block] {
                    reachable[next_block] = true
                    try queue.Push(next_block)
                }
            }
            _ {}
        }
    }

    var preds := List[List[int]].New(a)
    for _ in 0..n_blocks {
        try preds.Push(List[int].New(a))
    }
    for bi in 0..n_blocks {
        if !reachable[bi] { continue }
        match body.blocks[bi].term {
            .Goto(target, span: _) { try preds[target].Push(bi) }
            .Branch(cond: _, then_block, else_block, span: _) {
                try preds[then_block].Push(bi)
                try preds[else_block].Push(bi)
            }
            .Call(callee_sym: _, args_start: _, args_len: _, dest: _, next_block, span: _) {
                try preds[next_block].Push(bi)
            }
            _ {}
        }
    }

    var must_in := List[List[bool]].New(a)
    var must_out := List[List[bool]].New(a)
    var may_in := List[List[bool]].New(a)
    var may_out := List[List[bool]].New(a)
    for bi in 0..n_blocks {
        var mi := List[bool].New(a)
        var mo := List[bool].New(a)
        var yi := List[bool].New(a)
        var yo := List[bool].New(a)
        // Non-entry must_init starts at top (true) so back-edges intersect cleanly.
        init_must := bi != 0
        try {
            mi.Resize(n_locals, init_must)
            mo.Resize(n_locals, init_must)
            yi.Resize(n_locals, false)
            yo.Resize(n_locals, false)
        }
        if bi == 0 {
            for li in 0..n_locals {
                loc := &body.locals[li]
                if loc.kind == .Param || (loc.kind == .Return && loc.ty == check.TyVoid) {
                    mi[li] = true
                    yi[li] = true
                }
            }
        }
        try {
            must_in.Push(mi)
            must_out.Push(mo)
            may_in.Push(yi)
            may_out.Push(yo)
        }
    }

    var changed := true
    for changed {
        changed = false
        for bi in 0..n_blocks {
            if !reachable[bi] { continue }
            if bi != 0 {
                for li in 0..n_locals {
                    var new_must := true
                    var new_may := false
                    for p in &preds[bi] {
                        if !must_out[*p][li] { new_must = false }
                        if may_out[*p][li] { new_may = true }
                    }
                    if must_in[bi][li] != new_must {
                        must_in[bi][li] = new_must
                        changed = true
                    }
                    if may_in[bi][li] != new_may {
                        may_in[bi][li] = new_may
                        changed = true
                    }
                }
            }
            for li in 0..n_locals {
                var m := must_in[bi][li]
                var y := may_in[bi][li]
                for stmt in &body.blocks[bi].stmts {
                    match *stmt {
                        .Assign(local, rvalue: _, span: _) {
                            if local == li {
                                m = true
                                y = true
                            }
                        }
                        .ScopeEnd(local, span: _) {
                            if local == li {
                                m = false
                                y = false
                            }
                        }
                    }
                }
                if body.blocks[bi].term is .Call(
                    callee_sym: _,
                    args_start: _,
                    args_len: _,
                    dest: some(d),
                    next_block: _,
                    span: _,
                ), d == li {
                    m = true
                    y = true
                }
                if must_out[bi][li] != m {
                    must_out[bi][li] = m
                    changed = true
                }
                if may_out[bi][li] != y {
                    may_out[bi][li] = y
                    changed = true
                }
            }
        }
    }

    var cur_must := List[bool].New(a)
    var cur_may := List[bool].New(a)
    try cur_must.Resize(n_locals, false)
    try cur_may.Resize(n_locals, false)
    for bi in 0..n_blocks {
        if !reachable[bi] { continue }
        for li in 0..n_locals {
            cur_must[li] = must_in[bi][li]
            cur_may[li] = may_in[bi][li]
        }
        blk := &body.blocks[bi]
        for stmt in &blk.stmts {
            match *stmt {
                .Assign(local, rvalue, span) {
                    try CheckRvalueRead(body, &cur_must, rvalue, span, diags)
                    try CheckWrite(body, &cur_may, local, span, diags)
                    cur_must[local] = true
                    cur_may[local] = true
                }
                .ScopeEnd(local, span: _) {
                    cur_must[local] = false
                    cur_may[local] = false
                }
            }
        }
        match blk.term {
            .Branch(cond, then_block: _, else_block: _, span) {
                try CheckOperandRead(body, &cur_must, cond, span, diags)
            }
            .Call(callee_sym: _, args_start, args_len, dest, next_block: _, span) {
                for k in 0..args_len {
                    try CheckOperandRead(
                        body,
                        &cur_must,
                        body.call_args[args_start + k],
                        span,
                        diags,
                    )
                }
                if d := dest {
                    try CheckWrite(body, &cur_may, d, span, diags)
                }
            }
            _ {}
        }
    }
}

CheckOperandRead(
    body: &mir.Body,
    must_init: &List[bool],
    op: mir.Operand,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    if op is .Copy(local) {
        loc := &body.locals[local]
        if loc.kind == .User && !must_init[local] {
            try diags.Push(.Flow, "E0403", "use of possibly uninitialized local", span)
        }
    }
}

CheckRvalueRead(
    body: &mir.Body,
    must_init: &List[bool],
    rv: mir.Rvalue,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    match rv {
        .Use(op) { try CheckOperandRead(body, must_init, op, span, diags) }
        .Unary(op: _, operand) { try CheckOperandRead(body, must_init, operand, span, diags) }
        .Binary(op: _, lhs, rhs) {
            try CheckOperandRead(body, must_init, lhs, span, diags)
            try CheckOperandRead(body, must_init, rhs, span, diags)
        }
    }
}

CheckWrite(
    body: &mir.Body,
    may_init: &List[bool],
    local: int,
    span: load.Span,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    loc := &body.locals[local]
    if (loc.kind == .User || loc.kind == .Param) && !loc.mutable && may_init[local] {
        try diags.Push(.Flow, "E0404", "binding is not var and is already assigned", span)
    }
}

RunPipeline(a: &Arena, src: str): OutOfMemory!diag.DiagList from a {
    file := try load.SourceFile.New(a, 0, "flow.mk", src)
    tokens := try lex.ScanFile(a, &file)
    var diags := diag.DiagList.New(a)
    ast := try parse.File(a, &file, tokens[..], mut diags)
    if diags.HasErrors() { return diags }
    res := try resolve.File(a, &file, tokens[..], &ast, mut diags)
    if diags.HasErrors() { return diags }
    typed := try check.File(a, &file, tokens[..], &ast, &res, mut diags)
    if diags.HasErrors() { return diags }
    prog := lower.File(a, &file, tokens[..], &ast, &res, &typed) else e {
        match e {
            OutOfMemory { fail OutOfMemory }
            _ {
                Assert(false)
                return diags
            }
        }
    }
    try File(a, &prog, mut diags)
    return diags
}

test "MIR dataflow checks E0403 uninitialized reads and dead-code reachability" (sys: &System) {
    uninit := try RunPipeline(
        sys.arena,
        "Pick(c: bool): int {\n    y: int\n    if c { y = 1 }\n    return y\n}\n",
    )
    Assert(uninit.Len() == 1 && uninit.Items()[0].code == "E0403")
    Assert(uninit.EarliestPhase() is some(.Flow))

    both := try RunPipeline(
        sys.arena,
        "Pick(c: bool): int {\n    y: int\n    if c { y = 1 } else { y = 2 }\n    return y\n}\n",
    )
    Assert(!both.HasErrors())

    dead := try RunPipeline(
        sys.arena,
        "Pick(c: bool): int {\n    y: int\n    if c { return 1 } else { return 2 }\n    return y\n}\n",
    )
    Assert(!dead.HasErrors())

    discard_uninit := try RunPipeline(sys.arena, "F() {\n    y: int\n    _ = y\n}\n")
    Assert(discard_uninit.Len() == 1 && discard_uninit.Items()[0].code == "E0403")

    const_if := try RunPipeline(
        sys.arena,
        "F(): int {\n    y: int\n    if true { y = 1 }\n    if false { y = 2 }\n    return y\n}\n",
    )
    Assert(!const_if.HasErrors())
}

test "MIR dataflow checks E0404 on immutable locals, parameters, loops, and compound assigns" (sys: &System) {
    cases := [
        "Reset(): int {\n    n := 1\n    n = 2\n    return n\n}\n",
        "F(n: int): int {\n    n = 2\n    return n\n}\n",
        "F(c: bool): int {\n    y: int\n    y = 1\n    if c { y = 2 }\n    return y\n}\n",
        "F(): int {\n    x := 1\n    x += 2\n    return x\n}\n",
        "F(c: bool): int {\n    y: int\n    for c { y = 1 }\n    return 0\n}\n",
    ]
    for src in cases {
        diags := try RunPipeline(sys.arena, src)
        Assert(diags.Len() == 1 && diags.Items()[0].code == "E0404")
        Assert(diags.EarliestPhase() is some(.Flow))
    }

    // Immutable locals declared inside a loop scope reset at ScopeEnd on each iteration.
    loop_scoped := try RunPipeline(
        sys.arena,
        "Sum(n: int): int {\n    var total := 0\n    var i := 0\n    for i < n {\n        i += 1\n        step := i * 2\n        if step == 4 { continue }\n        total += step\n    }\n    return total\n}\n",
    )
    Assert(!loop_scoped.HasErrors())
}
