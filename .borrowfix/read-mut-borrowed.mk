Read(v: &i32): i32 {
    return *v
}

Conflict(): i32 {
    var n: i32 = 1
    a := mut n
    v := Read(&n)
    *a += 1
    return v
}
