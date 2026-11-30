---
name: retro-insights
description: Aggregate patterns from /self-retro rollups across all projects, or one project via --project <slug>. Use when the user invokes /retro-insights or asks for cross-session trends or a retrospective of retrospectives. Writes a dated report to ~/.claude/reviews/_insights/.
---

# Retro Insights

Synthesize recurring behavioral patterns from `/self-retro` rollups into a single dated report. Each `/self-retro` captures one session's retrospective; this skill reads across *all* sessions (and rollup tiers) to surface patterns no single review can show: things that keep going wrong, follow-ups that keep carrying forward, tools that consistently help or hurt.

## Trigger

- Invoked explicitly via `/retro-insights`.
- Invoked when the user explicitly asks for cross-session trends, a retrospective-of-retrospectives, or a "what patterns are showing up across my self-retros".
- Do NOT self-invoke. Only run when asked.

## Policy

Before anything else, resolve the `deep_budget` policy (`allow`, `deny`, or `ask`). It governs how much gets read into context.

```bash
policy="${XDG_CONFIG_HOME:-$HOME/.config}/scuba10steve-skills/policy"
v="$(tr -d '\r' 2>/dev/null < "$policy" | sed -n 's/^[[:space:]]*deep_budget[[:space:]]*=[[:space:]]*//p' | sed 's/[[:space:]]*$//' | tail -n 1)"
case "$v" in allow|deny|ask) src="$policy" ;; "") v=ask; src=default ;; *) src="default; invalid value '$v' in $policy"; v=ask ;; esac
echo "Policy: deep_budget=$v ($src)"
```

Print the `Policy:` line. Unset or invalid means `ask`.

Then resolve the `insights_rules` path key, the optional rules file that items 6 and 7 of the synthesis read:

```bash
r="$(tr -d '\r' 2>/dev/null < "$policy" | sed -n 's/^[[:space:]]*insights_rules[[:space:]]*=[[:space:]]*//p' | sed 's/[[:space:]]*$//' | tail -n 1)"
case "$r" in
  "")                     rules=; echo "Policy: insights_rules=unset (default)" ;;
  "~"|"~/"*)              rules="$HOME${r#\~}" ;;
  '$HOME'|'$HOME/'*)      rules="$HOME${r#\$HOME}" ;;
  /*)                     rules="$r" ;;
  *)                      rules=; echo "Policy: insights_rules=unset (default; relative path '$r' in $policy)" ;;
esac
if [ -n "$rules" ] && [ ! -r "$rules" ]; then echo "Policy: insights_rules=unset (default; unreadable '$rules')"; rules=; fi
[ -n "$rules" ] && echo "Policy: insights_rules=$rules ($policy)"
```

`--full`, or a request to read every session, beats deny. Policy pre-answers the offer; it never blocks a direct instruction.

## Args

- `/retro-insights` → aggregate across every project slug under `~/.claude/reviews/`.
- `/retro-insights --project <slug>` → scope to one slug. If the slug doesn't exist, print the list of available slugs (`ls ~/.claude/reviews/`) and stop.
- `--full` → read every session uncapped, whatever `deep_budget` holds (see "Read every tier").

## Source layout (from `/self-retro`)

```
~/.claude/reviews/
  <project-slug>/
    sessions/ YYYY-MM-DD-HHMM.md        # one review per file
    weeks/    YYYY-Www.md                # rolled-up: multiple reviews per file
    months/   YYYY-MM.md                 # rolled-up: multiple reviews per file
    years/    YYYY.md                    # rolled-up: multiple reviews per file
```

Session blocks carry an H1 of `# Self-Retro — ...` or, for older sessions, `# Self-Review — ...`.

Rollup files concatenate review blocks with this separator pattern:

```
---

# <original-basename>.md — rolled up YYYY-MM-DD

<full review content>
```

Each review (rolled-up or not) follows the fixed `/self-retro` template with section headings `## TL;DR`, `## 1. What was helpful ...`, ..., `## 10. Skill/tool effectiveness`. These headings are stable — match `^## N\. ` to extract sections.

## Procedure

List and read the reviews tree, including prior `_insights` reports, the harness memory store, and the configured `insights_rules` file with file tools; if those tools cannot reach a source, use read-only shell commands such as `ls`, `find` and `cat`.

### 1. Resolve scope

```bash
ls ~/.claude/reviews/
```

