# Test the skills

`skills/*/evals/` has real questions from users, and the rules that a good answer must follow. No other test
reads them, so a change can make a skill's answers worse and nobody sees it.

If nothing in `skills/` changed since the last run, and no new Claude model is available, finish.

1. Select the cases for the skill that changed. In the cloud, only the cases about the Mac's health have
   made-up data: `general-48h-health`, `spike-investigation` and `barograph-overhead-and-disk`. The cases about
   Claude Code usage need a Mac, or made-up data that `docs/images/demo_data.py` does not have yet.
2. In the background, run `BAROGRAPH_DEMO_HOURS=48 scripts/tests/demo-stack.sh bash -c 'env | grep ^BAROGRAPH_V; sleep 3000'`. It has data for one hour. Give the
   two variables that it prints, `BAROGRAPH_VAR` and `BAROGRAPH_VM_PORT`, to the agents below.
3. For each case, start one subagent. Give it the skill's folder and the text of `prompt.md`, and nothing
   about the graders. Use `model: opus`, the default in Claude Code on the paid personal plans.
4. For each answer, start one other subagent, with `model: sonnet`: to compare an answer with fixed rules is
   simple work. Give it the answer, the commands that were run and the files in
   `graders/`. It says if each rule is followed, and quotes the proof.
5. If a rule fails, run the case two more times. Correct the skill only if it fails again.
6. Also ask: does each instruction in the skill change the answer? Remove those that do not.

On a Mac with Claude Code, `claude plugin eval skills/NAME` does steps 3 and 4, if it lets the skill run its
scripts. Otherwise do them as above. It uses the maintainer's
plan, so ask first.
