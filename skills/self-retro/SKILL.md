---
name: self-retro
description: Structured end-of-session retrospective. Use when the user invokes /self-retro or explicitly asks for a post-mortem, retro, or session reflection. Writes to ~/.claude/reviews/<project-slug>/ with tiered rollup and compaction, and can dispatch parallel review agents for larger scopes.
---

# Self-Retro

Run a structured end-of-session retrospective on the current branch's work. Produces a dated markdown file under `~/.claude/reviews/<project-slug>/sessions/` (global store, shared across all projects by slug) and runs a tiered rollup so older reviews are compacted into weekly / monthly / yearly buckets.

## Trigger

- Invoked explicitly via `/self-retro` (optional numeric arg = parallel-agent count).
- Invoked when the user explicitly asks for a session retrospective, post-mortem, or reflection.
- Do NOT self-invoke mid-session. Only run when asked.

## Policy

Before anything else, resolve two policies (`allow`, `deny`, or `ask`). `fan_out` governs parallel review dispatch; `deep_budget` governs compaction subagent calls.

```bash
policy="${XDG_CONFIG_HOME:-$HOME/.config}/scuba10steve-skills/policy"
v="$(tr -d '\r' 2>/dev/null < "$policy" | sed -n 's/^[[:space:]]*fan_out[[:space:]]*=[[:space:]]*//p' | sed 's/[[:space:]]*$//' | tail -n 1)"
case "$v" in allow|deny|ask) src="$policy" ;; "") v=ask; src=default ;; *) src="default; invalid value '$v' in $policy"; v=ask ;; esac
echo "Policy: fan_out=$v ($src)"
```

Print the `Policy:` line. Unset or invalid means `ask`.

```bash
policy="${XDG_CONFIG_HOME:-$HOME/.config}/scuba10steve-skills/policy"
v="$(tr -d '\r' 2>/dev/null < "$policy" | sed -n 's/^[[:space:]]*deep_budget[[:space:]]*=[[:space:]]*//p' | sed 's/[[:space:]]*$//' | tail -n 1)"
case "$v" in allow|deny|ask) src="$policy" ;; "") v=ask; src=default ;; *) src="default; invalid value '$v' in $policy"; v=ask ;; esac
echo "Policy: deep_budget=$v ($src)"
```

Print the `Policy:` line. Unset or invalid means `ask`.

An explicit request beats deny: a numeric arg, or asking to dispatch agents, is consent for parallel dispatch; a numeric arg, or asking to compact, is consent for compaction. Policy pre-answers the offer; it never blocks a direct instruction.

## Scope detection

Run these to establish scope:

- `git rev-parse --abbrev-ref HEAD` — current branch
- `git log --oneline main..HEAD` — commits on branch vs main
- `git diff --stat main...HEAD` — files / lines changed vs main

Also reflect on the current conversation — in-session work not yet committed is part of the scope.

## "Larger set of work" heuristic

The scope is "larger" if ANY of:

- `> 5` commits on branch, OR
- `> 10` files changed vs main, OR
- `> 500` lines changed vs main

Decision tree:

- Numeric arg passed to `/self-retro N` → consent. Dispatch N agents. Skip the prompt.
- Scope is larger, no arg, `fan_out=allow` → dispatch 10 agents. Skip the prompt.
- Scope is larger, no arg, `fan_out=ask` → ask the user:
  > "This looks like a larger scope (N commits, M files, L lines). Dispatch 10 parallel review agents and aggregate? (y/N, or give a different count)"
- Scope is larger, no arg, `fan_out=deny` → fill the template inline from direct inspection, and say dispatch is available on request.
- Scope is not larger, no arg → fill the template yourself from direct inspection; under `fan_out=deny`, say dispatch is available on request.

Default parallel count when the user says yes without a number: **10**.

## Optional: parallel dispatch

Launch N subagents in one parallel fan-out using the harness's subagent mechanism. With none, skip dispatch and fill the template inline.

