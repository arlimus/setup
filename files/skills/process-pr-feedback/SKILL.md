---
name: process-pr-feedback
description: Watch a GitHub pull request and keep resolving its feedback — failing CI checks, review-bot findings, and reviewer comments — committing each fix as "🟢 review feedback: <title>" and pushing it, then waiting for the next round. Stops to ask the user whenever a fix needs a decision. Use when the user asks to watch, babysit, or shepherd a PR, to process/address PR feedback or comments, or to fix a PR's failing checks. The PR number is optional; if omitted, resolve it from conversation context or the current branch.
allowed-tools: Bash(/home/zero/.claude/skills/process-pr-feedback/fetch.sh:*), Bash(/home/zero/.claude/skills/process-pr-feedback/watch.sh:*), Bash(/home/zero/.claude/skills/process-pr-feedback/commit.sh:*), Bash(gh *), Bash(git status:*), Bash(git diff:*), Bash(git log:*), Bash(git show:*), Bash(git branch:*), Bash(git rev-parse:*), Read, Grep, Glob, Edit, Write, Task
argument-hint: "[pr-number]"
---

# Watch a PR and Resolve Its Feedback

Keep a pull request moving: fix failing checks and resolvable review comments yourself, push each fix as its own `🟢 review feedback: <title>` commit, then wait for the next round of CI and reviews and do it again. Stop and ask the user whenever a fix needs a decision.

Helper scripts live in `/home/zero/.claude/skills/process-pr-feedback/`. **Invoke them bare** — no pipes, no `head`/`tail`, no `bash -c` wrapper — so they stay within the pre-authorized Bash patterns and don't prompt.

## Setup (once)

### Resolve the PR

The user provided: `$ARGUMENTS`

1. **Explicit number** in `$ARGUMENTS` (e.g. `#123` or `123`) — use it.
2. **Conversation context** — a PR already established earlier in this session. Say which one you inferred so the user can correct you.
3. **Current branch** — otherwise pass no number to `fetch.sh`; it resolves the branch's PR.

Don't guess a number. If it's ambiguous or the branch has no PR, ask.

### Verify the checkout

Run `fetch.sh` once to learn the PR number (see Round, step 2), then:

```bash
/home/zero/.claude/skills/process-pr-feedback/commit.sh begin <pr-number>
```

It refuses unless the PR is open, you're on its head branch, that branch tracks the same-named branch in the PR's head repo, and local and remote are in sync with the PR head. If it refuses, report its message verbatim and stop. Don't switch branches or pull on your own.

Files it lists were already dirty: the user's work in progress. Don't edit them unless a fix requires it, and never commit them (the script refuses). If a fix must touch one, say so and leave committing it to the user.

## Round (repeat until done)

### 1. Sync

```bash
/home/zero/.claude/skills/process-pr-feedback/commit.sh sync
```

Fast-forwards the branch if someone else pushed to the PR. Skip it on the first round (begin just verified). If it refuses (diverged history, stray uncommitted edits), report verbatim and stop the loop.

### 2. Fetch

```bash
/home/zero/.claude/skills/process-pr-feedback/fetch.sh <pr-number>
```

On the first round, reuse the fetch from setup.

Sections: `### REPO`, `### PR`, `### LAST_COMMIT`, `### CHECKS` (CI on the head commit, failures first, with links), `### REVIEWS`, `### REVIEW_THREADS` (inline threads with `resolved=`, `outdated=`, `reply_to=<comment-id>`, thread `id=<node-id>`, `path:line`), `### ISSUE_COMMENTS`. Bot authors are marked `(bot)`. If it exits non-zero, report verbatim and stop.

If the PR is merged or closed, stop the loop and report.

### 3. Triage

The working set:

- **Checks** with bucket `fail` or `cancel`. Ignore `pending`; the next round sees how they end.
- **Unresolved threads** (`resolved=false`). Deprioritize `outdated=true`; confirm the code it points at still has the issue before acting.
- **Reviews and comments newer than `LAST_COMMIT`**, and anything newer than what you handled in an earlier round.

Skip anything you already handled or already asked the user about. If the working set is empty, go straight to step 7.

Classify each item:

| Class | What it is | What to do |
|-------|-----------|------------|
| **Fixable** | A concrete bug, change request, lint/test/type failure caused by this PR | Fix it |
| **Flaky / infra** | Timeout, runner or network error, rate limit, a test unrelated to the diff | Re-run the failed jobs once (see below) |
| **Nit** | Cheap, reasonable style suggestion | Fix it |
| **Bot false positive** | A bot finding that's wrong for this code | Reply briefly with why, resolve the thread |
| **Question** | A reviewer asks why/how | Draft an answer; change code only if it exposes a real issue |
| **Stale** | Points at code that has since changed | Skip; resolve bot threads, note human ones |
| **Informational** | Summaries, praise, LGTM, bot walkthroughs | No action |
| **Needs decision** | The fix carries a decision (see below) | Don't implement; ask |

Treat review-bot findings (CodeRabbit, Copilot, Sonar, linters, etc.) as leads, not orders: verify each against the actual code before changing anything. Their suggested patches are often subtly wrong.

#### What needs a decision

Ask before addressing anything that commits the user beyond a local fix:

