import src.check
import src.diag
import src.lex
import src.load
import src.lower
import src.mir
import src.parse
import src.resolve

struct Loan {
    is_param: bool
    param_idx: int
    mutable: bool
    place: mir.Place
    behind_deref: bool
    span: load.Span
}

struct FuncSummary {
    inferred: bool
    from_mask: List[bool]
    into_mask: List[List[bool]]
}

struct PlaceProps {
    ty: int
    saw_deref: bool
    through_shared: bool
}

struct BodyContext {
    n_blocks: int
    n_locals: int
    n_loans: int
    n_sites: int
    n_field_slots: int
    field_slot_start: List[int]
    field_slot_len: List[int]
    loans: List[Loan]
    stmt_loan: List[List[int]]
    stmt_site: List[List[int]]
    term_site: List[int]
    site_block: List[int]
    site_stmt: List[int]
    reachable: List[bool]
    preds: List[List[int]]
    loop_blocks: List[List[bool]]
    live_in: List[List[bool]]
    live_out: List[List[bool]]
}

/// Checks MIR moves, linear consumption, loan conflicts, and flow clauses across the program.
export File(
    a: &Arena,
    ast: &parse.Ast,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    prog: &mir.Program,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    try CheckPlainViewStructs(ast, typed, diags)

    n_funcs := prog.bodies.Len()
    if n_funcs == 0 { return }

    var summaries := List[FuncSummary].New(a)
    for fi in 0..n_funcs {
        body := &prog.bodies[fi]
        sig := &typed.func_sigs[fi]
        pcount := body.param_count
        var fmask := List[bool].New(a)
        try fmask.Resize(pcount, false)
        var imask := List[List[bool]].New(a)
        for _ in 0..pcount {
            var row := List[bool].New(a)
            try row.Resize(pcount, false)
            try imask.Push(row)
        }
        inferred := !sig.exported && !sig.has_explicit_clauses
        if !inferred {
            for k in sig.from_start..sig.from_start + sig.from_len {
                p := typed.from_params[k]
                if p >= 0 && p < pcount { fmask[p] = true }
            }
            if af := sig.auto_from, af >= 0 && af < pcount {
                fmask[af] = true
            }
            for k in sig.into_start..sig.into_start + sig.into_len {
                edge := typed.into_edges[k]
                if edge.src_param >= 0 && edge.src_param < pcount &&
                    edge.dst_param >= 0 && edge.dst_param < pcount {
                    imask[edge.src_param][edge.dst_param] = true
                }
            }
        }
        try summaries.Push(FuncSummary(inferred, from_mask: fmask, into_mask: imask))
    }

    // Build per-body static MIR contexts once so module flow fixpoint stays cheap.
    var contexts := List[BodyContext].New(a)
    for fi in 0..n_funcs {
        try contexts.Push(try BuildContext(a, &prog.bodies[fi], &typed.types))
    }

    // Infer private function flows to a module-wide fixpoint before emitting diagnostics.
    var changed := true
    for changed {
        changed = false
        for fi in 0..n_funcs {
            if !summaries[fi].inferred { continue }
            if try AnalyzeBody(
                a,
                res,
                typed,
                &prog.bodies[fi],
                &contexts[fi],
                mut summaries,
                fi,
                false,
                diags,
            ) {
                changed = true
            }
        }
    }

    for fi in 0..n_funcs {
        _ = try AnalyzeBody(
            a,
            res,
            typed,
            &prog.bodies[fi],
            &contexts[fi],
            mut summaries,
            fi,
            true,
            diags,
        )
    }
}

CheckPlainViewStructs(
    ast: &parse.Ast,
    typed: &check.TypedFile,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    for si in 0..ast.structs.Len() {
        sd := &ast.structs[si]
        if !(sd.is_view && sd.is_plain) { continue }
        info := &typed.types.structs[si]
        for k in 0..info.fields_len {
            fty := typed.types.field_infos[info.fields_start + k].ty
            if typed.types.KindOf(fty) != .Plain {
                try diags.Push(
                    .Flow,
                    "E0408",
                    "plain view struct cannot contain unique or linear fields",
                    ast.field_decls[sd.fields_start + k].span,
                )
            }
        }
    }
}

InspectPlace(body: &mir.Body, types: &check.TypeTable, place: mir.Place): PlaceProps {
    var cur_ty := body.locals[place.local].ty
    var saw_deref := false
    var through_shared := false
    var active_variant: ?int = none
    for p in body.PlaceProjs(place) {
        match p {
            .Deref {
                saw_deref = true
                if types.Get(cur_ty) is .Ref(mutable, elem) {
                    if !mutable { through_shared = true }
                    cur_ty = elem
                }
            }
            .Downcast(variant) {
                active_variant = some(variant)
            }
            .Field(index) {
                if v := active_variant {
                    if types.Get(cur_ty) is .Enum(decl_id) {
                        vinfo := &types.variants[types.enums[decl_id].variants_start + v]
                        cur_ty = types.field_infos[vinfo.fields_start + index].ty
                        active_variant = none
                    }
                } else if types.Get(cur_ty) is .Struct(decl_id) {
                    sinfo := &types.structs[decl_id]
                    cur_ty = types.field_infos[sinfo.fields_start + index].ty
                }
            }
        }
    }
    return PlaceProps(ty: cur_ty, saw_deref, through_shared)
}

