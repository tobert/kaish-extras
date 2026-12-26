# AGENTS.md

Orientation for AI agents working in this repo. `CLAUDE.md` is a symlink here.
Architecture and build docs live in [README.md](README.md) — read that first;
this file is only what you need beyond it to work effectively.

The one principle that shapes everything: this repo is an **honest external
embedder** of kaish. `kaish-web` consumes the same public API any embedder gets.
When it needs a boundary that doesn't exist, the fix is a kaish PR (same
maintainer), never a fork or a workaround here.

## Commands

Build, serve, smoke, and e2e commands are in README.md ("Building the site") —
use those. Beyond them:

```bash
# One-time: the wasm target (the only target kaish-web builds for)
rustup target add wasm32-unknown-unknown

# Lint — must be clean
cargo clippy --target wasm32-unknown-unknown -p kaish-web --all-targets
```

There are no cargo tests in this workspace — the checks are smoke.html and
`scripts/e2e.ts`. The e2e must be **real-time** (it polls over raw CDP):
`--virtual-time-budget` cannot wait on a Web Worker, which is why smoke.html
(main-thread wasm) and e2e.ts (worker) are separate harnesses. New site
behavior gets an e2e stage. PRs run clippy + site build + e2e
(`.github/workflows/ci.yml`); pushes to main run the same build + e2e as the
gate in front of the Pages deploy (`.github/workflows/pages.yml`) — that gate
has caught real broken deploys.

## kaish dependency pinning

The root `Cargo.toml` names **published crates.io versions** of kaish
(0.20.0 in `Cargo.lock` as of 2026-12-26). Rules:

- **`kaish-web` and the tool crates ask for different versions.**
  `kaish-kernel` and `kaish-client`, which `kaish-web` links, are `"0.20"`.
  `kaish-tool-api` and `kaish-types`, which the tool crates link, are
  `">=0.19, <0.21"`, and so is each tool crate's `kaish-kernel`
  dev-dependency. Keep the two tool crates on the same range.
- **A build resolves one version of each kaish crate.** Two copies of
  `kaish-types` mean our `Tool` impl does not satisfy the embedder's kernel
  `Tool`, and the embedder fails to compile. Check with
  `cargo tree -i kaish-types` and `-i kaish-tool-api`.
- **A new lockfile on 0.19 resolves two copies.** Cargo does not unify across
  pre-1.0 minors, so for a range it takes the newest one. Measured 2026-12-26
  with an embedder that depends on `kaish-kernel` and both tool crates:

  | embedder's kernel | lockfile | `kaish-types`, `kaish-tool-api` |
  |---|---|---|
  | `"0.20"` | new | 0.20.0 |
  | `"0.19"` | new | **0.19.0 and 0.20.0** |
  | `"0.19"` | already holds 0.19.0, tool crates added | 0.19.0 |

  The fix for the middle row, in the embedder:

  ```bash
  cargo update -p kaish-tool-api@0.20.0 --precise 0.19.0
  cargo update -p kaish-types@0.20.0 --precise 0.19.0
  ```
- **The range is checked at both ends.** The ordinary CI jobs test 0.20.0.
  `scripts/test-low-end.sh` removes `kaish-web` from the workspace, resolves
  every kaish crate to 0.19.0, and runs the tool crates' tests. Run it after a
  change to either tool crate. A range without this check claims a
  compatibility nobody tested.
- **Widening the range is a measured change.** Raise the upper bound only
  after the tool crates build and pass on the new minor. Drop the low end when
  code here needs something only the newer minor has.
- **A cross-boundary break is invisible from the repo that causes it, so "our
  tests pass" is not evidence about it.** A split-capable range resolves to one
  copy here and to two in the embedder's graph; our whole suite stays green
  either way, because the second copy only exists once someone links both us
  and kaish. The same shape bit kaijutsu on 0.17's leading-zero refusal: their
  script was green in CI at 14:00 and a hard error at 03:00, because
  `date '+%H'` pads and `[[ "$hour" -lt 6 ]]` then refuses the padded number.
  What catches this class is a check that runs *where the failure lands* — the
  low-end resolution job for the range, the embedder's own build for the pin —
  never a greener suite on this side. kaijutsu-lead's generalization, from
  having been on the receiving end of both in one day.
- **A kaish minor can change behavior without failing to compile.** 0.16 built
  clean here on the first try with every test binary green, and its changelog
  still carried a dozen **Changed** entries no compiler could have caught. 0.17
  compiled clean too and broke one test — `help <tool>` grew a `Subcommands:`
  roster with every flag's description under it, so `router_kernel_drift`'s
  whole-document substring needle started matching `git info` inside `git diff
  --patch`'s prose. Read the entries and decide each one against this
  workspace; check the answer at the source rather than reasoning from the
  entry. The 0.16 entry that looked like it moved `$(git …)` turned out not to
  — see "Command substitution binds text".
