# Ship a change

`main` accepts changes only through pull requests. The rules for a pull request are in
[CONTRIBUTING.md](../CONTRIBUTING.md#pull-requests).

## Before each push

1. Run `scripts/tests/local-ci.sh`. The macOS jobs in CI are slow, so find problems here.
2. Review the full branch once: `/code-review high <base>..HEAD` in Claude Code.
3. Correct each type of problem everywhere, not only where the review found it.
4. If you changed much, review a second time. Two reviews are the maximum. If the second one finds
   a problem in a correction from the first, make the design simpler. Do not add another
   correction.

Push once for each round.

## CodeRabbit

1. When CI is green, comment `@coderabbitai review` and nothing else. CodeRabbit does not start by
   itself while the repository has fewer than 10 stars.
2. Verify each finding before you act on it. If it is wrong, say why in its thread.
3. A few minutes after a push, list the review threads again.
4. Look at `Source mode` in the review. If it is `Auto` or `Trusted PR override`, tell the
   maintainer: the [settings that approvals need](../docs/security/CODERABBIT.md) are not in place.

CodeRabbit's approval never replaces the maintainer's review.

## Security findings

A review by an AI, such as `/security-review`, finds design problems that no scanner in CI finds.
Correct each one as a [new security
measure](../docs/maintain/develop.md#change-a-security-measure), so that it cannot come back.
