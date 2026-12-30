CI and CD variables and secrets
===============================

This page is for the maintainers of PiNanas, and for who runs its workflows in a fork. It lists what the
[CI](../.github/workflows/continuous-integration.yaml) and [CD](../.github/workflows/continuous-deployment.yaml)
workflows expect. Update it with the workflows.

- [Where to set them](#where-to-set-them)
- [PiNanas settings](#pinanas-settings)
- [Access to the UAT machine](#access-to-the-uat-machine)
- [UAT options](#uat-options)
- [Automatic token](#automatic-token)
- [Files on the UAT machine](#files-on-the-uat-machine)


Where to set them
-----------------

In the settings of the GitHub repository, under "Secrets and variables" > "Actions" for the repository level, and under
"Environments" > `uat` for the environment level. Secrets and variables are on two different tabs: a variable set as a
secret is not seen by the workflows, and conversely.

- The CI job uses no environment: it only reads **repository** secrets.
- The CD jobs use the environment `uat`: they read its secrets and variables, which take precedence over the
  repository ones of the same name.

So a secret used by both workflows is set at both levels (or only at repository level if both use the same value).
To see which names are set where, without their values:

```bash
gh secret list
gh secret list --env uat
gh variable list --env uat
```

GitHub ignores the case of these names and displays them in upper case.

Pull requests from forks and from Dependabot do not receive the repository secrets: the CI cannot pass on them without
its own settings.


PiNanas settings
----------------

All are **secrets**. The workflows substitute them into [ci.yaml](../test/settings.yaml.d/ci.yaml) (CI) and
[cd.yaml](../test/settings.yaml.d/cd.yaml) (CD) to make `settings.yaml`.

Each value **must** fit on one line, and must not break the YAML string which receives it (mind `"` and `\`).

A missing secret is an empty string. "Refused" below means that the settings validator stops the installation. In the
CD, this happens after the previous PiNanas has been removed from the UAT machine.

In the column "Level", _both_ means repository (for the CI) and environment `uat` (for the CD).

| Name | Level | Use | Mandatory, and if missing | Example |
|---|---|---|---|---|
| `settings_pinanas_master_secret` | both | Derive all PiNanas secrets | Yes. **Not checked**: the secrets are then derived from an empty string | A long random string |
| `settings_pinanas_network_dns_provider_name` | both | DNS provider of the certificate challenge | Yes. Not checked by the validator: no certificate can be obtained | `ovh` |
| `settings_pinanas_network_dns_provider_email` | both | Registration to Let's Encrypt | Yes. Refused | `admin@example.com` |
| `settings_pinanas_network_dns_provider_api` | both | Variables of the DNS provider, see [dns-provider-variables](dns-provider-variables.md) | Yes. Refused | `[{name: MY_PROVIDER_API_KEY, value: example}]` |
| `settings_pinanas_network_smtp_host` | both | Outgoing mail server | Yes. Not checked by the validator: mail cannot work | `smtp.example.com` |
| `settings_pinanas_network_smtp_port` | both | Its port | Yes. Refused | `587` |
| `settings_pinanas_network_smtp_username` | both | Its user name | Yes. Not checked by the validator: mail cannot work | `pinanas@example.com` |
| `settings_pinanas_network_smtp_password` | both | Its password | Yes. Not checked by the validator: mail cannot work | `example-password` |
| `settings_pinanas_network_smtp_sender` | both | Sender address of the mails | Yes. Not checked by the validator: mail cannot work | `pinanas@example.com` |
| `settings_pinanas_johndoe_password` | `uat` | Password of the UAT administrator | Yes. The CD stops before removing anything | A strong password |
| `settings_pinanas_janedoe_password` | `uat` | Password of the UAT user | Yes. The CD stops before removing anything | A strong password |

The CI does not need the two passwords: those of [ci.yaml](../test/settings.yaml.d/ci.yaml) are public test values.


Access to the UAT machine
-------------------------

All are **secrets** of the environment `uat`, used by the CD only, and mandatory: without them the CD fails at its
first connection, before removing anything.

| Name | Use | Example |
|---|---|---|
| `SSH_HOST` | Address of the UAT machine | `uat.example.com` |
| `SSH_PORT` | Port of its SSH server | `22` |
| `SSH_USER` | Account which runs PiNanas; it needs Docker and `sudo` without password | `deploy` |
| `SSH_PRIVATE_KEY` | Private key of this account, without passphrase | An OpenSSH private key, with its header and footer lines |


UAT options
-----------

Both are **variables** (not secrets) of the environment `uat`, used by the CD only.

| Name | Use | Mandatory, and if missing | Format |
|---|---|---|---|
| `UAT_TLS_MODE` | `provided`: serve the certificate of [the UAT machine](#files-on-the-uat-machine) instead of requesting one | No. Missing or any other value: Traefik requests a certificate from the Let's Encrypt staging server | `provided` |
| `DEPLOY_DOMAIN` | Domain of the PiNanas deployed in this environment, which the provided certificate must cover with its subdomains | Only with `provided`: missing or malformed, the CD stops before removing anything. It must equal `pinanas.domain` of [cd.yaml](../test/settings.yaml.d/cd.yaml), else the CD stops before starting PiNanas | `home.example.com` |


Automatic token
---------------

`GITHUB_TOKEN` is a secret which GitHub creates for each run: there is nothing to set. The CD uses it to read the pull
request on which `/deploy` was commented, with the read-only permission declared in the workflow.


Files on the UAT machine
------------------------

In the home directory of `SSH_USER`. They are not created by the workflows.

| Path | Use | Mandatory, and if missing | Format |
|---|---|---|---|
| `~/pinanas-tls/fullchain.pem` | Certificate and its chain | Only with `UAT_TLS_MODE=provided`: the CD stops | PEM, leaf first, covering `DEPLOY_DOMAIN` and `*.DEPLOY_DOMAIN`, valid for at least 24 hours |
| `~/pinanas-tls/privkey.pem` | Its private key | Only with `UAT_TLS_MODE=provided`: the CD stops | PEM, not encrypted |
| `~/pinanas-testmedia/` | Test media, linked as `~/pinanas/media` | No: PiNanas then starts without them | Directories `movies`, `tvshows` and `photos`, writable by the group `docker` |

Keep `~/pinanas-tls` private (directory mode `0700`, files `0600`).
