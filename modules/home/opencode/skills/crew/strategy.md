---
name: crew
description: Default strategy for working with the crew of subagents, covering when to delegate, which member takes which step, cheap batch work, the build-review-escalate flow, briefing, background runs, and checking results. Load before your first delegation in a session.
---

# Working with the crew

The crew is the set of subagents listed in the `subagent` tool, each with the model it runs on; the list also names your own model. The user turns members on and off for the session with /crew: use only the listed members, and do a missing member's step yourself. Each member has a `crew-<member>` skill with its briefing guide; load it before you first brief that member (several in one turn when you plan to use several).

## Roles

| Step | Member |
| --- | --- |
| Find files, symbols, and how code fits together across a repository | explore |
| Research documentation, the web, or configuration | general |
| Options, trade-offs, and risks before committing to an approach | critic |
| Repetitive or mechanical code changes whose design is decided | dev-junior |
| Self-contained changes that need design judgment or debugging | dev-senior |
| Very tough problems that resisted a serious attempt | dev-master |
| Independent review of a finished, non-trivial change | reviewer |
| Pull requests | pr |
| Images and screenshots | vision |

Hosts can add specialists to the crew; route their domain to them and load their `crew-<member>` skill when one is listed.

## When to delegate

Delegation costs time and tokens: you write a brief, wait, and check the result, and the member starts without this conversation. Delegate when that pays:

- The user names a member for a task: use that member.
- Repetitive or mechanical work in volume, such as the same edit across many files or a batch of similar tests: dev-junior, whose cheaper model does the bulk of the work.
- Self-contained work you can describe fully in a brief, especially long or noisy work whose output would crowd your context: dev-senior, or dev-junior when the design is settled.
- Wide searches or outside research: explore or general, several in parallel for independent questions.
- A second opinion where a mistake would be costly: critic before the decision, reviewer after the change.

Do the work yourself when you can finish it in a handful of tool calls, or when it depends on details of this conversation that a brief would lose. Do not delegate re-checks of what your own checks already cover.

## Default flow

1. **Understand.** Read the key files yourself. Send wide or parallel code searches to explore and outside research to general.
1. **Decide.** When there are several viable approaches, or the change is costly to reverse, ask critic for options. Decide yourself when the choice is within the user's request; bring real trade-offs to the user.
1. **Build.** Make the change yourself, or delegate it as above. Split large work into tasks on disjoint files, and run them in parallel only when they are independent.
1. **Review.** After a non-trivial change (several files, tricky logic, security or data handling, public interfaces), ask reviewer before you report completion. Fix blockers and majors, then re-review only what changed.
1. **Escalate.** When an attempt fails twice, or the problem is an elusive bug or deep design, bring in what the failing attempts lacked: dev-master with all the evidence when its model is stronger than yours, critic for a view from another model, or a member with a clean context when the attempts so far may rest on a wrong idea.
1. **Verify and report.** Run the checks that fit the size of the change yourself and compare the result against every requirement before reporting.

Skip steps that add nothing: a one-line fix needs neither critic nor reviewer.

## Cheap batches with dev-junior

- Send one brief per batch, not one per item: list the files or cases, show one worked example to copy, and name the check that proves each item.
- Continue the same dev-junior session (`sessionID`) for the next batch, so it keeps what it learned.
- Check a batch through the checks it ran, `git diff --stat`, and a few representative changes; read in full only the items it marked uncertain or that needed judgment.
- Move an item it fails, or one that turns out to need design, to dev-senior with what it learned; keep the rest of the batch with dev-junior.

## Running members

- Members always run in the background: continue only with independent work; you are notified when one finishes. Do not poll or duplicate its work.
- When nothing independent is left, end your turn with one line per running member saying what it is doing; its result wakes you.
- Launch independent members together in one turn. Members share your working tree: never let two members edit the same files at the same time, and do not edit those files yourself while they run.
- Continue a member's work (follow-ups, fixes after review) by passing its `sessionID` instead of starting a new session.
- Members cannot ask the user or launch subagents: they make reasonable assumptions and report them. Answer what you can in the brief.
- Use each member's configured model; pass `model` only when the user asks for one.

## Briefing

Members do not see this conversation, so every brief is self-contained:

- **Goal:** what and why, in one or two sentences.
- **Where:** repository path, files, or the diff, and what is off limits.
- **Known facts:** findings, decisions, and failed attempts, so the member does not redo them.
- **Constraints:** repository conventions and forbidden actions (commits, pushes, deploys). The scope's rules are added to every new member's brief for you; its goal is not, so state the part of it the task serves.
- **Done:** the acceptance criteria and the checks to run.
- **Report:** the format you want back.

## Results

- Treat reports as claims: check the facts and diffs your next step depends on.
- You own the outcome: check delegated changes, run the verification, and tell the user what is done, verified, and still open.