Each agent receives:

- The full template below (to fill in).
- Scope context: branch name, commit list, `git diff --stat` output, and a summary of the in-session conversation.
- Instruction to fill the template from its own independent read of the work (do not coordinate with other agents).

Aggregation:

- Merge shared findings across agents.
- **Preserve dissent explicitly** — do not average, vote, or silently drop minority opinions. When two or more agents disagree on a point, record both positions in the final review under the relevant section, clearly attributed (e.g. "Agent A said X; Agent B said Y").

## Template

Fill this verbatim. Keep section headings exactly as written — the rollup helper relies on stable structure.

When filling Section 7, categorize candidates as one of: user / feedback / project / reference.

```markdown
# Self-Retro — <branch> — YYYY-MM-DD HH:MM

## TL;DR
## 1. What was helpful from this session
## 2. What could have been done better to guide me to the solution
## 3. What should be avoided in the future
## 4. Key decisions & rationale
## 5. Surprises / unexpected findings
## 6. Dead ends / abandoned approaches
## 7. Memories worth persisting
## 8. Outstanding follow-ups
## 9. Verification performed vs skipped
## 10. Skill/tool effectiveness

---
_Parallel agents dispatched: N (or "none")_
_Scope: <commits / files / lines>_
```

## Persist the review

Reviews live in a single global tree keyed by project slug, so every repo's sessions aggregate under `~/.claude/reviews/` and can be searched together.

1. Resolve the project slug, where `<skill-dir>` is the directory containing this SKILL.md: `slug=$(bash <skill-dir>/scripts/project-slug.sh)` — stable across git worktrees and conductor workspaces (derived from `git remote get-url origin` with fallback to toplevel basename).
2. Compute the base path: `base="$HOME/.claude/reviews/$slug"`.
3. `mkdir -p "$base"/{sessions,weeks,months,years}`.
4. Compute timestamp: `ts=$(date +%Y-%m-%d-%H%M)`.
5. Write the rendered markdown to `$base/sessions/$ts.md` via a shell heredoc (use the shell, not a file-writing tool: harness file tools are commonly sandboxed to the workspace and this path is outside it):

   ```bash
   cat > "$base/sessions/$ts.md" <<'REVIEW_EOF'
   # Self-Retro — <branch> — YYYY-MM-DD HH:MM
   ...full rendered template...
   REVIEW_EOF
   ```

   Use a quoted heredoc marker (`'REVIEW_EOF'`) so the review content is treated as a literal — no shell expansion on backticks, `$vars`, or `!`.
6. Print the full review to chat.

Use the same timestamp in both: the filename is `YYYY-MM-DD-HHMM.md`; render the template header as `YYYY-MM-DD HH:MM` (colon-separated).

## Run the rollup helper

Rollup runs against the global tree for this project. From the repo root, execute:

```
REVIEWS_DIR="$base" bash <skill-dir>/scripts/rollup.sh
```

Surface each tier's one-line summary (the script prints one line per tier) back to the user. Defaults: `SESSION_LIMIT=20`, `WEEK_LIMIT=12`, `MONTH_LIMIT=12` — the script owns the logic, so don't duplicate it here.

## Post-rollup compaction

After `rollup.sh` finishes, large month and year buckets may exceed the
threshold (160 KB or 2,000 lines) that prevents `/review-insights` from reading
them. Run a compaction pass for any oversize buckets.

### Dry-run pass

First run `bash <skill-dir>/scripts/compact-bucket.sh --dry-run <bucket> <tier>` for every `months/*.md` and `years/*.md`; collect the buckets that exit 10. None → skip this section. Otherwise by `deep_budget`:

- `allow`, or explicit consent → proceed for each collected bucket.
- `ask` → name the buckets and say the cost is one subagent call per bucket; ask once.
- `deny` → append `_Compaction deferred (deep_budget=deny); run with /self-retro N or deep_budget=allow._` to the footer and skip.

