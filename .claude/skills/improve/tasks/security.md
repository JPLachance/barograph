# Look for security problems

1. Look for new versions and published vulnerabilities of VictoriaMetrics, Grafana and Telegraf, since the
   versions in the [threat model](../../../../docs/security/THREAT-MODEL.md). A new major version means a new
   review of that part.
2. Select one section of the threat model: the one whose code changed most since its last review. For each
   row, read the code and try to break the measure. Then look for a threat that has no row.
3. Look at what this loop itself can do: its scheduled tasks, its skills and `.github/workflows/`. Text from
   others must not be able to change what they do.
4. Take one **follow-up** from the threat model, if you found nothing worse.

**A problem that attackers could use now:** open no pull request, no issue and no public branch. Tell the
maintainer only, with the steps to reproduce it and the fix that you propose. They decide how to publish it.

Other improvements follow [Change a security
measure](../../../../docs/maintain/develop.md#change-a-security-measure).
