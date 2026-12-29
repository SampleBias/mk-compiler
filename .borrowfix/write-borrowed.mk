struct Point {
    x: i32
    y: i32
}

Read(v: &i32): i32 {
    return *v
}

Write(): i32 {
    var p := Point(x: 1, y: 2)
    a := &p.x
    p.x = 3
    return Read(a)
}
