Take(r: mut i32) {
    *r += 1
}

Again() {
    var n: i32 = 0
    r := mut n
    for {
        s := r
        Take(s)
    }
}
