linear struct Handle {
    id: i32
}

struct Wrap {
    h: Handle
}

Inner(w: &Wrap): Handle {
    return w.h
}
