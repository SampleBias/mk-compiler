linear struct Handle {
    id: i32
}

Close(h: Handle) {
    Handle(id) := h
    _ = id
}

Read(h: &Handle): i32 {
    return h.id
}

Moved(): i32 {
    h := Handle(id: 1)
    a := &h
    Close(h)
    return Read(a)
}