Exclude `_insights` (that's this skill's output dir) and any hidden entries. The remaining subdirectories are project slugs.

If `--project <slug>` was passed: filter to just that slug. If it doesn't exist, stop and show the user the real list.

### 2. Read every tier

For each in-scope slug, list `~/.claude/reviews/<slug>/{sessions,weeks,months,years}/*.md` and read every file.

**Read all four tiers** — not just the highest available. Rationale: rollup compresses *older* content into larger buckets, but recent unrolled sessions only live in `sessions/`. Skipping lower tiers would silently drop the most recent signal. The spec's "prefer years > months > weeks > sessions" only biases the narrative toward older/wider buckets when summarizing — every tier is still read.

**Session cap:** `deep_budget=allow` or `--full` → read every session; `ask` → ask once whether to read every session file or cap `sessions/` at the 5 most recent per slug; `deny` → cap. When capped, read `weeks/`, `months/`, and `years/` in full, but take only the **5 most-recent files per slug** from `sessions/`. Filenames are `YYYY-MM-DD-HHMM.md`, so a lexical sort is chronological — take the last 5 per slug:

```bash
ls "$HOME/.claude/reviews/<slug>/sessions/"*.md 2>/dev/null | sort | tail -5
```

When capped, note this in the report header: `_sessions/ capped to 5 most-recent per slug (deep_budget)._`

Within rollup files, recover individual review blocks for frequency counting in one of two ways depending on whether the file has been compacted:

- **Standard rollup file** (line 1 starts with `# Rolled-up reviews — <bucket>` without `(compacted ...)`): split on the `\n---\n\n# .+ — rolled up ` separator. Each block counts as one review.
- **Compacted rollup file** (line 1 matches `^# Rolled-up reviews — .+ \(compacted [0-9]{4}-[0-9]{2}-[0-9]{2} from ([0-9]+) source reviews?\)$`): the per-block separators have been replaced by coalesced/summarized bullets, so there are no blocks to split. Parse the count from the sentinel's `from N source reviews` capture group via `sed -nE '1s/.*from ([0-9]+) source reviews?\).*/\1/p' <file>` (use `sed`/`grep -oE`, NOT bash `=~` — the em-dash in the sentinel is a 3-byte UTF-8 char that silently breaks bash regex matching on macOS). Use N as the review count for this file. Section extraction (`^## N\. ` header regex) still works unchanged — coalesced bullets live under the same section headers as the source template.

### 3. Extract the signal sections

From each review block, pull Sections **2, 3, 5, 7, 8, 10**:

