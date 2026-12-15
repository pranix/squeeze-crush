# squeeze-crush

Native (pure-Crush) [squeeze](https://github.com/nixpt/squeeze):
the cargo-shaped command surface for Crush packages, implemented
in Crush itself. Like upstream, squeeze is the front door and
`crush-pkg` is the engine underneath: this capsule orchestrates
`crush-pkg` + `crush-run` (and `polish` for fmt/lint) through
`process.exec`, and does scaffolding checks and manifest edits
itself. It never reimplements dependency resolution, compilation,
or the VM.

Status: **v0.1.0 prototype**. Local only; the name collides with
nixpt's Rust tool, so registry naming is a later call.

## Requirements

- Crush 0.13.0 (`crush-run`, `crush-pkg` on PATH, or pass
  `--crush-run PATH` / `--crush-pkg PATH`).
- The `toml` capsule (declared dependency, fetched by crush-pkg).
- `polish` on PATH (or `--polish PATH`) for `fmt` / `lint` only.
- Grants: `--process --fs` with an `--fs-root` covering the
  package. Run from the package root, or pass `--dir DIR`.

```sh
crush-run run --process --fs --fs-root . -L src -L <toml>/src \
    src/cli.crush -- run -- --help
```

## Commands

| Command | What it does |
|---|---|
| `squeeze new NAME [--cli \| --lib] [--dir DIR]` | Create a package in the standard layout (delegates scaffolding to `crush-pkg new`). `--cli`: facet git dependency. `--lib`: `src/lib.crush`, no `main`. |
| `squeeze build [--release]` | Compile to `target/NAME.cvm1` + `target/NAME.casm`; `--release` copies them to `target/release/` (same code, no optimisation levels). |
| `squeeze run [--release] [--fs] [--env] [--time] [-- ARGS…]` | Build, then run the built `.cvm1`. `ARGS` are the program's `sys.args()`; the grant flags pass through to `crush-run`. |
| `squeeze` | Same as `squeeze run`. |
| `squeeze check` | Compile without writing `target/`, compare used capabilities with `[capabilities]`. |
| `squeeze test [FILTER]` | Run each `tests/*.crush` in its own process, with `src/`, the package by name, and dependencies importable. Output only for failures; ends `test result: ok. N passed; M failed`. |
| `squeeze clean` | Remove `target/`. |
| `squeeze add NAME --git URL (--tag T \| --rev R \| --branch B)` | Add or replace a git dependency, validated by `crush-pkg check`; a bad URL or tag changes nothing (manifest and lock roll back). |
| `squeeze add NAME --path DIR` | Add a path dependency. |
| `squeeze remove NAME` | Remove a dependency from `capsule.toml` and `capsule.lock`. |
| `squeeze fmt [--check]` / `squeeze lint` | Run polish over `src/` and `tests/`; exit status passes through. |

Global options (before the command): `--offline`, `--dir DIR`,
`--crush-pkg PATH`, `--crush-run PATH`, `--polish PATH`,
`--version`. Every command takes `--help`.

Exit codes: 0 success, 1 failure, 2 usage. `run` and bare
`squeeze` exit with the program's own status (`sys.exit(3)` gives
3). Status lines go to stderr; stdout carries only program (or
test) output.

## Examples

```sh
squeeze new hello --lib
squeeze new app
squeeze --dir app add hello --path ../hello
squeeze --dir app run -- squeeze     # hello, squeeze
squeeze --dir app test
squeeze --dir app build --release
```

## Divergences from Rust squeeze

- **No streaming output.** `process.exec` captures child output;
  it is printed after the child finishes. Interactive programs
  also get no stdin.
- **Manifest edits rewrite `capsule.toml` canonically** via the
  toml capsule (no `toml_edit` in Crush): comments and formatting
  elsewhere in the file are lost on `add` / `remove`.
- **No `SQUEEZE_ADMIT`** build-admission wrapper, and no
  `$SQUEEZE_POLISH`: there is no env capability in the grant set,
  so polish is `--polish PATH` (default `polish` on PATH).
- **No ancestor search** for `capsule.toml`: the fs sandbox
  rejects `../` probes that escape `--fs-root`, so run from the
  package root or pass `--dir`.
- **Tests run with no grants** (no fs/env/time), matching
  upstream's default runner; dependency entries are linked under
  `target/squeeze-test-links/` so `import NAME` resolves.
- Script/native capsules delegate `run` to `crush-pkg run`
  (build output and program output cannot be separated there).

## Layout

The implementation lives in `src/cli.crush` (the capsule entry):
the package is named `squeeze`, so `import squeeze` resolves to
the entry and a sibling library module cannot be imported from it
without a cycle. `src/squeeze.crush` re-exports the pub helpers
for `-L` consumers and the unit tests. One dependency: `toml`
(manifest parse/render); argument parsing is hand-rolled to keep
the dep list at one.

## Tests

```sh
bash run-tests.sh
```

crush-pkg check, capability audit (exactly the declared grants),
a crush-test unit suite, and an end-to-end fixture in a temp dir
against the real 0.13.0 toolchain: new, add (path + rolled-back
git), check, run with exit-code passthrough, release build, test
pass/fail/filter, remove, clean, fmt-without-polish, usage errors.
No network.

## License

MIT OR Apache-2.0.
