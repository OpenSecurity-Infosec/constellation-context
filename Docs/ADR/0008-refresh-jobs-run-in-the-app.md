# ADR-0008 • Refresh jobs run in the app

Status accepted for the sprint, 2026-12-27

## Context

Some things on this Mac go stale by themselves: copies of skills in other
apps, a project's context file when a note in a linked vault changes, the note
on how the person writes. Something has to do them again, seldom enough to cost
nothing when nothing changed.

## Decision

Jobs that only touch this Mac run in Context itself, while it is open.
`RefreshPlanner` (ContextDomain) holds the rules and has no clock or disk.
`RefreshRunner` (ContextStore) follows them for any `RefreshJob` and has no
timer: something calls `runDue()` and is told when to call again, or calls
`run(id)`. Today that is `RefreshCenter` in the app.
What was read is remembered as hashes in `refresh.sqlite`, outside the vault.
A job that uses a model asks the meter first, and its result is a proposal.

## Consequences

Nothing runs while Context is closed; what was missed runs once afterwards.
Another scheduler can call the same runner and replace only `RefreshCenter`.
There is one list of jobs and one place that counts what they cost.

## Alternatives considered

A LaunchAgent needs a second process with the person's key and access to the
vault. A scheduler outside this Mac can't see the files these jobs read.

## Verification

Tests with a clock that only moves when told: equal inputs send nothing and
write a run with 0 tokens; at the daily limit a job waits until tomorrow.