BuildContext(a: &Arena, body: &mir.Body, types: &check.TypeTable): OutOfMemory!BodyContext from a {
    n_blocks := body.blocks.Len()
    n_locals := body.locals.Len()

    var field_slot_start := List[int].New(a)
    var field_slot_len := List[int].New(a)
    var n_field_slots := 0
    for li in 0..n_locals {
        var flen := 0
        if types.Get(body.locals[li].ty) is .Struct(decl_id), types.structs[decl_id].carrier {
            flen = types.structs[decl_id].fields_len
        }
        try field_slot_start.Push(n_field_slots)
        try field_slot_len.Push(flen)
        n_field_slots += flen
    }

    // Reachability from entry bb0 so unreachable blocks cannot trigger flow diagnostics.
    var reachable := List[bool].New(a)
    try reachable.Resize(n_blocks, false)
    if n_blocks > 0 {
        var queue := List[int].New(a)
        reachable[0] = true
        try queue.Push(0)
        var head := 0
        for head < queue.Len() {
            bi := queue[head]
            head += 1
            try PushSuccs(body, bi, mut reachable, mut queue)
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
            .SwitchInt(discr: _, targets_start, targets_len, otherwise, span: _) {
                for ti in targets_start..targets_start + targets_len {
                    try preds[body.switch_targets[ti].block].Push(bi)
                }
                try preds[otherwise].Push(bi)
            }
            .Call(callee_sym: _, args_start: _, args_len: _, dest: _, next_block, span: _) {
                try preds[next_block].Push(bi)
            }
            _ {}
        }
    }

    // Natural loop membership for each loop (blocks reachable from header without exit
    // that can also return to header without leaving through exit).
    var loop_blocks := List[List[bool]].New(a)
    for li in 0..body.loops.Len() {
        lp := body.loops[li]
        var fwd := List[bool].New(a)
        try fwd.Resize(n_blocks, false)
        var q := List[int].New(a)
        if lp.header >= 0 && lp.header < n_blocks && reachable[lp.header] {
            fwd[lp.header] = true
            try q.Push(lp.header)
            var h := 0
            for h < q.Len() {
                cur := q[h]
                h += 1
                try PushSuccsExcluding(body, cur, lp.exit, mut fwd, mut q)
            }
        }
        var bwd := List[bool].New(a)
        try bwd.Resize(n_blocks, false)
        var bq := List[int].New(a)
        if lp.header >= 0 && lp.header < n_blocks && fwd[lp.header] {
            bwd[lp.header] = true
            for p in &preds[lp.header] {
                if fwd[*p] && !bwd[*p] {
                    bwd[*p] = true
                    try bq.Push(*p)
                }
            }
            var h := 0
            for h < bq.Len() {
                cur := bq[h]
                h += 1
                for p in &preds[cur] {
                    if fwd[*p] && !bwd[*p] {
                        bwd[*p] = true
                        try bq.Push(*p)
                    }
                }
            }
        }
        try loop_blocks.Push(bwd)
    }

    var loans := List[Loan].New(a)
    for k in 0..body.param_count {
        loc := &body.locals[1 + k]
        is_mut := types.Get(loc.ty) is .Ref(mutable: true, elem: _)
        try loans.Push(Loan(
            is_param: true,
            param_idx: k,
            mutable: is_mut,
            place: mir.LocalPlace(1 + k),
            behind_deref: false,
            span: loc.span,
        ))
    }

    var stmt_loan := List[List[int]].New(a)
    var stmt_site := List[List[int]].New(a)
    var term_site := List[int].New(a)
    var site_block := List[int].New(a)
    var site_stmt := List[int].New(a)
    try term_site.Resize(n_blocks, -1)
    for bi in 0..n_blocks {
        blk := &body.blocks[bi]
        var sloan := List[int].New(a)
        var ssite := List[int].New(a)
        for si in 0..blk.stmts.Len() {
            var lid := -1
            var sid := -1
            match blk.stmts[si] {
                .Assign(place: _, rvalue, span) {
                    if rvalue is .Ref(mutable, place: ref_place) {
                        props := InspectPlace(body, types, ref_place)
                        lid = loans.Len()
                        try loans.Push(Loan(
                            is_param: false,
                            param_idx: -1,
                            mutable,
                            place: ref_place,
                            behind_deref: props.saw_deref,
                            span,
                        ))
                    }
                    if RvalueHasMove(body, rvalue) {
                        sid = site_block.Len()
                        try site_block.Push(bi)
                        try site_stmt.Push(si)
                    }
                }
                .Consume(place: _, span: _) {
                    sid = site_block.Len()
                    try site_block.Push(bi)
                    try site_stmt.Push(si)
                }
                .DiscardLinear(span: _) {}
                .ScopeEnd(local: _, span: _) {}
            }
            try sloan.Push(lid)
            try ssite.Push(sid)
        }
        try stmt_loan.Push(sloan)
        try stmt_site.Push(ssite)
        if TermHasMove(body, blk.term) {
            term_site[bi] = site_block.Len()
            try site_block.Push(bi)
            try site_stmt.Push(blk.stmts.Len())
        }
    }

    var live_in := List[List[bool]].New(a)
    var live_out := List[List[bool]].New(a)
    for _ in 0..n_blocks {
        var li := List[bool].New(a)
        var lo := List[bool].New(a)
        try {
            li.Resize(n_locals, false)
            lo.Resize(n_locals, false)
            live_in.Push(li)
            live_out.Push(lo)
        }
    }

    var changed := true
    for changed {
        changed = false
        var bi := n_blocks
        for bi > 0 {
            bi -= 1
            if !reachable[bi] { continue }
            var cur := List[bool].New(a)
            try cur.Resize(n_locals, false)
            ComputeTermOutLive(body, &live_in, bi, mut cur)
            for li in 0..n_locals {
                if live_out[bi][li] != cur[li] {
                    live_out[bi][li] = cur[li]
                    changed = true
                }
            }
            ApplyTermLive(body, body.blocks[bi].term, mut cur)
            var si := body.blocks[bi].stmts.Len()
            for si > 0 {
                si -= 1
                ApplyStmtLive(body, body.blocks[bi].stmts[si], mut cur)
            }
            for li in 0..n_locals {
                if live_in[bi][li] != cur[li] {
                    live_in[bi][li] = cur[li]
                    changed = true
                }
            }
        }
    }

    return BodyContext(
        n_blocks,
        n_locals,
        n_loans: loans.Len(),
        n_sites: site_block.Len(),
        n_field_slots,
        field_slot_start,
        field_slot_len,
        loans,
        stmt_loan,
        stmt_site,
        term_site,
        site_block,
        site_stmt,
        reachable,
        preds,
        loop_blocks,
        live_in,
        live_out,
    )
}

PushSuccs(
    body: &mir.Body,
    bi: int,
    reachable: mut List[bool],
    queue: mut List[int],
): OutOfMemory!void {
    try PushSuccsExcluding(body, bi, -1, reachable, queue)
}

PushSuccsExcluding(
    body: &mir.Body,
    bi: int,
    excluded: int,
    seen: mut List[bool],
    queue: mut List[int],
): OutOfMemory!void {
    match body.blocks[bi].term {
        .Goto(target, span: _) {
            if target != excluded && !seen[target] {
                seen[target] = true
                try queue.Push(target)
            }
        }
        .Branch(cond: _, then_block, else_block, span: _) {
            if then_block != excluded && !seen[then_block] {
                seen[then_block] = true
                try queue.Push(then_block)
            }
            if else_block != excluded && !seen[else_block] {
                seen[else_block] = true
                try queue.Push(else_block)
            }
        }
        .SwitchInt(discr: _, targets_start, targets_len, otherwise, span: _) {
            for ti in targets_start..targets_start + targets_len {
                t := body.switch_targets[ti].block
                if t != excluded && !seen[t] {
                    seen[t] = true
                    try queue.Push(t)
                }
            }
            if otherwise != excluded && !seen[otherwise] {
                seen[otherwise] = true
                try queue.Push(otherwise)
            }
        }
        .Call(callee_sym: _, args_start: _, args_len: _, dest: _, next_block, span: _) {
            if next_block != excluded && !seen[next_block] {
                seen[next_block] = true
                try queue.Push(next_block)
            }
        }
        _ {}
    }
}

OperandIsMove(op: mir.Operand): bool {
    return (op is .Move(place: _)) || (op is .Extract(place: _))
}

RvalueHasMove(body: &mir.Body, rv: mir.Rvalue): bool {
    return match rv {
        .Use(op) { OperandIsMove(op) }
        .Unary(op: _, operand) { OperandIsMove(operand) }
        .Binary(op: _, lhs, rhs) { OperandIsMove(lhs) || OperandIsMove(rhs) }
        .Aggregate(kind: _, ty: _, ops_start, ops_len) {
            var found := false
            for k in ops_start..ops_start + ops_len {
                if OperandIsMove(body.operands[k]) { found = true }
            }
            found
        }
        _ { false }
    }
}

TermHasMove(body: &mir.Body, term: mir.Terminator): bool {
    return match term {
        .Call(callee_sym: _, args_start, args_len, dest: _, next_block: _, span: _) {
            var found := false
            for k in args_start..args_start + args_len {
                if OperandIsMove(body.operands[k]) { found = true }
            }
            found
        }
        _ { false }
    }
}

UnionVec(dst: mut List[bool], src: &List[bool]) {
    for i in 0..dst.Len() {
        if (*src)[i] { dst[i] = true }
    }
}

CopyVec(dst: mut List[bool], src: &List[bool]) {
    for i in 0..dst.Len() {
        dst[i] = (*src)[i]
    }
}

ComputeTermOutLive(
    body: &mir.Body,
    live_in: &List[List[bool]],
    bi: int,
    out: mut List[bool],
) {
    match body.blocks[bi].term {
        .Goto(target, span: _) { UnionVec(out, &(*live_in)[target]) }
        .Branch(cond: _, then_block, else_block, span: _) {
            UnionVec(out, &(*live_in)[then_block])
            UnionVec(out, &(*live_in)[else_block])
        }
        .SwitchInt(discr: _, targets_start, targets_len, otherwise, span: _) {
            for ti in targets_start..targets_start + targets_len {
                UnionVec(out, &(*live_in)[body.switch_targets[ti].block])
            }
            UnionVec(out, &(*live_in)[otherwise])
        }
        .Call(callee_sym: _, args_start: _, args_len: _, dest: _, next_block, span: _) {
            UnionVec(out, &(*live_in)[next_block])
        }
        .Return(span: _) {
            out[0] = true
            for k in 0..body.param_count {
                out[1 + k] = true
            }
        }
        .Unreachable(span: _) {}
    }
}

MarkOperandLive(op: mir.Operand, live: mut List[bool]) {
    match op {
        .Copy(place) { live[place.local] = true }
        .Move(place) { live[place.local] = true }
        .Extract(place) { live[place.local] = true }
        _ {}
    }
}

ApplyStmtLive(body: &mir.Body, stmt: mir.Stmt, live: mut List[bool]) {
    match stmt {
        .Assign(place, rvalue, span: _) {
            if place.proj_len == 0 {
                live[place.local] = false
            } else {
                live[place.local] = true
            }
            match rvalue {
                .Use(op) { MarkOperandLive(op, live) }
                .Ref(mutable: _, place: rp) { live[rp.local] = true }
                .Unary(op: _, operand) { MarkOperandLive(operand, live) }
                .Binary(op: _, lhs, rhs) {
                    MarkOperandLive(lhs, live)
                    MarkOperandLive(rhs, live)
                }
                .Aggregate(kind: _, ty: _, ops_start, ops_len) {
                    for k in ops_start..ops_start + ops_len {
                        MarkOperandLive(body.operands[k], live)
                    }
                }
                .Discriminant(place: dp) { live[dp.local] = true }
            }
        }
        .Consume(place, span: _) { live[place.local] = true }
        .DiscardLinear(span: _) {}
        .ScopeEnd(local, span: _) { live[local] = false }
    }
}

