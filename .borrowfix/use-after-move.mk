linear struct Handle {
    id: i32
}

Close(h: Handle) {
    Handle(id) := h
    _ = id
}

Twice() {
    h := Handle(id: 1)
    Close(h)
    Close(h)
}
