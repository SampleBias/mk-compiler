Bump(n: mut i32) {
    *n += 1
}

Grow() {
    n: i32 = 1
    Bump(mut n)
}
