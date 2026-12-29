import src.check
import src.diag
import src.lex
import src.load
import src.mir
import src.parse
import src.resolve

export type Error = mir.Invalid | OutOfMemory

struct LoopTarget {
    continue_block: int
    break_block: int
    scope_depth: int
}

struct Builder {
    source: str
    tokens: []lex.Token
    sym_to_local: List[int]
    loops: List[LoopTarget]
    scopes: List[List[int]]
    cur_block: int
    terminated: bool
}

/// Lowers every typed function into a validated MIR CFG body.
export File(
    a: &Arena,
    file: &load.SourceFile,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
): Error!mir.Program from a {
    var bodies := List[mir.Body].New(a)
    for fi in 0..ast.functions.Len() {
        body := try LowerFunction(a, file.text, tokens, ast, res, typed, fi)
        try mir.Validate(&body, &typed.types, typed.sym_types[..])
        try bodies.Push(body)
    }
    return mir.Program(bodies)
}

LowerFunction(
    a: &Arena,
    source: str,
    tokens: []lex.Token,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    fi: int,
): OutOfMemory!mir.Body from a {
    f := &ast.functions[fi]
    // Dup keeps body.name arena-owned so mir.Program does not borrow the source buffer.
    name := try a.Dup(lex.Text(source, tokens[f.name_tok]))
    var locals := List[mir.Local].New(a)
    try locals.Push(mir.Local(
        id: 0,
        ty: typed.func_results[fi],
        kind: .Return,
        mutable: true,
        sym: -1,
        span: tokens[f.name_tok].span,
    ))

    var sym_to_local := List[int].New(a)
    try sym_to_local.Resize(res.symbols.Len(), -1)
    for pi in f.params_start..f.params_start + f.params_len {
        sym := res.param_syms[pi]
        lid := locals.Len()
        try locals.Push(mir.Local(
            id: lid,
            ty: typed.sym_types[sym],
            kind: .Param,
            mutable: false,
            sym,
            span: res.symbols[sym].span,
        ))
        sym_to_local[sym] = lid
    }

    var blocks := List[mir.Block].New(a)
    try blocks.Push(mir.Block(
        id: 0,
        stmts: List[mir.Stmt].New(a),
        term: .Unreachable(span: f.span),
    ))
    var body := mir.Body(
        func_id: fi,
        func_sym: res.func_syms[fi],
        name,
        param_count: f.params_len,
        locals,
        blocks,
        call_args: List[mir.Operand].New(a),
        span: f.span,
    )
    var b := Builder(
        source,
        tokens,
        sym_to_local,
        loops: List[LoopTarget].New(a),
        scopes: List[List[int]].New(a),
        cur_block: 0,
        terminated: false,
    )
    end_span := tokens[f.close_brace_tok].span
    try b.LowerScoped(a, mut body, ast, res, typed, f.stmts_start, f.stmts_len, end_span)
    if !b.terminated {
        term := if typed.func_results[fi] == check.TyVoid {
            mir.Terminator.Return(span: end_span)
        } else {
            mir.Terminator.Unreachable(span: end_span)
        }
        b.SetTerm(mut body, term)
    }
    return body
}

Builder.PushScope(mut self, a: &Arena): OutOfMemory!void {
    try self.scopes.Push(List[int].New(a))
}

Builder.EmitScopeEnds(&self, body: mut mir.Body, down_to: int, span: load.Span): OutOfMemory!void {
    if self.terminated { return }
    var d := self.scopes.Len()
    for d > down_to {
        d -= 1
        frame := &self.scopes[d]
        var k := frame.Len()
        for k > 0 {
            k -= 1
            try self.EmitStmt(body, .ScopeEnd(local: (*frame)[k], span))
        }
    }
}

Builder.PopScope(mut self, body: mut mir.Body, span: load.Span): OutOfMemory!void {
    target := self.scopes.Len() - 1
    try self.EmitScopeEnds(body, target, span)
    self.scopes.Truncate(target)
}

Builder.LowerScoped(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    start: int,
    len: int,
    end_span: load.Span,
): OutOfMemory!void {
    try {
        self.PushScope(a)
        self.LowerStmts(a, body, ast, res, typed, start, len)
        self.PopScope(body, end_span)
    }
}

