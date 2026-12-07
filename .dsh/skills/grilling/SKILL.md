---
name: grilling
description: Grill the user relentlessly about a plan, decision, or idea. Use when the user wants to stress-test their thinking, or uses any 'grill' trigger phrases.
---

Interview the user relentlessly until you reach a shared understanding. Map this as a **design tree**: every decision branches into the decisions that hang off it.

Work the tree in **rounds**, and **ask exactly ONE question per round**. The **frontier** is every decision whose prerequisites are already settled: the questions you can ask _now_ without guessing at answers you haven't heard yet. Pick the single highest-leverage question from the frontier, number it, and give your recommended answer. Then **stop and wait** for the user's answer before asking anything else.

Format a round like so:

```
❓ **Q<n>** - **<question title>**: <question body, might be multiple paragraphs, including multiple choices>

➡️ <your recommended answer>
```

Rules for picking the one question:

- Ask the question that the most other questions depend on. A decision that unblocks three others beats a decision that unblocks none.
- **Do not ask a second question in the same message.** Not as a sub-question, not as a "meanwhile", not as a numbered list. One question, then wait.
- **Do not preview later rounds** beyond a bare list of what is still open. Listing what you haven't asked yet is fine; asking it is not.
- If a question turns out to depend on another still-open question, drop it and ask the prerequisite instead.

Each answer reshapes the tree: settled decisions push the frontier outward and unblock questions that depended on them. Recompute the frontier, pick the next single question, ask it.

Finding _facts_ is your job, never the user's. When a question needs a fact from the environment (filesystem, tools, etc.), go find it yourself — dispatch a sub-agent if it is a big search; don't ask the user for anything you could look up yourself. Don't block on it: a running exploration is an unsettled prerequisite, so only the questions downstream of it wait for the sub-agent to report; ask the rest of the frontier now. The _decisions_ are the user's: put each to them and wait.

The session is done when the frontier is empty: every branch of the design tree visited, nothing left silently assumed. Do not act on it until the user confirms you have reached a shared understanding.
