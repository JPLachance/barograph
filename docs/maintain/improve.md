# How barograph improves

barograph looks for its own problems. Scheduled tasks in Claude Code, on Anthropic's servers, each
look at one subject, and propose at most one change. The maintainer reviews and merges each change.

```text
measure ──▶ select one problem ──▶ fix and prove it ──▶ ask, then test on a Mac ──▶ the maintainer reviews
   ▲                                                                                           │
   └─────────────────── reviews become new checks, so a mistake occurs once ◀──────────────────┘
```

## The tasks

Each task has a page that says what to do. To change a task, change its page in a pull request: the next
run uses it.

| Task | How often | What it does |
|---|---|---|
| [build](../../.claude/skills/improve/tasks/build.md) | When the maintainer labels an order | Builds what the order asks |
| [targets](../../.claude/skills/improve/tasks/targets.md) | When the maintainer starts it | Keeps CI fast and barograph light |
| [bugs](../../.claude/skills/improve/tasks/bugs.md) | Each week | Attacks one part with damaged input |
| [docs](../../.claude/skills/improve/tasks/docs.md) | Each week | Finds sentences that are no longer true |
| [simplify](../../.claude/skills/improve/tasks/simplify.md) | Two times each month | Removes code that nothing uses |
| [learn](../../.claude/skills/improve/tasks/learn.md) | When the maintainer starts it | Changes repeated review comments into checks |
| [security](../../.claude/skills/improve/tasks/security.md) | Each month | Attacks one part of the threat model |
| [skills](../../.claude/skills/improve/tasks/skills.md) | Each month | Asks the skills real questions, and grades the answers |
| [next](../../.claude/skills/improve/tasks/next.md) | Each month | Proposes one bigger idea, and changes nothing |