Builder.NewBlock(&self, a: &Arena, body: mut mir.Body, span: load.Span): OutOfMemory!int {
    id := body.blocks.Len()
    try body.blocks.Push(mir.Block(
        id,
        stmts: List[mir.Stmt].New(a),
        term: .Unreachable(span),
    ))
    return id
}

Builder.NewLocal(
    &self,
    body: mut mir.Body,
    ty: int,
    kind: mir.LocalKind,
    mutable: bool,
    sym: int,
    span: load.Span,
): OutOfMemory!int {
    id := body.locals.Len()
    try body.locals.Push(mir.Local(id, ty, kind, mutable, sym, span))
    return id
}

Builder.SwitchTo(mut self, block_id: int) {
    self.cur_block = block_id
    self.terminated = false
}

Builder.EmitStmt(&self, body: mut mir.Body, stmt: mir.Stmt): OutOfMemory!void {
    if !self.terminated {
        try body.blocks[self.cur_block].stmts.Push(stmt)
    }
}

Builder.SetTerm(mut self, body: mut mir.Body, term: mir.Terminator) {
    if !self.terminated {
        body.blocks[self.cur_block].term = term
        self.terminated = true
    }
}

Builder.LowerStmts(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    start: int,
    len: int,
): OutOfMemory!void {
    for si in ast.StmtSlice(start, len) {
        if self.terminated { break }
        try self.LowerStmt(a, body, ast, res, typed, si)
    }
}

