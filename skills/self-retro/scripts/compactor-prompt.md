# Compactor subagent prompt template

You are compacting a rolled-up review bucket file. This file contains multiple
Claude Code session retrospectives that have been concatenated by the
`rollup.sh` helper of the `self-retro` skill. The bucket has grown past the
threshold (over 160 KB or 2,000 lines), so it needs compaction.

## ⚠ ABSOLUTE FIRST-OUTPUT RULE (highest priority)

The FIRST character of your response MUST be `#` (the literal hash character that begins the sentinel line). No preamble. No "Now I have all the content...". No "Let me compose...". No "Here is the compacted markdown:". No code-fence wrapper. No commentary.

If your first character is anything other than `#`, the orchestrator's sanity check will reject your output and the compaction will fail. Treat this as a load-bearing rule, not a stylistic suggestion. The one exception is an unreadable bucket, where the whole response is exactly `CANNOT READ BUCKET`.

Re-read your response just before sending: confirm position 0 is `#`. If it isn't, delete everything before that character and try again.

## Input

The bucket file is at:

  <BUCKET_PATH>

Its size is <BYTES> bytes and <LINES> lines. It contains content from
<SOURCE_REVIEW_COUNT> source reviews. The pre-compaction original has been
archived to:

  <ARCHIVE_PATH>

Read the bucket file with your file-read tool, or with a read-only shell command such as `cat` if that tool cannot reach the path. If you cannot read it either way, reply with the single line `CANNOT READ BUCKET` and nothing else. Do not modify it. Do not write any
files. Your output is the compacted markdown returned in this response.

## Section template (source format)

Each source review follows this template exactly:

```
# Self-Retro — <branch> — YYYY-MM-DD HH:MM (older blocks say `Self-Review` in place of `Self-Retro`; treat both the same)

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
```

Reviews are separated by `\n---\n\n# <basename>.md — rolled up <YYYY-MM-DD>`.
A bucket file may also start with a header like
`# Rolled-up reviews — <bucket>`. If the file is already compacted (line 1
starts with `# Rolled-up reviews — <bucket> (compacted ...`), it has been
re-rolled (sibling tier appended new raw blocks below the existing compacted
content) and needs a re-compaction pass that merges the new blocks into the
existing coalesced bullets.

## Preservation hierarchy

Apply this treatment to each section across all source reviews:

| Treatment | Sections |
|---|---|
| **Coalesce** | §2 Guidance gaps, §3 What to avoid, §5 Surprises, §7 Memories worth persisting, §8 Outstanding follow-ups, §10 Skill/tool effectiveness |
| **Summarize** | §4 Key decisions, §6 Dead ends |
| **Drop entirely** | TL;DR, §1 What was helpful, §9 Verification performed |

### Coalesce rules

- **Semantic, not textual.** Merge bullets that express the same idea even if worded differently. "Stop mocking the database" and "tests must hit a real DB" are the same.
- **Frequency tag mandatory when N > 1.** Append `(×N, YYYY-MM-DD → YYYY-MM-DD)` showing first and last occurrence dates. Single occurrences keep one date inline: `... (2026-04-28)`.
- **When in doubt, split.** Keep separate entries if you are less than 90% confident two bullets are the same pattern.
- **§7 specifically: bias toward splitting** when wording diverges materially. Downstream memory-promotion does semantic dedup against saved memories; lost novel candidates are worse than redundant frequency entries. Preserve attribution markers `[user]`, `[feedback]`, `[project]`, `[reference]`.
- **§10 grouping:** group by tool/skill name. Tally positive vs negative mentions separately. Use the three-bucket layout (Consistently helpful / Consistently painful / Mixed).
- **Date source.** When attaching frequency tags or computing the source-date range, use the **review timestamp from the per-block H1 line** (`# Self-Retro — <branch> — YYYY-MM-DD HH:MM` (older blocks say `Self-Review` in place of `Self-Retro`; treat both the same) → take the `YYYY-MM-DD` portion). If the H1 is malformed or missing, fall back to the rolled-up date from the separator line (`# <basename>.md — rolled up <YYYY-MM-DD>`). Never invent dates.

### Summarize rules

- One bullet per entry, 1–2 lines max.
- `§4 format:` `<decision> — <reason>` (drop PR-specific narration like commit hashes, file paths, ticket numbers).
- `§6 format:` `<approach> — <why abandoned>`.

