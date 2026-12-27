# Propose the next big thing

The other tasks repair. This one asks what would make barograph much better for its users. It changes no code.

1. Read [Product](../../../../docs/maintain/product.md), the maintainer's open issues
   (`python3 -I scripts/tests/owner_text.py issues`) and the last month of the [changelog](../../../../CHANGELOG.md).
2. Look outside: what do people ask for in similar tools, and what do they complain about? What can macOS,
   Claude or our components do now that they could not do three months ago?
3. Look back: what did we stop, or call too difficult? A newer model may do it now.
4. Write five ideas, in one line each. Select the one that helps the most users with the least to maintain.
   Try to kill it: who does not need it, what does it cost each day, and what do users have today?
5. If it survives, try the riskiest part for real, in a small throwaway test.

Report one idea: the problem, who has it and how you know, the smallest version that proves it, the result of
your test, and what barograph must not become because of it. Ask the maintainer: build it, keep it as an issue,
or drop it? Open an issue only after a yes.