ApplyTermLive(body: &mir.Body, term: mir.Terminator, live: mut List[bool]) {
    match term {
        .Branch(cond, then_block: _, else_block: _, span: _) { MarkOperandLive(cond, live) }
        .SwitchInt(discr, targets_start: _, targets_len: _, otherwise: _, span: _) {
            MarkOperandLive(discr, live)
        }
        .Call(callee_sym: _, args_start, args_len, dest, next_block: _, span: _) {
            if d := dest {
                if d.proj_len == 0 {
                    live[d.local] = false
                } else {
                    live[d.local] = true
                }
            }
            for k in args_start..args_start + args_len {
                MarkOperandLive(body.operands[k], live)
            }
        }
        .Return(span: _) {
            live[0] = true
            for k in 0..body.param_count {
                live[1 + k] = true
            }
        }
        _ {}
    }
}

view struct BlockState {
    must_init: List[bool]
    may_init: List[bool]
    move_sites: List[List[bool]]
    held: List[List[bool]]
    field_held: List[List[bool]]
}

view struct EmitState {
    emitted_escape: List[bool]
    reported_sites: List[bool]
    reported_e0503: List[bool]
    last_uninit_local: int
    last_uninit_bi: int
    last_uninit_si: int
}

NewEmitState(a: &Arena, n_loans: int, n_sites: int): OutOfMemory!EmitState from a {
    var emitted_escape := List[bool].New(a)
    var reported_sites := List[bool].New(a)
    var reported_e0503 := List[bool].New(a)
    try {
        emitted_escape.Resize(n_loans, false)
        reported_sites.Resize(n_sites, false)
        reported_e0503.Resize(n_loans, false)
    }
    return EmitState(
        emitted_escape,
        reported_sites,
        reported_e0503,
        last_uninit_local: -1,
        last_uninit_bi: -1,
        last_uninit_si: -1,
    )
}

NewBlockState(
    a: &Arena,
    n_locals: int,
    n_loans: int,
    n_sites: int,
    n_field_slots: int,
    init_must: bool,
): OutOfMemory!BlockState from a {
    var must_init := List[bool].New(a)
    var may_init := List[bool].New(a)
    try must_init.Resize(n_locals, init_must)
    try may_init.Resize(n_locals, false)
    var move_sites := List[List[bool]].New(a)
    var held := List[List[bool]].New(a)
    for _ in 0..n_locals {
        var ms := List[bool].New(a)
        var hl := List[bool].New(a)
        try {
            ms.Resize(n_sites, false)
            hl.Resize(n_loans, false)
            move_sites.Push(ms)
            held.Push(hl)
        }
    }
    var field_held := List[List[bool]].New(a)
    for _ in 0..n_field_slots {
        var fh := List[bool].New(a)
        try fh.Resize(n_loans, false)
        try field_held.Push(fh)
    }
    return BlockState(must_init, may_init, move_sites, held, field_held)
}

CopyBlockState(dst: mut BlockState, src: &BlockState) {
    for li in 0..dst.must_init.Len() {
        dst.must_init[li] = src.must_init[li]
        dst.may_init[li] = src.may_init[li]
        CopyVec(mut dst.move_sites[li], &src.move_sites[li])
        CopyVec(mut dst.held[li], &src.held[li])
    }
    for fs in 0..dst.field_held.Len() {
        CopyVec(mut dst.field_held[fs], &src.field_held[fs])
    }
}

StateDiffers(a: &BlockState, b: &BlockState): bool {
    for li in 0..a.must_init.Len() {
        if a.must_init[li] != b.must_init[li] || a.may_init[li] != b.may_init[li] { return true }
        for s in 0..a.move_sites[li].Len() {
            if a.move_sites[li][s] != b.move_sites[li][s] { return true }
        }
        for l in 0..a.held[li].Len() {
            if a.held[li][l] != b.held[li][l] { return true }
        }
    }
    for fs in 0..a.field_held.Len() {
        for l in 0..a.field_held[fs].Len() {
            if a.field_held[fs][l] != b.field_held[fs][l] { return true }
        }
    }
    return false
}

ClearBoolList(xs: mut List[bool]) {
    for i in 0..xs.Len() {
        xs[i] = false
    }
}

AnyTrue(xs: &List[bool]): bool {
    for v in xs {
        if v { return true }
    }
    return false
}

ClearLocalHeld(ctx: &BodyContext, st: mut BlockState, local: int) {
    ClearBoolList(mut st.held[local])
    fstart := ctx.field_slot_start[local]
    flen := ctx.field_slot_len[local]
    for f in 0..flen {
        ClearBoolList(mut st.field_held[fstart + f])
    }
}

RecomputeHeldFromFields(ctx: &BodyContext, st: mut BlockState, local: int) {
    ClearBoolList(mut st.held[local])
    fstart := ctx.field_slot_start[local]
    flen := ctx.field_slot_len[local]
    for f in 0..flen {
        UnionVec(mut st.held[local], &st.field_held[fstart + f])
    }
}

AnalyzeBody(
    a: &Arena,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    body: &mir.Body,
    ctx: &BodyContext,
    summaries: mut List[FuncSummary],
    fi: int,
    emit: bool,
    diags: mut diag.DiagList,
): OutOfMemory!bool {
    if ctx.n_blocks == 0 { return false }

    var in_states := List[BlockState].New(a)
    var out_states := List[BlockState].New(a)
    for bi in 0..ctx.n_blocks {
        // Non-entry must_init starts at top (true) so back-edges intersect cleanly.
        var ins := try NewBlockState(
            a,
            ctx.n_locals,
            ctx.n_loans,
            ctx.n_sites,
            ctx.n_field_slots,
            bi != 0,
        )
        var outs := try NewBlockState(
            a,
            ctx.n_locals,
            ctx.n_loans,
            ctx.n_sites,
            ctx.n_field_slots,
            bi != 0,
        )
        if bi == 0 {
            for li in 0..ctx.n_locals {
                loc := &body.locals[li]
                if loc.kind == .Param {
                    ins.must_init[li] = true
                    ins.may_init[li] = true
                    if typed.types.IsCarrier(loc.ty) {
                        ins.held[li][li - 1] = true
                        fstart := ctx.field_slot_start[li]
                        flen := ctx.field_slot_len[li]
                        for f in 0..flen {
                            ins.field_held[fstart + f][li - 1] = true
                        }
                    }
                } else if loc.kind == .Return && loc.ty == check.TyVoid {
                    ins.must_init[li] = true
                    ins.may_init[li] = true
                }
            }
        }
        try in_states.Push(ins)
        try out_states.Push(outs)
    }

    var scratch := try NewBlockState(
        a,
        ctx.n_locals,
        ctx.n_loans,
        ctx.n_sites,
        ctx.n_field_slots,
        false,
    )
    var dummy_live := List[bool].New(a)
    try dummy_live.Resize(ctx.n_locals, false)
    var dummy_emit := try NewEmitState(a, ctx.n_loans, ctx.n_sites)
    var summary_changed := false

    var changed := true
    for changed {
        changed = false
        for bi in 0..ctx.n_blocks {
            if !ctx.reachable[bi] { continue }
            if bi != 0 && JoinPreds(&out_states, &ctx.preds[bi], mut in_states[bi]) {
                changed = true
            }
            CopyBlockState(mut scratch, &in_states[bi])
            for si in 0..body.blocks[bi].stmts.Len() {
                if try TransferStmt(
                    a,
                    typed,
                    body,
                    ctx,
                    bi,
                    si,
                    mut scratch,
                    &dummy_live,
                    mut dummy_emit,
                    summaries,
                    fi,
                    false,
                    diags,
                ) {
                    summary_changed = true
                }
            }
            if try TransferTerm(
                a,
                res,
                typed,
                body,
                ctx,
                bi,
                mut scratch,
                &dummy_live,
                mut dummy_emit,
                summaries,
                fi,
                false,
                diags,
            ) {
                summary_changed = true
            }
            if StateDiffers(&out_states[bi], &scratch) {
                CopyBlockState(mut out_states[bi], &scratch)
                changed = true
            }
        }
    }

    // Final replay with exact per-statement liveness for conflict checks and flow inference.
    var es := try NewEmitState(a, ctx.n_loans, ctx.n_sites)
    for bi in 0..ctx.n_blocks {
        if !ctx.reachable[bi] { continue }
        blk := &body.blocks[bi]
        n_stmts := blk.stmts.Len()

        var live_after := List[List[bool]].New(a)
        for _ in 0..n_stmts {
            var lv := List[bool].New(a)
            try lv.Resize(ctx.n_locals, false)
            try live_after.Push(lv)
        }
        var cur_live := List[bool].New(a)
        try cur_live.Resize(ctx.n_locals, false)
        CopyVec(mut cur_live, &ctx.live_out[bi])
        var term_live := List[bool].New(a)
        try term_live.Resize(ctx.n_locals, false)
        CopyVec(mut term_live, &cur_live)
        ApplyTermLive(body, blk.term, mut cur_live)
        var si := n_stmts
        for si > 0 {
            si -= 1
            CopyVec(mut live_after[si], &cur_live)
            ApplyStmtLive(body, blk.stmts[si], mut cur_live)
        }

        CopyBlockState(mut scratch, &in_states[bi])
        for idx in 0..n_stmts {
            if try ReplayStmt(
                a,
                typed,
                body,
                ctx,
                bi,
                idx,
                mut scratch,
                &live_after[idx],
                mut es,
                summaries,
                fi,
                emit,
                diags,
            ) {
                summary_changed = true
            }
        }
        if try TransferTerm(
            a,
            res,
            typed,
            body,
            ctx,
            bi,
            mut scratch,
            &term_live,
            mut es,
            summaries,
            fi,
            emit,
            diags,
        ) {
            summary_changed = true
        }
    }
    return summary_changed
}