- `## 2. What could have been done better to guide me to the solution` — guidance gaps.
- `## 3. What should be avoided in the future` — explicit avoid rules.
- `## 5. Surprises / unexpected findings` — surprises (repeated surprises = latent preference the user hasn't articulated).
- `## 7. Memories worth persisting` — candidate memories.
- `## 8. Outstanding follow-ups` — follow-ups (for trending-followup detection).
- `## 10. Skill/tool effectiveness` — tool/skill effectiveness.

Sections 1, 4, 6, 9, and TL;DR are not part of pattern-detection — skip them.

### 4. Synthesize

Produce the report segments in this order:

1. **Cross-project patterns** — patterns that show up in ≥2 distinct slugs. Bullet = the pattern + the slugs where it appeared + a representative quote or summary. End each bullet with a stable kebab-case slug derived from the pattern's key phrase, written as `<!-- insight: <kebab-case slug> -->`; reuse the slug from the insights_rules file when the pattern matches an existing marker there.
2. **Per-project patterns** — one `###` subsection per slug, bulleting patterns that recur ≥2 times *within that slug alone*. Omit slugs with no intra-project recurrence.
3. **Trending follow-ups** — Section 8 items that appear in ≥3 reviews (across any tier) without being marked resolved. Note the oldest and newest occurrence. A "resolved" follow-up is one the user explicitly crossed off or the review noted as done.
4. **Tool/skill effectiveness trends** — aggregated Section 10. Three buckets: consistently helpful, consistently painful, mixed/situational. Name the tool/skill and cite example reviews.
5. **Suggested feedback memories to persist** — Section 7 candidates that (a) recur and (b) are not already covered by an existing memory file (see dedup below).
6. **Promotion candidates** — cross-project patterns seen in three or more distinct projects whose slug has no `<!-- insight: <kebab-case slug> -->` marker anywhere in the insights_rules file. List each with its slug, pattern, and the slugs of the projects where it appeared.
7. **Demotion candidates** — markers anywhere in the insights_rules file whose slug appears in neither of the two most recent reports in `~/.claude/reviews/_insights/`: sort filenames lexically and take today's report plus the newest file before it. Skip a previous report that has no slugged cross-project list and use the next older one; if no prior slugged report exists, print `no prior slugged report` instead of listing candidates. List each with its slug and the first words of its rules-file line. This skill only lists candidates and never edits the rules file. A `--project` run has no cross-project list: it emits neither Promotion nor Demotion candidates, and is skipped as a 'previous report' by later runs.

When no rules file is configured, items 6 and 7 each print `no rules file configured (insights_rules)` under their heading. A --project run omits both sections whatever the key holds.

Use LLM judgement, not regex, to group semantically similar bullets. "stop mocking the database" and "hit real DB in tests" are the same pattern.

### 5. Dedup suggested memories

Read the harness's memory store. On Claude Code that is every `~/.claude/projects/*/memory/*.md`. When no store is found, skip dedup and write `_Memory dedup skipped: no memory store found._` under the suggested-memories heading.

For each candidate memory from Section 7, compare semantically against the existing bodies + `description:` frontmatter:

- If the substance is already expressed — skip it, list under "Skipped (already covered): …" with the existing filename.
- When unsure, err toward skipping. Repeating an already-saved memory is noise; missing a novel one is fine (the user can re-surface it next session).

### 6. Write the report

Write the report with a shell heredoc (use the shell, not a file-writing tool: harness file tools are commonly sandboxed to the workspace and `~/.claude/reviews/_insights/` is outside it). Use a quoted marker so the content is literal — no expansion of `$vars`, backticks, or `!`:

```bash
mkdir -p ~/.claude/reviews/_insights
d="$(date +%Y-%m-%d)"
cat > ~/.claude/reviews/_insights/"$d".md <<'INSIGHTS_EOF'
# Retro Insights — <YYYY-MM-DD>
...full rendered report...
INSIGHTS_EOF
```

If a report for today already exists, overwrite it (second run = freshest synthesis, not append).

### 7. Print the report to chat

Surface the full report in chat, plus:

- Output path (`~/.claude/reviews/_insights/<date>.md`).
- Scope (all-projects or `--project <slug>`).
- Counts: projects examined, reviews examined, and the tier breakdown (S sessions / W weeks / Mo months / Y years).

## Report template

```markdown
# Retro Insights — <YYYY-MM-DD>
_Scope: <all projects | project=<slug>>_
_Reviewed: <N> projects, <M> reviews across <S> sessions / <W> weeks / <Mo> months / <Y> years_

## Cross-project patterns
- <pattern> — _seen in_: `<slug-a>`, `<slug-b>`. _Example_: "<short quote or summary>". <!-- insight: <kebab-case slug> -->

## Per-project patterns
### <slug>
- <pattern> — <N> occurrences. _Example_: "<short quote>".

## Trending follow-ups (carried 3+ times, unresolved)
- <follow-up> — _first seen_: <date>. _last seen_: <date>. _occurrences_: <N>. _slug_: `<slug>`.

## Tool / skill effectiveness trends
### Consistently helpful
- `<tool-or-skill>` — <N> positive mentions. _Example_: "<quote>".
### Consistently painful
- `<tool-or-skill>` — <N> negative mentions. _Example_: "<quote>".
### Mixed / situational
- `<tool-or-skill>` — helpful when <X>, painful when <Y>.

## Suggested feedback memories to persist
- **<user|feedback|project|reference>** — <rule>. _Why_: <reason from source review>. _How to apply_: <applicability>. _Seen in_: `<slug(s)>`.

_Skipped (already covered): <N> — <short list of existing memory filenames>._

## Promotion candidates (≥3 projects, not in the rules file)
- `<slug>` — <pattern> — _seen in_: `<slug-a>`, `<slug-b>`, `<slug-c>`.

## Demotion candidates (absent from the two most recent reports)
- `<slug>` — rules-file line: "<first words…>".
```

## Guardrails

- Read-only against `~/.claude/reviews/<slug>/**` — never modify source reviews.
- Only file this skill creates is `~/.claude/reviews/_insights/<today>.md`.
- If there are zero reviews (no slugs exist, or `--project <slug>` has empty tiers), say so plainly and do not write a report.
