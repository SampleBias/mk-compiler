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
    seq: int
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
    // Several loan paths can report the same error on one MIR instruction.
    if phase == .Flow {
        for item in &self.items {
            if item.phase == phase && item.code == code && item.span.file == span.file &&
                item.span.start == span.start && item.span.end == span.end {
                return
            }
        }
    }
    seq := self.items.Len()
    try self.items.Push(Diagnostic(phase, code, message, span, seq))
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

/// Orders diagnostics by source span while preserving emission order on equal spans.
export DiagList.Sort(mut self) {
    var items := mut self.items[..]
    items.Sort(fn(a: &Diagnostic, b: &Diagnostic): bool {
        if a.span.file != b.span.file { return a.span.file < b.span.file }
        if a.span.start != b.span.start { return a.span.start < b.span.start }
        if a.span.end != b.span.end { return a.span.end < b.span.end }
        return a.seq < b.seq
    })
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

test "DiagList collects diagnostics, sorts by span, and selects the earliest phase" (sys: &System) {
    var diags := DiagList.New(sys.arena)
    Assert(!diags.HasErrors())
    Assert(diags.EarliestPhase().IsNone())
    late := load.Span(file: 0, start: 20, end: 25)
    early := load.Span(file: 0, start: 4, end: 8)
    try {
        diags.Push(.Types, "E0301", "mismatch", late)
        diags.Push(.Names, "E0201", "unknown", early)
        diags.Push(.Types, "E0208", "unused", early)
    }
    Assert(diags.HasErrors())
    Assert(diags.Len() == 3)
    Assert(diags.EarliestPhase() is some(.Names))
    Assert(Phase.Names.Name() == "names")
    diags.Sort()
    Assert(diags.Items()[0].code == "E0201")
    Assert(diags.Items()[1].code == "E0208")
    Assert(diags.Items()[2].code == "E0301")
}
