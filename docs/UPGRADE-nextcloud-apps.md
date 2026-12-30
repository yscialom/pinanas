Keeping the applications of Nextcloud
=====================================

Up to v1.2.0, the applications you install in Nextcloud, such as Calendar, are lost by `docker compose down`. So is
`user_oidc`, which provides the _Connect with Authelia_ button. They are now stored in `nextcloud/data/apps`, in your
installation directory.

Follow this procedure once, on each existing installation up to v1.2.0. New installations have nothing to do.

**Follow it before starting PiNanas with a new `docker-compose.yaml`**, whatever the reason you generated it again.
Otherwise Nextcloud starts with an empty `nextcloud/data/apps`, without the applications you installed.

All commands are run from your installation directory (`/opt/pinanas` for instance), as the user who installed PiNanas.


Prerequisites
-------------

- Free space for the applications, usually less than 1 GB.
- Nextcloud is running. Do not install or update any application during the procedure.


Reinstall the applications already lost
---------------------------------------

If you ran `docker compose down` in the past, applications may be missing. List them:
```bash
docker compose exec -T -u abc nextcloud sh -c 'php /app/www/public/occ config:list |
    jq -r ".apps | to_entries[] | select((.value.enabled // \"no\") != \"no\") | .key" |
    while read -r app; do [ -d "/config/www/nextcloud/apps/${app}" ] || echo "${app}"; done'
```

Their settings and data are still in the database. Reinstall each one you want to keep:
```bash
docker compose exec -u abc nextcloud php /app/www/public/occ app:install user_oidc
```


Copy the applications
---------------------

If `nextcloud/data/apps` already exists, stop here: this procedure was already done.

```bash
mkdir -p nextcloud/data/apps
docker compose cp nextcloud:/config/www/nextcloud/apps/. nextcloud/data/apps/
ls nextcloud/data/apps
```
The last command must list the applications you installed, along with those shipped with Nextcloud.


Mount the directory
-------------------

In `docker-compose.yaml`, add the first line below to the `volumes` of the `nextcloud` service, unless it is already
there:
```yaml
      - ./nextcloud/data/apps:/config/www/nextcloud/apps
      - ./nextcloud/data/crontabs:/config/crontabs
```

Then recreate the container:
```bash
docker compose up -d --no-deps nextcloud
```


Verification
------------

- `docker compose ps` shows `nextcloud` as `healthy`.
- The applications you installed are listed as enabled:
  ```bash
  docker compose exec -u abc nextcloud php /app/www/public/occ app:list --enabled
  ```
- In a private browser window, log in to Nextcloud with _Connect with Authelia_.


Rollback
--------

Remove the line added to `docker-compose.yaml`, recreate the container, then copy the applications back into it:
```bash
docker compose up -d --no-deps nextcloud
```
Once `docker compose ps` shows `nextcloud` as `healthy`:
```bash
docker compose cp nextcloud/data/apps/. nextcloud:/config/www/nextcloud/apps/
docker compose restart nextcloud
```
Then move `nextcloud/data/apps` away.
