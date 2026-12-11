# skills

A set of agent skills for working with pull requests, code review, research and open-work tracking. Each skill is a folder with a `SKILL.md` and, where needed, helper scripts. They are written to be harness-agnostic: they name actions ("dispatch a subagent", "ask the user") rather than any one tool's identifiers.

## Skills

| Skill | Description |
|---|---|
| `pr` | Create a pull request or merge request from the current branch with safety checks. |
| `merge-main` | Merge the default branch into the current branch, verify a clean build, and report before pushing. |
| `clean-comments` | Remove or rewrite noisy, redundant or stale code comments, keeping TODO/FIXME markers and license headers. |
| `research` | Research an external technical question; every claim carries a verbatim quote from a page that was read. |
| `task-estimate` | Estimate token usage for a task prompt, bucket it S/M/L/XL, and produce split prompts at L/XL. |
| `outside-voice` | Send the current work to a different AI harness for a read-only review and relay it verbatim. |
| `spec-and-plan` | Drive work through spec, outside review, plan and outside review, then execute on approval. |
| `open-work` | Show your open PRs/MRs and assigned issues across GitHub and GitLab, joined to local sessions where detectable. |
| `security-insights` | Aggregate open vulnerability findings for the current repo from its forge and Moderne, merged and ranked, with remediation guidance. |
| `self-retro` | End-of-session retrospective written to `~/.claude/reviews/<slug>/`, with tiered rollup and compaction of oversize buckets. |
| `retro-insights` | Cross-project pattern report over past `self-retro` rollups, written to `~/.claude/reviews/_insights/`. |
| `open-reviews` | Show the PRs/MRs waiting on your review across GitHub and GitLab. |
| `open-prs` | List open PRs/MRs for the current repo, grouped by label. |
| `open-issues` | List open issues for the current repo, grouped by label. |
| `update` | Preview what a pack update would bring in for each install on this machine, then update on a yes. |
| `rfr` | Draft an "RFR: <link>" message in Slack, or copy it to the clipboard for Microsoft Teams. |

## Install

Each skill folder is self-contained, so you can copy just one into a skills directory instead of installing the whole pack.

### Claude Code

```
/plugin marketplace add scuba10steve/skills
/plugin install skills@scuba10steve
```

For a local checkout, use `claude --plugin-dir <path>`. Manifests: `.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json`.

To pin to a release tag:

```
/plugin marketplace add https://github.com/scuba10steve/skills.git#<tag>
```

### Codex CLI

```
codex plugin marketplace add scuba10steve/skills
```

Then enable `skills@scuba10steve`. Marketplace: `.agents/plugins/marketplace.json`. Codex prefers the root `plugin.json` (portable Agent Plugins format); `.codex-plugin/plugin.json` is the compatibility layout and is also shipped.

To pin to a release tag:

```
codex plugin marketplace add https://github.com/scuba10steve/skills.git --ref <tag>
```

### Cursor

Install through the Customize panel. For local development, place the repo in `~/.cursor/plugins/local/`. Manifest: `.cursor-plugin/plugin.json`. No pinned form is known for Cursor.

### Kiro (IDE and CLI v3)

Install as a Power from the marketplace or a GitHub URL (Agent Plugins format). Manifest: root `plugin.json`, which has no `skills` field; Kiro finds the fixed `skills/` directory. Plain skills can also be copied to `.kiro/skills/` or `~/.kiro/skills/`. `kiro-cli powers install <catalog-name|local-path>` installs a Power from a catalog name or local path; `--help` lists no URL form (as of 2.32.0). `npx skills add scuba10steve/skills -g -a kiro-cli` installs to `~/.kiro/skills/`. A custom Kiro agent must list `skill://~/.kiro/skills/**/SKILL.md` in its `resources` to load global skills. No pinned form is known for Kiro: `powers install` takes a catalog name or local path.

### GitLab Duo CLI

```
duo plugin marketplace add https://github.com/scuba10steve/skills.git
duo plugin install skills@scuba10steve
```

Duo reads the root `plugin.json` (and legacy `.claude-plugin/plugin.json`), and uses `.claude-plugin/marketplace.json` as its marketplace file. Alternatively copy the skills to `skills/` or `.agents/skills/` in a project, or `~/.gitlab/duo/skills/` (GitLab 18.10+, CLI 8.73+). Whether bundled scripts can be executed is not documented.

To pin to a release tag:

```
duo plugin marketplace add https://github.com/scuba10steve/skills.git#<tag>
```

### OpenCode

No manifest: OpenCode plugins are JS/TS modules and there is no documented way to load a skills folder through them. Copy the folders in `skills/` to `.opencode/skills/` or `~/.config/opencode/skills/` (it also reads `.claude/skills/` and `.agents/skills/`).

### Gemini CLI

```
gemini extensions install https://github.com/scuba10steve/skills
```

Manifest: `gemini-extension.json`; skills in `skills/` are discovered automatically.

To pin to a release tag:

```
gemini extensions install https://github.com/scuba10steve/skills --ref <tag>
```

### Any other harness

```
npx skills add scuba10steve/skills -g -a <agent…>
```

Or copy the folders in `skills/` into your harness's skills directory.

To pin to a release tag:

```
npx skills add https://github.com/scuba10steve/skills.git#<tag> -g -a <agent…>
```

## Updating

Run `/update`; as a Claude Code plugin the skill is namespaced, `/skills:update`: it previews what a pack update would bring in for each install on this machine and updates on a yes.

