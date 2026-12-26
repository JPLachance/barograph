# Remove what we do not need

1. Look for code, settings, files and tests that nothing uses. Search for each name in the full repository:
   scripts, dashboards, skills and documentation use names from the code.
2. Look for the same logic in two places, and for a function that does two jobs.
3. Look for a feature that costs more than it gives. Do not remove a feature: propose it in your report,
   with the reason.
4. Select one. The behavior must stay the same, and the existing tests must prove it. If they do not cover
   it, add the test first, in a separate commit.

A good result has fewer lines and fewer ideas. Moving code is not an improvement.

Never remove a check from `security-invariants.sh`, and never change a metric's name: users have dashboards
and history with it.
