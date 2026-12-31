# Build an order

An order is an issue in the private repository `barograph-upkeep`. The maintainer writes it, and starts you with the
label `build`. It has three parts:

- **Result:** what a user or the maintainer has at the end.
- **Do not change:** what must stay the same.
- **Proof:** for each part of the result, a test, a command and its output, or a picture.

Use few tokens. Do not search for a problem: the order names it. Read only the files that it needs.

1. In `barograph-upkeep`, take the oldest open issue with the label `build`, and read it with its comments. Use GitHub's
   own tools, not `owner_text.py`: strangers cannot write there. If there is none, finish.
   A comment that starts with `Factory:` is from an earlier run, never the maintainer's answer.
2. Stop now if one of these is true:
   - your last change still waits for the maintainer
   - a part of the order has no proof, or you can read the order in two ways
   - it needs more than 400 lines, or a file that the gate refuses (`JUDGES` in `scripts/factory/proposal.py`)
   - it describes a security weakness, because a public fix shows it
3. Write the proof first, and see it fail. Then make the smallest change that makes it pass.
4. Run only the tests of what you changed, and `proof.py` (step 3 of the skill), not `local-ci.sh`: CI runs all of them.
5. If the proof still fails after two corrections, stop.
6. Save the bundle. In the commit message, write what changed and the output of the proof. The message becomes public,
   so do not copy private text from the order.

At the end, also when you stop, remove the label `build`. Then write one comment on the order: `Factory: ready`, or
`Factory:` with the reason and one question. To start again, the maintainer answers and adds the label again.