- A pinned install records the tag, and no update command moves it. To move to a newer release, remove the install and add it again at the newer tag.
- Claude Code and GitLab Duo CLI take an update only when the manifest `version` changed.
- An unpinned Codex or Gemini CLI install takes any new commit.
- `npx skills update` without skill names also updates skills from other sources in the lock; `/update` names the skills.
- Plain-folder installs are updated skill by skill, only for skills whose folder changed, and skills added to the pack since the install are offered too.

## Releasing

- Bump `version` in all six manifests in the release PR.
- After the merge, tag the merge commit `v<version>` and push the tag.
- Without the bump, Claude Code and GitLab Duo CLI users receive nothing.

## Requirements

- `git` and `jq`.
- `gh` and/or `glab`, optional, for the PR/MR/issue skills.
- `mod` (Moderne CLI), optional, for the Moderne source of `security-insights`.
- Optional reviewer CLIs for `outside-voice`: `claude`, `gemini`, `codex`, `opencode`, `kiro-cli`, and `glab` for the `duo` target (runs `glab duo cli` headless under a read-only flow config; needs a GitLab project or a default Duo namespace).
- The superpowers plugin, for `spec-and-plan`.

## Configuration

`outside-voice` env vars (flags override them) are listed under Configuration in `skills/outside-voice/SKILL.md`.

`task-estimate` reads `${XDG_CONFIG_HOME:-~/.config}/scuba10steve-skills/task-estimate.json` (cache: `${XDG_CACHE_HOME:-~/.cache}/scuba10steve-skills/task-estimate/`); keys and merge rules are in `skills/task-estimate/SKILL.md`, Step 1.

`"providers": {"planning"|"bulk_edit"|"verify": "<harness name>"}` is optional; the labels are shown on split prompts.

### Tuning

An optional policy file pre-answers the choices skills otherwise ask about. With no file, every skill behaves as before.

Path: `${XDG_CONFIG_HOME:-~/.config}/scuba10steve-skills/policy`. Format: `key=value` lines. A line whose first non-space character is `#` is a comment; an inline `#` after a value is not, so `fan_out=allow # work` has the value `allow # work`, which is invalid (`ask`, or passed literally for `review_model`). Keys and values are trimmed, CRLF is tolerated, unknown keys are ignored, the last occurrence wins, an unreadable file counts as absent, and an empty value is unset. Each affected skill prints a `Policy:` line for the keys it resolves; `review_model` and `review_effort` are resolved in the script, and their only output is the `review_model=auto` stderr notice.

| Key | Values | Governs | Skills |
|---|---|---|---|
| `fan_out` | `allow` / `deny` / `ask` | parallel subagents for large inputs | `clean-comments` (sweep > 20 files), `self-retro` (parallel dispatch on a larger scope) |
| `deep_budget` | `allow` / `deny` / `ask` | expensive budget tiers | `research` (deep budget), `task-estimate` (deep-scope subagent), `security-insights` (Moderne build and recipe run), `self-retro` (compaction), `retro-insights` (uncapped read of `sessions/`) |
| `multi_target` | `allow` / `deny` / `ask` | multi-target outside reviews | `outside-voice`, `spec-and-plan` |
| `review_targets` | comma list | default reviewer targets when none are named | `outside-voice`, `spec-and-plan` |
| `review_model` | `auto` / `<model-id>` / unset | reviewer model passed to kiro | `outside-voice`, `spec-and-plan` |
| `review_effort` | `<level>` / unset | `--effort` passed to kiro builds that support it | `outside-voice`, `spec-and-plan` |
| `insights_rules` | absolute path / unset | file whose `<!-- insight: <slug> -->` markers drive promotion and demotion candidates; `~` and `$HOME` expand, a relative or unreadable path counts as unset | `retro-insights` |

- `allow`: take the expensive path without asking when the skill's own trigger is met. `deny`: do not offer it; take the cheap path and say the expensive one is available on request. `ask`: the default. Any other value resolves to `ask`.
- An explicit request beats `deny` (`--deep`, "go deep", naming several targets). Policy pre-answers the offer; it never blocks a direct instruction.
- `multi_target=allow` replaces the confirmation ask, not the cost preview, which is still shown before `--yes`.
- `OUTSIDE_VOICE_MODEL` and `OUTSIDE_VOICE_EFFORT` beat `review_model` and `review_effort`. `OUTSIDE_VOICE_MODEL=auto` passes `--model auto` literally.
- `review_effort` goes through the same `--effort` capability probe as the env var.

`review_model=auto` applies to kiro only, picking a model from a different provider than the caller:

| Caller provider | kiro `--model` |
|---|---|
| `anthropic` | `gpt-5.6-terra` |
| `openai` | `claude-opus-5` |
| anything else, including `unknown` | `claude-opus-5` (a default, not an avoidance choice; the notice says so) |

A literal `review_model=<id>` pins the model; unset passes no `--model`.

`review_targets` is a comma list of `claude`, `gemini`, `codex`, `opencode`, `kiro`, `duo`. Unknown names and duplicates are dropped, names whose CLI is not installed are skipped, and `all` is not accepted. It applies only when the user named no targets. One resolved target runs alone; two or more follow `multi_target`.

The same-provider exception (asking before every unnamed target matches the caller's own provider) is described in `skills/outside-voice/SKILL.md` and `skills/spec-and-plan/SKILL.md`.

## Name collisions

In plain-folder installs, skills such as `pr` and `research` can shadow same-named skills or commands your harness already has. Rename the folder (and the `name` in its frontmatter) or install only the skills you want.

## Contributing

Run tests with `bash tests/<name>.test.sh` (for example `bash tests/outside-voice.test.sh`).

## License

MIT. See `LICENSE`.
