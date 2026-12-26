# Embedding `kaish-tools-git`

The guide a maintainer reads before registering this crate's `git` tool in
their own kaish kernel — kaibo or kaijutsu, or anyone else building a
kernel-embedding agent surface. It covers what to type, what each knob costs,
exactly what "read-only" does and does not guarantee, and what to know before
committing to it.

Everything here has a test behind it, cited by name. Where a claim does not,
that is said explicitly rather than left implicit — see "Guarantees without a
test" at the end.

## Register it

```rust
use kaish_tools_git::GitConfig;

let git = kaish_tools_git::tool(GitConfig::read_only())?;
// tools.register(git);  // inside Kernel::with_backend's configure_tools closure
```

This is `src/lib.rs`'s own module-doc example, compiled by
`cargo test --doc -p kaish-tools-git` on every run — it cannot silently rot.
`GitConfig::read_only()` is the *only* constructor: the read profile, all nine
implemented verbs (`info`, `status`, `log`, `ls`, `show`, `diff`, `branch`,
`tag`, `worktree list`), tool name `git`
(deliberately shadowing external `git` — kaish resolves builtins before
`PATH`), and the default [`Limits`](#limits). `tool()` fails at registration,
not at first use, if the config could never produce a working tool — an empty
verb set, or a tool name that is empty or contains whitespace
(`tool_rejects_a_config_with_no_verbs`, `tool_rejects_an_unusable_name`,
`src/tool.rs`).

A narrower embedder — a different command word, one verb dropped, lower
output caps — chains from there, and only ever narrows:

```rust
use kaish_tools_git::{GitConfig, Limits, Verb};

let git = kaish_tools_git::tool(
    GitConfig::read_only()
        .without_verb(Verb::Show) // no blob/tree reads from this build
        .with_tool_name("kgit")   // register beside real `git`, not over it
        .with_limits(Limits { max_rows: 200, ..Limits::default() }),
)?;
```

Also a compiled doctest (`src/lib.rs`, "Narrowing the profile"). There is no
`with_verb` — `without_verb` is the only way to change the verb set, so no
chain of calls, however long, can widen a build's surface past what
`read_only()` granted (`no_public_method_can_widen_the_verb_set`,
`src/config.rs`).

## `GitConfig`, knob by knob

| Method | Default | What it costs to change |
|---|---|---|
| `GitConfig::read_only()` | — | The only constructor. Read profile, every verb in `Verb::ALL`, name `git`, default `Limits`. |
| `.without_verb(Verb)` | none subtracted | Removes a verb from the schema, not just from dispatch — see [Verb visibility](#verb-visibility-a-disabled-verb-is-genuinely-gone). Subtracting an already-absent verb is a no-op. Subtracting every verb makes `tool()` fail at registration (`NoVerbsEnabled`). |
| `.with_tool_name(name)` | `"git"` | Registering as anything else means external `git` on `PATH` is not shadowed — a caller who types `git` gets whichever one kaish's own PATH-vs-builtin resolution picks, not necessarily this tool. An empty or whitespace-containing name is rejected at registration (`UnusableToolName`). |
| `.with_patch_renderer(Arc<dyn PatchRenderer>)` | none: this build's own patch text | Replaces the text `git diff --patch` prints, and nothing else — no verb or flag is added, and no read the caps would refuse. Needs the `textdiff` feature. See [Rendering `--patch` yourself](#rendering---patch-yourself), including what it costs in memory. |
| `.with_limits(Limits)` | see below | Every field is a **hard cap** — a verb's own `--limit` flag may only lower it, never raise it. Raising a limit raises real cost: `max_blob_bytes` and `max_diff_files` bound single-allocation and single-invocation work respectively (see [L3](#known-limitations) for where "per-blob bounded, not per-commit bounded" still bites). |

`Verb` is `#[non_exhaustive]` and today carries exactly the implemented verbs:

<!-- verb-list:begin — `the_verb_list_in_the_guide_is_the_verb_enum` asserts
     every `Verb::ALL` name appears between these markers. Prose cannot
     iterate the enum, so the markers are what makes the claim below true.
     Keep every verb name inside them. -->
`info`, `status`, `log`, `ls`, `show`, `diff`, `branch`, `tag`,
`worktree list`
<!-- verb-list:end -->

`read_only_enables_every_implemented_verb` (`src/config.rs`) pins the config
side, and `the_verb_list_in_the_guide_is_the_verb_enum` (`src/tool.rs`) pins
this list against `Verb::ALL`. A verb is added to the enum in the same PR that
implements it, never ahead of its implementation, so there is never a schema
entry for something that cannot actually run.

This list is written out because the guard that used to be cited here did not
cover it. `the_embedding_guide_names_every_verb` checks that each verb is named
*somewhere in this file* — deliberately, since the failure it was built for is a
verb landing with no mention at all — but the sentence here claimed it pinned
"this list", and the list went stale anyway when `branch`, `tag` and
`worktree list` landed. It said six verbs while the page said nine forty lines
above.

### `Limits`

| Field | Default | Bounds |
|---|---|---|
| `max_rows` | 1000 | Rows any listing verb (`status`, `log`, `ls`, `show`'s tree form, `branch`, `tag`, `worktree list`) returns. Not `diff` — a diff's rows are files, and they have their own cap below. |
| `max_diff_files` | 500 | Files compared in one invocation: `git diff`'s whole result, and `log --stat`'s per-commit file list. A verb's `--limit` may lower it, never raise it. |
| `max_blob_bytes` | 8 MiB (`8 * 1024 * 1024`) | Bytes of blob content `show` will read, and of a single working-tree file `status` and `diff` will hash. Over the cap the content is never read — never a truncated prefix — and each verb reports it differently. `show`: no content, exit 0, and a stderr note (`git show: blob '<oid>' is <size> bytes, over this build's <cap>-byte cap`). `status`: **that one path** is declined and the report continues, exit 0 — its entry carries `blob_capped: true` with a `null` worktree column, `totals.blob_capped` counts them, `clean` is `false`, and the text row renders `~` in the worktree column. Like every total, those two cover the paths `--path` selects: an over-cap file outside the filter is not in the answer. `diff`: the whole call fails, exit 1 (`docs/issues.md` **P16**), because the comparison is the answer. |
| `max_hunk_bytes_per_file` | 256 KiB | Bytes of hunk text `git diff --patch` will produce for one file, under the `textdiff` feature. Measured before a hunk's lines are built and applied at whole-hunk granularity — a half-hunk is not a patch — so a file it cuts is marked `hunks_capped` with its counts still exact —
distinct from `lines_capped`, which means the file was not read at all. Not consulted by a build without `textdiff`, which has no hunks. With a [patch renderer](#rendering---patch-yourself) installed it is passed to the renderer as `PatchOptions::max_hunk_bytes_per_file` and does not bound the renderer's output. |
| `max_patch_content_bytes` | 64 MiB (`64 * 1024 * 1024`) | Bytes of file content one `git diff --patch` call hands an embedder's [patch renderer](#rendering---patch-yourself), summed over every file. Files are filled in path order; the first that would take the total past the budget, and every file after it, arrives with no content and `withheld: OverMaxPatchContentBytes`, and stderr counts them. The default is eight `max_blob_bytes`. Not consulted without a renderer, whose built-in counterpart holds one file at a time, nor by a build without `textdiff`. |
| `submodule_depth` | 1 | Reserved; `git info`'s `submodules` count reads `.gitmodules` in the working tree only, no recursive descent exists yet to bound. |

Pinned by `limits_defaults_match_the_design` (`src/config.rs`) — a silent
drift in a default is a silent change in how much an agent gets back, so the
numbers above are asserted, not just documented.

### Verb visibility: a disabled verb is genuinely gone

`GitConfig::without_verb` does not add a runtime check that rejects the verb
when asked for by name — it removes the verb from the `ToolSchema` the tool
builds. That schema is the single source three surfaces read from, and
disabling a verb removes it from all three:

- **`tools --json` / `help git` / completion.** All three are built from
  `Kernel::tool_schemas()`, captured once at kernel construction from each
  registered tool's `.schema()`. A disabled verb is absent from the
  subcommand list (`schema_carries_only_the_enabled_verbs`, `src/tool.rs`)
  and from `help git`'s Examples section, which is filtered by the same
  config (`examples_are_filtered_by_the_config_and_every_verb_has_one`,
  `src/tool.rs`) — the negative control there confirms every *other*
  verb's example survives in the same schema, so this is not an
  accidental blanket removal.
- **Dispatch.** `route()` (the argv router) and the kernel's own subcommand
  selector are two independently written readings of the same schema-walking
  rule; `tests/router_kernel_drift.rs` builds a real `kaish_kernel::Kernel`,
  registers this tool, and drives it through `Kernel::execute` to prove they
  agree — for every disabled verb, dispatch is refused *before* it reaches
  this crate's own belt-and-braces `VerbNotEnabled` guard (exit 5), and the
  refusal does not name the verb as existing-but-disabled (an internal detail
  that would tell a probing agent more than a plain "no such command" does).
  Every other verb this same config still enables is asserted to keep working
  through the identical kernel and schema, in the same test — a check that
  only ever proves absence can pass vacuously.
- **`git info`'s own capability report.** `capabilities.verbs` in `git info`'s
  JSON output is what lets an agent ask "what can I do here" instead of
  discovering a disabled verb by being refused (architecture.md §B.1). It is
  pinned against the same schema for both the full config and every
  one-verb-narrowed config (`info_capabilities_are_pinned_to_the_schema`,
  `tests/router_kernel_drift.rs`) — it cannot report a verb the schema does
  not also offer, or omit one the schema does.

`worktree list` is the one verb spelled with two words, because `worktree` is
a schema **node** rather than a leaf — the write profiles add `add`, `remove`,
`lock` and `prune` beside `list` under the same word (architecture.md §B.11).
`Verb::WorktreeList` is what `without_verb` takes, and subtracting it removes
the whole `worktree` node: a build that cannot list working trees does not
advertise a `worktree` group with nothing in it
(`subtracting_the_verb_removes_the_worktree_node`, `tests/worktree.rs`). A
bare `git worktree` is a usage error naming what the group holds, not a
listing.

## Rendering `--patch` yourself

`textdiff` is a default feature, so `git diff --patch` prints unified-patch
text out of the box. An embedder with its own diff engine can replace that
text with `GitConfig::with_patch_renderer`. The doctest on `PatchRenderer`
(`src/renderer.rs`) is the compiled form of this:

```rust
use std::sync::Arc;
use kaish_tools_git::{
    ChangedFile, GitConfig, PatchOptions, PatchRenderError, PatchRenderer, RenderedPatch,
};

struct Names;

impl PatchRenderer for Names {
    fn render(
        &self,
        files: &[ChangedFile<'_>],
        _opts: &PatchOptions,
    ) -> Result<RenderedPatch, PatchRenderError> {
        let mut text = String::new();
        for file in files {
            let path = file.new_path.or(file.old_path).unwrap_or_default();
            text.push_str(&format!("{:?} {path}\n", file.kind));
        }
        Ok(RenderedPatch::new(text))
    }
}

let git = kaish_tools_git::tool(GitConfig::read_only().with_patch_renderer(Arc::new(Names)))?;
```

The tests cited below are in `tests/patch_renderer.rs`. Most drive a real
`kaish_kernel::Kernel`, and the one that checks what the renderer receives
compares it with real git's `git diff --raw` and `git cat-file`. A claim with
no test named is said to be untested.

**When it is called.** Once per `git diff --patch` invocation, with every
changed file in one slice, in path order
(`the_renderer_receives_every_changed_file_as_git_reports_it`), after
`--limit` has cut the list — stderr says when it did. It is not called under
`--json`, which reports this build's own model with its own `hunks`
(`json_output_is_unaffected_by_a_renderer`), and not without `--patch`
(`plain_diff_does_not_call_the_renderer`). It runs inside the same blocking
section that read the repository, so CPU-bound work belongs there directly
(untested: nothing observable distinguishes it).

**What each file carries** (`ChangedFile`, `#[non_exhaustive]`):

| Field | Value |
|---|---|
| `old_path`, `new_path` | Repository-relative, slash-separated, no `a/`/`b/` prefix. `None` on the absent side: `old_path` for an add, `new_path` for a delete. |
| `kind` | `Added`, `Deleted`, `Modified` (content, mode, or both), `Renamed { similarity }`, `TypeChanged`. Renames are exact-match only, so `similarity` is always `100` and the two sides are the same bytes; a file moved *and* edited arrives as a delete plus an add. |
| `old_mode`, `new_mode` | Six-digit octal strings (`100644`, `100755`, `120000`, `160000`), `None` on the absent side. |
| `old_oid`, `new_oid` | Full hex oids, `None` on the absent side and on a working-tree side, which has no oid. |
| `before`, `after` | The content as **bytes**, `None` on the absent side, on a submodule side (`160000`), and on both sides of a file whose content is withheld. A symlink's content is its target. The renderer decides what is binary: this build's NUL-byte rule is not applied to what it passes. |
| `old_size`, `new_size` | Bytes, set whenever the side holds a blob — including when the content was not read. |
| `withheld` | Why the file carries no content, `None` when it carries all it has: `Some(OverMaxBlobBytes)` when a side is over `max_blob_bytes`, `Some(OverMaxPatchContentBytes)` when the call's content budget was spent before it. The enum is `#[non_exhaustive]`. |

**The cap rule.** A file with either side over `max_blob_bytes` arrives with
`before` and `after` both `None`, the size of each side that exists, and
`withheld: Some(OverMaxBlobBytes)` — a renderer cannot diff half a file, and
installing one cannot cause a read the cap refused
(`a_file_over_max_blob_bytes_arrives_with_sizes_and_no_content`). That covers
revision and index sides. A **working-tree** file over the cap never reaches
a renderer: `git diff` hashes every tracked working-tree file to find what
changed, and one over the cap fails the whole call with exit 1 before any
renderer is asked (**P16**;
`a_worktree_file_over_the_cap_fails_before_the_renderer_is_asked`). A
working-tree **symlink** is the one exception: its target is read whatever
its length, as the hashing pass reads it, so it arrives as content with
`withheld: None` even when its size is over the cap
(`a_worktree_symlink_target_is_content_whatever_the_cap`). A symlink target
is bounded by the platform's path length.

One read is added: the built-in renderer reads nothing for an exact rename,
and a renderer is handed the renamed blob, under the same cap. The model
behind the rendered text is the one plain `git diff` builds — counts,
`binary` and `lines_capped` included
(`the_renderer_path_builds_the_model_json_reports`). The stderr note counts
the files the renderer got no content for, which can be more than
`lines_capped` counts: a renamed file over the cap is withheld and still
`0/0`, uncapped, in the model
(`the_note_counts_what_the_renderer_did_not_get`).

**What is not passed.** `ChangedFile` and `PatchOptions` have no field for
hunks — the renderer makes its own — nor for the endpoints, which are on
stderr as they are for this build's own patch, nor for `--limit` truncation,
which stderr also carries. Unmerged paths are not in the slice (a diff omits
them, **D2**), and nothing is read from `.gitattributes` (**T3**, **T5**).

**`PatchOptions`** (`#[non_exhaustive]`, with a `Default`):

| Field | Value |
|---|---|
| `context` | `--context <N>`, default 3 (`the_parsed_options_reach_the_renderer`). |
| `max_hunk_bytes_per_file` | The embedder's `Limits::max_hunk_bytes_per_file`, passed through as a budget the renderer may use. This build does not measure the renderer's output against it. |
| `word_diff` | Always `false`: no flag sets it yet. Declared so a renderer can be written against it. |

**The output.** `RenderedPatch::text` is stdout, verbatim
(`the_renderer_text_is_stdout`). `RenderedPatch::data`, when set, becomes the
result's structured data — the pipeline's structured input, so
`git diff --patch | jq …` reads it. It does **not** change what
`x=$(git diff --patch)` binds: the tool leaves `typed_substitution` off, so a
substitution binds the text. `renderer_data_is_attached_and_a_substitution_still_binds_text`
checks both through the kernel, with `jq` reading the data as the control
that it was attached, and goes red when the schema declares typed
substitution. With a renderer installed, `--patch`'s published description
stops promising that `git apply` takes the output, since that is now the
renderer's promise to make (`the_patch_description_says_who_renders`).

**Failure.** A renderer `Err` fails the call with exit 1, empty stdout, and
a stderr message that begins `git diff: the patch renderer failed, so no
patch was printed: <message>`, the message being the error's `Display` and
each `source()` joined with `": "`
(`a_renderer_error_is_a_loud_failure_naming_its_message`). There is no
fallback to this build's renderer. A panic is not caught (untested).

**The budget.** The built-in renderer holds one file's two sides at a time.
A renderer gets every file at once, so the content handed to it is bounded
per call by `Limits::max_patch_content_bytes` (64 MiB by default). Files are
filled in path order — the order the slice is in — and two sides that are
the same blob count once. The first file whose content would take the total
past the budget, and **every file after it**, arrives with `before` and
`after` both `None`, its sizes, and `withheld: Some(OverMaxPatchContentBytes)`,
so which files carry content depends on path order alone, not on whether a
later, smaller file would have fit. A file over `max_blob_bytes` keeps that
reason wherever it falls and costs nothing. Withheld files are still read
one at a time for the model's counts and their content dropped, so peak
memory is the budget plus one file, and the model is the one plain
`git diff` builds. Stderr counts the withheld files and names
`max_patch_content_bytes` (`a_spent_content_budget_withholds_every_later_file`,
`a_spent_budget_leaves_the_model_alone`), and `git info` reports the budget
under `capabilities.limits` (`git_info_reports_the_content_budget`).

**With no renderer**, `--patch` prints this build's own patch text exactly as
it did before the boundary existed: `tests/textdiff.rs` compares it to real
`git diff --patch` byte for byte and runs unchanged. With
`default-features = false` there is no `--patch` (exit 4, naming `textdiff`)
and no `PatchRenderer` to implement.

## The read-only story: five layers, stated precisely

The claim is not "a flag is checked." It is that **in a default build, the
code that could write does not exist** — and the two facts below are what
keep that from being a false sense of safety.

1. **The code does not exist.** `ReadRepo` (`src/repo.rs`) assembles its
   object store, ref store, and parsed config itself. It lends the first two
   to the verbs only as `OdbRead` and `RefsRead`, borrowed wrappers that have
   find, header, exists and iterate and no write trait, no transaction and
   no `Deref` to the real handle (`the_handles_a_read_repo_lends_cannot_write`,
   `src/repo.rs`). There is no facade `Repository` handle a caller could
   reach a ref transaction or index writer through. Every write-shaped gitoxide
   identifier (`gix-ref`'s `transaction`/`prepare`/`commit`, `gix-index`'s
   `write_to`/`write`, `gix_object::Write`) is asserted absent outside
   `src/verbs/write/` and `src/verbs/write.rs`, which are compiled only with
   the `commit` cargo feature; the scan reads source files, so it runs the
   same with the feature on or off
   (`write_shaped_plumbing_appears_only_under_verbs_write`,
   `tests/write_shaped_identifiers.rs`).
2. **Isolation by construction.** Nothing is loaded that this crate did not
   choose to load — no system config, no user config, no `GIT_*`
   environment reads, no credential helpers. Repo-local `.git/config` is
   read with `gix_config::File::from_bytes_no_includes`, so no library code
   path can follow an `include.path` on our behalf. This crate does not
   resolve one either: a repo-local config that declares any include —
   `include.path` or `includeIf.*.path`, escaping or repo-relative — is
   refused with exit 4, because the config that was parsed is not the config
   its author wrote. Real git reads such a repository; inline the included
   settings into the repository's own config if you need this crate to.
3. **No spawn machinery, anywhere.** `gix-command`, `gix-transport`, and
   `gix-filter` are absent from the dependency tree — verified empirically
   in CI's `git-tool-dependency-tripwires` job (`.github/workflows/ci.yml`),
   which runs `cargo tree -i` for each of the three and fails the build if
   any resolves, not assumed from a feature flag. Both feature
   configurations are asserted, `textdiff` included, because a tripwire that
   only ran on the default set would say nothing about the feature. That
   means a repository's `diff.*.textconv` or `filter.*.clean` declaration is
   inert text with nothing to read it. **And that is proved as behavior, not
   only as a dependency graph.** `PwnRepo` in `tests/hostile_repo.rs` is a
   repository declaring `diff.pwn.textconv`, `diff.pwn.command`,
   `filter.pwn.clean` / `smudge` / `process` and `core.hooksPath`, with
   `.gitattributes` mapping `* diff=pwn filter=pwn` and a script per
   mechanism that plants its own sentinel file. Every verb that touches blob
   content runs against it (`no_verb_runs_textconv_a_filter_or_a_hook`) and
   none of them plants anything. The control that makes that mean something
   is `the_hostile_fixture_pwns_real_git`: the same repository, handed to
   real git, answers `git diff` with the script's output, and fires textconv,
   the external diff driver, the clean and smudge filters, and the
   pre-commit hook out of `core.hooksPath`. The tripwire says the code is not
   linked; the fixture says what a caller gets, which is the claim that
   survives a pin bump quietly adding an edge.
4. **The proof: a `.git` fingerprint.** `tests/readonly_fingerprint.rs`
   builds a repository with packed objects, multiple branches, and a dirty,
   multi-state working tree; fingerprints every path, size, mtime, and
   content hash under `.git`; runs every read verb across a representative
   flag matrix; fingerprints again; asserts byte-identical. This is the
   test that would fail if any of the above stopped being true — and
   `real_git_status_writes_to_dot_git` in the same file keeps the contrast
   honest: real command-line `git status` *does* touch `.git` (the index
   stat-cache refresh), which is exactly the class of write this crate does
   not have.
5. **The VFS boundary — and the trap.** Two facts, and they are easy to
   confuse in exactly the direction that creates false confidence:

   - **This crate does not read through `kaish-vfs`.** It operates on real
     host paths, reached through `ctx.backend().resolve_real_path()`, behind
     whatever the embedder's backend exposes there — the `localfs` axis, in
     kaish's own terms. On a backend where `resolve_real_path` returns
     `None` (a `MemoryFs` mount, a `NoLocal` kernel, any backend with no
     disk-backed notion of the path), every verb refuses with
     `GitError::NotRealPath`, **exit 4**, naming the VFS path and stating
     plainly that this crate reads through the host filesystem and cannot
     see a mount with no real path.
   - **Mounting a repository `LocalFs::read_only` does NOT make this crate
     read-only.** It makes kaish's *own* file verbs (`cat`, `write`, `mv`,
     …) read-only on that path — worth doing, and orthogonal to this. Git
     goes around the VFS entirely on the native path this crate takes, so a
     `LocalFs::read_only` mount contributes nothing to the read-only
     property claimed above. **Layers 1–4 are what make this crate
     read-only**, and layer 4's fingerprint test is what can falsify that
     claim if it stops being true. Believing the opposite — that a
     read-only mount is what protects `.git` here — is the dangerous
     misreading this section exists to head off.

## Containment: what stops discovery from walking outside your mount

`ctx.resolve_path()` still supplies the containment ceiling for repository
*discovery* — this is the one place kaish-vfs still matters even though
object reads bypass it. `git status` run from a subdirectory needs to search
upward for `.git`, and the ceiling is what stops that search from walking
past the mount that contains the path an agent named: the containing mount's
real root, from `ctx.backend().mounts()` plus `resolve_real_path()` on the
mount path, is the boundary `ReadRepo::discover` is given
(`an_outer_repo_is_invisible_from_the_mount_root`, `tests/discovery_ceiling.rs`).
Every directory a repository names for itself after that — its `git_dir`
(a `.git` *file*'s `gitdir:` line can point anywhere), its `common_dir`
(`.git/commondir`, itself a path), symlinked leaves under an already-checked
parent, `objects/info/alternates` entries — is separately ceiling-checked
against that same root, because all of them are attacker-controlled the
moment a repository was not created by the caller. `tests/hostile_repo.rs`
is the fixture suite that proves each one; see architecture.md §D.5's
"containment invariant" write-up for the full primitive-by-primitive
breakdown.

The **start path** is checked the same way, and it is the one an embedder can
hand over by accident. If your `resolve_real_path` joins lexically rather
than canonicalizing — kaish's own `LocalFs` canonicalizes and refuses an
escape, but the trait does not require it — then a symlinked directory inside
the mount is a path this crate is given as inside and the kernel resolves as
outside, and discovery would walk from the target. A start path that resolves
outside the mount is refused with the same "no repository", exit 1, that a
start path which does not resolve at all produces
(`a_symlinked_start_path_cannot_report_whether_its_target_exists`,
`tests/hostile_repo.rs`). The two are byte-identical on purpose: the
difference between them is one bit about whatever the symlink points at.

### Several allowed trees, and linked worktrees as the sharp case

An embedder's allowed set is rarely one mount. kaibo's own read scope, for
example, is `--root` plus repeatable `--allow-path` entries, computed per
call — and it also follows git worktrees off a common git dir it can reach,
resolving the "containing tree" dynamically rather than as one static path.
**A linked worktree mounted without its main repository is the case this
produces**, and it is not an edge case: `git worktree add` puts the worktree
and its main repository in *sibling* directories by default (kaibo's own PR
workflow: `~/src/wt/<repo>-<topic>` beside `~/src/<repo>`), so a kernel
launched with only the worktree in its allowed set hits this on its very
first git call.

**What happens, precisely.** A linked worktree's `.git` is not a directory —
it is a *file* whose `gitdir:` line names the worktree's private git
directory under `<main-repo>/.git/worktrees/<name>`. If the main repository
is outside the mount, that line escapes it, and this crate refuses with
`GitError::EscapesMount`, **exit 4**, naming the linked worktree (a
directory the caller already knows about) and the mount root, and stating
that nothing was read
(`a_legitimate_worktree_whose_common_dir_is_unmounted_is_refused_helpfully`,
`tests/hostile_repo.rs`). A second, less common route reaches the same
error variant: an ordinary repository whose own `.git/commondir` file (not
its `gitdir:` line) points outside the mount fails the same containment
check on the *content* of that file. Grep for either route's `what:` text
if you are debugging a refusal — `"git directory (the \`gitdir:\` line in
its .git file)"` for the first, `"common directory (.git/commondir)"` for
the second; both raise the identical `EscapesMount` variant with the
identical recovery text.

**The refusal is correct, not a bug to route around.** Under the sandbox
model, the main repository genuinely is not readable from inside this
mount, and the refusal cannot tell the honest case (a worktree PR workflow)
from the hostile one (a repository trying to point kaish-git somewhere it
was never given) — so it does not try, and it does not echo the escaping
path either: that path is repository content from a source the tool has not
decided to trust, and repeating it back would turn the refusal into a
one-bit oracle for probing the host filesystem
(`the_escape_refusal_does_not_echo_the_escaping_path`, `src/error.rs`).

**What the message hands you instead is a command, run in a place you
trust:**

```
git rev-parse --git-common-dir --path-format=absolute
```

Run **inside the worktree that was refused** — the command answers relative
to `cwd`, and running it anywhere else gives a plausible-looking answer for
the wrong repository. One command answers both routes above: a linked
worktree's `gitdir:` target always nests under
`<common-dir>/worktrees/<name>`, so the directory the command reports is
what needs mounting either way. Verified on a real worktree:

```
gitdir:  ~/src/<repo>/.git/worktrees/<name>
common:  ~/src/<repo>/.git
```

Mount what it reports, and retry.

**This is a mount-table requirement your embedder must satisfy — this crate
does not, and cannot, arrange it for you.** It has no way to add a mount to
your backend's allowed set on your behalf; it can only tell you, honestly
and without leaking anything, that one is missing.

**The cost is not free, and is worth stating alongside the fix.** If your
allowed-set entries double as your kaish mount table — as they do for a
kernel where the same paths gate both this tool's discovery ceiling and
`cat`/`grep`/every other file-reading builtin — then "mount the common dir"
does not only grant the git verbs access to `.git`. It makes the whole
`.git` directory readable to the model-facing shell: every branch's
history, packfiles, reflogs, everything `cat`/`grep`/`ls` can see once a
path is mounted. That is a materially wider read scope than the git verbs
themselves need, granted as a side effect of satisfying this precondition.
Decide that deliberately — a dedicated mount scoped to exactly the common
dir, if your backend supports one, is narrower than widening an existing
allowed-tree entry to cover it.

## The commit profile

Design: `docs/design/git-write-profile.md`. This section says what exists as of
phase 4: **the index verbs write; `commit` (with `--amend`), `reset --soft`
and `--mixed <rev>`, and `var` exist; `RewritePolicy` is read; and `branch
<name>`, `tag <name>`, `switch -c` and `checkout -b` create refs.** Creation
only: no verb here deletes, renames or moves a branch or a tag that exists, and
none writes a file into the working tree.

A build with the `commit` cargo feature (off by default) has:

- `GitConfig::with_commit_profile()`, which returns a `WritableGitConfig`.
  `tool()` accepts either config. The write verbs exist only when `tool()` was
  given a `WritableGitConfig`: a clone of `read_config()` lists the `commit`
  profile but carries no write settings, and builds a tool with no write verbs.
- Nine write verbs, added to the verb set by `with_commit_profile()` and
  removable one by one with `without_verb`: `add`, `rm`, `mv`,
  `restore --staged`, `reset`, `commit`, `var`, `switch` and `checkout`
  (`Verb::WRITE`). `GitConfig::read_only()` still publishes exactly
  `Verb::ALL`. `branch` and `tag` are in `Verb::ALL`: the commit profile
  widens what they accept (a name to create) and subtracting `Verb::Branch`
  or `Verb::Tag` takes the creation with the listing. Their text surface is in
  `docs/git.md`, "`git add`, `rm`, `mv`, `restore --staged` and `reset`",
  "`git commit` and `git var`" and "Creating refs".
- Effect ids on the schema, for `plan`. Each write leaf declares what any of
  its spellings can do, and the root lists the union:

  | Leaf | `operations` |
  |---|---|
  | `add`, `restore` | `git.index` |
  | `reset` | `git.index`, `git.ref`, `git.rewrite` |
  | `rm` | `git.index`, `fs.remove` |
  | `mv` | `git.index`, `fs.rename` |
  | `commit` | `git.index`, `git.commit`, `git.ref`, `git.rewrite` |
  | `branch`, `tag`, `switch`, `checkout` | `git.ref` |

  `commit` and `reset` declare `git.ref` and `git.rewrite` for every
  spelling, a plain `commit` and a plain `reset` included: the schema is
  reflected before argv is known, and `plan` reports the command's words and
  not the leaf they resolve to. The same holds for `branch` and `tag`, which
  declare `git.ref` on a tool with the commit profile although `git branch`
  and `git tag --list` write nothing. `var` declares none. The other read
  verbs declare none. The root of a read-only tool declares none, and a
  read-only tool's `branch` and `tag` accept no creation flag.
- `WritableGitConfig::with_hooks` and `with_identity`, and the types they take
  (`GitHooks`, `Identity`). `with_hooks` is read by `commit`, `reset`, `branch`,
  `tag`, `switch -c` and `checkout -b`; `with_identity` by those verbs when
  they write a reflog line or a tag (a branch writes none when
  `core.logAllRefUpdates` is false and its log file is absent), and by `var`.
  `with_rewrite_policy` takes a `RewritePolicy`, described next.
- The per-profile router text. A tool without write settings answers `git add`
  with "this git is read-only". A tool with them never says that: for a git
  command it has no verb for (`stash`, `merge`, `rebase`) it names
  the verbs it does have, and for a verb the embedder subtracted it says the
  embedder turned it off.

**The rewrite policy.** `RewritePolicy` decides whether a branch move may
drop commits. `commit --amend` and `reset --soft|--mixed <rev>` are the moves
that can. One function checks every branch move before anything is written.

| Policy | A move that drops nothing (a commit, a forward reset) | A move that drops commits |
|---|---|---|
| `Refuse` | allowed | refused, exit 2 |
| `Unpublished` (the default) | allowed | allowed only if no dropped commit is reachable from a `refs/remotes/*` ref; else refused, exit 2 |
| `Allow` | allowed | allowed |

"Dropped" means reachable from the old tip and not from the new one. `--amend`
drops the old tip. `reset --soft HEAD~3` drops three commits, and one published
commit among them refuses it, even when HEAD itself is not published. A
refusal has the five parts, names the dropped commit and the remote-tracking
ref, says those refs are the last fetch and not the remote, gives one next
command (a new commit; never `reset --soft`), and says no flag overrides it
and the embedder sets the policy. The refusal text for `commit-tree`,
`update-ref`, `hash-object` and `write-tree` names the policy unless it is
`Allow`. Two refusals are not about the policy: a shallow repository under
`Unpublished` (exit 4), and a walk past 100,000 commits (exit 1) in a
repository with no `objects/info/commit-graph`. With no remote-tracking refs,
nothing counts as published. Cost, trust and the other limits are
`docs/issues.md` W29-W32.

**What `commit` does with your hooks and identity.**

- *Identity.* `with_identity(author, committer)` pins both, and then no kernel
  variable is read for identity, dates included (`--author` still sets the
  author). Otherwise the kernel's `GIT_AUTHOR_NAME` and `GIT_AUTHOR_EMAIL` are
  required (seed them with `KernelConfig::with_var`; the kernel never copies
  them from the process environment), `GIT_COMMITTER_NAME` and
  `GIT_COMMITTER_EMAIL` fall back to the author's field by field, and
  `GIT_AUTHOR_DATE` and `GIT_COMMITTER_DATE` are optional. With nothing to
  use, `commit`, `var`, `reset`, `branch`, `tag`, `switch -c` and `checkout -b`
  exit 2 naming both variables and the pin (a reset or a branch needs a
  committer only, and a branch needs one only when a reflog line is written). Repo-local
  `user.name`/`user.email` are not read. A date with no offset and the clock
  are UTC.
- *Hooks.* This crate spawns nothing. Without a provider, a hook git would run
  for a write (`pre-commit`, `prepare-commit-msg`, `commit-msg`,
  `post-commit`, `reference-transaction`, `post-rewrite` for `--amend`, and
  `post-index-change` when `-a` or `--only` writes the index) refuses the
  write, exit 4, naming it; a `reset`, `branch <name>` and `tag <name>`
  refuse for `reference-transaction`, and `switch -c` and `checkout -b` for that
  and for `post-checkout`; so does `--no-verify` when one is present. "Present"
  is an executable regular file or a link, not a `.sample`, in
  `<common dir>/hooks` or the directory `core.hooksPath` names (any value
  counts; a path outside the working tree, or through a symbolic link, refuses
  by name). With a `GitHooks` provider the hook file is not run and does not
  refuse for `commit`, `reset --soft`, `branch`, `tag`, `switch -c` and
  `checkout -b`: the provider is called whether or not the file exists, and
  decides. Two refusals stay with a provider installed: a `core.hooksPath`
  outside the working tree or through a link (W63), and a `post-index-change`
  hook, which refuses `add`, `rm`, `mv`, `restore --staged` and `reset` without
  `--soft` (W62). `post-index-change` and `prepare-commit-msg` have no method.
  Every method of `GitHooks` is required, so a provider decides each hook.
  `pre_commit` gets the tree oid before the commit object is written (its
  `Err` aborts, exit 1), `commit_msg` may rewrite the message (git cleans it
  again afterward), and `post_commit` runs after the ref moved, its failures
  reported on stderr and not fatal. Every verb that writes a ref calls
  `reference_transaction` with `RefTransactionState::Preparing` and then
  `Prepared`, with the `<old> <new> <ref>` lines git would pass its hook,
  before it writes anything; `Err` at either refuses the command (exit 1) and
  leaves `.git` as it was, apart from objects already written (a commit's, an
  annotated tag's), and the refusal says which. It then sends `Committed` as
  each transaction is written, or `Aborted` for each that was not (a refusal, or
  a write that failed after `Prepared`). These are the four states git runs
  the hook in, so a provider can forward to the repository's script for each.
  `reset` makes two transactions (`ORIG_HEAD`, then the branch), `switch -c`
  and `checkout -b` two (the branch, then `HEAD`), and the rest one; every
  `Preparing` and `Prepared` is sent before the first write, which is not git's
  order (docs/issues.md W21 lists both, per verb). `Prepared` is also sent
  before any ref lock is taken, where git's `prepared` follows the locks
  (W60). `switch -c` and `checkout -b` then call `post_checkout` when HEAD has
  a commit, and `commit --amend` calls
  `post_rewrite` with `amend` after `post_commit`. The provider is told
  `no_verify` and decides what it means. `HookContext::tree` is `None` for
  the verbs that make no commit. The lines each state carries, and the state
  order for each transaction, were compared with git 2.56's scripts in
  `tests/write_hooks.rs`; the order across the two transactions of one command
  differs from git's, as the table in W21 shows.
- *Signing* is refused: `-S`, `tag -s` and `-u`, and `commit.gpgSign` true
  (for `commit`) or `tag.gpgSign` true (for `tag`) in the repository's own
  config (`tag.forceSignAnnotated` refuses an annotated tag). Host `~/.gitconfig` is never read, so a host
  that signs by default still gets an unsigned commit from this tool; the
  tool description says so.

**Order of a commit.** Refusals first, from an unlocked read (a refusal leaves
`.git` byte-identical, which `tests/write_fingerprint.rs` and
`tests/write_commit.rs` assert for the refusals that say "Nothing was changed.");
then, for `-a` and `--only`, `index.lock`; blobs, trees and the
commit as loose objects, all fsynced; then one `gix-ref` transaction on the branch
HEAD names (on `HEAD` itself when detached), compare-and-swap against the oid read at the
start, with reflog lines in git's format in the branch's log and in
`logs/HEAD` (for a branch, `HEAD.lock` is held across the move and the
`logs/HEAD` line is appended here, not by gix-ref); then, for `-a` and `--only`
only, the index rename (a plain commit does not rewrite the index, W20). A branch that moved in between fails with
exit 1 naming the ref and both oids. A stale lock is never removed (exit 4).
gix-ref 0.66.0 hangs when the branch's lock exists and it is given a symbolic
HEAD edit, so it is never given one; the locks are also looked at first, to
refuse before any object is written (`docs/issues.md`, W13). The refusals that
come after objects exist (`pre_commit` is handed the tree id, W15; a branch that
moved) say so: objects remain, no ref or index changed, `git gc` prunes them.

**Creating refs.** `branch <name> [<start>]`, `tag <name> [<rev>]`,
`tag -a <name> -m <message>`, `switch -c <name>` and `checkout -b <name>` write
a ref that did not exist, with a compare-and-swap on "does not exist" after a
look of this crate's own at the name (gix-ref passes that swap for a ref that
exists at the same oid). The name is checked as git checks it (`HEAD`, a
leading `-` and git's ref-format rules refuse, exit 2); a name that exists, or
that would sit above or below another ref (`a` and `a/b`), refuses with exit
1. A branch gets git's reflog line, `branch: Created from <start as typed>`
(the current branch's name, or `HEAD` when detached, when no start is given).
A tag gets no reflog line, as in git, unless its log file already exists: git
appends to it, and so does this. An annotated tag is a tag object written byte
for byte as git writes it, with the committer identity as tagger, and `-m`
alone makes one, as in git. `switch -c` and `checkout -b` make the branch at
HEAD, point `HEAD` at it, and append `checkout: moving from <old> to <new>` to
`logs/HEAD` themselves, under one `HEAD.lock`; the index and the working tree
are not touched, and a start point is accepted only when it names the commit
HEAD is on (`HEAD` is resolved like any other start point, so on an unborn HEAD
it refuses, exit 1). `switch <branch>`, `checkout <branch>`, `checkout <path>`,
`switch -C`, `checkout -B`, `-d`, `-D`, `-m`, `-M`, `-c`, `-C`, `-f`, `-s` and
the upstream flags are refused with the command to type instead. Every
creation passes the containment walk over what it writes before it writes: a
branch walks the ref, its lock, its reflog and `packed-refs`; `switch -c` and
`checkout -b` add `logs/HEAD`; a tag walks the ref, its lock and `packed-refs`
and the directories above its log path (the log itself too, when it is a file
and gets the line), so a directory at the log path does not stop it, as in
git. An empty directory tree where a ref or a reflog goes is replaced, as git
replaces it. A planted link refuses (exit 4); a lock that
exists is never removed (exit 4). An annotated tag writes its object before the
ref, and a commit writes its objects before the branch moves, so a refusal or
an I/O failure after that says the objects remain, that nothing refers to them
and that `git gc` prunes them. The differences from git are `docs/issues.md`
W37-W39, W47 and W70.

What the verbs do not do, stated plainly:

- **No content conversion.** `add` stores the working-tree bytes as they are.
  A path that real git would convert is refused, exit 4, naming why: any
  `filter=` attribute (wherever the driver is defined), `working-tree-encoding`,
  and, when the file has a `\r` or `$Id`, any `text`, `eol`, `crlf` or `ident`
  attribute, `core.autocrlf` of `true` or `input`, or `core.eol`. A file with
  none of those bytes is stored raw even under `* text=auto`, which is what git
  stores for it. Attributes are read from `.gitattributes` files from the
  working tree root down, and `info/attributes`, with a matcher in this crate;
  a line it cannot match exactly and that names a conversion refuses. Tests
  compare the staged blob id with `git hash-object` over a matrix of 36 cases.
- **No hooks, no signing, no user-level configuration.** A hook git would run
  for an index write is `post-index-change`; a repository with one (in
  `hooks/`, or under a `core.hooksPath` inside the working tree) is refused,
  as is a `core.hooksPath` that points outside it. `~/.gitconfig`,
  `core.attributesFile` and `~/.config/git/attributes` are never read, and a
  repository that sets `core.attributesFile` is refused by name.
- **Repository states are refused, exit 4:** a merge, rebase, cherry-pick,
  revert or bisect in progress; unmerged index entries; a split or sparse
  index; `core.symlinks=false`, `core.ignorecase=true`,
  `core.splitIndex=true`, `core.sparseCheckout=true`; SHA-256 repositories
  (the read side's refusal); a bare repository (exit 1).
- **No refresh.** The index is rewritten without the cache-tree, untracked
  cache and fsmonitor extensions; git rebuilds them. Entries the verb did not
  touch keep their stat.

Write safety, in the order it applies:

1. Refusals first. A verb decides everything it will refuse from a read-only
   snapshot of the index and the working tree, before it creates a file. A
   refusal that says "Nothing was changed." leaves the files in `.git`
   byte-identical, and the mtimes of the directories inside it
   (`tests/write_fingerprint.rs`, and the commit refusals in
   `tests/write_commit.rs`). One refusal moves the mtime of `.git` itself: a
   hook veto of `reset --mixed`, which takes and releases `index.lock` first
   (W64). Every blob's object path passes
   containment before the first blob is written.
2. Then `index.lock` is created exclusively, the index is read again under it,
   and the plan is rebuilt if the bytes changed. A lock that already exists is
   never removed: exit 4, naming it.
3. Blobs are written as loose objects and fsynced, with their directories,
   before the index is renamed into place, so the index never names an object a
   crash could lose.
4. Every path written or removed passes the containment walk (design 6.1) from
   the root of the store it lands in. A symbolic link anywhere on the path, or
   a hard-linked file that would be written in place, refuses. `rm` and `mv`
   walk both working-tree paths. The threat is a hostile repository at rest,
   not a process racing the walk; `openat2(RESOLVE_BENEATH)` would close that
   (kaish #276).
5. The index is written with git's racy-entry rule applied to every entry (see
   `docs/issues.md`, "write: racy smudge").

The `commit` feature adds one dependency, `gix-lock` (pinned, optional, and
already in the graph under `gix-ref`; `git info` reports it in `gix_pins` only
when the feature is on). `cargo tree -i gix-command`, `gix-filter` and
`gix-transport` stay empty with it on, and CI asserts that.

## What this tool does not protect you from

The threat model this crate addresses is stated above: read-only by
construction (layers 1–4), containment against a repository naming its own
escape, no spawn surface, and a falsifiable fingerprint test rather than an
argument. It is real, and it holds against a repository that names its own
escape — the axis those layers were built for.

It does not hold on the axis this section is about, and on that one a
short-lived `git(1)` invocation is *better* off than you are. Read on before
deciding how much the layers above buy you.

What it does not address: **a pure-Rust, no-exec git tool still puts a large
parser over attacker-controlled bytes — `.git/index`, packfiles, refs,
config — inside your process.** For a short-lived CLI, a crash in that
parser costs one invocation. For a long-lived server — kaibo, kaijutsu, any
kernel that stays up across many callers — a panic or a stack overflow in
that parsing path takes down the whole process and every in-flight job, not
just the one repository that triggered it. That is the risk shape a
long-lived embedder should weigh, and it is a different question from
"is this tool read-only."

**What is guarded explicitly, today:** `.git/index`'s cache-tree extension
(the `TREE` extension) is decoded by `gix-index` with unbounded recursion
and no depth bound of its own — confirmed by probe, a crafted 1200-level
chain overflows a 2 MiB thread before any of this crate's code runs. This
crate's own `index_depth_guard` re-derives enough of the index format to
walk that structure iteratively (a heap `Vec`, not the call stack) *before*
handing the bytes to `gix_index::State::from_bytes`, and refuses past 256
levels, exit 1.

That threshold sits far above any real repository rather than close to one.
The bound is on cache-tree nesting, which tracks directory nesting; measured
across five checkouts on hand, the deepest tracked path was 10 directories
(in a 2,640-file workspace), so 256 is roughly twenty-five times the deepest
shape we have seen. It is `MAX_STATUS_TREE_DEPTH` in `verbs/status.rs` if you
want the reasoning.

The guard fails **closed**: an index shape it cannot fully
account for — a truncated record, an unrecognized structure — is refused as
unreadable, not waved through on the assumption that gitoxide's own decode
would also stop. This is `docs/issues.md`'s **R4** entry, in full.

**What is guarded by construction:** no `include.path` is resolved at all.
`from_bytes_no_includes` keeps `gix-config`'s own include machinery out of
reach, so no library code path could follow one even if a parsing bug existed
elsewhere in that crate, and a config that declares an include is refused
rather than answered from. `gix-diff`
is taken without its `blob` feature specifically because that feature pulls
`gix-command`, closing an entire spawn-capable code path rather than
patching around it.

**What is not closed, and what it yields:** gitoxide opens objects, packs and
ref files by name, under directories this crate has already ceiling-checked,
and a symlink at one of those leaves is not interceptable without wrapping
every gix open. For an *object* that residual is small for arbitrary host
files — a loose object is zlib-compressed and `/etc/passwd` is not, so the
read lands outside and fails with "An error occurred while obtaining an
object from the loose object store", exit 1, naming nothing out of the file
(`a_loose_object_symlinked_at_an_ordinary_host_file_is_refused_without_echoing_it`,
whose control arm, with nothing planted, fails with a different message) —
and it is **not** small for the host's *other repositories*, whose objects
are already exactly the shape gix reads. For a *ref* it is not small either,
and this document said otherwise until 2026-08-23. A loose ref is 40 hex
characters and `packed-refs` is `<40 hex> <name>` lines; those are shapes
real host files have, and content that parses is content that comes back.

**The object half is a cross-project read.** Measured against a donor
repository outside the mount (checked both lexically and after
`canonicalize`) holding two commits and a blob whose bytes appear nowhere in
the repository under test, which, before anything is planted, cannot answer
for either commit or the blob:

- `.git/objects/<ab>/<rest>` symlinked at the donor's loose object of the
  same oid: `show <oid>` returns the donor's blob, exit 0. For a blob whose
  oid is public — any commit in any public repository — the attacker names
  that path exactly.
- `.git/objects/<ab>` symlinked at the donor's fan-out directory: the same
  read, exit 0, without naming the object file.
- `.git/objects/pack` symlinked at the donor's `objects/pack`: `show <oid>`
  returns the donor's blob, `show <commit>` its commit metadata, and `log
  <commit>` walks its history — both commits, in order. Exit 0 throughout.
- `.git/objects/pack/pack-<hash>.pack` symlinked at the donor's pack, beside
  a real copy of its `.idx`: `show <oid>` returns the donor's blob, exit 0.
  The pack file is opened by the name the index implies, and nothing checks
  that it is not a symlink.
- `.git/objects/pack/pack-<hash>.idx` symlinked, alone or with its `.pack`:
  nothing comes back, exit 1. `gix_odb`'s pack scan filters directory entries
  on `DirEntry::metadata()`, an lstat, so a symlinked index is not a file to
  it and is skipped before it is opened
  (`gix-odb-0.83.0/src/store_impls/dynamic/load_index.rs:486`). That is gix's
  implementation, not a check this crate makes, and the same pack copied in
  **is** read — which is what says the fixture reached the pack path at all.
  The previous bullet is why this is not a close: it is the index that must
  be real, not the pack.

So a repository from an untrusted source reads the objects of every other
repository on the host it can name a path to, whole, not 160 bits at a time.
The `objects` directory itself is screened (exit 4,
`a_symlinked_objects_dir_outside_the_mount_is_refused`) and every path
`objects/info/alternates` names is contained. Screening `objects/pack` and
the 256 `objects/<ab>` fan-out directories on the same terms would narrow
the carve-out without closing it: a `.pack` symlinked inside a real
`objects/pack` still reads, and a loose object path the repository names is
not a fixed name. Pinned by
`a_symlinked_loose_object_reads_another_repositorys_object`,
`a_symlinked_object_fan_out_directory_reads_another_repositorys_object`,
`a_symlinked_objects_pack_directory_reads_another_repositorys_pack`,
`a_symlinked_pack_file_beside_a_real_index_reads_another_repositorys_pack`,
`a_symlinked_pack_index_alone_is_skipped` and
`a_symlinked_pack_index_is_skipped_by_gixs_pack_scan`, with
`the_same_pack_copied_in_is_read` as the control (`tests/hostile_repo.rs`),
and tracked as `docs/issues.md`'s **P13**.

**The ref half.** The fixed names in that family are screened, with exit 4
and no read: `HEAD`, `packed-refs`, and each of the `refs/heads`,
`refs/tags` and `refs/remotes` hierarchies, through both `branch` and `tag`
(`a_symlinked_packed_refs_is_refused_before_it_is_read`,
`a_symlinked_head_is_refused_before_it_is_read`,
`every_symlinked_ref_hierarchy_is_refused_by_branch_and_tag`, with
`every_real_ref_hierarchy_is_answered_by_branch_and_tag` as its control). So
is `info/exclude`, which `status` reads
(`a_symlinked_info_exclude_is_refused_before_it_is_read`). Before that
screen, a `packed-refs` symlinked at a host file returned a branch named out
of the file's own bytes, with an oid out of them too.

What remains open is a symlink at a path *inside* `refs/` that the repository
names — `refs/heads/pwn` pointing at a host file. gix's ref iteration does
not follow one, so it never appears in a listing
(`a_symlinked_loose_ref_does_not_appear_in_a_listing`, with
`a_real_loose_ref_at_the_same_path_does_appear_in_the_listing` as its
control), but a lookup by name does, and a `.git/HEAD` reading `ref:
refs/heads/pwn` makes six verbs do that lookup, measured: `info`, `status`,
`ls`, `log`, `show` and `branch`, each at exit 1, of which `info` needs no
argument at all. `diff`, `tag` and `worktree list` do not return the bytes
(`the_verbs_that_return_a_symlinked_loose_refs_bytes_are_the_measured_set`,
with `no_verb_returns_the_host_oid_when_the_loose_ref_is_a_real_file` as its
control). The host file's first 40 characters come back inside "Object …
could not be found". 160 bits per invocation, of any host file whose first 40
characters are hex: a file that merely *begins* with 40 hex leaks those 40
and no more, whatever follows them
(`a_host_file_that_only_begins_with_40_hex_leaks_those_40`). Non-hex content
fails the parse with a message naming only the ref the repository named
(`a_non_hex_host_file_is_refused_without_echoing_its_bytes`), and that
message differs from the hex case's, so it is still a one-bit content probe
(`a_hex_and_a_non_hex_host_file_fail_with_different_errors`). It is pinned by
`a_symlinked_loose_ref_still_reaches_a_host_file` and tracked as
`docs/issues.md`'s **P13**. Closing it eagerly — walking `refs/` at open
time — would cost every verb an lstat per loose ref on a tree the repository
sizes, so the close is the platform-level one (`openat2(RESOLVE_BENEATH)` or
a kaish VFS boundary), not a cheaper check. If your embedder points this tool
at repositories from an untrusted source, both halves are the residual to
weigh, and the object half first: it returns whole objects rather than 160
bits.

**What is not fuzzed at all, and this is stated plainly rather than
implied otherwise:** there is no fuzz corpus, no `cargo-fuzz` target, and no
fuzzing infrastructure anywhere in this repository today. R4 was found by
manual analysis and a hand-crafted probe, not a fuzzer — the same is true of
every other hostile-input fixture in `tests/hostile_repo.rs`. The gitoxide
plumbing crates this build pins (`gix-index`, `gix-pack`, `gix-object`,
`gix-config`, …) are dependencies, not vendored code, and this crate does
not independently fuzz-test their parsers. If your threat model includes a
repository from an untrusted source reaching this tool, weigh that
honestly: the guards that exist are real and tested, but they are not a
substitute for exhaustive input coverage that does not exist yet.

**R4's own history is worth two sentences as illustration, not reassurance.**
The depth guard was added, refused the crafted attack, and shipped. A later
review then found the guard *itself* had a bug: its NUL-terminated
entry-name branch under-consumed a name's terminator by one byte, and reusing
the same padding formula from the length-prefixed branch overshot an entry's
true end by a full 8 bytes whenever the miscount happened to land on an
8-byte boundary — walking to a wrong offset while still returning `Some`,
which could miss a `TREE` extension entirely (the false-safe direction) or
wrongly refuse a legitimate index (the false-refuse direction). Real git,
run to produce the exact boundary case, was the oracle that caught it; the
fix is in and pinned by two tests built from real git rather than
hand-assembled bytes. The point is the class, not the specific bug: a guard
written over hostile bytes needs an oracle it did not have the first time,
and having one guard pass review once is not the same claim as having
proven the class of bug is gone.

**If there is something you can do about the blast radius, it is at your
layer, not this crate's.** This crate offers no async cancellation for a
long verb today — `kaish-tool-api`'s `ctx.patient(budget)` exists and
architecture.md §E.3 names it as the intended fix so a legitimate slow
`log`/`blame` read is not killed by the script watchdog, but nothing in
`src/` calls it yet (`blame` is unimplemented, and `log` does not call it
either), so an unbounded read today has only `--limit` and the kernel's own
output cap between it and running to completion — and no panic-catching
boundary of its own either way. An embedder that runs tool invocations
behind a supervised task, a process boundary, or a catch_unwind at the
dispatch seam gets some protection against a crash taking down more than
the one call; one that calls this tool inline in its
main request loop does not, and should decide that with the risk above in
view rather than after finding out the hard way.

### Cost that scales with the repository, not with the result

Found by cross-model review on 2026-08-22 and stated here because a
long-lived server is where it bites. **`--limit` bounds rows and blob reads.
It does not bound the work that finds the changed paths.** Flatten-and-compare
has to look at every path before it can know which ones changed, so
per-invocation cost tracks repository size, not answer size.

Concretely, for a repository a caller chose rather than one you control:

- **`git status` and `git diff` hash every tracked file** against its worktree
  entry. `max_blob_bytes` caps each read; nothing caps how many. A million
  tracked files is a million reads per call, and `--limit 1` does not change
  that (`docs/issues.md` **G7**).
- **A tree flatten allocates one map entry per leaf.** Depth is capped at 64,
  width is not (**G8**).
- **A patch renderer holds the change set's content in memory at once,**
  up to `max_patch_content_bytes` (64 MiB by default) plus the one file being
  read, where the built-in renderer holds one file at a time
  ([Rendering `--patch` yourself](#rendering---patch-yourself)).
- **A single diff has no deadline.** Myers is O(ND) in edit distance over
  blobs capped at 8 MiB each, so one pathological pair can stall a call, and
  there is no cancellation to interrupt it (**G9**, and see the no-cancellation
  entry below).
- **`git status`'s tree walk recurses on the call stack**, bounded at 256
  levels. That bound was measured against a **2 MiB thread**, where overflow
  began at 700–800 levels. If you run this tool on a smaller stack, your real
  margin is smaller than the constant suggests — size the thread, or prefer
  the verbs that walk iteratively (**G10**).

- **`git branch` and `git tag`'s ancestry flags cost commits, not rows**
  (**B4**). A plain listing reads refs and decodes no commit at all
  (`commits_examined` is 0). `--contains` and `--merged` are *filters*, so
  they judge every candidate ref before `--limit` truncates, and their cost
  does not fall when you lower the limit. `--ahead-behind` is *decoration*, so
  it runs only on the rows that survive truncation — which is why it is
  opt-in, and why lowering `--limit` does lower its cost
  (`the_limit_bounds_the_ahead_behind_cost_because_it_runs_first`,
  `tests/branch.rs`). Each `--ahead-behind` branch reads both its own history
  and its upstream's, to the roots; the counts are exact and independent of
  commit ordering, and that is what the full read buys (**B1**). Every one of
  these walks is metered against a shared per-invocation budget of **100,000
  commits**, and passing it is a **refusal** (exit 1) naming the limit, not a
  partial listing — a filter that gave up looking would report a branch as
  not matching. `commits_examined` in `--json` is the number to watch.

None of these is a memory-safety problem and none is reachable past the
containment boundary. They are resource cost, and the mitigation available
today is the same one in every case: **pass `--path` to bound the flatten**,
size your timeouts against repository scale rather than result size, and do
not point a shared server at an arbitrary repository without a budget around
the call.

## Checklist: containing this tool

- [ ] Register with `GitConfig::read_only()` and narrow from there —
      `.without_verb` for anything you do not want offered, `.with_limits`
      for output caps appropriate to your context budget.
- [ ] Confirm your `KernelBackend::resolve_real_path` returns `Some` only
      for paths you intend this tool to read — it is the entire native-path
      boundary (layer 5 above).
- [ ] Do **not** rely on a `LocalFs::read_only` mount for git-level
      read-only. It does nothing for this crate; layers 1–4 are the whole
      story.
- [ ] If your allowed set includes a linked worktree, mount its common git
      dir too (`git rev-parse --git-common-dir --path-format=absolute`,
      run inside the worktree) — and decide deliberately whether that widens
      shell-wide read access more than the git verbs alone need.
- [ ] If your kernel is long-lived, weigh the parsing-surface risk above
      against your process-isolation story; this crate does not provide one.
- [ ] Read `docs/issues.md` before depending on exact numeric output —
      several `git status` divergences (C2, C3, C7, C8) and `git log --stat`
      line-count precision (L6) are characterized, not silent, but they are
      real if your caller diffs output against real git byte-for-byte.

## Known limitations

Selected from `docs/issues.md` — the ones that change an adoption decision,
not the whole backlog. Read that file for the rest, including the two
tree-depth bounds and the entries not listed here.

- **`git status` divergences from real git (C2, C3, C7, C8):** each is
  characterized and pinned by a test built against a live git oracle, so a
  regression is caught, but the *current* behavior still differs from real
  git in specific shapes — an unstaged file→directory typechange, an ignored
  directory holding tracked files, an empty untracked directory, a directory
  wholly ignored by its own nested `.gitignore`. See `docs/issues.md`'s "git
  status — divergences from git" for exact behavior on each.
- **`git log --stat` line counts (L1, L3, L6):** no rename detection (a
  rename counts as a full delete + a full add); `max_blob_bytes` bounds each
  file's read but not the aggregate per commit; and line counts can differ
  from `git show --numstat` by a handful on real-world diffs where more than
  one minimal edit script exists — confirmed against three real repositories,
  in both directions (over and under).
- **`git branch`/`git tag` divergences from real git (B2, B3):**
  `refs/remotes/<remote>/HEAD` is reported as `origin/HEAD`, where git's own
  `%(refname:short)` shortens that one ref to the bare remote name (`origin`);
  and a lightweight tag's `message_summary` is `null`, where git's
  `%(contents:subject)` falls back to the *target commit's* subject. Both are
  pinned against a live git oracle in `tests/branch.rs` and `tests/tag.rs`.
- **`git worktree list` names a working tree it cannot reach, and does not
  probe it (B5).** A worktree registered outside every mount gets
  `path_vfs: null` **and** `prunable: null`: deciding prunability would mean
  stat-ing a host path the repository chose, which is a one-bit existence
  oracle for anything outside the sandbox. The same null covers a worktree
  *inside* the mount whose `.git` is a symlink pointing out of it — a shape a
  cross-model review found this verb answering before the review, and one the
  suite now pins in both directions. Its registration metadata — name,
  branch, HEAD, lock — still comes through, because all of that lives under
  the common dir. `git branch` also does not mark a branch as checked out in
  another working tree the way `git branch`'s `+` does; `git worktree list`'s
  `branch` column is where that lives.
- **Message bodies are unbounded on the `show` path (L7):** `git show`
  always reads a commit's full message body with no cap, even though `show`
  is a single-commit read; `git log`'s per-commit body is gated behind
  `--body` but pays the same uncapped cost once that flag is set. A hostile
  commit with a very large message costs a correspondingly large allocation.
- **The blob cap declines the whole blob, never a truncated prefix.** A blob
  over `max_blob_bytes` is not read at all — `git show` reports its oid and
  real size and nothing else, and `git status` reports the path with
  `blob_capped: true` and no worktree state rather than guessing at one. Raise
  the cap if you need the content; there is no partial-read mode.
- **Two independent tree-depth bounds, not unified.** `log`'s `--stat` walk
  (64 levels, no call-stack recursion) and `status`'s worktree walk (256
  levels, genuinely self-recursive, empirically anchored to a measured
  overflow point) are different mechanisms with different appropriate
  values — not an oversight, and not planned to converge.
- **A sparse index is refused, not expanded.** A repository whose index holds
  sparse-directory entries — `git sparse-checkout init --cone --sparse-index`
  writes them, one per collapsed subtree — is refused by `git status` and
  `git diff --staged` with **exit 4**, naming the mode (`040000`) and the way
  out: `git sparse-checkout disable` expands the index, after which the
  repository reads normally. Expanding the entry ourselves is a read this
  build does not do, and skipping it reported every path under the collapsed
  directory as `deleted`. A sparse *checkout* without `--sparse-index` is not
  affected: its entries are ordinary ones.
- **A fail-closed guard can refuse a legitimate repository.** The
  `.git/index` depth guard walks the entries itself before handing them to
  gitoxide, and an index shape it cannot fully account for is refused as
  unreadable (exit 4) rather than passed through. That is the safe direction
  and it is deliberate — the alternative is a stack overflow that takes your
  whole process — but the consequence a user meets is a **false refusal**: a
  real repository this build declines to read. It has happened. The 2026-08-21
  follow-up bug had exactly this direction: the guard mis-skipped
  NUL-terminated entry names by 8 bytes, walking to a wrong offset. If you see
  exit 4 on a repository real `git` reads without complaint, that is a bug in
  this crate, not a policy decision — report it with the index, and read
  "What this tool does not protect you from" for why the guard exists at all.
- **No cancellation.** A slow read cannot be interrupted: `ctx.patient(budget)`
  is named by the design doc and called nowhere in this crate, and `blame` (its
  other named consumer) is unimplemented. `--limit` and the kernel's output cap
  are the only bounds on a full-history `log`. If you run this inline on a
  request path, size the timeout around that.
- **`--patch` is a build feature, and only `git diff` has it.** Unified patch
  text needs the `textdiff` cargo feature, which is on by default and off
  with `default-features = false`; `git info` lists it under
  `capabilities.features` so an agent can tell. Without it,
  `git diff --patch` and `--context` refuse with exit 4 naming the feature.
  With it and no [patch renderer](#rendering---patch-yourself) installed,
  `git diff --patch` renders the patch — byte-identical to
  `git diff --patch` for the two object-backed endpoint pairs over the inputs
  the tests compare, and accepted by `git apply --check` — with six stated
  non-fidelities: no `index` line for a working-tree side, no binary patch
  encoding, lossy rendering of content that is not valid UTF-8, lossy
  rendering of a path that is not valid UTF-8, git's default section-heading
  rule rather than a `.gitattributes` `xfuncname` pattern, and a
  seven-character abbreviated oid that is not grown when seven is ambiguous.
  `git log --patch`
  refuses in both builds: bounding a patch per commit needs a cap `Limits`
  does not have. See `docs/git.md`, "`--patch`".

## Version and pin guidance

This crate publishes as **`0.10.0`** and does **not** inherit
`[workspace.package].version` (`0.1.0` in this repo) — see
`docs/design/publishing.md` for why: crates.io already holds a libgit2-era
`kaish-tools-git` at `0.8.x` under the same owner, a different codebase, and
`^0.8` does not resolve to `0.10.0`, so publishing forward rather than
resetting the number does not move any existing consumer.

It accepts kaish 0.19 and 0.20; `AGENTS.md`, "kaish dependency pinning", says
what an embedder on 0.19 does to get one copy of each kaish crate.

Depend on it with a caret range on a **published** version (`"0.10"`, not a
git rev), so
a patch release resolves automatically and a minor bump — pre-1.0, a minor
here can carry a breaking change — is a deliberate, reviewed step rather
than something that rides in silently. `git info`'s `capabilities.limits`
and `gix_pins` report the exact gitoxide plumbing crate versions this build
links (`GIX_PINS` in `src/lib.rs`, cross-checked against `Cargo.toml`'s exact
pins by `pins_match_the_manifest`) — read those at runtime if you need to
correlate a running build against a gitoxide security advisory rather than
trusting this document to stay current between releases.

## Guarantees without a test

Most of this document is backed by a named test. These are the claims that
are not — enumerated rather than counted, because a count in a section like
this is one more thing that can quietly go stale:

- **Process-isolation advice** in "What this tool does not protect you
  from" (supervised tasks, `catch_unwind` at the dispatch seam) is guidance,
  not a property this crate enforces or tests — there is nothing in this
  codebase that could assert an embedder followed it.
- **The absence of a fuzz corpus** is a fact about this repository's current
  state (verified by search, not by a passing test), not a claim this crate
  makes about itself in code. It can only go stale in the direction of
  becoming false — if fuzzing infrastructure is added later, this section
  should be the first thing updated.
- **The absence of cancellation** — `ctx.patient(budget)` is named by
  architecture.md §E.3 and called nowhere in this crate. Same category as the
  fuzz corpus: an absence verified by search (`grep -rn 'patient(' crates/`
  returns no call site), not a property any test asserts. Load-bearing if you
  are deciding whether to run this inline on a request path, so it is stated
  in "Known limitations" too rather than only here.

## See also

- [`docs/design/architecture.md`](design/architecture.md) — the full design:
  §B the verb surface, §C the profile config (this document's source of
  truth for `GitConfig`), §D read-only enforcement in full, §E kaish
  integration (schema/routing, the `resolve_real_path` bridge, the error
  taxonomy), §H phasing.
- [`docs/git.md`](git.md) — history and design intent; the old libgit2-era
  embedding guide lives there as Appendix A, for provenance only — it is not
  current API.
- [`docs/issues.md`](issues.md) — the full deferred-work backlog.
