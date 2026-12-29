Add(a: int, b: int): int {
    return a + b
}

Touch(n: int) {
    _ = n
    return
}

export Compute(limit: int, flag: bool): int {
    var total: int = 0
    var i := 0
    for i < limit {
        i += 1
        if i == 2 {
            continue
        }
        if flag && i > 4 {
            break
        }
        {
            step := (i * 2) - 1
            total = total +% step
        }
    }
    Touch(total)
    var pick: int
    if !flag || total == 0 {
        pick = -1
    } else if total > 10 {
        pick = Add(total, ~0)
    } else {
        pick = total
    }
    return pick
}

MinI64(): i64 {
    return -9_223_372_036_854_775_808
}

Forever(): int {
    for {
        return 1
    }
}
