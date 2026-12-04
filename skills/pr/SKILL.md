---
name: pr
description: Create a pull request or merge request from the current branch with safety checks. Use whenever the user wants to create a PR/MR, push and open a PR/MR, submit work for review, or says "create a PR" / "open a PR" / "submit this" / "pr this". Also use when the user types /pr. Handles fork detection, branch verification, conventional commit titles, and project-specific verification, sets assignee and reviewers from CODEOWNERS and fills the repository's PR/MR template.
---

# Create Pull Request

This skill creates a pull request (GitHub) or merge request (GitLab) with built-in safety checks to prevent common mistakes like targeting the wrong repository or pushing unverified code.

## Detect code platform

```bash
origin="$(git remote get-url origin 2>/dev/null)"
if [[ "$origin" == *"gitlab"* ]]; then
  platform="gitlab"
else
  platform="github"
fi
```

Announce the detected platform, e.g. `Detected GitHub repo → creating PR.`

## Workflow

Follow these steps in order. Stop and report if any step fails.

### 1. Pre-flight checks

Run these in parallel:
- `git status` — confirm working tree is clean (no uncommitted changes). If dirty, ask the user whether to commit first or proceed without those changes.
- `git branch --show-current` — get current branch name. If on `main` or `master`, stop and tell the user they need to be on a feature branch.
- `git log --oneline main..HEAD` (or `master..HEAD`) — confirm there are commits to include. If none, stop.

### 2. Identify the correct remote

This is the most important safety check — past mistakes have come from pushing to or creating PRs against the wrong repository.

```bash
git remote -v
```

**GitHub fork detection:**
- If there are two remotes (typically `origin` and `upstream`), this is a fork. The PR target should be `origin` (the fork), NOT `upstream`.
- If there is only `origin`, use that.

**GitLab fork detection:**
```bash
glab repo view -F json --jq '.forked_from_project.path_with_namespace'
```
- If non-empty, the repo is a fork. The MR target is the parent project (the value returned).
- If empty/null, this is not a fork. Use `origin`.

**Verify the remote URL** — show the user which repository the PR/MR will target and confirm before proceeding.

### 2b. Resolve assignee, reviewers and template

Run once, where `<skill-dir>` is the directory containing this SKILL.md:

```bash
bash <skill-dir>/scripts/pr-context.sh [--base <branch>] [--target <parent path>]
```

Pass `--base` only when the user named a base branch, and `--target` only when step 2 found a GitLab fork. Exit 1 is a bad flag and exit 2 is not a repository or no `origin`: show stderr and stop. Exit 0 prints one JSON document; render it as one block:

```
Assignee:   alice
Reviewers:  bob (CODEOWNERS: Maint, src/), carol (CODEOWNERS: Maint, src/)
Template:   .gitlab/merge_request_templates/Default.md (quick actions: /label ~needs-review)
Unresolved: security@example.com (email owners cannot be requested as reviewers)
Errors:     codeowners: cannot read CODEOWNERS at origin/main
```

- Assignee is `me.login`; `me: null` means no assignee. Reviewer sources come from `reviewers[].sources[]` (`codeowners` rows carry `section` and `pattern`, `history` rows carry `count`). Template shows `template.path` and the kept `template.quick_actions`. Unresolved lists each `unresolved[]` token with its `reason`. Errors lists each `errors[]` row as `step: text`. Omit a line that has nothing to show.
- After the block, one line per `ineligible` row: `dropped: <login> — not a member of <project>`, and one per `unknown` row: `unchecked: <login> — <error text>`, where `<error text>` is the matching `errors[]` text, or `eligibility unknown` if none.
- Only `eligible` user rows and `team` rows go on the create command. `ineligible` and `unknown` rows never do.
- If an error's text contains `x509: OSStatus -26276`, the script ran sandboxed. Say so and re-run that one command with the harness's bypass. Do not guess at the cause.

Then apply the rule for `reviewers_source`:

- `codeowners`: proceed without asking. If any `sources[].expanded` exceeds 5, or the eligible set exceeds 5, print each expanded token with the logins it produced and ask one question with three answers: yes (request all), no (request none from that token), or an edited list.
- `history`: print `history.candidates` with their counts and ask the same three-way question once.
- `none`: proceed with no reviewers and say so.
- `blocked`: report "reviewers could not be resolved" with the errors. Never report it as "no reviewers".

### 3. Run project verification

Before pushing, detect the project type and run verification. Check for these markers in order:

| Marker | Type | Command |
|--------|------|---------|
| `terragrunt.hcl` | Terragrunt | `terragrunt validate` |
| `*.tf` files | Terraform | `terraform init -backend=false && terraform validate` |
| `build.gradle` / `build.gradle.kts` | Gradle | `./gradlew build` |
| `pom.xml` | Maven | `./mvnw verify` |
| `go.mod` | Go | `go build ./... && go test ./...` |
| `Cargo.toml` | Rust | `cargo build && cargo test` |
| `package.json` | Node | `npm test` |
| `pytest.ini` / `pyproject.toml` | Python | `pytest` |

