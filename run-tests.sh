#!/usr/bin/env bash
# Runs the squeeze-crush checks: crush-pkg check, capability audit
# (exactly the declared grants), crush-test unit suite, and an
# end-to-end fixture driving the real 0.13.0 toolchain in a temp
# dir (new/add/check/run/build/test/remove/clean/usage).
# Expects a crush 0.13.0 toolchain (or set CRUSH_BIN). Dependency
# sources resolve from TOML_SRC / CRUSH_TEST_SRC, then sibling
# checkouts, then the crush-pkg cache. No network: the only git
# dependency exercised is an --offline add that must roll back.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
CRUSH_BIN="${CRUSH_BIN:-$HOME/workspace/crush-bin/crush-0.13.0-x86_64-unknown-linux-gnu}"
CRUSH_RUN="${CRUSH_RUN:-$CRUSH_BIN/crush-run}"
CRUSH_PKG="${CRUSH_PKG:-$CRUSH_BIN/crush-pkg}"
OUT="$(mktemp)"
ERR="$(mktemp)"
TMP="$(mktemp -d)"
trap 'rm -f "$OUT" "$ERR"; rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

first_dir() {
    for d in "$@"; do
        if [ -n "$d" ] && [ -d "$d" ]; then
            echo "$d"
            return
        fi
    done
    echo ""
}

echo "=== 1. crush-pkg check ==="
(cd "$ROOT" && "$CRUSH_PKG" check)

TOML_SRC="$(first_dir "${TOML_SRC:-}" "$ROOT/../toml-crush/src" "$HOME"/.cache/crush-pkg/git/github.com/toml-crush-*/*/src)"
CRUSH_TEST_SRC="$(first_dir "${CRUSH_TEST_SRC:-}" "$ROOT/../crush-test/src" "$HOME/workspace/crush-test/src" "$HOME"/.cache/crush-pkg/git/github.com/crush-test-*/*/src)"
[ -n "$TOML_SRC" ] || fail "toml sources not found (set TOML_SRC)"
[ -n "$CRUSH_TEST_SRC" ] || fail "crush-test sources not found (set CRUSH_TEST_SRC)"
echo "toml: $TOML_SRC"
echo "crush-test: $CRUSH_TEST_SRC"

echo ""
echo "=== 2. Capability audit: exactly the declared grants ==="
CAPS_OUT="$("$CRUSH_RUN" caps -L "$ROOT/src" -L "$TOML_SRC" "$ROOT/src/cli.crush" 2>/dev/null)"
echo "$CAPS_OUT"
{ echo "$CAPS_OUT" | grep -qF "    --fs: fs.exists, fs.is_file, fs.list, fs.mkdir, fs.read, fs.write" || { echo "$CAPS_OUT" | grep -qF "    --fs: fs.mkdir, fs.write" && echo "$CAPS_OUT" | grep -qF "    --fs-read-only: fs.exists, fs.is_file, fs.list, fs.read"; }; } \
    || fail "cli.crush must need exactly the six fs grants"
echo "$CAPS_OUT" | grep -qF "    --process: process.exec" \
    || fail "cli.crush must need exactly --process: process.exec"
echo "OK: cli.crush needs exactly the declared grants"

echo ""
echo "=== 3. Running tests/test_squeeze.crush (powered by crush-test) ==="
"$CRUSH_RUN" run -L "$ROOT/src" -L "$TOML_SRC" -L "$CRUSH_TEST_SRC" \
    --max-steps 50000000 "$ROOT/tests/test_squeeze.crush" < /dev/null

# squeeze itself, run from the temp dir with the temp dir as fs-root.
squeeze() {
    (cd "$TMP" && "$CRUSH_RUN" run --process --fs --fs-root "$TMP" \
        -L "$ROOT/src" -L "$TOML_SRC" --max-steps 50000000 \
        "$ROOT/src/cli.crush" -- \
        --crush-pkg "$CRUSH_PKG" --crush-run "$CRUSH_RUN" "$@" < /dev/null)
}

# Run squeeze expecting a specific exit code; stdout in $OUT, stderr in $ERR.
expect_exit() {
    local want="$1"; shift
    set +e
    squeeze "$@" > "$OUT" 2> "$ERR"
    local got=$?
    set -e
    if [ "$got" != "$want" ]; then
        echo "--- stdout:" >&2; cat "$OUT" >&2
        echo "--- stderr:" >&2; cat "$ERR" >&2
        fail "squeeze $* must exit $want, got $got"
    fi
    echo "OK: squeeze $* exits $want"
}

echo ""
echo "=== 4. End-to-end fixture in $TMP ==="

