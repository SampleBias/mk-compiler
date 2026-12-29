Escape(flag: bool): i32 {
    long: i32 = 1
    var r := &long
    if flag {
        short: i32 = 2
        r = &short
    }
    return *r
}
