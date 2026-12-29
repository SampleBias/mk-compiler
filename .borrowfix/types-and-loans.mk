export struct Point {
    export x: i32
    export y: i32
}

export linear struct Handle {
    id: i32
}

export plain view struct SpanView {
    export start: int
    export end: int
}

export enum Shape {
    Dot
    Circle(r: i32)
    Rect(w: i32, h: i32)
}

export struct RefBox {
    export r: mut &i32
}

export Acquire(id: i32): Handle {
    return Handle(id)
}

export Close(h: Handle): i32 {
    Handle(id) := h
    return id
}

UseHandle(h: &Handle): i32 {
    return h.id
}

Bump(n: mut i32) {
    *n += 1
}

BumpTwice(r: mut i32) {
    Bump(r)
    Bump(r)
}

PrivPick(a: &i32, b: &i32, first: bool): &i32 {
    if first {
        return a
    }
    return b
}

export Pick(a: &i32, b: &i32, first: bool): &i32 from a, b {
    return PrivPick(a, b, first)
}

export StoreRef(b: mut RefBox, v: &i32 into b) {
    *b.r = v
}

export Area(s: Shape): i32 {
    match s {
        .Dot {
            return 0
        }
        .Circle(r) {
            return r * r
        }
        .Rect(w, h) {
            return w * h
        }
    }
}

export MakeDot(): Shape {
    return .Dot
}

export Run(flag: bool): i32 {
    var p := Point(x: 1, y: 2)
    p.x = 4
    var n: i32 = p.x
    a := mut n
    *a += 1
    b := mut n
    *b += 2
    BumpTwice(mut n)

    h := Acquire(n)
    got := UseHandle(&h)
    closed := Close(h)

    sv := SpanView(start: 0, end: 5)
    sv2 := sv
    _ = sv2.end

    var cell: &i32 = &p.x
    var box := RefBox(r: mut cell)
    StoreRef(mut box, &p.y)
    picked := Pick(&p.x, &p.y, flag)

    c := Shape.Circle(r: 3)
    d := MakeDot()
    return got + closed + *picked + Area(c) + Area(d)
}