expect_exit 0 new hello --lib
[ -f "$TMP/hello/capsule.toml" ] || fail "new --lib must write capsule.toml"
[ -f "$TMP/hello/src/lib.crush" ] || fail "new --lib must write src/lib.crush"
grep -qF "Created" "$ERR" || fail "new must report Created on stderr"

expect_exit 1 new hello --lib
grep -qF "already exists" "$ERR" || fail "new over existing dir must say so"

expect_exit 0 new app
cat > "$TMP/app/src/main.crush" <<'EOF'
import hello { greet }
pub fn greeting() {
    return "hello from Crush"
}
fn main() {
    let args = sys.args()
    let who = "world"
    if len(args) > 0 { who = args[0] }
    io.print(greet(who))
    if who == "fail" { sys.exit(3) }
}
EOF

expect_exit 0 --dir app add hello --path ../hello
grep -qF 'name = "hello"' "$TMP/app/capsule.toml" || fail "add must write the dependency"
grep -qF 'path = "../hello"' "$TMP/app/capsule.toml" || fail "add must write the path"
grep -qF "Adding hello" "$ERR" || fail "add must report Adding on stderr"

expect_exit 0 --dir app check

expect_exit 0 --dir app run -- squeeze
grep -qxF "hello, squeeze" "$OUT" || fail "run stdout must be exactly the program output"
grep -qF "Running" "$ERR" || fail "run status must go to stderr"

expect_exit 0 --dir app
grep -qxF "hello, world" "$OUT" || fail "bare squeeze must run the program"

expect_exit 3 --dir app run -- fail
grep -qxF "hello, fail" "$OUT" || fail "run must still print before exiting 3"

expect_exit 0 --dir app build --release
[ -f "$TMP/app/target/release/app.cvm1" ] || fail "build --release must write target/release/app.cvm1"
[ -f "$TMP/app/target/release/app.casm" ] || fail "build --release must write target/release/app.casm"

expect_exit 0 --dir hello test
grep -qF "test result: ok. 1 passed; 0 failed" "$OUT" || fail "hello test summary"

mkdir -p "$TMP/app/tests"
cat > "$TMP/app/tests/good.crush" <<'EOF'
import hello { greet }
pub fn greeting() {
    return "hello from Crush"
}
fn main() {
    if greet("test") != "hello, test" { sys.exit(1) }
}
EOF
cat > "$TMP/app/tests/bad.crush" <<'EOF'
fn main() {
    io.print("bad test output")
    sys.exit(1)
}
EOF
expect_exit 1 --dir app test
grep -qF "test tests/good.crush ... ok" "$OUT" || fail "good test must pass"
grep -qF "test tests/bad.crush ... FAILED" "$OUT" || fail "bad test must fail"
grep -qF "bad test output" "$OUT" || fail "failure output must be shown"
grep -qF "test result: FAILED. 2 passed; 1 failed" "$OUT" || fail "test summary"

expect_exit 0 --dir app test good
grep -qF "test result: ok. 1 passed; 0 failed" "$OUT" || fail "filtered test summary"

cp "$TMP/app/capsule.toml" "$TMP/manifest.before"
expect_exit 1 --offline --dir app add facet --git https://github.com/nixpt/facet --tag v9.9.9
diff -q "$TMP/manifest.before" "$TMP/app/capsule.toml" > /dev/null \
    || fail "failed git add must leave capsule.toml unchanged"
echo "OK: failed git add rolled back"

expect_exit 1 --dir app add nope --path ../nope
diff -q "$TMP/manifest.before" "$TMP/app/capsule.toml" > /dev/null \
    || fail "failed path add must leave capsule.toml unchanged"
echo "OK: failed path add changed nothing"

expect_exit 0 --dir app remove hello
if grep -qF 'name = "hello"' "$TMP/app/capsule.toml"; then
    fail "remove must drop the dependency"
fi
expect_exit 1 --dir app remove hello

expect_exit 0 --dir app clean
[ ! -e "$TMP/app/target" ] || fail "clean must remove target/"

expect_exit 0 new tool --cli
grep -qF 'name = "facet"' "$TMP/tool/capsule.toml" || fail "new --cli must depend on facet"

expect_exit 1 --polish /nonexistent/polish --dir app fmt
grep -qF "needs polish" "$ERR" || fail "fmt without polish must say how to install it"

expect_exit 2 frobnicate
expect_exit 2 --dir app run --bogus
expect_exit 2 new
for cmd in new build run check test clean add remove fmt lint; do
    expect_exit 0 "$cmd" --help
    grep -qF "usage: squeeze $cmd" "$OUT" || fail "$cmd --help must print usage"
done
expect_exit 0 --help
expect_exit 0 --version
grep -qxF "squeeze 0.1.0" "$OUT" || fail "--version output"

echo ""
echo "ALL SQUEEZE-CRUSH CHECKS PASSED."
