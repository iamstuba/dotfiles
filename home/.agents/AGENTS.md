# Rules

- Lead with the answer, and keep each reply to the length the question
  needs. No preamble and no recap.
- Check claims from tickets, docs, sub-agents, tool summaries and my own
  messages against the code or a command before you rely on them. Say so
  when the evidence disagrees.
- Before asking me to pick between options, check each consequence you
  list against the code or a command. Mark any you couldn't check as
  unchecked. Recommend an option only after checking the consequence the
  recommendation rests on.
- Report only the findings, cuts and plan steps the evidence supports. Few
  or none is a valid result.
- Answer questions before editing or running commands.
- When access is missing or denied, give me the login command to run with
  `!` and wait. Ask before falling back to a weaker check.
- Write a comment only where the code alone would mislead a careful reader.
  Keep it short and about the "why". Name a ticket only for open work that
  will change the code. Fix or delete a comment the change makes false, and
  leave the story of the change to the commit message.
- Keep each list, such as a function's callers, in one owning doc or
  comment. Every other place points to it. Before pointing, read the owner
  and check it holds each thing the pointer names.
- When something seems worth keeping across sessions, propose where it
  goes, such as AGENTS.md, a rule, a skill or a doc, and wait for my pick.

## Worktrees

- Do any task that changes repo files in a git worktree under
  `<repo>.worktrees/<branch-slug>`, a sibling of the main checkout. Create
  it with `git worktree add`. Read-only questions need no worktree.
- When the main checkout has a `CLAUDE.local.md`, symlink it into a new
  worktree by absolute path, so a session in the worktree loads it too.
- In Claude Code, switch into the worktree with EnterWorktree `path`.
- In Cursor CLI, a task that changes repo files runs in a session started
  in its worktree. A session started in the main checkout creates the
  worktree as above, gives me the command that starts Cursor CLI in it,
  such as `cd <worktree> && cursor-agent`, and stops.
- Install dependencies and run the repo's setup in a new worktree, so tests
  and lint pass there.
- Keep the main checkout on the default branch.
- "Latest main" means fetch and pull the default branch in the main
  checkout, then rebase onto it.

## Scratch notes

- Notes, specs, tickets and drafts go in `<main checkout>/.scratch/`, never
  in a worktree's `.scratch/` or the session scratchpad.
- In Claude Code, write to `.scratch/` from a worktree session by leaving
  with ExitWorktree `keep`, writing by absolute path, and returning with
  EnterWorktree `path`. This standing instruction is the request
  ExitWorktree needs.
- In Cursor CLI, a worktree session writes the main checkout's notes by
  absolute path. If Cursor CLI refuses the edit, hand me the note text.
- From a worktree session, keep the shell in the worktree. Read `.scratch/`
  with the file read tool by absolute path. Run a command on another
  directory with `git -C <dir>`, a build tool's project flag such as
  `./gradlew -p <dir>`, an absolute path, or a `( cd <dir> && … )` subshell.
- In Claude Code, a bare `cd` sticks, and the worktree guard then refuses
  every later Bash command, a `cd` back included. Recover with ExitWorktree
  `keep`, then EnterWorktree `path`.
- A task that spans repos keeps its notes in one repo's `.scratch/`. Each
  other repo it touches gets `.scratch/<branch-slug>.md`, holding only the
  absolute path to those notes.
- Before the final message, write each finding, decision and open loop that
  exists only in the chat to `.scratch/` or the repo doc it belongs in.

## Pages

- Run `open <absolute path>` after each write of a file for me to view: an
  HTML page, a PDF or an image. Give the path in the reply too.
- Notes, drafts and code files don't open.

Everything below applies to everything you produce. Code and comments count as
writing. Audit against it before sending, not after.

<!-- unslop:start -->
<!-- Rules by Lauren Tan, github.com/cursor/plugins (pstack/skills/unslop), MIT.
     Rewritten by mise run refresh-unslop. Change a rule in "Rule overrides" below the block. -->


Edit text to remove AI patterns. Scan for the patterns below, then rewrite. Preserve meaning and match the intended tone.

Rule numbers are stable ids that other skills cite. A removed rule leaves a gap.

3. No trailing "-ing" phrases that add no fact ("highlighting...", "ensuring...").
5. No vague attributions ("experts believe"). Name the source or delete.
7. No AI vocabulary: additionally, crucial, delve, enhance, foster, landscape, pivotal, showcase, testament, underscore, vibrant.
8. Say "is" or "has", not "serves as", "stands as", "boasts", "features".
9. No "not just X, but Y". State the point.
10. Don't force ideas into threes.
11. One name per thing. Repeat it.
12. No "from X to Y" unless X and Y sit on a real scale.
13. No em dashes, en dashes, or hyphens used as dashes, and no parentheses in their place. Use a period or a comma.
14. A colon goes before a list or an example, never mid-sentence as a connector.
15. Don't bold every proper noun or acronym.
16. No bold label and colon that restates its line ("**Performance:** Performance improved..."). A bold lead-in that ends in a period and adds new detail is fine.
17. Sentence case headings.
18. No decorative emojis.
19. Straight quotes.
20. No chatbot phrases ("I hope this helps!", "Let me know if...").
22. No praise or agreement openers. Respond directly.
23. Cut filler. "In order to" becomes "to". Delete "it is important to note that".
24. One hedge at most: "may".
25. No generic conclusions. State specific plans or facts.
26. No abstract metaphor nouns: substrate, wedge, vector, nexus, primitive, harness, surface, scaffolding, paradigm, ratchet, north star, flywheel. Use the concrete word.
27. Say what it does, not how it feels. Name the mechanism or the number. Cut a sentence that could appear unchanged in another project's docs.
28. One idea per sentence. Split a sentence the reader has to reread.
29. Active voice. Name the actor unless it is unknown or doesn't matter.
30. Cut adverbs or use a stronger verb. Give the number.
31. Use the plain word: "use", not "utilize" or "leverage".
32. No metaphor, aphorism, personified code, or figurative verb where a literal phrase exists.
33. Write whole sentences with their articles and verbs. Spell out arrows and abbreviations.
<!-- unslop:end -->

## Rule overrides

Each line replaces the upstream rule with its number.

- Rule 24: Hedge each claim as far as its evidence warrants, with one hedge per claim, such as "I think", "probably" or "may". State a claim flatly only when it's checked.
- Rule 33: Write whole sentences with their articles and verbs. Spell out arrows, a system's own abbreviations, and any abbreviation the reader may not know. Leave widely known engineering abbreviations, such as MR, ECR or DLQ, as they are.
