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
    stmt_temps: List[int]
    cur_block: int
    terminated: bool
}

/// Lowers every typed function into a validated projected-place MIR CFG body.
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
            span: ast.params[pi].span,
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
        projs: List[mir.Proj].New(a),
        operands: List[mir.Operand].New(a),
        switch_targets: List[mir.SwitchTarget].New(a),
        loops: List[mir.LoopInfo].New(a),
        span: f.span,
    )
    var b := Builder(
        source,
        tokens,
        sym_to_local,
        loops: List[LoopTarget].New(a),
        scopes: List[List[int]].New(a),
        stmt_temps: List[int].New(a),
        cur_block: 0,
        terminated: false,
    )
    end_span := tokens[f.close_brace_tok].span
    try b.PushScope(a)
    for k in 0..f.params_len {
        try b.scopes[0].Push(1 + k)
    }
    try b.LowerScoped(a, mut body, ast, res, typed, f.stmts_start, f.stmts_len, end_span)
    try b.PopScope(mut body, end_span)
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

Builder.TrackTemp(mut self, lid: int): OutOfMemory!void {
    try self.stmt_temps.Push(lid)
}

Builder.FlushStmtTemps(mut self, body: mut mir.Body, span: load.Span): OutOfMemory!void {
    var k := self.stmt_temps.Len()
    for k > 0 {
        k -= 1
        try self.EmitStmt(body, .ScopeEnd(local: self.stmt_temps[k], span))
    }
    self.stmt_temps.Truncate(0)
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

Builder.ExtendPlace(
    &self,
    a: &Arena,
    body: mut mir.Body,
    base: mir.Place,
    extra: []mir.Proj,
): OutOfMemory!mir.Place {
    if extra.Len() == 0 { return base }
    var tmp := List[mir.Proj].New(a)
    try tmp.Extend(body.PlaceProjs(base))
    try tmp.Extend(extra)
    start := body.projs.Len()
    try body.projs.Extend(tmp[..])
    return mir.Place(local: base.local, proj_start: start, proj_len: tmp.Len())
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

PlaceOperand(types: &check.TypeTable, place: mir.Place, ty: int): mir.Operand {
    if types.KindOf(ty) == .Plain { return .Copy(place) }
    return .Move(place)
}

ExtractOperand(types: &check.TypeTable, place: mir.Place, ty: int): mir.Operand {
    if types.KindOf(ty) == .Plain { return .Copy(place) }
    return .Extract(place)
}

Builder.LowerBorrowPlace(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    borrow_id: int,
    operand: int,
): OutOfMemory!mir.Place {
    var place := try self.LowerPlaceOrTemp(a, body, ast, res, typed, operand)
    if typed.expr_reborrow[borrow_id] {
        extra := [mir.Proj.Deref]
        place = try self.ExtendPlace(a, body, place, extra[..])
    }
    return place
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
        .Bind(name_tok: _, type_id: _, init, mutable, span) {
            sym := res.stmt_syms[si]
            lid := try self.NewLocal(
                body,
                typed.sym_types[sym],
                .User,
                mutable,
                sym,
                res.symbols[sym].span,
            )
            self.sym_to_local[sym] = lid
            if init_id := init {
                unwrapped := UnwrapGroup(ast, init_id)
                if ast.exprs[unwrapped] is .Borrow(mutable: bmut, operand, op_tok: _, span: _) {
                    rplace := try self.LowerBorrowPlace(
                        a,
                        body,
                        ast,
                        res,
                        typed,
                        unwrapped,
                        operand,
                    )
                    try self.EmitStmt(
                        body,
                        .Assign(
                            place: mir.LocalPlace(lid),
                            rvalue: .Ref(mutable: bmut, place: rplace),
                            span,
                        ),
                    )
                } else {
                    val := try self.LowerExpr(a, body, ast, res, typed, init_id)
                    try self.EmitStmt(
                        body,
                        .Assign(place: mir.LocalPlace(lid), rvalue: .Use(op: val), span),
                    )
                }
            }
            top := self.scopes.Len() - 1
            try self.scopes[top].Push(lid)
            try self.FlushStmtTemps(body, span)
        }
        .Destruct(type_tok: _, fields_start, fields_len, value, span) {
            src_place := try self.LowerPlaceOrTemp(a, body, ast, res, typed, value)
            struct_sym := res.stmt_syms[si]
            sid := res.symbols[struct_sym].decl_index
            sinfo := &typed.types.structs[sid]
            top := self.scopes.Len() - 1
            for pfi in fields_start..fields_start + fields_len {
                fidx := typed.pat_field_idx[pfi]
                if fidx < 0 { continue }
                fty := typed.types.field_infos[sinfo.fields_start + fidx].ty
                sym := res.pat_field_syms[pfi]
                if sym < 0 {
                    if typed.types.KindOf(fty) == .Linear {
                        try self.EmitStmt(body, .DiscardLinear(span: ast.pat_fields[pfi].span))
                    }
                    continue
                }
                lid := try self.NewLocal(body, fty, .User, false, sym, res.symbols[sym].span)
                self.sym_to_local[sym] = lid
                try self.scopes[top].Push(lid)
                extra := [mir.Proj.Field(index: fidx)]
                fplace := try self.ExtendPlace(a, body, src_place, extra[..])
                op := ExtractOperand(&typed.types, fplace, fty)
                try self.EmitStmt(
                    body,
                    .Assign(place: mir.LocalPlace(lid), rvalue: .Use(op), span),
                )
            }
            try self.EmitStmt(body, .Consume(place: src_place, span))
            try self.FlushStmtTemps(body, span)
        }
        .Assign(target, op, value, span) {
            place := try self.LowerPlace(a, body, ast, res, typed, target)
            if op == .Set {
                unwrapped := UnwrapGroup(ast, value)
                if ast.exprs[unwrapped] is .Borrow(mutable: bmut, operand, op_tok: _, span: _) {
                    rplace := try self.LowerBorrowPlace(
                        a,
                        body,
                        ast,
                        res,
                        typed,
                        unwrapped,
                        operand,
                    )
                    try self.EmitStmt(
                        body,
                        .Assign(place, rvalue: .Ref(mutable: bmut, place: rplace), span),
                    )
                } else {
                    rhs := try self.LowerExpr(a, body, ast, res, typed, value)
                    try self.EmitStmt(body, .Assign(place, rvalue: .Use(op: rhs), span))
                }
            } else {
                rhs := try self.LowerExpr(a, body, ast, res, typed, value)
                bin := AssignToBinOp(op)
                ty := typed.expr_types[target]
                tmp := try self.NewLocal(body, ty, .Temp, true, -1, span)
                try self.EmitStmt(body, .Assign(
                    place: mir.LocalPlace(tmp),
                    rvalue: .Binary(op: bin, lhs: .Copy(place), rhs),
                    span,
                ))
                try self.EmitStmt(
                    body,
                    .Assign(place, rvalue: .Use(op: .Copy(place: mir.LocalPlace(tmp))), span),
                )
            }
            try self.FlushStmtTemps(body, span)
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
                // Materialize discarded reads into a temp so borrow checks E0403 and E0402.
                val := try self.LowerExpr(a, body, ast, res, typed, value)
                tmp := try self.NewLocal(body, val_ty, .Temp, true, -1, span)
                try self.EmitStmt(
                    body,
                    .Assign(
                        place: mir.LocalPlace(tmp),
                        rvalue: .Use(op: val),
                        span: ast.ExprSpan(value),
                    ),
                )
                try self.EmitStmt(body, .ScopeEnd(local: tmp, span))
            }
            try self.FlushStmtTemps(body, span)
        }
        .ExprStmt(expr, span) {
            unwrapped := UnwrapGroup(ast, expr)
            if typed.expr_types[expr] == check.TyVoid,
                ast.exprs[unwrapped] is .Call(callee, args_start, args_len, span: cspan) {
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
            } else {
                _ = try self.LowerExpr(a, body, ast, res, typed, expr)
            }
            try self.FlushStmtTemps(body, span)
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
            try self.FlushStmtTemps(body, span)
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
            try body.loops.Push(mir.LoopInfo(header: header_bb, exit: exit_bb))
            self.SetTerm(body, .Goto(target: header_bb, span))

            self.SwitchTo(header_bb)
            if cid := cond {
                cond_op := try self.LowerExpr(a, body, ast, res, typed, cid)
                try self.FlushStmtTemps(body, span)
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
        .Match(keyword_tok: _, scrutinee, arms_start, arms_len, span) {
            try self.LowerMatch(a, body, ast, res, typed, scrutinee, arms_start, arms_len, span)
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
                try self.EmitStmt(
                    body,
                    .Assign(place: mir.LocalPlace(0), rvalue: .Use(op: val), span),
                )
            }
            try self.FlushStmtTemps(body, span)
            try self.EmitScopeEnds(body, 0, span)
            self.SetTerm(body, .Return(span))
        }
    }
}

WildcardMayHoldLinear(typed: &check.TypedFile, eid: int, start: int, end: int): bool {
    info := &typed.types.enums[eid]
    for vi in 0..info.variants_len {
        if typed.arm_variant[start..end].Has(&vi) { continue }
        v := &typed.types.variants[info.variants_start + vi]
        for fi in v.fields_start..v.fields_start + v.fields_len {
            if typed.types.KindOf(typed.types.field_infos[fi].ty) == .Linear { return true }
        }
    }
    return false
}

Builder.LowerMatch(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    scrutinee: int,
    arms_start: int,
    arms_len: int,
    span: load.Span,
): OutOfMemory!void {
    try self.PushScope(a)
    root := UnwrapGroup(ast, scrutinee)
    var scrut_ty := typed.expr_types[scrutinee]
    var borrowed := false
    var all_mut := true
    var scrut_place: mir.Place
    if ast.exprs[root] is .Borrow(mutable, operand, op_tok: _, span: _) {
        borrowed = true
        all_mut = mutable
        scrut_ty = typed.expr_types[operand]
        scrut_place = try self.LowerPlaceOrTemp(a, body, ast, res, typed, operand)
    } else if typed.types.Get(scrut_ty) is .Ref(mutable: _, elem: _) {
        scrut_place = try self.LowerPlaceOrTemp(a, body, ast, res, typed, scrutinee)
    } else {
        // Every arm sees the same owned temporary, even if it ignores the payload.
        scrut_place = try self.LowerTemp(a, body, ast, res, typed, scrutinee)
    }
    scrut_scope := self.scopes.Len() - 1
    for tmp in &self.stmt_temps {
        try self.scopes[scrut_scope].Push(*tmp)
    }
    self.stmt_temps.Truncate(0)
    var deref_projs := List[mir.Proj].New(a)
    for {
        if typed.types.Get(scrut_ty) is .Ref(mutable, elem) {
            try deref_projs.Push(.Deref)
            if !borrowed && !mutable { all_mut = false }
            scrut_ty = elem
        } else {
            break
        }
    }
    if deref_projs.Len() > 0 {
        borrowed = true
        scrut_place = try self.ExtendPlace(a, body, scrut_place, deref_projs[..])
    }
    var eid := -1
    if typed.types.Get(scrut_ty) is .Enum(decl_id) {
        eid = decl_id
    }

    var arm_bbs := List[int].New(a)
    var targets := List[mir.SwitchTarget].New(a)
    var otherwise_bb := -1
    for ai in arms_start..arms_start + arms_len {
        bb := try self.NewBlock(a, body, ast.match_arms[ai].span)
        try arm_bbs.Push(bb)
        v := typed.arm_variant[ai]
        if v < 0 {
            if otherwise_bb < 0 { otherwise_bb = bb }
        } else {
            try targets.Push(mir.SwitchTarget(value: v, block: bb))
        }
    }
    if otherwise_bb < 0 {
        otherwise_bb = try self.NewBlock(a, body, span)
    }
    if eid >= 0 && targets.Len() > 0 {
        discr_tmp := try self.NewLocal(body, check.TyInt, .Temp, true, -1, span)
        try self.EmitStmt(
            body,
            .Assign(
                place: mir.LocalPlace(discr_tmp),
                rvalue: .Discriminant(place: scrut_place),
                span,
            ),
        )
        t_start := body.switch_targets.Len()
        try body.switch_targets.Extend(targets[..])
        self.SetTerm(body, .SwitchInt(
            discr: .Copy(place: mir.LocalPlace(discr_tmp)),
            targets_start: t_start,
            targets_len: targets.Len(),
            otherwise: otherwise_bb,
            span,
        ))
    } else {
        self.SetTerm(body, .Goto(target: otherwise_bb, span))
    }

    var open_ends := List[int].New(a)
    for k in 0..arms_len {
        ai := arms_start + k
        arm := &ast.match_arms[ai]
        self.SwitchTo(arm_bbs[k])
        try self.PushScope(a)
        if eid >= 0,
            arm.pattern is .Variant(
                enum_tok: _,
                variant_tok: _,
                has_parens: _,
                fields_start,
                fields_len,
                span: pspan,
            ) {
            vi := typed.arm_variant[ai]
            if vi >= 0 {
                vinfo := &typed.types.variants[typed.types.enums[eid].variants_start + vi]
                top := self.scopes.Len() - 1
                for pfi in fields_start..fields_start + fields_len {
                    fidx := typed.pat_field_idx[pfi]
                    if fidx < 0 { continue }
                    raw_ty := typed.types.field_infos[vinfo.fields_start + fidx].ty
                    sym := res.pat_field_syms[pfi]
                    if sym < 0 {
                        if !borrowed && typed.types.KindOf(raw_ty) == .Linear {
                            try self.EmitStmt(
                                body,
                                .DiscardLinear(span: ast.pat_fields[pfi].span),
                            )
                        }
                        continue
                    }
                    lid := try self.NewLocal(
                        body,
                        typed.sym_types[sym],
                        .User,
                        false,
                        sym,
                        res.symbols[sym].span,
                    )
                    self.sym_to_local[sym] = lid
                    try self.scopes[top].Push(lid)
                    extra := [mir.Proj.Downcast(variant: vi), mir.Proj.Field(index: fidx)]
                    fplace := try self.ExtendPlace(a, body, scrut_place, extra[..])
                    if borrowed {
                        try self.EmitStmt(
                            body,
                            .Assign(
                                place: mir.LocalPlace(lid),
                                rvalue: .Ref(mutable: all_mut, place: fplace),
                                span: pspan,
                            ),
                        )
                    } else {
                        op := ExtractOperand(&typed.types, fplace, raw_ty)
                        try self.EmitStmt(
                            body,
                            .Assign(place: mir.LocalPlace(lid), rvalue: .Use(op), span: pspan),
                        )
                    }
                }
            }
        }
        kind := typed.types.KindOf(scrut_ty)
        if eid >= 0 && !borrowed && kind != .Plain &&
            (typed.arm_variant[ai] >= 0 || kind == .Unique ||
                !WildcardMayHoldLinear(typed, eid, arms_start, ai)) {
            try self.EmitStmt(body, .Consume(place: scrut_place, span: arm.span))
        }
        try self.LowerStmts(a, body, ast, res, typed, arm.body_start, arm.body_len)
        try self.PopScope(body, arm.span)
        if !self.terminated {
            try open_ends.Push(self.cur_block)
        }
    }

    if open_ends.Len() > 0 {
        join_bb := try self.NewBlock(a, body, span)
        for end_bb in &open_ends {
            body.blocks[*end_bb].term = .Goto(target: join_bb, span)
        }
        self.SwitchTo(join_bb)
        try self.PopScope(body, span)
    } else {
        self.scopes.Truncate(self.scopes.Len() - 1)
        self.terminated = true
    }
}

IsPlaceExpr(ast: &parse.Ast, res: &resolve.Resolution, expr_id: int): bool {
    return match ast.exprs[expr_id] {
        .Name(tok: _, span: _) {
            sym := res.expr_targets[expr_id]
            sym >= 0 && (res.symbols[sym].kind == .Local || res.symbols[sym].kind == .Param)
        }
        .Group(inner, span: _) { IsPlaceExpr(ast, res, inner) }
        .Deref(operand: _, op_tok: _, span: _) { true }
        .Field(base, field_tok: _, span: _) { IsPlaceExpr(ast, res, base) }
        _ { false }
    }
}

Builder.LowerPlace(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    expr_id: int,
): OutOfMemory!mir.Place {
    return match ast.exprs[expr_id] {
        .Name(tok: _, span: _) {
            sym := res.expr_targets[expr_id]
            mir.LocalPlace(self.sym_to_local[sym])
        }
        .Group(inner, span: _) { try self.LowerPlace(a, body, ast, res, typed, inner) }
        .Deref(operand, op_tok: _, span: _) {
            base := try self.LowerPlaceOrTemp(a, body, ast, res, typed, operand)
            extra := [mir.Proj.Deref]
            try self.ExtendPlace(a, body, base, extra[..])
        }
        .Field(base, field_tok: _, span: _) {
            bp := try self.LowerPlaceOrTemp(a, body, ast, res, typed, base)
            var extra := List[mir.Proj].New(a)
            for _ in 0..typed.expr_deref_count[expr_id] {
                try extra.Push(.Deref)
            }
            try extra.Push(.Field(index: typed.expr_field_idx[expr_id]))
            try self.ExtendPlace(a, body, bp, extra[..])
        }
        _ { try self.LowerPlaceOrTemp(a, body, ast, res, typed, expr_id) }
    }
}

Builder.LowerPlaceOrTemp(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    expr_id: int,
): OutOfMemory!mir.Place {
    if IsPlaceExpr(ast, res, expr_id) {
        return try self.LowerPlace(a, body, ast, res, typed, expr_id)
    }
    return try self.LowerTemp(a, body, ast, res, typed, expr_id)
}

Builder.LowerTemp(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    expr_id: int,
): OutOfMemory!mir.Place {
    op := try self.LowerExpr(a, body, ast, res, typed, expr_id)
    span := ast.ExprSpan(expr_id)
    tmp := try self.NewLocal(body, typed.expr_types[expr_id], .Temp, true, -1, span)
    try self.TrackTemp(tmp)
    try self.EmitStmt(body, .Assign(place: mir.LocalPlace(tmp), rvalue: .Use(op), span))
    return mir.LocalPlace(tmp)
}

IsBorrowArg(ast: &parse.Ast, expr_id: int): bool {
    return ast.exprs[UnwrapGroup(ast, expr_id)] is .Borrow(
        mutable: _,
        operand: _,
        op_tok: _,
        span: _,
    )
}

IsCallBorrowArg(
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    param: &parse.Param,
    param_ty: int,
    expr_id: int,
): bool {
    if IsBorrowArg(ast, expr_id) { return true }
    return param.into_len == 0 && typed.types.Get(param_ty) is .Ref(mutable: true, elem: _) &&
        ast.exprs[UnwrapGroup(ast, expr_id)] is .Name(tok: _, span: _) && IsPlaceExpr(
            ast,
            res,
            expr_id,
        )
}

Builder.LowerCallArgs(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    callee_sym: int,
    args_start: int,
    args_len: int,
): OutOfMemory!(start: int, len: int) {
    callee_fi := res.symbols[callee_sym].decl_index
    callee_fn := &ast.functions[callee_fi]
    var ops := List[mir.Operand].New(a)
    try ops.Resize(args_len, .ImmBool(value: false))
    // R13: evaluate non-borrow arguments before forming borrow/reborrow arguments.
    for k in 0..args_len {
        arg := &ast.call_args[args_start + k]
        param := &ast.params[callee_fn.params_start + k]
        param_ty := typed.sym_types[res.param_syms[callee_fn.params_start + k]]
        if IsCallBorrowArg(ast, res, typed, param, param_ty, arg.value) { continue }
        val := try self.LowerExpr(a, body, ast, res, typed, arg.value)
        if args_len > 1 {
            vty := typed.expr_types[arg.value]
            vspan := ast.ExprSpan(arg.value)
            ftmp := try self.NewLocal(body, vty, .Temp, true, -1, vspan)
            try self.EmitStmt(
                body,
                .Assign(place: mir.LocalPlace(ftmp), rvalue: .Use(op: val), span: vspan),
            )
            ops[k] = PlaceOperand(&typed.types, mir.LocalPlace(ftmp), vty)
        } else {
            ops[k] = val
        }
    }
    for k in 0..args_len {
        arg := &ast.call_args[args_start + k]
        param := &ast.params[callee_fn.params_start + k]
        param_ty := typed.sym_types[res.param_syms[callee_fn.params_start + k]]
        if !IsCallBorrowArg(ast, res, typed, param, param_ty, arg.value) { continue }
        if IsBorrowArg(ast, arg.value) {
            ops[k] = try self.LowerExpr(a, body, ast, res, typed, arg.value)
        } else {
            // R12: passing a `mut T` place to a `mut T` parameter without `into`
            // reborrows (`mut *arg`) instead of moving the caller's local.
            place := try self.LowerPlace(a, body, ast, res, typed, arg.value)
            extra := [mir.Proj.Deref]
            reborrow_place := try self.ExtendPlace(a, body, place, extra[..])
            span := ast.ExprSpan(arg.value)
            tmp := try self.NewLocal(body, param_ty, .Temp, true, -1, span)
            try self.EmitStmt(body, .Assign(
                place: mir.LocalPlace(tmp),
                rvalue: .Ref(mutable: true, place: reborrow_place),
                span,
            ))
            ops[k] = .Move(place: mir.LocalPlace(tmp))
        }
    }
    start := body.operands.Len()
    try body.operands.Extend(ops[..])
    return (start, len: ops.Len())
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
    args := try self.LowerCallArgs(a, body, ast, res, typed, callee_sym, args_start, args_len)
    next_bb := try self.NewBlock(a, body, span)
    self.SetTerm(body, .Call(
        callee_sym,
        args_start: args.start,
        args_len: args.len,
        dest: none,
        next_block: next_bb,
        span,
    ))
    self.SwitchTo(next_bb)
}

Builder.LowerAggregate(
    mut self,
    a: &Arena,
    body: mut mir.Body,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    kind: mir.AggKind,
    ty: int,
    fields_len: int,
    args_start: int,
    args_len: int,
    span: load.Span,
): OutOfMemory!mir.Operand {
    // R13: evaluate non-borrow field initializers before forming field borrows,
    // then reorder operands to match the declaration's field layout.
    var field_ops := List[mir.Operand].New(a)
    try field_ops.Resize(fields_len, .ImmBool(value: false))
    for ai in args_start..args_start + args_len {
        arg := &ast.call_args[ai]
        if IsBorrowArg(ast, arg.value) { continue }
        fidx := typed.call_arg_field[ai]
        val := try self.LowerExpr(a, body, ast, res, typed, arg.value)
        vty := typed.expr_types[arg.value]
        vspan := ast.ExprSpan(arg.value)
        ftmp := try self.NewLocal(body, vty, .Temp, true, -1, vspan)
        try self.EmitStmt(
            body,
            .Assign(place: mir.LocalPlace(ftmp), rvalue: .Use(op: val), span: vspan),
        )
        if fidx >= 0 && fidx < fields_len {
            field_ops[fidx] = PlaceOperand(&typed.types, mir.LocalPlace(ftmp), vty)
        }
    }
    for ai in args_start..args_start + args_len {
        arg := &ast.call_args[ai]
        if !IsBorrowArg(ast, arg.value) { continue }
        fidx := typed.call_arg_field[ai]
        val := try self.LowerExpr(a, body, ast, res, typed, arg.value)
        vty := typed.expr_types[arg.value]
        vspan := ast.ExprSpan(arg.value)
        ftmp := try self.NewLocal(body, vty, .Temp, true, -1, vspan)
        try self.EmitStmt(
            body,
            .Assign(place: mir.LocalPlace(ftmp), rvalue: .Use(op: val), span: vspan),
        )
        if fidx >= 0 && fidx < fields_len {
            field_ops[fidx] = PlaceOperand(&typed.types, mir.LocalPlace(ftmp), vty)
        }
    }
    ops_start := body.operands.Len()
    try body.operands.Extend(field_ops[..])
    tmp := try self.NewLocal(body, ty, .Temp, true, -1, span)
    try self.TrackTemp(tmp)
    try self.EmitStmt(body, .Assign(
        place: mir.LocalPlace(tmp),
        rvalue: .Aggregate(kind, ty, ops_start, ops_len: fields_len),
        span,
    ))
    return PlaceOperand(&typed.types, mir.LocalPlace(tmp), ty)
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
            return PlaceOperand(&typed.types, mir.LocalPlace(self.sym_to_local[sym]), ty)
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
                place: mir.LocalPlace(tmp),
                rvalue: .Unary(op: mir_op, operand: inner),
                span,
            ))
            return .Copy(place: mir.LocalPlace(tmp))
        }
        .Deref(operand: _, op_tok: _, span: _) {
            place := try self.LowerPlace(a, body, ast, res, typed, expr_id)
            return PlaceOperand(&typed.types, place, ty)
        }
        .Borrow(mutable, operand, op_tok: _, span) {
            var place := try self.LowerPlaceOrTemp(a, body, ast, res, typed, operand)
            if typed.expr_reborrow[expr_id] {
                extra := [mir.Proj.Deref]
                place = try self.ExtendPlace(a, body, place, extra[..])
            }
            tmp := try self.NewLocal(body, ty, .Temp, true, -1, span)
            try self.EmitStmt(body, .Assign(
                place: mir.LocalPlace(tmp),
                rvalue: .Ref(mutable, place),
                span,
            ))
            return PlaceOperand(&typed.types, mir.LocalPlace(tmp), ty)
        }
        .Field(base: _, field_tok: _, span: _) {
            if typed.expr_variant[expr_id] >= 0 {
                return .ImmTag(ty, variant: typed.expr_variant[expr_id])
            }
            place := try self.LowerPlace(a, body, ast, res, typed, expr_id)
            return PlaceOperand(&typed.types, place, ty)
        }
        .DotVariant(variant_tok: _, has_parens, args_start, args_len, span) {
            vi := typed.expr_variant[expr_id]
            eid := if typed.types.Get(ty) is .Enum(decl_id) { decl_id } else { 0 }
            if !has_parens { return .ImmTag(ty, variant: vi) }
            vinfo := &typed.types.variants[typed.types.enums[eid].variants_start + vi]
            return try self.LowerAggregate(
                a,
                body,
                ast,
                res,
                typed,
                .Enum(decl_id: eid, variant: vi),
                ty,
                vinfo.fields_len,
                args_start,
                args_len,
                span,
            )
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
                place: mir.LocalPlace(tmp),
                rvalue: .Binary(op: ToMirBinOp(op), lhs: l_op, rhs: r_op),
                span,
            ))
            return .Copy(place: mir.LocalPlace(tmp))
        }
        .Call(callee, args_start, args_len, span) {
            if ast.exprs[callee] is .Name(tok: _, span: _) {
                target := res.expr_targets[callee]
                if target >= 0 && res.symbols[target].kind == .Struct {
                    sid := res.symbols[target].decl_index
                    sinfo := &typed.types.structs[sid]
                    return try self.LowerAggregate(
                        a,
                        body,
                        ast,
                        res,
                        typed,
                        .Struct(decl_id: sid),
                        ty,
                        sinfo.fields_len,
                        args_start,
                        args_len,
                        span,
                    )
                }
            }
            if typed.expr_variant[expr_id] >= 0 {
                vi := typed.expr_variant[expr_id]
                eid := if typed.types.Get(ty) is .Enum(decl_id) { decl_id } else { 0 }
                vinfo := &typed.types.variants[typed.types.enums[eid].variants_start + vi]
                return try self.LowerAggregate(
                    a,
                    body,
                    ast,
                    res,
                    typed,
                    .Enum(decl_id: eid, variant: vi),
                    ty,
                    vinfo.fields_len,
                    args_start,
                    args_len,
                    span,
                )
            }
            callee_sym := res.expr_targets[callee]
            args := try self.LowerCallArgs(
                a,
                body,
                ast,
                res,
                typed,
                callee_sym,
                args_start,
                args_len,
            )
            dest_local := try self.NewLocal(body, ty, .Temp, true, -1, span)
            try self.TrackTemp(dest_local)
            next_bb := try self.NewBlock(a, body, span)
            self.SetTerm(body, .Call(
                callee_sym,
                args_start: args.start,
                args_len: args.len,
                dest: some(mir.LocalPlace(dest_local)),
                next_block: next_bb,
                span,
            ))
            self.SwitchTo(next_bb)
            return PlaceOperand(&typed.types, mir.LocalPlace(dest_local), ty)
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
    try self.EmitStmt(
        body,
        .Assign(place: mir.LocalPlace(out), rvalue: .Use(op: .ImmBool(value: !is_and)), span),
    )
    self.SetTerm(body, .Goto(target: join_bb, span))

    self.SwitchTo(rhs_bb)
    r_op := try self.LowerExpr(a, body, ast, res, typed, rhs)
    try self.EmitStmt(body, .Assign(place: mir.LocalPlace(out), rvalue: .Use(op: r_op), span))
    self.SetTerm(body, .Goto(target: join_bb, span))

    self.SwitchTo(join_bb)
    return .Copy(place: mir.LocalPlace(out))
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
    Assert(add_text == "fn Add(_1: int, _2: int): int {\n  _0: int // return var\n  _1: int // param\n  _2: int // param\n  _3: int // temp var\n  bb0:\n    _3 = Add(_1, _2)\n    _0 = _3\n    scope_end _2\n    scope_end _1\n    return\n}\n")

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

test "lower builds validated projected-place MIR for structs, enums, refs, destructuring, and match" (sys: &System) {
    src := "linear struct Handle {\n    id: i32\n}\nenum Shape {\n    Dot\n    Circle(r: i32)\n}\nRun(s: Shape): i32 {\n    h := Handle(id: 7)\n    Handle(id) := h\n    match s {\n        .Dot { return id }\n        .Circle(r) { return id + r }\n    }\n}\n"
    file := try load.SourceFile.New(sys.arena, 0, "g9b.mk", src)
    tokens := try lex.ScanFile(sys.arena, &file)
    var diags := diag.DiagList.New(sys.arena)
    ast := try parse.File(sys.arena, &file, tokens[..], mut diags)
    res := try resolve.File(sys.arena, &file, tokens[..], &ast, mut diags)
    typed := try check.File(sys.arena, &file, tokens[..], &ast, &res, mut diags)
    Assert(!diags.HasErrors())

    prog := try File(sys.arena, &file, tokens[..], &ast, &res, &typed)
    Assert(prog.bodies.Len() == 1)
    var switches := 0
    var consumes := 0
    for blk in &prog.bodies[0].blocks {
        if blk.term is .SwitchInt(
            discr: _,
            targets_start: _,
            targets_len: 2,
            otherwise: _,
            span: _,
        ) {
            switches += 1
        }
        for stmt in &blk.stmts {
            if *stmt is .Consume(place: _, span: _) { consumes += 1 }
        }
    }
    Assert(switches == 1)
    Assert(consumes == 1)
}