Builder.LowerStmt(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    si: int,
): OutOfMemory!void {
    match ast.stmts[si] {
        .Bind(name_tok: _, type_tok: _, init, mutable, span) {
            sym := res.stmt_syms[si]
            lid := try self.NewLocal(body, typed.sym_types[sym], .User, mutable, sym, span)
            self.sym_to_local[sym] = lid
            if init_id := init {
                val := try self.LowerExpr(a, body, ast, res, typed, init_id)
                try self.EmitStmt(body, .Assign(local: lid, rvalue: .Use(op: val), span))
            }
            top := self.scopes.Len() - 1
            try self.scopes[top].Push(lid)
        }
        .Assign(target_tok: _, op, value, span) {
            sym := res.stmt_syms[si]
            lid := self.sym_to_local[sym]
            rhs := try self.LowerExpr(a, body, ast, res, typed, value)
            if op == .Set {
                try self.EmitStmt(body, .Assign(local: lid, rvalue: .Use(op: rhs), span))
            } else {
                bin := AssignToBinOp(op)
                tmp := try self.NewLocal(body, body.locals[lid].ty, .Temp, true, -1, span)
                try self.EmitStmt(body, .Assign(
                    local: tmp,
                    rvalue: .Binary(op: bin, lhs: .Copy(local: lid), rhs),
                    span,
                ))
                try self.EmitStmt(
                    body,
                    .Assign(local: lid, rvalue: .Use(op: .Copy(local: tmp)), span),
                )
            }
        }
        .Discard(value, span) {
            val_ty := typed.expr_types[value]
            if val_ty == check.TyVoid {
                unwrapped := UnwrapGroup(ast, value)
                if ast.exprs[unwrapped] is .Call(callee, args_start, args_len, span: cspan) {
                    try self.LowerVoidCall(
                        a,
                        body,
                        ast,
                        res,
                        typed,
                        callee,
                        args_start,
                        args_len,
                        cspan,
                    )
                }
            } else {
                // Materialize discarded reads into a temp so borrow checks E0403 on `_ = y`.
                val := try self.LowerExpr(a, body, ast, res, typed, value)
                tmp := try self.NewLocal(body, val_ty, .Temp, true, -1, span)
                try self.EmitStmt(
                    body,
                    .Assign(local: tmp, rvalue: .Use(op: val), span: ast.ExprSpan(value)),
                )
            }
        }
        .ExprStmt(expr, span: _) {
            unwrapped := UnwrapGroup(ast, expr)
            if ast.exprs[unwrapped] is .Call(callee, args_start, args_len, span) {
                try self.LowerVoidCall(a, body, ast, res, typed, callee, args_start, args_len, span)
            } else {
                _ = try self.LowerExpr(a, body, ast, res, typed, expr)
            }
        }
        .If(cond, then_start, then_len, else_start, else_len, span) {
            if known := ConstBool(ast, cond) {
                if known {
                    try self.LowerScoped(a, body, ast, res, typed, then_start, then_len, span)
                } else if else_len > 0 {
                    try self.LowerScoped(a, body, ast, res, typed, else_start, else_len, span)
                }
                return
            }
            cond_op := try self.LowerExpr(a, body, ast, res, typed, cond)
            then_bb := try self.NewBlock(a, body, span)
            else_bb := try self.NewBlock(a, body, span)
            self.SetTerm(
                body,
                .Branch(cond: cond_op, then_block: then_bb, else_block: else_bb, span),
            )

            self.SwitchTo(then_bb)
            try self.LowerScoped(a, body, ast, res, typed, then_start, then_len, span)
            then_open := !self.terminated
            then_end := self.cur_block

            self.SwitchTo(else_bb)
            if else_len > 0 {
                try self.LowerScoped(a, body, ast, res, typed, else_start, else_len, span)
            }
            else_open := !self.terminated
            else_end := self.cur_block

            if then_open || else_open {
                join_bb := try self.NewBlock(a, body, span)
                if then_open {
                    body.blocks[then_end].term = .Goto(target: join_bb, span)
                }
                if else_open {
                    body.blocks[else_end].term = .Goto(target: join_bb, span)
                }
                self.SwitchTo(join_bb)
            } else {
                self.terminated = true
            }
        }
        .Loop(cond, body_start, body_len, span) {
            header_bb := try self.NewBlock(a, body, span)
            body_bb := try self.NewBlock(a, body, span)
            exit_bb := try self.NewBlock(a, body, span)
            self.SetTerm(body, .Goto(target: header_bb, span))

            self.SwitchTo(header_bb)
            if cid := cond {
                cond_op := try self.LowerExpr(a, body, ast, res, typed, cid)
                self.SetTerm(body, .Branch(
                    cond: cond_op,
                    then_block: body_bb,
                    else_block: exit_bb,
                    span,
                ))
            } else {
                self.SetTerm(body, .Goto(target: body_bb, span))
            }

            try self.loops.Push(LoopTarget(
                continue_block: header_bb,
                break_block: exit_bb,
                scope_depth: self.scopes.Len(),
            ))
            self.SwitchTo(body_bb)
            try self.LowerScoped(a, body, ast, res, typed, body_start, body_len, span)
            if !self.terminated {
                self.SetTerm(body, .Goto(target: header_bb, span))
            }
            self.loops.Truncate(self.loops.Len() - 1)
            self.SwitchTo(exit_bb)
        }
        .Block(stmts_start, stmts_len, span) {
            try self.LowerScoped(a, body, ast, res, typed, stmts_start, stmts_len, span)
        }
        .Break(keyword_tok: _, span) {
            loop := self.loops[self.loops.Len() - 1]
            try self.EmitScopeEnds(body, loop.scope_depth, span)
            self.SetTerm(body, .Goto(target: loop.break_block, span))
        }
        .Continue(keyword_tok: _, span) {
            loop := self.loops[self.loops.Len() - 1]
            try self.EmitScopeEnds(body, loop.scope_depth, span)
            self.SetTerm(body, .Goto(target: loop.continue_block, span))
        }
        .Return(keyword_tok: _, value, span) {
            if expr_id := value {
                val := try self.LowerExpr(a, body, ast, res, typed, expr_id)
                try self.EmitStmt(body, .Assign(local: 0, rvalue: .Use(op: val), span))
            }
            try self.EmitScopeEnds(body, 0, span)
            self.SetTerm(body, .Return(span))
        }
    }
}