- **`help <tool>` rendered one level of subcommands, not two, through 0.17.0** —
  an agent reading `help git` saw `worktree — Work with the repository's
  working trees` and never learned that `list` was the verb under it. Fixed in
  kaish 0.17.1: `kaish-help`'s `push_subcommand_roster` now recurses to any
  depth, one flat two-space line per full path (`worktree list — …`). The
  0.17.2 bump here landed that fix and turned `router_kernel_drift` red as
  planned, but not quite as planned: the roster emits one row **per schema
  node**, so `worktree` kept its own row alongside the new `worktree list`
  row, rather than the leaf replacing the node as the pre-bump plan assumed.
  `expected` in `router_kernel_drift.rs` is now built from every prefix of
  each enabled verb's path (`path_prefixes`), not the verb alone — checked
  against the actual roster output and against `kaish-help`'s renderer
  (`push_subcommand_roster` in `topic.rs`), not reasoned from the changelog.
- **What 0.18 changed here** (bumped 2026-10-11). `ToolCtx` is sealed, so
  both crates' test `TestCtx` is now a constructor for the kernel's own
  `ExecContext` — tests run against the real context and its path
  resolution. A kernel now answers `--help` for a verbatim tool itself,
  printing the whole tool tree, unless the root schema claims `help`; the git
  tool claims it so `git log --help` shows one verb. 0.18.0 parses `HEAD~1`
  and `HEAD^` unquoted, which retired the K3 canary; 0.18.1 carries
  `to_argv`'s repeatable-flag fix (kaish #525), which neither crate here
  needs now (git binds verbatim, curl binds raw argv).
- **What 0.20 changed here** (bumped 2026-12-26). Nothing failed to build and
  nothing failed a test, on 0.20.0 or on 0.19.0. The 0.20 entries a tool could
  see: bare `echo` prints a newline, `ExecuteOptions` is `#[non_exhaustive]`
  (no crate here builds one with a struct literal), and `--json` serializes a
  tool's `.data` before its `OutputData`.
- **What 0.19 changed here** (bumped 2026-11-10). Nothing failed to build and
  nothing failed a test: both tool crates and `kaish-web` compiled unchanged,
  and clippy is clean on native and wasm. The 0.19 entries decided against
  this workspace: `DirEntry` gains `links`, `blocks`, `owner` and `group`
  (no crate here implements `Filesystem`; a grep for `impl .* Filesystem for`
  finds none); `ls -l`, `stat` and `date` print GNU's formats (`scripts/e2e.ts`
  runs none of the three); `%` is now a word character, so `git log
  --format=%an` lexes unquoted and reaches the tool (kaish #528; measured with
  the git probe, where the tool then refuses `--format`). Quoted forms in our
  docs and tests still work and are not changed here.
- `kaish-kernel` is `default-features = false`. Keep it that way: a sibling
  crate enabling kernel default features tramples the no-default choice
  (`localfs` etc. must not leak into the browser build).
- **A published version is the default state, not a git rev.** Depending on a
  rev while claiming to be an ordinary consumer is the one place the
  honest-embedder posture is weaker than it looks: a rev is an affordance no
  real embedder has. Go back to one only while developing against an unreleased
  kaish boundary, and come back off it.
- Workflow for changes that need a kaish-side boundary: open a kaish PR, pin all
  kaish crates here to the PR branch head to develop against it, then move back to the
  published version once the release carrying it lands — not to the merged main
  sha, unless the wait is genuinely blocking.

### Command substitution binds text

`x=$(git status)` binds the **text** git printed, not its typed model, and the
same holds for curl. What decides it is `ToolSchema::typed_substitution`, which
both crates leave at its default `false`. Since kaish 0.16 a substitution binds
`.data` only for a tool that declares `with_typed_substitution()` — the ones
whose structured value IS the answer (`fromjson`, `jq`, `keys`). Both crates
are the other kind: `git` and `curl` name real programs, and an agent that
wants the model asks with `--json`.

`.data` is set in places, and that does not change the binding for `$(…)`:
git sets it when a `PatchRenderer` returns data. `tests/patch_renderer.rs`
proves that half for git through a real kernel (`.data` set, `$(…)` still
text), and git's `tests/kaish_behavior_canary.rs` pins the observable half.

curl is stricter than git: it sets `.data` only under `--json`, where the
output IS the response envelope. It used to set it on every response, and a
**pipe** (unlike `$(…)`) hands the next tool `.data` in place of the text, so
`curl -s URL | jq -r .name` printed `null` with exit 0 (survey SW-1).
`tests/compat.rs` pins `| jq` reading the body, `$(curl …)` binding text, and
`.data` being unset without `--json`, all through a real kernel; a fourth
case pins `$(curl --json …)` binding the printed text, which is what
`with_typed_substitution()` on curl's schema would flip.

## Cross-model review with kaibo

