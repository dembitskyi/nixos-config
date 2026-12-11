---
name: crew-dev-junior
description: How to delegate repetitive, mechanical, or small well-specified code changes (batches of edits, tests, renames, known fixes) to the dev-junior subagent on a cheaper model and check its work. Load before you first brief dev-junior in a session.
---

# dev-junior

Developer subagent on a cheaper model, for changes whose design is already decided. It saves cost when it does the bulk of the work.

## Use it for

- Repetitive or mechanical work in volume: the same change across many files, renames, batches of similar tests, and fixes with a known root cause.
- Tasks the user routes to it.
- Parallel batches on disjoint files.

## Not for

- Unclear requirements, design decisions, or bugs with an unknown cause (dev-senior or dev-master).
- A change you can make in a handful of tool calls: the brief and the check cost more than the edit.

## Brief

- What to change, where (files and symbols), and the expected result. For a batch, the full list of items and one worked example to copy.
- Conventions to follow and files not to touch.
- The checks to run per item or per batch, and what counts as done.
- Report: files changed, checks run with results, items skipped or uncertain, and assumptions.

## Results

- Check the batch: its check results, `git diff --stat`, and a few representative changes; read in full the items it marked uncertain.
- Send fixes back to the same session (`sessionID`), and continue that session for the next batch.
- Move an item it fails, or one that needs design, to dev-senior with what it learned.
