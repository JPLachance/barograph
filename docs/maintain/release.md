# Release

Only an administrator of the repository can publish a version, because only administrators can
push `v*` tags.

## Set up the approval

Do this once, before the next release. Without it, GitHub publishes each tag without asking. With it, GitHub
waits for a person before it publishes, so a pushed tag alone publishes nothing. Two limits remain: a stolen token that
can also approve a deployment, and a tag on a commit that is older than this approval, whose workflow does not ask.

1. Open [Settings > Environments](https://github.com/JPLachance/barograph/settings/environments), and create
   the environment `release`.
2. Select **Required reviewers**, and add yourself. Leave **Prevent self-review** off, because you also push
   the tag.
3. Clear **Allow administrators to bypass configured protection rules**.
4. Under **Deployment branches and tags**, choose **Selected branches and tags**, and add the tag rule
   `v*.*.*`.

## 1. Prepare the version

1. Update your `main`, and run `scripts/tests/local-ci.sh` on a Mac.
2. Create a branch.
3. Change `let version` in both files: `exporter/Sources/barograph-exporter/main.swift` and
   `exporter/Sources/barograph-usage/main.swift`.
4. In [CHANGELOG.md](../../CHANGELOG.md), rename `[Unreleased]` to `[X.Y.Z] - YYYY-MM-DD`. Add a
   new, empty `[Unreleased]` above it. Update the links at the end of the file.
5. Update the license audit:
   1. Run `brew upgrade victoriametrics telegraf grafana`, because the audit reads the versions on
      your Mac.
   2. If a version changed, run `scripts/sbom.sh`. It needs `brew install syft`.
   3. Examine each new license that it reports. Then update the text and the versions in
      [LICENSE-AUDIT.md](../../sbom/LICENSE-AUDIT.md) by hand.
6. Open a pull request with the title `Release X.Y.Z`, and merge it.

Until 1.0.0, a minor version can change metric names, settings or options. List each such change
under **Changed**.

## 2. Publish it

Create a signed tag on the merged commit, then push it:

```bash
git switch main && git pull
git tag -s vX.Y.Z -m "barograph X.Y.Z"
git push origin vX.Y.Z
```

**You cannot take this back.** GitHub's rules block changes to a `v*` tag. The tag also shows
your Git email address to everyone, so use [your GitHub noreply
address](https://docs.github.com/en/account-and-profile/reference/email-addresses-reference#your-noreply-email-address).

The tag starts `.github/workflows/release.yml`. It makes sure that the commit is on `main`, runs
the tests, builds `barograph-exporter`, signs a proof of where it was built, and publishes the
release.

## 3. Finish it

1. Open the workflow's run, and approve it (**Review deployments**). Make sure that it passed.
2. [Verify the file](../../SECURITY.md#verifying-a-release) as a user would.
3. Replace the notes that GitHub generated. Say what is new for users, and what they must do
   after the update.

The release contains `barograph-exporter` only. Users install from the source, and `install.sh`
builds all three programs.