JoinPreds(out_states: &List[BlockState], preds: &List[int], dst: mut BlockState): bool {
    var changed := false
    n_locals := dst.must_init.Len()
    for li in 0..n_locals {
        var nm := true
        var ny := false
        for p in preds {
            if !(*out_states)[p].must_init[li] { nm = false }
            if (*out_states)[p].may_init[li] { ny = true }
        }
        if dst.must_init[li] != nm {
            dst.must_init[li] = nm
            changed = true
        }
        if dst.may_init[li] != ny {
            dst.may_init[li] = ny
            changed = true
        }
        for s in 0..dst.move_sites[li].Len() {
            var mv := false
            for p in preds {
                if (*out_states)[p].move_sites[li][s] { mv = true }
            }
            if dst.move_sites[li][s] != mv {
                dst.move_sites[li][s] = mv
                changed = true
            }
        }
        for l in 0..dst.held[li].Len() {
            var hl := false
            for p in preds {
                if (*out_states)[p].held[li][l] { hl = true }
            }
            if dst.held[li][l] != hl {
                dst.held[li][l] = hl
                changed = true
            }
        }
    }
    for fs in 0..dst.field_held.Len() {
        for l in 0..dst.field_held[fs].Len() {
            var fh := false
            for p in preds {
                if (*out_states)[p].field_held[fs][l] { fh = true }
            }
            if dst.field_held[fs][l] != fh {
                dst.field_held[fs][l] = fh
                changed = true
            }
        }
    }
    return changed
}

ReplayStmt(
    a: &Arena,
    typed: &check.TypedFile,
    body: &mir.Body,
    ctx: &BodyContext,
    bi: int,
    si: int,
    st: mut BlockState,
    live_after: &List[bool],
    es: mut EmitState,
    summaries: mut List[FuncSummary],
    fi: int,
    emit: bool,
    diags: mut diag.DiagList,
): OutOfMemory!bool {
    if body.blocks[bi].stmts[si] is .ScopeEnd(local, span: _) {
        if emit {
            loc := &body.locals[local]
            if typed.types.KindOf(loc.ty) == .Linear && st.may_init[local] {
                try diags.Push(
                    .Flow,
                    "E0402",
                    "linear value is not consumed before its scope ends",
                    loc.span,
                )
            }
            var live_closure := try TransitiveLive(a, ctx, &st, live_after)
            for lid in 0..ctx.n_loans {
                loan := &ctx.loans[lid]
                if loan.is_param || loan.behind_deref || loan.place.local != local { continue }
                if es.emitted_escape[lid] { continue }
                // Skip _0 (return local): returning a local loan is E0603 at Return, not E0505/E0506.
                var escaped := false
                for h in 1..ctx.n_locals {
                    if h != local && live_closure[h] && st.held[h][lid] {
                        escaped = true
                        break
                    }
                }
                if escaped {
                    es.emitted_escape[lid] = true
                    if loc.kind == .Temp {
                        try diags.Push(.Flow, "E0506", "loan outlives temporary", loan.span)
                    } else {
                        try diags.Push(
                            .Flow,
                            "E0505",
                            "loan outlives the local it borrows",
                            loan.span,
                        )
                    }
                }
            }
        }
        st.must_init[local] = false
        st.may_init[local] = false
        ClearBoolList(mut st.move_sites[local])
        ClearLocalHeld(ctx, st, local)
        return false
    }
    return try TransferStmt(
        a,
        typed,
        body,
        ctx,
        bi,
        si,
        st,
        live_after,
        es,
        summaries,
        fi,
        emit,
        diags,
    )
}

TransitiveLive(
    a: &Arena,
    ctx: &BodyContext,
    st: &BlockState,
    base_live: &List[bool],
): OutOfMemory!List[bool] from a {
    var live := List[bool].New(a)
    try live.Resize(ctx.n_locals, false)
    CopyVec(mut live, base_live)
    var changed := true
    for changed {
        changed = false
        for h in 0..ctx.n_locals {
            if !live[h] { continue }
            for lid in 0..ctx.n_loans {
                if !st.held[h][lid] { continue }
                root := ctx.loans[lid].place.local
                if root >= 0 && root < ctx.n_locals && !live[root] {
                    live[root] = true
                    changed = true
                }
            }
        }
    }
    return live
}

LiveWithExtraOp(
    a: &Arena,
    ctx: &BodyContext,
    st: &BlockState,
    live_after: &List[bool],
    extra: mir.Operand,
): OutOfMemory!List[bool] from a {
    var base := List[bool].New(a)
    try base.Resize(ctx.n_locals, false)
    CopyVec(mut base, live_after)
    MarkOperandLive(extra, mut base)
    return try TransitiveLive(a, ctx, st, &base)
}

LiveWithLaterOps(
    a: &Arena,
    body: &mir.Body,
    ctx: &BodyContext,
    st: &BlockState,
    live_after: &List[bool],
    ops_start: int,
    ops_len: int,
    after_k: int,
): OutOfMemory!List[bool] from a {
    var base := List[bool].New(a)
    try base.Resize(ctx.n_locals, false)
    CopyVec(mut base, live_after)
    for j in after_k + 1..ops_len {
        MarkOperandLive(body.operands[ops_start + j], mut base)
    }
    return try TransitiveLive(a, ctx, st, &base)
}

PlacesOverlap(body: &mir.Body, access: mir.Place, loan: mir.Place, shallow: bool): bool {
    if access.local != loan.local { return false }
    p1 := body.PlaceProjs(access)
    p2 := body.PlaceProjs(loan)
    min_len := if p1.Len() < p2.Len() { p1.Len() } else { p2.Len() }
    for i in 0..min_len {
        match p1[i] {
            .Field(index: f1) {
                if p2[i] is .Field(index: f2), f1 != f2 { return false }
            }
            .Downcast(variant: v1) {
                if p2[i] is .Downcast(variant: v2), v1 != v2 { return false }
            }
            .Deref {}
        }
    }
    if shallow {
        for k in p1.Len()..p2.Len() {
            if p2[k] is .Deref { return false }
        }
    }
    return true
}

FindLiveConflict(
    body: &mir.Body,
    ctx: &BodyContext,
    st: &BlockState,
    live: &List[bool],
    access: mir.Place,
    shallow: bool,
    only_exclusive: bool,
    exclude_holder: int,
): int {
    for lid in 0..ctx.n_loans {
        loan := &ctx.loans[lid]
        if loan.is_param { continue }
        if only_exclusive && !loan.mutable { continue }
        if !PlacesOverlap(body, access, loan.place, shallow) { continue }
        for h in 0..ctx.n_locals {
            if h == exclude_holder { continue }
            if (*live)[h] && st.held[h][lid] { return lid }
        }
    }
    return -1
}