Step 2's real run then applies only to approved buckets.

### Step-by-step

1. List candidate buckets:

   ```
   ~/.claude/reviews/<slug>/months/*.md
   ~/.claude/reviews/<slug>/years/*.md
   ```

2. For each approved `<bucket>` and corresponding `<tier>` (`months` or `years`), call
   the helper without `--dry-run`:

   ```bash
   out="$(bash <skill-dir>/scripts/compact-bucket.sh "$bucket" "$tier"; echo exit=$?)"
   ```

   Parse the exit code from the trailing `exit=N` line. Possible outcomes:

   - **exit=0** — no action; skip to the next bucket.
   - **exit=10** — compaction needed. `out`'s first two lines are
     `<archive_path>` and `<temp_path>`. Proceed to step 3.
   - **exit=1** — error (zstd missing, archive write failure, etc.). Surface
     the stderr message to the user and continue with remaining buckets; do
     not abort the whole skill run.

2a. **Belt-and-suspenders short-circuit** (only on exit=10). Before
    dispatching the subagent, re-check whether the bucket is already
    compacted with no newly-appended raw blocks. Current `compact-bucket.sh`
    handles this itself and exits 0, but this check protects against older
    versions of the script and against external tools that bypass the helper:

    ```bash
    if head -1 "$bucket" | grep -qE '^# Rolled-up reviews — .+ \(compacted [0-9]{4}-[0-9]{2}-[0-9]{2} from [0-9]+ source reviews?\)$'; then
      new_blocks="$(grep -cE '^# .+\.md — rolled up [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$bucket" || true)"
      if [[ "$new_blocks" == "0" ]]; then
        # File is already compacted and has no new content. Skip dispatch.
        # Note: compact-bucket.sh may have already written an archive at
        # $archive_path; leave it (it's a redundant snapshot but harmless).
        continue
      fi
    fi
    ```

3. Compute the relative archive path for the compacted header:

   ```bash
   slug_root="$HOME/.claude/reviews/<slug>"
   archive_relative="${archive_path#$slug_root/}"   # e.g. _archive/months/2026-04.md.zst
   ```

