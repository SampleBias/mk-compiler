linear struct Handle {
    id: i32
}

Use(h: &Handle): i32 {
    return h.id
}

Forget(): i32 {
    h := Handle(id: 1)
    return Use(&h)
}