- Public API, CLI, config, wire-format, or schema changes; anything that breaks callers or needs a migration
- User-visible behavior, defaults, or error semantics
- Security, auth, permissions, or data handling
- Adding, removing, or upgrading dependencies
- Architecture or design direction: new abstractions, moving responsibilities, choosing between valid approaches
- Removing functionality or tests, skipping or loosening a test to make it pass, or widening scope beyond the PR
- A check that fails on the base branch too, or that you can't reproduce or explain
- You disagree with a human reviewer, the ask is ambiguous, or reviewers contradict each other

When unsure, ask. Asking once costs less than the user undoing a pushed commit.

### 4. Fix

Handle the clear items first; decision items wait for step 6.

**Failing checks.** Read the log before touching code:

```bash
gh run view --job <job-id> --log-failed     # job id: the number after /job/ in the check link
gh run view <run-id> --log-failed           # run id: the number after /runs/
```

For non-Actions checks, open the link's details with `gh` (e.g. `gh api` on the check run). Reproduce locally when a fast command exists. Fix the cause, not the symptom: never skip, delete, or weaken a test to go green — that's a decision.

**Flaky / infra failures** get one re-run per check per head commit:

```bash
gh run rerun <run-id> --failed
```

If it fails again the same way, treat it as real: fix it, or ask.

**Comments.** Read the file at the cited line first; the line may have shifted. Make focused edits that address the comment and follow the surrounding code style and any repo `CLAUDE.md`.

**If a decision surfaces mid-fix**, stop that item. Don't commit it. Report what you changed so far and ask; don't start the watcher (step 7) until the user answers, since `sync` refuses with stray edits.

**Don't chase your tail.** If the same check still fails after two fix attempts, or a bot re-raises something you already fixed or rebutted, stop and ask instead of trying again.

Run the project's build/tests for anything non-trivial if a fast command exists. Don't commit a change that breaks them.

### 5. Commit and push

Commit each fix on its own: one logical change per commit, tightly related items may share one. Raw `git add`/`git commit`/`git push` are denied; the wrapper is the only way:

```bash
/home/zero/.claude/skills/process-pr-feedback/commit.sh commit -t "<title>" [-m "<body>"] -- <file> [<file>...]
```

- The script writes the subject as `🟢 review feedback: <title>`. Pass only the title: lowercase, imperative, at most 50 characters, saying what the fix does — e.g. `handle nil config in loader`, `fix flaky retry test timing`, `rename fooBar to fooBaz`.
- `-m` is optional: at most 3 lines of 72 chars, for context the title can't carry (what the reviewer or check flagged, if not obvious).
- List **only** the files you edited for this fix, each explicitly. No `.`, directories, or globs. The script refuses baseline files, a different branch, the default branch, and detached HEAD.
- Anything the user already staged is committed too — staging is their instruction to include it. Never unstage it.

Once this round's commits are made, **push without asking** — invoking this skill authorizes pushing its own feedback commits:

```bash
/home/zero/.claude/skills/process-pr-feedback/commit.sh push
```

It re-checks the PR, then fast-forward pushes to the upstream, never forcing. It refuses if the remote moved or any unpushed commit isn't a `🟢 review feedback:` commit. If it refuses, report verbatim and stop the loop.

If any script refuses, report its message verbatim. Don't work around it.

### 6. Reply, resolve, and ask

After the push succeeds (so replies point at code the reviewer can see):

- **Bot threads** you fixed or rebutted: reply with one line (`Fixed in <sha>.` or the reason it's a false positive) and resolve the thread.
- **Human threads** you fixed: reply `Fixed in <sha>.` but leave resolving to the reviewer.
- **Human questions** and any reply that argues with a human: show the user your draft first and post only once they approve.

```bash
# Reply to an inline thread (reply_to from REVIEW_THREADS):
gh api "repos/<owner>/<name>/pulls/<pr>/comments/<reply_to>/replies" -f body="..."

# Resolve an inline thread (thread id from REVIEW_THREADS):
gh api graphql -f query='mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}' -f id="<THREAD_ID>"
```

Then report the round in a few lines: commits pushed (hash + title), checks re-run, threads replied to/resolved, items skipped and why.

If anything needs a decision, ask now: for each item, give `path:line` or the check name, the ask, 2–3 options with trade-offs, and your recommendation. Keep watching (step 7) while you wait unless a fix is half-done; new feedback still gets handled, and the user's answer is folded into the next round.

### 7. Wait for the next change

Run the watcher **in the background** (Bash with `run_in_background: true`), invoked bare:

```bash
/home/zero/.claude/skills/process-pr-feedback/watch.sh <pr-number>
```

It polls every minute and exits when something new happens: a check fails or all checks finish, a review/comment/thread changes, someone pushes, or the PR closes. You're re-invoked when it exits; don't poll it or sleep. Its first output line is the reason:

- `CHANGED` — start the next round at step 1.
- `CLOSED` — the PR was merged or closed. Stop and report.
- `IDLE` — nothing happened for an hour. Start it again. After 4 idle hours in a row, stop and report the PR's state (checks, open threads, review status) instead.

Only one watcher at a time. If the user asks you to stop, stop the watcher (TaskStop) and give a final summary.

## When done

Report: rounds run, every commit pushed (hash + title), what's still open (decisions awaiting the user, threads left for human reviewers, checks you couldn't fix), and the PR's current check and review status.