[The rules for all tasks](../../.claude/skills/improve/SKILL.md) limit what they can do. They never use the maintainer's
Mac, and they never open a pull request. While [the gate](#how-a-change-becomes-a-pull-request) is off, a conversation that
the maintainer starts reads the change, tests it on the Mac after a yes, and opens it. If two of their changes wait for the maintainer, the tasks
start nothing new. A change to a file that judges changes does not count, because only such a conversation can publish it.

No scheduled task has access to this repository on GitHub: each clones it like anybody. *targets* and *learn* need
that access to read the checks and the reviews, so they have no schedule.

You can also run one by hand. In Claude Code, write: *Use the improve skill to do the bugs task.*

## Order a change

An order is an issue in the private repository `barograph-upkeep`. Strangers cannot write there.

1. Write the issue in three parts: *Result*, *Do not change* and *Proof*. [What each part contains](../../.claude/skills/improve/tasks/build.md).
2. Add the label `build`. The label starts the scheduled *build* task, which takes one order at a time. Without that
   schedule, start the task by hand, as above.
3. If it has a question, it writes a comment on the issue. Answer there, then add the label again.
4. Review the pull request when the gate asks you. After the merge, close the issue.

The other tasks, except *next* and *security*, write an order too, when they find a second problem. It has no label, so nothing starts: add `build` if
you want it, or close the issue. The prompt of each scheduled task must allow this one issue.

A small order costs less and is easier to review. Split an order that needs more than 400 lines.

## How a change becomes a pull request

A task never opens a pull request. *The gate* does: a program without AI, in `scripts/factory/`. GitHub starts
[factory.yml](../../.github/workflows/factory.yml) from `main` after each merge, and each run starts the next one after 30
minutes. It works only while the repository variable `FACTORY` is `on`.

The environment `factory-later` makes a run wait. If a run stops the chain, a merge or the workflow's schedule starts it again.
GitHub drops most scheduled runs, so that can take hours. After 60 days without activity in the repository, GitHub turns the
workflow off. To start the gate now, open [Factory](https://github.com/JPLachance/barograph/actions/workflows/factory.yml)
and press *Run workflow*.

1. A task saves its change as a Git bundle, `improve/NAME.bundle`, in the private repository `barograph-upkeep`, the
   mailbox.
2. The gate reads the bundle as data. It never runs it.
3. The gate moves the change onto the newest `main`. A change that conflicts with it waits for the task's next version.
4. The gate opens a draft pull request, as a robot that cannot merge.
5. CI tests the draft. For a fix of Python code from *bugs*, it also puts the old code back: the new test must then fail.
   For *bugs* and *build*, it also makes each operator in the changed Python lines wrong, one at a time: a test must notice.
   If GitHub had no free Mac, the gate starts that job again, five times at most.
6. If a check fails, CodeRabbit has comments or the change conflicts with `main`, the gate sends it back: see below.
7. When each check is green, also the Swift scan if the change needs it, and CodeRabbit has no open comment, the gate ends the
   draft and asks the maintainer for a review. This is the only time that it calls the maintainer. If CodeRabbit did not review
   the change after two hours, the pull request says so: green checks are not a review.

### How the factory corrects its own pull request

```text
a problem ──▶ the gate writes an order ──▶ the build task adds a commit ──▶ the gate checks it ──▶ CI tests it again
```

The order is an issue in `barograph-upkeep` with the label `build`, which starts the task. It contains the last lines of the
failed check, and the place and title of each open comment of CodeRabbit. If a stranger wrote on the pull request, it
contains no titles, because CodeRabbit can repeat their words.

The correction is a commit on top of the branch, and the gate checks the complete change again. It only adds: a branch that
a person changed is theirs. The gate asks once for each problem of a commit, for one pull request at a time, and adds
two corrections at most. If a check still fails, it writes the reason and closes the pull request without a call. To see these, [filter the closed
ones](https://github.com/JPLachance/barograph/pulls?q=is%3Apr+is%3Aunmerged+is%3Aclosed+author%3Aapp%2Fbarograph-factory). If you open
one again, it stays open. If only comments of CodeRabbit stay open, the gate says so and asks you for the review.

The gate refuses a change that:

- has more than 400 lines or 30 files
- adds a line of more than 600 characters, or more than 40,000 characters
- does not start from a commit of `main`
- has a hidden file, a link, a binary file or a file that becomes a program
- changes a file that judges changes or instructs an AI, such as CI, the security tests, a `SKILL.md` or the gate. The list
  is `JUDGES` in `scripts/factory/proposal.py`.

A refused change waits in the mailbox for a conversation, as in section 4 of the skill. The *security* task never uses the
gate, because a public fix also shows the problem.

At most four of these pull requests are open, one for each task. A
newer proposal of that task waits until the pull request is merged or closed. To see what the gate did, read its last run on
the *Actions* page.
To count what it delivered in each month, run `python3 -I scripts/tests/factory-results.py`.

### Set up the gate

Do these steps in this order. The switch is last, because GitHub creates a missing environment without any protection.

1. Create the mailbox: a private repository, `barograph-upkeep`. In the text of each scheduled task, say that *the project's
   files* in the skill are this repository, and that the task commits its files there, in `improve/`, and pushes them. Do not do
   this for the *security* task: give it a private repository of its own. Otherwise another task could copy a weakness
   into a public change before its fix.
2. In [Rules](https://github.com/JPLachance/barograph/settings/rules), import
   [all-tags.json](../../.github/rulesets/all-tags.json) and [other-branches.json](../../.github/rulesets/other-branches.json).
   They keep the robot away from tags and from other branches. Dependabot and CodeRabbit can pass over the second one.
3. Create a private GitHub App with three repository permissions: *Contents*, *Issues* and *Pull requests*, each *Read and write*.
   The gate uses *Issues* only in the mailbox. Turn off
   its webhook. Install it only on this repository and on the mailbox.
4. In [Environments](https://github.com/JPLachance/barograph/settings/environments), create `factory`. Under *Deployment
   branches and tags*, allow only the branch `main`.
   Create `factory-later` too, with the same limit and a *Wait timer* of 30 minutes. It holds no secret.
5. In the environment `factory`, add the App's private key as the secret `FACTORY_APP_KEY`. Then delete the file.
6. In [Variables](https://github.com/JPLachance/barograph/settings/variables/actions), add `FACTORY_APP_ID`, the App's client ID.
7. Try the real robot, because the tests use a false GitHub. GitHub must refuse its merge, its push to `main`, its tag and its
   branch outside `factory/`. It must accept and sign the robot's commit, and send you its request for a review.
   GitHub never gives a secret back, so make a second key for this. Delete it on GitHub after.
8. Add the variable `FACTORY` with the value `on`.

To stop the gate, delete the variable `FACTORY`. To stop the robot, suspend the App.

## The targets

`scripts/tests/scorecard.py` contains the targets, and fails if barograph misses one.

```bash
python3 -I scripts/tests/scorecard.py          # CI. It needs GitHub's command, gh.
python3 -I scripts/tests/scorecard.py --mac    # what barograph costs on this Mac, over seven days
```

The targets for the Mac follow [what we tell users](../explain/costs.md). If you change one, change the other.

## Pause or change the schedule

The schedule is in the maintainer's Claude account, not in this repository. Open
[claude.ai/code/routines](https://claude.ai/code/routines) to pause a task, run it now, or read its last runs.
A schedule contains only the name of its task and where to report.
