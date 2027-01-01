Releasing PiNanas
=================

This page is for maintainers. See [CONTRIBUTING](CONTRIBUTING.md "docs/CONTRIBUTING.md") for the rules on issues,
branches and pull requests: they apply here too.

GitHub only allows squash merges on this repository: the merge commits and tags below are made locally by a maintainer,
then pushed.


Version names
-------------

Versions follow [Semantic Versioning](https://semver.org/). Each release is also named after a fruit, in alphabetical
order: 1.0.0 Ananas, 1.1.0 Banana, 1.2.0 Cherry. The next one starts with a D.

Tags used for releases **must** be named `vX.Y.Z` and be annotated tags (`git tag -a`). This applies to hotfixes too.


Release
-------

The examples below release 1.3.0; replace `<Name>` with the fruit.

1. Open an issue labelled `type:release`, in the milestone of the version.
2. Create the release branch from `develop`. Each push to it is deployed on UAT.
   ```bash
   git fetch origin
   git switch -c release/1.3.0-<name> origin/develop
   git push -u origin release/1.3.0-<name>
   ```
3. Test the release on UAT. Fix bugs with pull requests into the release branch. CodeQL does not run on those.
4. Merge the release branch into `master`, then tag it with a signed tag:
   ```bash
   git switch master
   git pull
   git merge --no-ff release/1.3.0-<name> -m "Release v1.3.0 <Name>"
   git tag -a -s v1.3.0 -m "1.3.0 <Name>"
   git push --atomic origin master v1.3.0
   ```
5. Bring `master` back into `develop`:
   ```bash
   git switch develop
   git pull
   git merge --no-ff master -m "Merge branch 'master' into develop [skip ci]"
   git push origin develop
   ```
6. [Publish the GitHub release](#github-release).
7. Delete the release branch, then close the issue and the milestone.


Hotfix
------

A hotfix fixes a released version without releasing what is on `develop`. It increments the patch number. The latest
release or an older one can be fixed.

1. Open an issue.
2. Find the target branch of the fix:
   - for the latest release, it is `master`;
   - for an older release, such as 1.1.0 while the latest one is 1.2.0, it is `support/1.1.x`. If it does not exist,
     create it from the tag, then protect it: `support/` branches **must** be protected.
     ```bash
     git fetch origin --tags
     git push origin 'v1.1.0^{commit}:refs/heads/support/1.1.x'
     ```
3. Create the branch `hotfix/x.y.z` from the target branch, then open a pull request into it. CodeQL does not run on
   pull requests into `support/` branches.
4. Once it is merged, tag the target branch:
   ```bash
   git switch <target>
   git pull
   git tag -a -s vx.y.z -m "Hotfix x.y.z"
   git push origin vx.y.z
   ```
5. Bring the fix into `develop`:
   - from `master`, merge it:
     ```bash
     git switch develop
     git pull
     git merge --no-ff master -m "Merge branch 'master' into develop"
     git push origin develop
     ```
   - from a `support/` branch, only if the fix is relevant there: open a pull request into `develop` which cherry-picks
     it. Do not merge the `support/` branch.
6. [Publish the GitHub release](#github-release), titled `Hotfix x.y.z`. For an older release, add `--latest=false`.


GitHub release
--------------

Publish the release from the existing tag:
```bash
gh release create v1.3.0 --verify-tag --title "1.3.0 <Name>" --notes-file notes.md
```

The notes have three sections: **Breaking changes** (with a link to the upgrade guides), **Improvements** and
**Bug fixes**. See [1.2.0 Cherry](https://github.com/yscialom/pinanas/releases/tag/v1.2.0) for an example.
