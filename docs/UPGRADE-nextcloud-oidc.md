Changing the OpenID Connect secret of Nextcloud
===============================================

Nextcloud and Authelia share a secret, used when users log in to Nextcloud with Authelia. From v1.0.0 to v1.2.0, this
secret was the same on every PiNanas installation. It is now derived from your `master_secret`.

Follow this procedure once, on each existing installation from v1.0.0 to v1.2.0. New installations have nothing to do.
Nextcloud accounts and files are not affected. Users cannot log in with Authelia during the procedure.

All commands are run from your installation directory (`/opt/pinanas` for instance), as the user who installed PiNanas.


Prerequisites
-------------

`pinanas.master_secret` and `pinanas.domain` must not have changed in `settings.yaml` since your installation: every
secret of PiNanas is derived from them.


Regenerate the configuration
----------------------------

Get the new version of the PiNanas sources. Then set aside the two files to regenerate:
```bash
mkdir upgrade-backup
chmod 700 upgrade-backup
mv authelia/config/configuration.yml upgrade-backup/
mv nextcloud/build/custom-cont-init.d/20-install-user_oidc.sh upgrade-backup/
```

Run the installer **without `--force`**, so that it only creates the missing files:
```bash
/path/to/pinanas/src/install/installer.sh
```

Compare the old and new files:
```bash
diff upgrade-backup/configuration.yml authelia/config/configuration.yml
diff upgrade-backup/20-install-user_oidc.sh nextcloud/build/custom-cont-init.d/20-install-user_oidc.sh
```

- In `configuration.yml`, the private key (`jwks`) and every `client_secret` change: they are generated again by each
  installation. The `nextcloud` client also gets `require_pkce` and `pkce_challenge_method`.
- **`encryption_key` must not change**, or Authelia cannot read its database. If it does, do not go further: put the old
  files back and check the [prerequisites](#prerequisites).
- Review every other difference, and carry over the changes you had made by hand.


Apply the new secret
--------------------

Rebuild the image of Nextcloud, which contains the second file, then restart both services:
```bash
docker compose build nextcloud
docker compose up -d --no-deps nextcloud
docker compose restart authelia
```
Do not use `docker compose down` unless you have followed
[Keeping the applications of Nextcloud](UPGRADE-nextcloud-apps.md): the applications you installed would be lost.

Nextcloud keeps the old secret in its database. Once `docker compose ps` shows `nextcloud` as `healthy`, replace it:
```bash
secret="$(sed -n 's/^ *--clientsecret="\([^"]*\)".*/\1/p' nextcloud/build/custom-cont-init.d/20-install-user_oidc.sh)"
echo "${#secret}" # must print 88
docker compose exec -u abc nextcloud php /app/www/public/occ user_oidc:provider Authelia --clientsecret="${secret}"
unset secret
```
The command prints nothing. The other settings of the provider are kept, so users find their account back.


Verification
------------

- `docker compose ps` shows `authelia` and `nextcloud` as `healthy`. Nextcloud can still answer `502 Bad Gateway` for a
  few seconds after that.
- In a private browser window, log in to Nextcloud with _Connect with Authelia_, with an existing account: its files are
  there.
- Log in to the other applications which use Authelia, such as Immich.

If Nextcloud reports an error after the login page of Authelia, look for `Client authentication failed` in
`logs/authelia/authelia.log`: it means that the two secrets differ. Replace the secret in Nextcloud again, as in the
previous section.

Once everything works, delete the old files:
```bash
rm -r upgrade-backup
```


Rollback
--------

Put the old files back, and the old secret in the database of Nextcloud:
```bash
mv upgrade-backup/configuration.yml authelia/config/configuration.yml
mv upgrade-backup/20-install-user_oidc.sh nextcloud/build/custom-cont-init.d/20-install-user_oidc.sh
docker compose build nextcloud
docker compose up -d --no-deps nextcloud
docker compose restart authelia
```
Then run the commands which [replace the secret](#apply-the-new-secret) again: they read it from the restored file. This
time, its length is 16.
