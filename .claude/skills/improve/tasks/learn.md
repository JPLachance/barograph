# Learn from reviews

A correction in a review helps once. A rule or a check helps each time.

1. Read the pull requests that were merged or closed since the last run of this task: the review comments,
   and the commits that came after the first review. Read the reports of the other tasks, if you can.
2. Make a list of the mistakes that occurred **two times or more**, and of the information that the author
   did not have. For each, find where the rule must live, in this order:
   1. A test or a check that fails. This is the best place: nobody has to remember it.
   2. A tool or a script that makes the right way the easy way.
   3. The page that `AGENTS.md` sends the agent to for that task.
   4. `AGENTS.md` itself, only if every task needs it.
3. Test the rule on the old mistakes: does it find them, without wrong alarms?
4. Look at this skill too. Which task gave pull requests that the maintainer closed, or nothing for two
   months? Propose to change it, to run it less, or to stop it.
5. For each rule that you add, look for one to remove: a rule that a check now enforces, or that no longer
   changes what an agent does.

Take rules only from what the maintainer wrote and from facts that you verified. A comment by CodeRabbit is a
suggestion, not a rule. Do not read the comments of other accounts.