HasLiveConflict(
    body: &mir.Body,
    ctx: &BodyContext,
    st: &BlockState,
    live: &List[bool],
    access: mir.Place,
    shallow: bool,
    only_exclusive: bool,
    exclude_holder: int,
): bool {
    return FindLiveConflict(body, ctx, st, live, access, shallow, only_exclusive, exclude_holder) >=
        0
}

SiteReachesInOneIter(
    a: &Arena,
    body: &mir.Body,
    ctx: &BodyContext,
    loop_idx: int,
    site: int,
    use_bi: int,
    use_si: int,
): OutOfMemory!bool {
    sb := ctx.site_block[site]
    ss := ctx.site_stmt[site]
    if sb == use_bi && ss < use_si { return true }
    header := body.loops[loop_idx].header
    var seen := List[bool].New(a)
    try seen.Resize(ctx.n_blocks, false)
    var q := List[int].New(a)
    try PushSuccsExcluding(body, sb, header, mut seen, mut q)
    var h := 0
    for h < q.Len() {
        cur := q[h]
        h += 1
        if !ctx.loop_blocks[loop_idx][cur] { continue }
        if cur == use_bi { return true }
        try PushSuccsExcluding(body, cur, header, mut seen, mut q)
    }
    return false
}

IsMovedInLoop(
    a: &Arena,
    body: &mir.Body,
    ctx: &BodyContext,
    use_bi: int,
    use_si: int,
    sites: &List[bool],
): OutOfMemory!bool {
    for li in 0..body.loops.Len() {
        if !ctx.loop_blocks[li][use_bi] { continue }
        var ok := true
        var any := false
        for s in 0..ctx.n_sites {
            if !(*sites)[s] { continue }
            any = true
            if !ctx.loop_blocks[li][ctx.site_block[s]] {
                ok = false
                break
            }
            if try SiteReachesInOneIter(a, body, ctx, li, s, use_bi, use_si) {
                ok = false
                break
            }
        }
        if any && ok { return true }
    }
    return false
}

CheckLocalReadInit(
    a: &Arena,
    body: &mir.Body,
    ctx: &BodyContext,
    st: &BlockState,
    local: int,
    use_bi: int,
    use_si: int,
    span: load.Span,
    es: mut EmitState,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    loc := &body.locals[local]
    if (loc.kind == .User || loc.kind == .Param) && !st.must_init[local] {
        if AnyTrue(&st.move_sites[local]) {
            var has_new := false
            for s in 0..ctx.n_sites {
                if st.move_sites[local][s] && !es.reported_sites[s] {
                    has_new = true
                    break
                }
            }
            if !has_new { return }
            for s in 0..ctx.n_sites {
                if st.move_sites[local][s] { es.reported_sites[s] = true }
            }
            if try IsMovedInLoop(a, body, ctx, use_bi, use_si, &st.move_sites[local]) {
                try diags.Push(
                    .Flow,
                    "E0405",
                    "value was moved in an earlier iteration of this loop",
                    span,
                )
            } else {
                try diags.Push(.Flow, "E0401", "use of moved value", span)
            }
        } else {
            if es.last_uninit_local == local && es.last_uninit_bi == use_bi &&
                es.last_uninit_si == use_si {
                return
            }
            es.last_uninit_local = local
            es.last_uninit_bi = use_bi
            es.last_uninit_si = use_si
            try diags.Push(.Flow, "E0403", "use of possibly uninitialized local", span)
        }
    }
}

ReadPlaceLoans(
    body: &mir.Body,
    ctx: &BodyContext,
    st: &BlockState,
    place: mir.Place,
    saw_deref: bool,
    out_loans: mut List[bool],
) {
    if !saw_deref && place.proj_len >= 1 {
        projs := body.PlaceProjs(place)
        if projs[0] is .Field(index: fidx), fidx < ctx.field_slot_len[place.local] {
            UnionVec(out_loans, &st.field_held[ctx.field_slot_start[place.local] + fidx])
            return
        }
    }
    UnionVec(out_loans, &st.held[place.local])
}

ProcessOperand(
    a: &Arena,
    typed: &check.TypedFile,
    body: &mir.Body,
    ctx: &BodyContext,
    op: mir.Operand,
    use_bi: int,
    use_si: int,
    site: int,
    span: load.Span,
    st: mut BlockState,
    live: &List[bool],
    es: mut EmitState,
    out_loans: mut List[bool],
    emit: bool,
    diags: mut diag.DiagList,
): OutOfMemory!void {
    match op {
        .Copy(place) {
            props := InspectPlace(body, &typed.types, place)
            if emit {
                try CheckLocalReadInit(
                    a,
                    body,
                    ctx,
                    &st,
                    place.local,
                    use_bi,
                    use_si,
                    span,
                    es,
                    diags,
                )
                if HasLiveConflict(body, ctx, &st, live, place, false, true, -1) {
                    try diags.Push(.Flow, "E0504", "cannot read while exclusively borrowed", span)
                }
            }
            if typed.types.IsCarrier(props.ty) {
                ReadPlaceLoans(body, ctx, &st, place, props.saw_deref, out_loans)
            }
        }
        .Move(place) {
            props := InspectPlace(body, &typed.types, place)
            if emit {
                if place.proj_len > 0 {
                    try diags.Push(
                        .Flow,
                        "E0409",
                        "cannot move value out of a reference or field",
                        span,
                    )
                } else {
                    try CheckLocalReadInit(
                        a,
                        body,
                        ctx,
                        &st,
                        place.local,
                        use_bi,
                        use_si,
                        span,
                        es,
                        diags,
                    )
                    conflict := FindLiveConflict(
                        body,
                        ctx,
                        &st,
                        live,
                        place,
                        false,
                        false,
                        place.local,
                    )
                    if conflict >= 0 && !es.reported_e0503[conflict] {
                        es.reported_e0503[conflict] = true
                        try diags.Push(
                            .Flow,
                            "E0503",
                            "cannot move value while it is borrowed",
                            span,
                        )
                    }
                }
            }
            if typed.types.IsCarrier(props.ty) {
                ReadPlaceLoans(body, ctx, &st, place, props.saw_deref, out_loans)
            }
            if place.proj_len == 0 && !props.saw_deref {
                st.must_init[place.local] = false
                st.may_init[place.local] = false
                ClearLocalHeld(ctx, st, place.local)
                if site >= 0 {
                    st.move_sites[place.local][site] = true
                }
            } else if !props.saw_deref {
                // Suppress cascading E0402 on the enclosing linear local after E0409.
                st.may_init[place.local] = false
            }
        }
        .Extract(place) {
            props := InspectPlace(body, &typed.types, place)
            if emit {
                if props.saw_deref {
                    try diags.Push(.Flow, "E0409", "cannot move value out of a reference", span)
                } else {
                    try CheckLocalReadInit(
                        a,
                        body,
                        ctx,
                        &st,
                        place.local,
                        use_bi,
                        use_si,
                        span,
                        es,
                        diags,
                    )
                }
            }
            if typed.types.IsCarrier(props.ty) {
                ReadPlaceLoans(body, ctx, &st, place, props.saw_deref, out_loans)
            }
        }
        _ {}
    }
}

RecordStoreThroughLoans(
    ctx: &BodyContext,
    st: mut BlockState,
    target_loans: &List[bool],
    value_loans: &List[bool],
    summaries: mut List[FuncSummary],
    fi: int,
    span: load.Span,
    emit: bool,
    diags: mut diag.DiagList,
): OutOfMemory!bool {
    var summary_changed := false
    for tid in 0..ctx.n_loans {
        if !(*target_loans)[tid] { continue }
        tloan := &ctx.loans[tid]
        root := tloan.place.local
        for vid in 0..ctx.n_loans {
            if !(*value_loans)[vid] { continue }
            vloan := &ctx.loans[vid]
            if tloan.is_param {
                if vloan.is_param {
                    if summaries[fi].inferred {
                        if !summaries[fi].into_mask[vloan.param_idx][tloan.param_idx] {
                            summaries[fi].into_mask[vloan.param_idx][tloan.param_idx] = true
                            summary_changed = true
                        }
                    } else if emit && !summaries[fi].into_mask[vloan.param_idx][tloan.param_idx] {
                        try diags.Push(
                            .Flow,
                            "E0604",
                            "store of parameter loan is not declared with into",
                            span,
                        )
                    }
                } else if emit && !vloan.behind_deref {
                    try diags.Push(
                        .Flow,
                        "E0505",
                        "loan of local cannot be stored through a parameter",
                        span,
                    )
                }
            }
            // R11: a stored loan becomes reachable from the target root (including parameter roots).
            st.held[root][vid] = true
            fstart := ctx.field_slot_start[root]
            flen := ctx.field_slot_len[root]
            for f in 0..flen {
                st.field_held[fstart + f][vid] = true
            }
        }
    }
    return summary_changed
}