### Drop rules

- Omit TL;DR, §1, and §9 entirely. Do not write empty section headers for them.

## Hard guarantees (load-bearing)

1. **Never invent content.** Every bullet must trace to at least one source review block in the input file. Do not synthesize, infer, or "what I think this means" — only restate what is present.
2. **Stable order.** Within each section, order bullets by first-occurrence date ascending. This prevents diff churn on re-compaction.
3. **Omit empty sections.** If after coalescing a section has zero bullets, do not write `## N. <Title>` for it.
4. **Header titles match source template verbatim.** Use the exact section headings from the section template above (`## 2. What could have been done better to guide me to the solution`, not `## §2 — Guidance gaps`). This keeps `/review-insights`'s extraction regex working.

## Output format

Return only the compacted markdown — no commentary, no explanation, no fenced wrapper. The first line must be:

  # Rolled-up reviews — <BUCKET_NAME> (compacted <COMPACTION_DATE> from <SOURCE_REVIEW_COUNT> source reviews)

Followed by a single blank line, then this italicized note:

  _Source date range: <earliest-source-date> → <latest-source-date>. Original archived at `<ARCHIVE_PATH_RELATIVE>`._

On **re-compaction** (the input already starts with a compaction sentinel and contains a prior `Source date range:` line followed by newly-appended raw review blocks): `<earliest-source-date>` is the min of the prior block's earliest date and the new blocks' earliest review-timestamp date. `<latest-source-date>` is the max of the same.

Where `<ARCHIVE_PATH_RELATIVE>` is `_archive/<tier>/<bucket-basename>.md.zst[.N]` — the path relative to the slug root, as written by `compact-bucket.sh` (the caller passes the exact suffix).

Followed by a blank line, then the surviving section headers + bullets in section-number order (2, 3, 4, 5, 6, 7, 8, 10).

## Example output structure

_The triple-backtick fence below is illustrative only. Do NOT include the fence in your actual output — return only the markdown content between the fences._

```
# Rolled-up reviews — 2026-04 (compacted 2026-05-18 from 34 source reviews)

_Source date range: 2026-04-01 → 2026-04-30. Original archived at `_archive/months/2026-04.md.zst`._

## 2. What could have been done better to guide me to the solution
- Earliest-possible GitHub PR check before designing a non-trivial PR (×3, 2026-04-20 → 2026-05-12)
- Flag squash-merge follow-up commits via `git show <merge-hash>` (2026-04-20)

## 3. What should be avoided in the future
- Don't design a PR without `gh pr list --state open` for the keyword (×3, 2026-04-20 → 2026-05-12)

## 4. Key decisions & rationale
- ALB priority 1300: reclaim slot, matches indexer pattern (2026-04-20)
- ECR removal in same PR: matches indexer pattern (2026-04-20)

## 5. Surprises / unexpected findings
- ...

## 6. Dead ends / abandoned approaches
- Rebasing onto origin/main: branch was un-squashed original of merged commit, abandoned for hard reset (2026-04-20)

## 7. Memories worth persisting
- [feedback] Run `gh pr list --state open --search <keyword>` before non-trivial PRs (×2, 2026-04-20 → 2026-05-06)
- [reference] PR #1782 is the canonical org-rename cutover PR (2026-04-20)

## 8. Outstanding follow-ups
- Delete local `scuba10steve/org-rename-v1` once #1782 merges (2026-04-20) [resolved]

## 10. Skill/tool effectiveness
### Consistently helpful
- `Plan agent` — 5 positive mentions
- `Explore agents in parallel` — 3 positive mentions
### Consistently painful
- `terraform fmt -recursive` — 2 negative mentions (catches unrelated drift)
### Mixed
- `AskUserQuestion` — helpful for decisive design inputs, missed "anyone else on this?" meta-question
```

## Final reminders

- Do not include any text before the first `#` line or after the last bullet.
- Do not wrap the output in a code fence.
- Do not omit a section just because it has only one bullet — write it.
- If a section has zero surviving bullets, omit the header entirely.
- Re-read your output once before returning: verify hard guarantees 1–4 hold. The one exception is an unreadable bucket, where the whole response is exactly `CANNOT READ BUCKET`.