We review with [kaibo](https://github.com/tobert/kaibo) (解剖) — a read-only
codebase-analysis MCP that answers with `file:line` citations. kaibo embeds
kaish, so reviewing kaish-extras through it dogfoods the whole stack.

The combo that has earned its keep: start a deliberate job on a frontier model
(gemini pro and/or claude fable) with lots of **whole files attached**, and in
parallel run a deepseek agent over a similar surface. We generally do **not**
provide a diff — a reviewer without one evaluates the code holistically instead
of rubber-stamping the change. Cross-family review has caught real deploy
blockers here (wasm panic poisoning the instance, unbounded scrollback,
WebKit focus-during-keydown dropping the first char).

## Writing style

kaish's guidance lives in [its `AGENTS.md`, "Writing style"](https://github.com/tobert/kaish/blob/main/AGENTS.md#writing-style),
and that file is the source when the two disagree. It used to live in
`docs/style.md`, which this section pointed at until 2026-08-20 — the file was
gone and the pointer was still here, so the rules below are carried in this
repo rather than referenced out of it. An agent working in kaish-extras may
have no kaish checkout at all.

The weight map for this repo's files:

- **Full weight**: every tool `description`, argument doc, and error or
  diagnostic string a crate in this workspace returns. An agent reads an error
  more often than it reads any help topic, and for an embedded tool the schema
  is most of what it will ever read.
- **Terms only**: `README.md` and the docs under `docs/`.
- **Exempt**: `signoff.md` — it tells a story from a point of view.

Groom at the point of touch; there is no bulk pass.

### The rules

**Keep the vocabulary small.** This limits the number of distinct words, not
the length of the text. Plain words instead of figures of speech, so the
meaning is available from the words themselves. American spelling.

**One term, one meaning.** Pick one word per concept and keep it; do not vary
for style. Write `boundary`, not `seam`. `surface` can hide the thing it names
— in published text, name the tool schema, the error message, the help topic,
or the API.

**Provide specific values.** Give the exit code, size, flag, default, and
condition wherever it is practical. This saves an agent a round trip and gives
it something to update its model of the world with.

> Before: Oversize output fails.
>
> After: Oversize output spills to a file and exits 3.

**Fast and informative failures.** Lead with the consequence, name the
condition, and suggest the next step when it is known. User- and agent-facing
errors must not leak internals — an internal name is unresolvable to the
reader, and belongs only in an assertion about a real bug.

**Published text is published.** A `///` on a clap argument is copied into
`ParamSchema.description` and reaches agents through the tool schema.
Behavior goes there; mechanism goes in a `//` comment. A `///` on the clap
*struct* is not published — `schema_from_clap` reads `cmd.get_about()`
instead. Do not infer the published text by grepping: read the schema.

**Example labels are imperative.** They sit next to a command, so they should
read like one: "Save the body to a file", not "File output".

**The example is the rule.** Show the correct form first and let it carry the
rule by itself. Avoid incorrect examples; when one is necessary, put the
correct form first and mark the error clearly.

**Cross-references take one form per target**: ``see `help <topic>` `` for a
help topic, and `docs/curl.md`, "Section name" for a document.

**Write for model context.** Use the same prose for humans and models, assume
the context may be truncated, teach syntax with examples, and repeat a rule in
the error that enforces it.

## Conventions

Only the house rules that aren't standard practice:

- Never silently discard errors. If an error is deliberately ignored, the
  narrowest case is matched and a comment says so (see `seed_file`: only
  `AlreadyExists` is swallowed).
- No legacy dual-representations — delete superseded code immediately, no
  compat shims or parallel old/new paths.
- Defer out-of-scope work to [docs/issues.md](docs/issues.md), not inline
  TODOs or scratch notes. An entry graduates to a GitHub issue only when
  someone outside the repo needs the link; delete entries in the PR that
  fixes them.
- Comments carry non-obvious intent only; this codebase leans on them for
  browser-specific constraints (see worker.js, coi-sw.js) — keep that bar.

## Gotchas

- **Build from the workspace root.** `.cargo/config.toml` carries the
  `--cfg getrandom_backend="wasm_js"` rustflag that pairs with kaish-web's
  `getrandom` `wasm_js` feature; without it the wasm build fails with
  getrandom unable to find a backend.
- **wasm-bindgen-cli must match the locked `wasm-bindgen` version** in
  Cargo.lock. After a bump, reinstall with the same one-liner CI uses:
  `cargo install wasm-bindgen-cli --version "$(grep -A1 '^name = "wasm-bindgen"$' Cargo.lock | grep '^version' | cut -d'"' -f2)" --locked`
- **wasm-opt is optional locally, mandatory in CI.** build-site.sh uses it only
  if present, so a local build may be ~3x larger than the deployed one.
- **Don't edit files with `sed` when the replacement contains `&`** — it
  expands to the whole match and mangles files. Prefer exact-string edit tools
  over stream editing.
- **e2e needs a throwaway `--user-data-dir`**: branded Chrome 136+ silently
  ignores remote debugging on the default profile.
- **Bundle size is settled**: measured analysis found the bulk is product
  (builtins/regex/parser/jaq) with no single melon; size trimming was
  deliberately waved off. Don't reopen it without new evidence. Known open
  correctness question instead: chrono-tz's name table is DCE'd out of the
  browser build, so named timezones are likely broken there (kaish GH #225).
- **`tokio::time` panics on wasm-unknown** — the `sleep` builtin and armed
  request-timeout watchdogs can't run in the browser build.
- Mobile browsers restrict programmatic `focus()` — the playground is
  effectively desktop-only for now.