TransferStmt(
    a: &Arena,
    typed: &check.TypedFile,
    body: &mir.Body,
    ctx: &BodyContext,
    bi: int,
    si: int,
    st: mut BlockState,
    live_after: &List[bool],
    es: mut EmitState,
    summaries: mut List[FuncSummary],
    fi: int,
    emit: bool,
    diags: mut diag.DiagList,
): OutOfMemory!bool {
    stmt := body.blocks[bi].stmts[si]
    site := ctx.stmt_site[bi][si]
    var summary_changed := false

    match stmt {
        .Assign(place, rvalue, span) {
            dprops := InspectPlace(body, &typed.types, place)
            dloc := &body.locals[place.local]
            var live := if emit {
                try TransitiveLive(a, ctx, &st, live_after)
            } else {
                List[bool].New(a)
            }
            var rv_loans := List[bool].New(a)
            try rv_loans.Resize(ctx.n_loans, false)
            var agg_field_loans := List[List[bool]].New(a)
            var copy_src_fields := -1
            var src_field_snap := List[List[bool]].New(a)

            match rvalue {
                .Use(op) {
                    if op is .Copy(place: sp), sp.proj_len == 0 && ctx.field_slot_len[sp.local] > 0 {
                        copy_src_fields = sp.local
                        fstart := ctx.field_slot_start[sp.local]
                        for f in 0..ctx.field_slot_len[sp.local] {
                            var snap := List[bool].New(a)
                            try snap.Resize(ctx.n_loans, false)
                            CopyVec(mut snap, &st.field_held[fstart + f])
                            try src_field_snap.Push(snap)
                        }
                    } else if op is .Move(place: sp),
                        sp.proj_len == 0 && ctx.field_slot_len[sp.local] > 0 {
                        copy_src_fields = sp.local
                        fstart := ctx.field_slot_start[sp.local]
                        for f in 0..ctx.field_slot_len[sp.local] {
                            var snap := List[bool].New(a)
                            try snap.Resize(ctx.n_loans, false)
                            CopyVec(mut snap, &st.field_held[fstart + f])
                            try src_field_snap.Push(snap)
                        }
                    }
                    try ProcessOperand(
                        a,
                        typed,
                        body,
                        ctx,
                        op,
                        bi,
                        si,
                        site,
                        span,
                        st,
                        &live,
                        es,
                        mut rv_loans,
                        emit,
                        diags,
                    )
                }
                .Ref(mutable, place: ref_place) {
                    rprops := InspectPlace(body, &typed.types, ref_place)
                    ref_exclude := if !dprops.saw_deref && place.proj_len == 0 {
                        place.local
                    } else {
                        -1
                    }
                    if emit {
                        try CheckLocalReadInit(
                            a,
                            body,
                            ctx,
                            &st,
                            ref_place.local,
                            bi,
                            si,
                            span,
                            es,
                            diags,
                        )
                        if mutable {
                            if rprops.through_shared {
                                try diags.Push(
                                    .Flow,
                                    "E0507",
                                    "cannot borrow mut through a shared reference",
                                    span,
                                )
                            } else if !rprops.saw_deref && !body.locals[ref_place.local].mutable {
                                try diags.Push(
                                    .Flow,
                                    "E0508",
                                    "cannot borrow immutable binding mutably",
                                    span,
                                )
                            }
                            if HasLiveConflict(
                                body,
                                ctx,
                                &st,
                                &live,
                                ref_place,
                                false,
                                false,
                                ref_exclude,
                            ) {
                                try diags.Push(
                                    .Flow,
                                    "E0501",
                                    "exclusive borrow conflicts with an active loan",
                                    span,
                                )
                            }
                        } else {
                            if HasLiveConflict(
                                body,
                                ctx,
                                &st,
                                &live,
                                ref_place,
                                false,
                                true,
                                ref_exclude,
                            ) {
                                try diags.Push(
                                    .Flow,
                                    "E0504",
                                    "shared borrow conflicts with an active exclusive loan",
                                    span,
                                )
                            }
                        }
                    }
                    // Self-reborrow overwriting `a` (`a = mut *a`) inherits `a`'s underlying
                    // loans without adding a self-referential loan on `a`.
                    self_reborrow := !dprops.saw_deref && place.proj_len == 0 && rprops.saw_deref &&
                        ref_place.local == place.local
                    lid := ctx.stmt_loan[bi][si]
                    if lid >= 0 && !self_reborrow { rv_loans[lid] = true }
                    // R8/R12: borrowing through a reference also carries the loans held by that reference.
                    if rprops.saw_deref {
                        UnionVec(mut rv_loans, &st.held[ref_place.local])
                    }
                }
                .Unary(op: _, operand) {
                    try ProcessOperand(
                        a,
                        typed,
                        body,
                        ctx,
                        operand,
                        bi,
                        si,
                        site,
                        span,
                        st,
                        &live,
                        es,
                        mut rv_loans,
                        emit,
                        diags,
                    )
                }
                .Binary(op: _, lhs, rhs) {
                    var lhs_live := if emit {
                        try LiveWithExtraOp(a, ctx, &st, live_after, rhs)
                    } else {
                        List[bool].New(a)
                    }
                    try ProcessOperand(
                        a,
                        typed,
                        body,
                        ctx,
                        lhs,
                        bi,
                        si,
                        site,
                        span,
                        st,
                        &lhs_live,
                        es,
                        mut rv_loans,
                        emit,
                        diags,
                    )
                    try ProcessOperand(
                        a,
                        typed,
                        body,
                        ctx,
                        rhs,
                        bi,
                        si,
                        site,
                        span,
                        st,
                        &live,
                        es,
                        mut rv_loans,
                        emit,
                        diags,
                    )
                }
                .Aggregate(kind: _, ty: _, ops_start, ops_len) {
                    for k in 0..ops_len {
                        var op_live := if emit {
                            try LiveWithLaterOps(
                                a,
                                body,
                                ctx,
                                &st,
                                live_after,
                                ops_start,
                                ops_len,
                                k,
                            )
                        } else {
                            List[bool].New(a)
                        }
                        var fl := List[bool].New(a)
                        try fl.Resize(ctx.n_loans, false)
                        try ProcessOperand(
                            a,
                            typed,
                            body,
                            ctx,
                            body.operands[ops_start + k],
                            bi,
                            si,
                            site,
                            span,
                            st,
                            &op_live,
                            es,
                            mut fl,
                            emit,
                            diags,
                        )
                        UnionVec(mut rv_loans, &fl)
                        try agg_field_loans.Push(fl)
                    }
                }
                .Discriminant(place: dp) {
                    if emit {
                        try CheckLocalReadInit(
                            a,
                            body,
                            ctx,
                            &st,
                            dp.local,
                            bi,
                            si,
                            span,
                            es,
                            diags,
                        )
                        if HasLiveConflict(body, ctx, &st, &live, dp, false, true, -1) {
                            try diags.Push(
                                .Flow,
                                "E0504",
                                "cannot read while exclusively borrowed",
                                span,
                            )
                        }
                    }
                }
            }

            if emit {
                if dprops.through_shared {
                    try diags.Push(
                        .Flow,
                        "E0507",
                        "cannot write through a shared reference",
                        span,
                    )
                } else if !dprops.saw_deref {
                    if place.proj_len > 0 {
                        try CheckLocalReadInit(
                            a,
                            body,
                            ctx,
                            &st,
                            place.local,
                            bi,
                            si,
                            span,
                            es,
                            diags,
                        )
                    }
                    if (dloc.kind == .User || dloc.kind == .Param) && !dloc.mutable &&
                        (st.may_init[place.local] || place.proj_len > 0) {
                        try diags.Push(
                            .Flow,
                            "E0404",
                            "binding is not var and is already assigned",
                            span,
                        )
                    }
                    exclude := if place.proj_len == 0 { place.local } else { -1 }
                    if HasLiveConflict(body, ctx, &st, &live, place, true, false, exclude) {
                        try diags.Push(.Flow, "E0502", "cannot write to borrowed place", span)
                    }
                } else {
                    try CheckLocalReadInit(
                        a,
                        body,
                        ctx,
                        &st,
                        place.local,
                        bi,
                        si,
                        span,
                        es,
                        diags,
                    )
                    if HasLiveConflict(body, ctx, &st, &live, place, false, false, -1) {
                        try diags.Push(
                            .Flow,
                            "E0502",
                            "cannot write through borrowed reference",
                            span,
                        )
                    }
                    if typed.types.KindOf(dprops.ty) == .Linear {
                        try diags.Push(
                            .Flow,
                            "E0402",
                            "linear value is overwritten without being consumed",
                            span,
                        )
                    }
                }
            }

            if dprops.saw_deref && !dprops.through_shared {
                if AnyTrue(&rv_loans) {
                    var target_loans := List[bool].New(a)
                    try target_loans.Resize(ctx.n_loans, false)
                    UnionVec(mut target_loans, &st.held[place.local])
                    if try RecordStoreThroughLoans(
                        ctx,
                        st,
                        &target_loans,
                        &rv_loans,
                        summaries,
                        fi,
                        span,
                        emit,
                        diags,
                    ) {
                        summary_changed = true
                    }
                }
            } else if !dprops.saw_deref {
                if place.proj_len == 0 {
                    // Overwriting a live unconsumed linear local leaks it (E0402).
                    if emit && typed.types.KindOf(dloc.ty) == .Linear && st.may_init[place.local] {
                        try diags.Push(
                            .Flow,
                            "E0402",
                            "linear value is overwritten without being consumed",
                            dloc.span,
                        )
                    }
                    st.must_init[place.local] = true
                    st.may_init[place.local] = true
                    ClearBoolList(mut st.move_sites[place.local])
                    if typed.types.IsCarrier(dloc.ty) {
                        CopyVec(mut st.held[place.local], &rv_loans)
                        fstart := ctx.field_slot_start[place.local]
                        flen := ctx.field_slot_len[place.local]
                        if flen > 0 {
                            if agg_field_loans.Len() == flen {
                                for f in 0..flen {
                                    CopyVec(mut st.field_held[fstart + f], &agg_field_loans[f])
                                }
                            } else if copy_src_fields >= 0 && src_field_snap.Len() == flen {
                                for f in 0..flen {
                                    CopyVec(mut st.field_held[fstart + f], &src_field_snap[f])
                                }
                            } else {
                                for f in 0..flen {
                                    CopyVec(mut st.field_held[fstart + f], &rv_loans)
                                }
                            }
                        }
                    } else {
                        ClearLocalHeld(ctx, st, place.local)
                    }
                } else {
                    if emit && typed.types.KindOf(dprops.ty) == .Linear && st.may_init[place.local] {
                        try diags.Push(
                            .Flow,
                            "E0402",
                            "linear value is overwritten without being consumed",
                            span,
                        )
                    }
                    if typed.types.IsCarrier(dloc.ty) {
                        projs := body.PlaceProjs(place)
                        flen := ctx.field_slot_len[place.local]
                        if place.proj_len == 1, projs[0] is .Field(index: fidx), fidx < flen {
                            fstart := ctx.field_slot_start[place.local]
                            CopyVec(mut st.field_held[fstart + fidx], &rv_loans)
                            RecomputeHeldFromFields(ctx, st, place.local)
                        } else {
                            if projs[0] is .Field(index: fidx), fidx < flen {
                                UnionVec(
                                    mut st.field_held[ctx.field_slot_start[place.local] + fidx],
                                    &rv_loans,
                                )
                            }
                            UnionVec(mut st.held[place.local], &rv_loans)
                        }
                    }
                }
            }
        }
        .Consume(place, span) {
            var live := if emit {
                try TransitiveLive(a, ctx, &st, live_after)
            } else {
                List[bool].New(a)
            }
            var dummy := List[bool].New(a)
            try dummy.Resize(ctx.n_loans, false)
            try ProcessOperand(
                a,
                typed,
                body,
                ctx,
                .Move(place),
                bi,
                si,
                site,
                span,
                st,
                &live,
                es,
                mut dummy,
                emit,
                diags,
            )
        }
        .DiscardLinear(span) {
            if emit {
                try diags.Push(.Flow, "E0408", "cannot discard a linear value with _", span)
            }
        }
        .ScopeEnd(local, span: _) {
            st.must_init[local] = false
            st.may_init[local] = false
            ClearBoolList(mut st.move_sites[local])
            ClearLocalHeld(ctx, st, local)
        }
    }
    return summary_changed
}