If verification fails, stop and report the errors. Do not push broken code.

### 4. Push the branch

```bash
git push -u origin HEAD
```

If the push is rejected (e.g., needs force push), ask the user — do not force-push without explicit permission.

### 5. Create the PR/MR

**Body.** With `template.status` of `ok`, build the body from `template.body` under one contract:

- Every line of the template is kept, in order.
- Under each heading, add the content that heading asks for, drawn from the branch's commits and diff.
- HTML comments are instructions to the author: follow each, then remove it.
- Replace `<...>` placeholders with the value they name.
- Leave checkbox lists, tables, prefilled examples and any wording you do not understand exactly as they are.
- The quick actions remaining in `body` stay verbatim and in place.

Write the result to a temporary file and pass it with `--body-file` (GitHub) or `--description-file` (GitLab). Mention each `quick_actions_dropped` entry in the report as handled by the create flags instead. With `template.status` of `missing`, use the Summary / Test plan body below.

```markdown
## Summary
- <bullet points>

## Test plan
- <how to verify>
```

**GitHub:**
```bash
gh pr create --title "<type>: <description>" --body-file <body-file> \
  --base <repo.base> --assignee <me.login> --reviewer <login> --reviewer <org/team>
```

**GitLab:**
```bash
glab mr create \
  --title "<type>: <description>" \
  --description-file <body-file> \
  --assignee <me.login> \
  --reviewer <login>,<login> \
  --target-branch <repo.base>
```

`<repo.base>` is the branch step 2b diffed against, so the CODEOWNERS match and the PR/MR describe the same change. Repeat `--reviewer` once per reviewer on `gh`; comma-join the logins on `glab`. Omit `--assignee` when `me` is null and `--reviewer` when no reviewer is requested.

For GitLab forks: `--source-branch <current-branch>` is automatic when targeting the parent project via `glab repo view`.

Use a conventional commit-style title (e.g., `feat:`, `fix:`, `chore:`, `refactor:`):
- Keep the title under 70 characters
- Body with a `## Summary` section containing 1-3 bullet points
- A `## Test plan` section if the changes affect behavior

Important constraints:
- Do NOT add "Generated with Claude Code" or any AI attribution to the PR/MR body
- Do NOT add "Co-Authored-By" trailers to any commits
- Target the fork's repository, not upstream (if this is a fork)

### 6. Report

Output the PR/MR URL so the user can review it in their browser. Then read the assignee and reviewers back:

```bash
bash <skill-dir>/scripts/pr-context.sh --verify <number> --expect-assignee <me.login> --expect-reviewers <a,b,...> [--target <parent path>]
```

Pass `--expect-reviewers ""` when no reviewer was requested, and omit `--expect-assignee` when no assignee was set. Exit 0 is ok, 3 is something expected missing, 2 is the PR/MR could not be read (the document is still emitted, with `errors`). On exit 2, report that the read failed and nothing was checked, with the `errors` text; do not claim values are missing.

- Report any `missing` value first (`missing.assignee`, `missing.reviewers`): say what did not land and leave the fix to the user.
- Then report any `unexpected` value (`unexpected.assignees`, `unexpected.reviewers`) as information only; it never counts as a failure.
- A reviewer with `state: reviewed` counts as present.
- `glab mr update --reviewer` undrafts a draft MR. To fix reviewers on a draft MR use the API instead: `PUT projects/:id/merge_requests/:iid` with `reviewer_ids`, which leaves the draft state alone.

## Edge cases

- **No `gh`/`glab` CLI**: If the platform CLI is not installed, provide the URL to create the PR/MR manually in the browser.
- **Draft PR/MR**: If the user says "draft" or "wip", add `--draft` (GitHub) or `--draft` (GitLab) to the create command.
- **Specific base branch**: If the user names a target branch, pass it to step 2b as `--base <branch>`; `repo.base` then carries it to `--base` (GitHub) or `--target-branch` (GitLab). If `repo.base` is null, ask for the base branch rather than guessing.
- **`[bot]` reviewer on GitHub**: it cannot be requested; name it and leave it off the command.
- **GitHub team**: a `team` row is requested as `org/team`, and GitHub notifies the team.
- **GitHub reviewer it will not accept** (for example one without write access): the create succeeds, exits 0 and prints no error, and the reviewer is not requested; the create output does not show it. Rely on step 6's `--verify`, report the reviewer as `missing` (`missing.reviewers`, exit 3), do not claim the review was requested, and leave the fix to the user.
- **GitLab group that failed to expand**: it appears under `unresolved`. Name its members only if the user supplies them.
- **`template.status` is `choose`**: ask one question listing `template.alternatives`. If the user declines, use the Summary / Test plan body.
- **Multiple commits**: Use `git log --oneline main..HEAD` and `git diff main...HEAD` to understand the full scope when writing the description — not just the latest commit.
