import src.load

export enum Phase {
    Parse
    Imports
    Names
    Types
    Flow
}

export Phase.Name(self): str {
    return match self {
        .Parse { "parse" }
        .Imports { "imports" }
        .Names { "names" }
        .Types { "types" }
        .Flow { "flow" }
    }
}

export Phase.Rank(self): int {
    return match self {
        .Parse { 0 }
        .Imports { 1 }
        .Names { 2 }
        .Types { 3 }
        .Flow { 4 }
    }
}

export plain view struct Diagnostic {
    export phase: Phase
    export code: str
    export message: str
    export span: load.Span
}

export view struct DiagList {
    items: List[Diagnostic]
}

export DiagList.New(a: &Arena): DiagList from a {
    return DiagList(items: List[Diagnostic].New(a))
}

export DiagList.Push(
    mut self,
    phase: Phase,
    code: str into self,
    message: str into self,
    span: load.Span,
): OutOfMemory!void {
    try self.items.Push(Diagnostic(phase, code, message, span))
}

export DiagList.HasErrors(&self): bool {
    return self.items.Len() > 0
}

export DiagList.Len(&self): int {
    return self.items.Len()
}

export DiagList.Items(&self): []Diagnostic {
    return self.items[..]
}

/// Returns the lowest-ranked phase present in this list, matching stage 0's earliest-phase rule.
export DiagList.EarliestPhase(&self): ?Phase {
    if self.items.Len() == 0 { return none }
    var best := self.items[0].phase
    for item in &self.items {
        if item.phase.Rank() < best.Rank() {
            best = item.phase
        }
    }
    return some(best)
}

test "DiagList collects diagnostics and selects the earliest phase" (sys: &System) {
    var diags := DiagList.New(sys.arena)
    Assert(!diags.HasErrors())
    Assert(diags.EarliestPhase().IsNone())
    span := load.Span(file: 0, start: 0, end: 1)
    try {
        diags.Push(.Types, "E0301", "mismatch", span)
        diags.Push(.Names, "E0201", "unknown", span)
        diags.Push(.Types, "E0208", "unused", span)
    }
    Assert(diags.HasErrors())
    Assert(diags.Len() == 3)
    Assert(diags.EarliestPhase() is some(.Names))
    Assert(Phase.Names.Name() == "names")
    Assert(diags.Items()[1].code == "E0201")
}