TransferTerm(
    a: &Arena,
    res: &resolve.Resolution,
    typed: &check.TypedFile,
    body: &mir.Body,
    ctx: &BodyContext,
    bi: int,
    st: mut BlockState,
    live_after: &List[bool],
    es: mut EmitState,
    summaries: mut List[FuncSummary],
    fi: int,
    emit: bool,
    diags: mut diag.DiagList,
): OutOfMemory!bool {
    term := body.blocks[bi].term
    term_si := body.blocks[bi].stmts.Len()
    site := ctx.term_site[bi]
    var summary_changed := false
    var live := if emit {
        try TransitiveLive(a, ctx, &st, live_after)
    } else {
        List[bool].New(a)
    }

    match term {
        .Branch(cond, then_block: _, else_block: _, span) {
            var dummy := List[bool].New(a)
            try dummy.Resize(ctx.n_loans, false)
            try ProcessOperand(
                a,
                typed,
                body,
                ctx,
                cond,
                bi,
                term_si,
                site,
                span,
                st,
                &live,
                es,
                mut dummy,
                emit,
                diags,
            )
        }
        .SwitchInt(discr, targets_start: _, targets_len: _, otherwise: _, span) {
            var dummy := List[bool].New(a)
            try dummy.Resize(ctx.n_loans, false)
            try ProcessOperand(
                a,
                typed,
                body,
                ctx,
                discr,
                bi,
                term_si,
                site,
                span,
                st,
                &live,
                es,
                mut dummy,
                emit,
                diags,
            )
        }
        .Call(callee_sym, args_start, args_len, dest, next_block: _, span) {
            var arg_loans := List[List[bool]].New(a)
            for k in 0..args_len {
                var arg_live := if emit {
                    try LiveWithLaterOps(a, body, ctx, &st, live_after, args_start, args_len, k)
                } else {
                    List[bool].New(a)
                }
                var al := List[bool].New(a)
                try {
                    al.Resize(ctx.n_loans, false)
                    ProcessOperand(
                        a,
                        typed,
                        body,
                        ctx,
                        body.operands[args_start + k],
                        bi,
                        term_si,
                        site,
                        span,
                        st,
                        &arg_live,
                        es,
                        mut al,
                        emit,
                        diags,
                    )
                    arg_loans.Push(al)
                }
            }

            callee_fi := res.symbols[callee_sym].decl_index
            // Snapshot callee masks so calling self (recursion) does not alias summaries[fi].
            var from_snap := List[bool].New(a)
            try from_snap.Resize(args_len, false)
            for p in 0..args_len {
                if p < summaries[callee_fi].from_mask.Len() {
                    from_snap[p] = summaries[callee_fi].from_mask[p]
                }
            }
            var into_pairs := List[check.IntoEdge].New(a)
            for s in 0..summaries[callee_fi].into_mask.Len() {
                for d in 0..summaries[callee_fi].into_mask[s].Len() {
                    if summaries[callee_fi].into_mask[s][d] {
                        try into_pairs.Push(check.IntoEdge(src_param: s, dst_param: d))
                    }
                }
            }

            for edge in &into_pairs {
                if edge.src_param < args_len && edge.dst_param < args_len {
                    if try RecordStoreThroughLoans(
                        ctx,
                        st,
                        &arg_loans[edge.dst_param],
                        &arg_loans[edge.src_param],
                        summaries,
                        fi,
                        span,
                        emit,
                        diags,
                    ) {
                        summary_changed = true
                    }
                }
            }

            if dplace := dest {
                var res_loans := List[bool].New(a)
                try res_loans.Resize(ctx.n_loans, false)
                for p in 0..args_len {
                    if from_snap[p] {
                        UnionVec(mut res_loans, &arg_loans[p])
                    }
                }
                st.must_init[dplace.local] = true
                st.may_init[dplace.local] = true
                ClearBoolList(mut st.move_sites[dplace.local])
                if typed.types.IsCarrier(body.locals[dplace.local].ty) {
                    CopyVec(mut st.held[dplace.local], &res_loans)
                    fstart := ctx.field_slot_start[dplace.local]
                    for f in 0..ctx.field_slot_len[dplace.local] {
                        CopyVec(mut st.field_held[fstart + f], &res_loans)
                    }
                } else {
                    ClearLocalHeld(ctx, st, dplace.local)
                }
            }
        }
        .Return(span) {
            for lid in 0..ctx.n_loans {
                if !st.held[0][lid] { continue }
                loan := &ctx.loans[lid]
                if loan.is_param {
                    if summaries[fi].inferred {
                        if !summaries[fi].from_mask[loan.param_idx] {
                            summaries[fi].from_mask[loan.param_idx] = true
                            summary_changed = true
                        }
                    } else if emit && !summaries[fi].from_mask[loan.param_idx] {
                        try diags.Push(
                            .Flow,
                            "E0602",
                            "returned loan is not declared in from clause",
                            span,
                        )
                    }
                } else if emit && !loan.behind_deref {
                    try diags.Push(
                        .Flow,
                        "E0603",
                        "return value borrows a local that ends when the function returns",
                        span,
                    )
                }
            }
        }
        _ {}
    }
    return summary_changed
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
    try File(a, &ast, &res, &typed, &prog, mut diags)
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

test "MIR borrow checker enforces moves, linear values, loan conflicts, and flows" (sys: &System) {
    flow_cases := [
        (src: "linear struct H {\n    id: i32\n}\nClose(h: H) {\n    H(id) := h\n    _ = id\n}\nF() {\n    h := H(id: 1)\n    Close(h)\n    Close(h)\n}\n", code: "E0401"),
        (src: "linear struct H {\n    id: i32\n}\nF() {\n    h := H(id: 1)\n    _ = h.id\n}\n", code: "E0402"),
        (src: "linear struct H {\n    id: i32\n}\nF() {\n    _ = H(id: 1)\n}\n", code: "E0402"),
        (src: "Take(r: mut i32) { *r += 1 }\nF() {\n    var n: i32 = 0\n    r := mut n\n    for {\n        s := r\n        Take(s)\n    }\n}\n", code: "E0405"),
        (src: "linear struct H {\n    id: i32\n}\nstruct W {\n    h: H\n}\nF(w: &W): H { return w.h }\n", code: "E0409"),
        (src: "F() {\n    var n := 1\n    a := mut n\n    b := mut n\n    *a += 1\n    *b += 1\n}\n", code: "E0501"),
        (src: "struct P {\n    x: i32\n    y: i32\n}\nF(): i32 {\n    var p := P(x: 1, y: 2)\n    a := &p.x\n    p.x = 3\n    return *a\n}\n", code: "E0502"),
        (src: "linear struct H {\n    id: i32\n}\nClose(h: H) {\n    H(id) := h\n    _ = id\n}\nF(): i32 {\n    h := H(id: 1)\n    a := &h\n    Close(h)\n    return a.id\n}\n", code: "E0503"),
        (src: "F(): i32 {\n    var n: i32 = 1\n    a := mut n\n    b := &n\n    *a += 1\n    return *b\n}\n", code: "E0504"),
        (src: "F(c: bool): i32 {\n    long: i32 = 1\n    var r := &long\n    if c {\n        short: i32 = 2\n        r = &short\n    }\n    return *r\n}\n", code: "E0505"),
        (src: "struct S {\n    n: mut i32\n}\nF(s: &S) { *s.n = 1 }\n", code: "E0507"),
        (src: "Bump(n: mut i32) { *n += 1 }\nF() {\n    n: i32 = 1\n    Bump(mut n)\n}\n", code: "E0508"),
        (src: "Second(a: &i32, b: &i32): &i32 from a { return b }\n", code: "E0602"),
        (src: "Local(): &i32 {\n    n: i32 = 1\n    return &n\n}\n", code: "E0603"),
        (src: "export struct S {\n    export r: mut &i32\n}\nexport Set(s: mut S, v: &i32) { *s.r = v }\n", code: "E0604"),
        (src: "linear struct H {\n    id: i32\n}\nF(h: H): i32 { return h.id }\n", code: "E0402"),
        (src: "linear struct H {\n    id: i32\n}\nstruct W {\n    h: H\n}\nClose(h: H) {\n    H(id) := h\n    _ = id\n}\nF(w: W) { Close(w.h) }\n", code: "E0409"),
        (src: "F(): i32 {\n    var n: i32 = 1\n    a := mut n\n    b := &*a\n    *a = 2\n    return *b\n}\n", code: "E0502"),
        (src: "F(a: i32, b: i32): i32 {\n    r := &(a + b)\n    return *r\n}\n", code: "E0506"),
        (src: "linear struct H {\n    id: i32\n}\nF(): i32 { return H(id: 1).id }\n", code: "E0402"),
        (src: "linear struct H {\n    id: i32\n}\nstruct W {\n    h: H\n}\nF(w: W) { W(h: _) := w }\n", code: "E0408"),
        (src: "linear struct H {\n    id: i32\n}\nReplace(dst: mut H, src: H) { *dst = src }\n", code: "E0402"),
        (src: "plain view struct Bad {\n    r: mut i32\n}\n", code: "E0408"),
        (src: "struct P {\n    x: i32\n}\nF() {\n    var p: P\n    p.x = 1\n}\n", code: "E0403"),
        (src: "F(): i32 {\n    var n: i32 = 5\n    r := mut n\n    *r = 6\n    return n + *r\n}\n", code: "E0504"),
        (src: "linear struct H {\n    id: i32\n}\nClose(h: H) {\n    H(id) := h\n    _ = id\n}\nF(c: bool) {\n    h := H(id: 1)\n    Close(h)\n    for c { Close(h) }\n}\n", code: "E0401"),
        (src: "StepA(n: int, x: &int): &int {\n    if n <= 0 {\n        local := 7\n        return StepB(n - 1, &local)\n    }\n    return StepB(n - 1, x)\n}\nStepB(n: int, x: &int): &int { return StepC(n, x) }\nStepC(n: int, x: &int): &int {\n    if n <= -2 { return x }\n    return StepA(n - 1, x)\n}\n", code: "E0603"),
        (src: "struct S {\n    a: mut &i32\n    b: &i32\n}\nstruct H {\n    s: S\n}\nDirect(h: mut H, x: S into h) {\n    v := x.b\n    h.s = x\n    *h.s.a = v\n}\n", code: "E0604"),
    ]
    for c in flow_cases {
        diags := try RunPipeline(sys.arena, c.src)
        Assert(diags.Len() == 1)
        Assert(diags.Items()[0].code == c.code)
        Assert(diags.EarliestPhase() is some(.Flow))
    }

    // Disjoint nested field borrows, R13 literals, var ref rebinds, and field overwrites pass.
    for ok_src in [
        "struct P {\n    x: i32\n    y: i32\n}\nF(): i32 {\n    var p := P(x: 1, y: 2)\n    a := &p.x\n    p.y = 4\n    v := *a\n    b := mut p.x\n    *b += p.y\n    return v + p.x\n}\n",
        "struct Inner {\n    x: i32\n    y: i32\n}\nstruct Outer {\n    a: Inner\n    b: Inner\n}\nF(): i32 {\n    var o := Outer(a: Inner(x: 1, y: 2), b: Inner(x: 3, y: 4))\n    r1 := mut o.a.x\n    r2 := mut o.a.y\n    *r1 += 1\n    *r2 += 2\n    return o.a.x + o.a.y\n}\n",
        "struct P {\n    a: mut i32\n    b: i32\n}\nF(): i32 {\n    var n: i32 = 1\n    p := P(a: mut n, b: n)\n    *p.a += p.b\n    return *p.a\n}\n",
        "F(): i32 {\n    var n: i32 = 1\n    var a := mut n\n    *a += 1\n    a = mut n\n    a = mut *a\n    *a += 1\n    return *a\n}\n",
        "struct Box {\n    r: &i32\n}\nF(c: bool): i32 {\n    long: i32 = 1\n    var b := Box(r: &long)\n    if c {\n        short: i32 = 2\n        b.r = &short\n        _ = *b.r\n        b.r = &long\n    }\n    return *b.r\n}\n",
    ] {
        ok := try RunPipeline(sys.arena, ok_src)
        Assert(!ok.HasErrors())
    }
}