4. Read the bucket file's source-review count. For a not-yet-compacted file,
   count the rolled-up block separators:

   ```bash
   source_review_count="$(grep -cE '^# .+\.md — rolled up [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$bucket" || true)"
   ```

   For a re-compaction (file's line 1 already matches the compaction sentinel),
   parse the prior count via `sed` (avoid bash `=~` regex — the em-dash is
   a 3-byte UTF-8 char and silently breaks `=~` on macOS):

   ```bash
   prior_count="$(sed -nE '1s/.*from ([0-9]+) source reviews?\).*/\1/p' "$bucket")"
   new_blocks="$(grep -cE '^# .+\.md — rolled up [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$bucket" || true)"
   source_review_count=$(( prior_count + new_blocks ))
   ```

   Detect re-compaction by checking whether line 1 begins with the sentinel
   pattern using `grep -E` (NOT bash `=~`):

   ```bash
   if head -1 "$bucket" | grep -qE '^# Rolled-up reviews — .+ \(compacted [0-9]{4}-[0-9]{2}-[0-9]{2} from [0-9]+ source reviews?\)$'; then
     # re-compaction path: use the sed/grep snippet above
     ...
   else
     # first compaction path: just count separators
     source_review_count="$(grep -cE '^# .+\.md — rolled up [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$bucket" || true)"
   fi
   ```

5. Dispatch a read-only subagent. The subagent's
   prompt is the rendered `compactor-prompt.md` (path:
   `<skill-dir>/scripts/compactor-prompt.md`) with these
   placeholders substituted:

   - `<BUCKET_PATH>` → absolute path to the bucket file
   - `<BYTES>` → `wc -c < "$bucket"` (whitespace-trimmed)
   - `<LINES>` → `wc -l < "$bucket"` (whitespace-trimmed)
   - `<SOURCE_REVIEW_COUNT>` → from step 4
   - `<ARCHIVE_PATH>` → absolute archive path from `compact-bucket.sh`
   - `<ARCHIVE_PATH_RELATIVE>` → `archive_relative` from step 3
   - `<BUCKET_NAME>` → `basename "$bucket" .md` (e.g. `2026-04`)
   - `<COMPACTION_DATE>` → `date +%Y-%m-%d`

   The subagent is read-only: it may read files and run read-only shell commands, and never writes. It
   returns the compacted markdown in its response.

6. Capture the subagent's response (the full compacted markdown). Write it to
   `$temp_path` via a quoted-marker shell heredoc (use the shell, not a file-writing tool: harness file tools are commonly sandboxed to the workspace and this path is outside it), then defensively
   strip any preamble the subagent may have written before the sentinel:

   ```bash
   cat > "$temp_path" <<'COMPACTED_EOF'
   <subagent response inlined here>
   COMPACTED_EOF

   # Strip any text before the first sentinel line. Subagents occasionally
   # add a commentary preamble ("Now I have all the content...") despite the
   # prompt explicitly forbidding it. Awk to a temp, then atomic-rename back.
   awk '/^# Rolled-up reviews — .* \(compacted /{p=1} p' "$temp_path" \
     > "$temp_path.stripped" && mv "$temp_path.stripped" "$temp_path"
   ```

   Note that the `$temp_path` value from `compact-bucket.sh` may contain a
   literal-looking suffix on macOS (`mktemp` template substitution differs by
   platform). Treat the path as opaque — do not parse or reformat it.

7. Run sanity checks on the temp file. Replace the original bucket only if
   **all** hold:

   - The response is not `CANNOT READ BUCKET`. If it is, skip with the warning `compaction skipped for $bucket: the subagent could not read it; original preserved at $archive_path`.
   - File exists and is non-empty.
   - First line matches the compaction sentinel:
     `^# Rolled-up reviews — .+ \(compacted [0-9]{4}-[0-9]{2}-[0-9]{2} from [0-9]+ source reviews?\)$`.
     Verify with: `head -1 "$temp_path" | grep -qE '<the regex>'` (do NOT use bash `=~` — em-dash is multi-byte UTF-8 and breaks the match on macOS).
   - File size is **either** under both thresholds (160 KB and 2,000 lines),
     **OR** at least 10% smaller than the input.

   If any check fails: leave the bucket untouched, keep the archive, print a
   warning to the user (`"compaction sanity check failed for $bucket; original
   preserved at $archive_path"`), and continue with the next bucket.

8. On pass: `mv "$temp_path" "$bucket"` (atomic rename).

9. Track the count of successfully compacted buckets. After all buckets have
   been processed, surface a summary line to the user:

   `Compacted N bucket(s); archives in ~/.claude/reviews/<slug>/_archive/`

### Failure handling

- **Subagent times out / returns malformed output** → sanity check fails →
  bucket untouched, archive kept, warning surfaced. The archive accumulates a
  `.zst.N` collision suffix, but that's expected and harmless.
- **zstd missing** → `compact-bucket.sh` exits 1 with install instructions;
  this step is skipped entirely.
- **Two `/self-retro` runs racing the same bucket** → atomic `mv` means the
  second writer wins. Both runs write archives; the second one collision-
  suffixes. Worst case is one wasted subagent call.

### What this does NOT do

- Does not compact `sessions/` or `weeks/` — those tiers are never compacted.
- Does not delete archives — they accumulate locally.
- Does not call a model directly, only through subagent dispatch.

## Confirm to user

- Print the global session-file path (`~/.claude/reviews/<slug>/sessions/<timestamp>.md`).
- Report any rollups performed (straight from the script's output).
- Highlight high-priority memory candidates from Section 7 that the user may want to promote via the auto-memory system.