Builder.LowerVoidCall(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    callee: int,
    args_start: int,
    args_len: int,
    span: load.Span,
): OutOfMemory!void {
    callee_sym := res.expr_targets[callee]
    var ops := List[mir.Operand].New(a)
    for arg_id in ast.ExprSlice(args_start, args_len) {
        try ops.Push(try self.LowerExpr(a, body, ast, res, typed, arg_id))
    }
    start := body.call_args.Len()
    try body.call_args.Extend(ops[..])
    next_bb := try self.NewBlock(a, body, span)
    self.SetTerm(body, .Call(
        callee_sym,
        args_start: start,
        args_len: ops.Len(),
        dest: none,
        next_block: next_bb,
        span,
    ))
    self.SwitchTo(next_bb)
}

Builder.LowerExpr(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    expr_id: int,
): OutOfMemory!mir.Operand {
    ty := typed.expr_types[expr_id]
    match ast.exprs[expr_id] {
        .Name(tok: _, span: _) {
            sym := res.expr_targets[expr_id]
            return .Copy(local: self.sym_to_local[sym])
        }
        .Integer(tok: _, value, span: _) {
            return .ImmInt(ty, value, negative: false)
        }
        .Boolean(tok: _, value, span: _) {
            return .ImmBool(value)
        }
        .Group(inner, span: _) {
            return try self.LowerExpr(a, body, ast, res, typed, inner)
        }
        .Unary(op, op_tok: _, operand, span) {
            if op == .Neg, ast.exprs[operand] is .Integer(tok: _, value, span: _) {
                return .ImmInt(ty, value, negative: value != 0)
            }
            inner := try self.LowerExpr(a, body, ast, res, typed, operand)
            tmp := try self.NewLocal(body, ty, .Temp, true, -1, span)
            mir_op := match op {
                .Neg { mir.UnOp.Neg }
                .Not { mir.UnOp.Not }
                .BitNot { mir.UnOp.BitNot }
            }
            try self.EmitStmt(body, .Assign(
                local: tmp,
                rvalue: .Unary(op: mir_op, operand: inner),
                span,
            ))
            return .Copy(local: tmp)
        }
        .Binary(op, op_tok: _, lhs, rhs, span) {
            if op == .And || op == .Or {
                return try self.LowerShortCircuit(
                    a,
                    body,
                    ast,
                    res,
                    typed,
                    op == .And,
                    lhs,
                    rhs,
                    span,
                )
            }
            l_op := try self.LowerExpr(a, body, ast, res, typed, lhs)
            r_op := try self.LowerExpr(a, body, ast, res, typed, rhs)
            tmp := try self.NewLocal(body, ty, .Temp, true, -1, span)
            try self.EmitStmt(body, .Assign(
                local: tmp,
                rvalue: .Binary(op: ToMirBinOp(op), lhs: l_op, rhs: r_op),
                span,
            ))
            return .Copy(local: tmp)
        }
        .Call(callee, args_start, args_len, span) {
            callee_sym := res.expr_targets[callee]
            var ops := List[mir.Operand].New(a)
            for arg_id in ast.ExprSlice(args_start, args_len) {
                try ops.Push(try self.LowerExpr(a, body, ast, res, typed, arg_id))
            }
            start := body.call_args.Len()
            try body.call_args.Extend(ops[..])
            dest_local := try self.NewLocal(body, ty, .Temp, true, -1, span)
            next_bb := try self.NewBlock(a, body, span)
            self.SetTerm(body, .Call(
                callee_sym,
                args_start: start,
                args_len: ops.Len(),
                dest: some(dest_local),
                next_block: next_bb,
                span,
            ))
            self.SwitchTo(next_bb)
            return .Copy(local: dest_local)
        }
    }
}

Builder.LowerShortCircuit(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    is_and: bool,
    lhs: int,
    rhs: int,
    span: load.Span,
): OutOfMemory!mir.Operand {
    out := try self.NewLocal(body, check.TyBool, .Temp, true, -1, span)
    l_op := try self.LowerExpr(a, body, ast, res, typed, lhs)
    rhs_bb := try self.NewBlock(a, body, span)
    short_bb := try self.NewBlock(a, body, span)
    join_bb := try self.NewBlock(a, body, span)
    if is_and {
        self.SetTerm(body, .Branch(cond: l_op, then_block: rhs_bb, else_block: short_bb, span))
    } else {
        self.SetTerm(body, .Branch(cond: l_op, then_block: short_bb, else_block: rhs_bb, span))
    }

    self.SwitchTo(short_bb)
    try self.EmitStmt(body, .Assign(local: out, rvalue: .Use(op: .ImmBool(value: !is_and)), span))
    self.SetTerm(body, .Goto(target: join_bb, span))

    self.SwitchTo(rhs_bb)
    r_op := try self.LowerExpr(a, body, ast, res, typed, rhs)
    try self.EmitStmt(body, .Assign(local: out, rvalue: .Use(op: r_op), span))
    self.SetTerm(body, .Goto(target: join_bb, span))

    self.SwitchTo(join_bb)
    return .Copy(local: out)
}

