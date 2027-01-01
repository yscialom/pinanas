Contributing to the PiNanas project
===================================

This page explains how to contribute to PiNanas. Maintainers follow [RELEASING](RELEASING.md "docs/RELEASING.md") to
publish a new version.

In this document, **must** marks a rule and **should** marks a recommendation.

- [Test PiNanas on new hardware or OSes](#test-pinanas-on-new-hardware-or-oses)
- [Issues](#issues)
- [Set up your environment](#set-up-your-environment)
- [Branches](#branches)
- [Pull requests](#pull-requests)
- [Quality](#quality)


Test PiNanas on new hardware or OSes
------------------------------------

If you happen to test PiNanas on architectures or OSes not listed in [INSTALL](INSTALL.md "docs/INSTALL.md"), please
report your findings. You can either do a [pull request](#pull-requests) to update PiNanas' documentation, or open an
[issue](#issues) as if it was a "bug" of documentation.


Issues
------

Report bugs, suggest features or share your success on new hardware by
[opening an issue](https://github.com/yscialom/pinanas/issues/new/choose).

- Every pull request **must** have an issue, even a very short one. The only exceptions are typos, small documentation
  fixes and pull requests opened by bots.
- You **should** use the bug report or feature request template.
- An issue **should** list its acceptance criteria as checkboxes. It may be solved by several pull requests.

Labels and milestones are set by the maintainers:

- An issue **must** have a `type:` label and a `status:` label (`status:analysis`, `status:todo` or `status:wontdo`).
- The `complexity:` label (`XS` to `XL`) **must** only be set when the issue moves from `status:analysis` to
  `status:todo`.
- An issue **should** have the milestone of the version it targets (`PiNanas X.Y.Z`).


Set up your environment
-----------------------

You will need [Git](https://git-scm.com/) and a [GitHub account](https://github.com/join). If you don't really know how
to use Git, we recommend this [guide](https://git-scm.com/book/en/v2/Getting-Started-Git-Basics).

Associate your GitHub account and your local Git configuration:
```bash
git config --global user.name "Firstname Lastname"
git config --global user.email "email@example.com"
```

Fork the [PiNanas repository](https://github.com/yscialom/pinanas):

![GitHub: fork a repository](res/github-forking.png)

Then clone your fork (replace `username` with your GitHub username):
```bash
git clone https://github.com/username/pinanas
```

If there is activity on the upstream repository, [sync your fork](https://help.github.com/articles/syncing-a-fork/).


Branches
--------

- A branch **must** start from `develop`. `master` only receives [releases and hotfixes](RELEASING.md).
  [Hotfixes](RELEASING.md#hotfix) are the exception: they start from the released version.
- A branch **must** be named `feature/<issue>-<short-description>` or `fix/<issue>-<short-description>`. Omit the number
  when there is no issue.

For example, to work on the issue #42:
```bash
git switch develop
git switch -c feature/42-make-coffee
# modify, test, commit
git push origin feature/42-make-coffee
```


Pull requests
-------------

Open a pull request into `develop`. GitHub offers it when you have just pushed a branch:

![GitHub: creating a pull request](res/github-creating-a-pull-request.png)

### Title

The title **must** be `[<issue>] <Description>`, in English and in the imperative mood. The description may start with
the name of a component (`CI:`, `CD:`, `Immich:`, ...). The title becomes the commit message on `develop`.

- `[42] Make coffee`
- `[42] Immich: start the server once its database is healthy`
- `[] Fix a typo in INSTALL.md`: `[]` is reserved for the [exceptions](#issues) which have no issue.

### Description

The description **must** contain:

- `Closes #<issue>`, or `Refs #<issue>` if the pull request does not complete the issue (not for the exceptions which
  have no issue);
- the problem, the fix, how it was tested and its limits.

### Review and merge

- The CI and CodeQL checks **must** pass.
- A maintainer **must** review and approve the pull request.
- Only a human **must** merge it, including when an AI agent wrote it.
- Pull requests **must** be squash merged, and their branch deleted. Merge commits are reserved to
  [releases and hotfixes](RELEASING.md).
- AI agents **should** use their own GitHub identity.

### Test on UAT

A pull request **should** be tested on the UAT machine: the repository owner comments `/deploy` on it. This is not
available for pull requests from forks. Note that `/deploy` runs the workflow of `develop` with the code of the pull
request: changes to the deployment workflow itself are not tested.

Every merge into `develop` is deployed on UAT: you **should** check that this deployment succeeds.

The secrets and variables which the CI and the deployment expect are listed in [CI-VARIABLES](CI-VARIABLES.md "docs/CI-VARIABLES.md").


Quality
-------

- Code, documentation, issues and pull requests **must** be written in English.
- YAML files **must** use the `.yaml` extension.
- The documentation **must** be updated along with the code. A breaking change **must** come with an upgrade guide,
  `docs/UPGRADE-<subject>.md` (see [Upgrading Immich](UPGRADE-immich.md)).
- A new behaviour **should** have a test in `test/`, run by the CI.
- Container image versions **must** be pinned. An upgrade pull request is titled `[<issue>] Upgrade X from A to B`.
- A new setting **must** be added to [settings.yaml.defaults](../src/configure/settings.yaml.defaults),
  [settings.yaml.sample](../src/configure/settings.yaml.sample) and
  [schema.json](../src/configure/settings-validator/schema.json).
- Secrets **must not** be committed, nor printed in CI logs.

Thank you for your time, interest and effort :)
