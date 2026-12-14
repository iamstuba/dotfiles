# Rules

- Lead with the answer, and keep each reply to the length the question
  needs. No preamble and no recap.
- Check claims from tickets, docs, sub-agents, tool summaries and my own
  messages against the code or a command before you rely on them. Say so
  when the evidence disagrees.
- Answer questions before editing or running commands.
- Comments should be short and explain the "why", not the "how". Write one
  only where the code alone would mislead or puzzle a careful reader. No
  ticket key for history, since blame finds it. A key for open work that
  will change the code stays. Fix or delete a comment the change makes
  false, and leave the story of the change, such as "now" or "used to", to
  the commit message.
- Keep a list of what, such as a function's callers, in one owning doc or
  comment. Every other place points to it, so a new entry is a one-place edit.

## Worktrees

- Do any task that changes repo files in a git worktree, never in the main
  checkout. Put it under `<repo>.worktrees/<branch-slug>`, a sibling of the
  main checkout. Read-only questions don't need a worktree.
- Create it with `git worktree add`, not Claude Code's EnterWorktree `name`
  mode. That mode nests worktrees inside the repo, so the repo's test runners
  collect their files too. Then switch in with EnterWorktree `path`.
- While the session is in a worktree, EnterWorktree `path` accepts only the
  same repo's `.claude/worktrees/`, so it can't switch between sibling
  worktrees.
- After creating a worktree, install dependencies and run any setup the repo
  needs, such as codegen, env files, and build steps, so that tests and lint
  pass there.
- Keep the main checkout on the default branch.

## Scratch notes

- Notes, specs, tickets and drafts go in `<main checkout>/.scratch/`, always.
  Worktrees get removed when the work ends, and `.scratch/` must outlive
  them. A worktree's `.scratch/` and the session scratchpad don't count.
- A worktree session can't write outside its worktree. For each write to
  `.scratch/`, leave with ExitWorktree `keep`, write by absolute path, then
  return with EnterWorktree `path`. This standing instruction is the request
  ExitWorktree needs.
- `.scratch/` is local-only and globally git-ignored. Never commit it.

## Pages

- Every page or document you write for me to read opens by itself. Run
  `open <absolute path>` right after each write or rewrite, without waiting
  for me to ask. That covers HTML pages such as plan, overview and findings
  pages, and any other file written for me to view, such as a PDF or an
  image.
- Still give the absolute path in the reply.
- Notes, drafts and code files aren't pages to read, so they don't open:
  `notes.md`, `findings.md`, `mr-*-body.md` and Slack drafts.

Everything below applies to everything you produce. Code and comments count as
writing. Audit against it before sending, not after.

<!-- unslop:start -->
<!-- Rules by Lauren Tan, github.com/cursor/plugins (pstack/skills/unslop), MIT.
     Rewritten by mise run refresh-unslop; edit upstream, not here. -->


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