UnwrapGroup(ast: &parse.Ast, expr_id: int): int {
    var cur := expr_id
    for {
        if ast.exprs[cur] is .Group(inner, span: _) {
            cur = inner
        } else {
            return cur
        }
    }
}

ConstBool(ast: &parse.Ast, expr_id: int): ?bool {
    return match ast.exprs[UnwrapGroup(ast, expr_id)] {
        .Boolean(tok: _, value, span: _) { some(value) }
        _ { none }
    }
}

ToMirBinOp(op: parse.BinaryOp): mir.BinOp {
    return match op {
        .Add { .Add }
        .Sub { .Sub }
        .Mul { .Mul }
        .Div { .Div }
        .Rem { .Rem }
        .AddWrap { .AddWrap }
        .SubWrap { .SubWrap }
        .MulWrap { .MulWrap }
        .Shl { .Shl }
        .Shr { .Shr }
        .BitAnd { .BitAnd }
        .BitOr { .BitOr }
        .BitXor { .BitXor }
        .Eq { .Eq }
        .Ne { .Ne }
        .Lt { .Lt }
        .Le { .Le }
        .Gt { .Gt }
        _ { .Ge }
    }
}

AssignToBinOp(op: parse.AssignOp): mir.BinOp {
    return match op {
        .Add { .Add }
        .Sub { .Sub }
        .Mul { .Mul }
        .Div { .Div }
        .Rem { .Rem }
        .AddWrap { .AddWrap }
        .SubWrap { .SubWrap }
        .MulWrap { .MulWrap }
        .BitAnd { .BitAnd }
        .BitOr { .BitOr }
        .BitXor { .BitXor }
        .Shl { .Shl }
        _ { .Shr }
    }
}

test "lower builds validated CFG MIR for control flow, loops, calls, and short-circuit logic" (sys: &System) {
    src := "Add(a: int, b: int): int { return a + b }\nRun(n: int, ok: bool): int {\n    var acc := 0\n    var i := 0\n    for i < n {\n        i += 1\n        if ok && i > 2 { break }\n        acc = Add(acc, i)\n    }\n    return acc\n}\n"
    file := try load.SourceFile.New(sys.arena, 0, "lower.mk", src)
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)
    ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
    res := try resolve.File(sys.arena, &file, tokens[..], &ast, mut diags)
    typed := try check.File(sys.arena, &file, tokens[..], &ast, &res, mut diags)
    Assert(!diags.HasErrors())

    prog := try File(sys.arena, &file, tokens[..], &ast, &res, &typed)
    Assert(prog.bodies.Len() == 2)
    add_text := try mir.Print(sys.arena, &prog.bodies[0], &typed.types)
    Assert(add_text == "fn Add(_1: int, _2: int): int {\n  _0: int // return var\n  _1: int // param\n  _2: int // param\n  _3: int // temp var\n  bb0:\n    _3 = Add(_1, _2)\n    _0 = _3\n    return\n}\n")

    run_body := &prog.bodies[1]
    Assert(run_body.blocks.Len() >= 8)
    var branches := 0
    var calls := 0
    for blk in &run_body.blocks {
        match blk.term {
            .Branch(cond: _, then_block: _, else_block: _, span: _) { branches += 1 }
            .Call(callee_sym, args_start: _, args_len: 2, dest: some(_), next_block: _, span: _) {
                Assert(callee_sym == res.func_syms[0])
                calls += 1
            }
            _ {}
        }
    }
    // Loop header + short-circuit && + if condition => 3 branches.
    Assert(branches == 3)
    Assert(calls == 1)
}
