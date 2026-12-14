# Resolve a set of top-level Alpine package names into the complete set of
# .apk filenames (plus which repository each lives in), using a concatenated
# APKINDEX from the pinned ALPINE_BRANCH main + community repositories.
#
# Input is produced by 06-fetch-apks.sh: each APKINDEX record is emitted with
# an extra "R:main" / "R:community" line, then all records are concatenated
# with blank lines between them.
#
#   awk -v seeds="pkg1 pkg2 ..." -f extra-apks-resolve.awk ALL_INDEX
#
# Output: one "<name>-<version>.apk <repo>" line per package, unsorted.
#
# apk dependencies may be plain package names, virtual provides (so:...,
# cmd:..., pc:...), version constraints (foo>=1.2), conflicts (!foo) or
# absolute paths (/bin/sh). We build a provides map first, then walk the
# dependency graph until it reaches a fixed point.

BEGIN { RS=""; FS="\n" }
{
    P=""; V=""; D=""; PR=""; R=""
    for (i = 1; i <= NF; i++) {
        x = $i
        if      (x ~ /^P:/) P = substr(x, 3)
        else if (x ~ /^V:/) V = substr(x, 3)
        else if (x ~ /^D:/) D = substr(x, 3)
        else if (x ~ /^p:/) PR = substr(x, 3)
        else if (x ~ /^R:/) R = substr(x, 3)
    }
    if (P == "") next
    ver[P] = V; repo[P] = R; deps[P] = D
    n = split(PR, a, " ")
    for (j = 1; j <= n; j++) {
        key = a[j]
        sub(/=.*/, "", key)
        if (!(key in provides)) provides[key] = P
    }
}
END {
    split(seeds, s, " ")
    for (i in s) if (s[i] != "") want[s[i]] = 1
    changed = 1
    while (changed) {
        changed = 0
        for (p in want) {
            if (seen[p]) continue
            seen[p] = 1
            n = split(deps[p], d, " ")
            for (j = 1; j <= n; j++) {
                x = d[j]
                if (x == "" || x ~ /^!/ || x ~ /^\//) continue
                sub(/[<>=~].*/, "", x)
                if (x ~ /^(so|cmd|pc|pkgconfig):/) {
                    if (x in provides) x = provides[x]
                    else continue
                }
                if (x == "" || x in want) continue
                want[x] = 1
                changed = 1
            }
        }
    }
    for (p in want) {
        if (ver[p] == "" || repo[p] == "") continue
        printf "%s-%s.apk %s\n", p, ver[p], repo[p]
    }
}
