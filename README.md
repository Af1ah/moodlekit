# Moodle on Coolify

One Moodle 5.3.1 image with PHP 8.4 FPM, Nginx, and support for MariaDB 11.4 or PostgreSQL 17. Deploy one application per site. External, host-based Nginx owns HTTPS. This project contains Moodle core only. It is intended for a staging rollout and restore rehearsal before production use.

## Set up two sites

1. Create a private Docker network on the deployment server, for example `docker network create moodle-db-private`. Attach the Coolify-managed database to that network with a stable internal hostname. Use a persistent network configuration on the database resource and verify connectivity after recreating it. Keep the database port private.
2. Run `bash docker/create-site-env.sh` once and enter the client name. It writes a private `.env` with a generated 10-character password. For example, `ariise` maps to database `ariise_db` and user `ariise_user`. Provision an empty database and a user scoped to it with those names and the generated password. Use UTF-8 for PostgreSQL and `utf8mb4_unicode_ci` for MariaDB. The table prefix defaults to `mdl_`.
3. Create one Git-backed application per site in Coolify. Select the `moodle-coolify` branch and base directory `/`. Run Smart Scan and select **Compose** with `/compose.yaml`. Review and import the detected `.env.example` before continuing. For an existing application, load the updated Compose file to pick up its fallback values.

   Copy the two entries from the generated `.env` into Coolify’s Environment Variables Developer view alongside any site overrides. Existing deployments can continue to set `MOODLE_DB_NAME`, `MOODLE_DB_USER`, and `MOODLE_DB_PASSWORD` explicitly. For PostgreSQL, set `MOODLE_DB_TYPE=pgsql`.

   The default database hostname is `moodle-db` on the external Docker network `moodle-db-private`. Override either value if your database uses different names. Leave the database port blank to use the selected driver's default.

   The first site defaults to loopback port `18081`. Give each additional site its own client name, port, and generated password. Compose scopes volumes to each application. Leave the application domain unset in Coolify when using external Nginx.
4. First-deploy installation initializes the `admin` account with `M00de123#` unless you set `MOODLE_ADMIN_PASSWORD`. For a local test, leave `MOODLE_URL` blank to use the loopback URL. Change the initial password in Moodle before exposing the site.

   For a public site, set `MOODLE_URL` to the final HTTPS URL and supply a unique `MOODLE_ADMIN_PASSWORD` before the first deploy. Enter the same hostname in DNS and in the external Nginx HTTPS virtual host. The image reads the URL and database settings into `/opt/moodle/config.php` from the runtime environment.

   | Setting | Value |
   |---|---|
   | `MOODLE_AUTO_INSTALL` | Defaults to `1` |
   | `MOODLE_ADMIN_PASSWORD` | Initial password for the `admin` account |
   | `MOODLE_SITE_FULLNAME` | Full site name |
   | `MOODLE_SITE_SHORTNAME` | Short site name |

   Startup waits for the database and runs the Moodle installer only on an empty schema. A restart leaves the installed database and admin password intact. If tables exist and the installation looks incomplete, startup stops for operator review. After the first successful login, remove the initial password from Coolify and keep the actual password in your password manager.

   For a manual installation, leave `MOODLE_AUTO_INSTALL=0`, deploy, and run the following command once for an empty database. Use a strong password and avoid placing it in shell history. For a restored database, also restore the corresponding files and run the upgrade procedure when applicable.

   ```bash
   read -rsp 'Moodle admin password: ' moodle_admin_password
   echo
   moodle-cli install --agree-license --fullname='Example College' \
     --shortname='Example' --adminuser=admin --adminpass="$moodle_admin_password"
   unset moodle_admin_password
   ```

5. From the host, check the app endpoint with `curl -f http://127.0.0.1:18081/_health`. The endpoint checks Nginx and PHP-FPM. Verify database readiness separately by signing into Moodle.
6. Add one Coolify Scheduled Task per application, targeting the `moodle` service with command `moodle-cli cron` and schedule `* * * * *`. The wrapper skips overlapping cron runs. Check the first execution in Coolify. Set the timeout to cover the site's longest expected cron run.
7. Set a PHP worker limit and CPU and memory limits per instance. The supplied values are staging defaults. Tune them against real worker RSS and peak quiz load on the shared host. If sharing Redis, set the optional `MOODLE_REDIS_*` settings for sessions. Session keys use a site-specific prefix. Configure a separate per-site key prefix if also using Redis for Moodle application caches.

## External Nginx

Add this to the site's existing HTTPS vhost. Keep its TLS certificate and HTTP-to-HTTPS redirect in the external Nginx configuration.

```nginx
client_max_body_size 272m;

location / {
    proxy_pass http://127.0.0.1:18081;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_read_timeout 320s;
}
```

Use the second site's loopback port for its vhost. Reload external Nginx after checking `nginx -t`.

## Plugins

Moodle administrators can deploy **block** and **local** plugins from the web installer. The image patches the central plugin manager to enforce the allowlist and grants PHP write access only to these two plugin roots. Image-provided entries in those roots are root-owned. Dashboard-installed plugins persist in separate per-site Compose volumes. Only trusted Moodle admins should have this access, because a plugin is executable PHP.

For file-based installation, put the approved plugin directory under its regular location relative to Moodle's `public/` directory in the build context. For example, place a new theme at `plugins/theme/example/` or a module at `plugins/mod/example/`, commit it, deploy the candidate and run the CLI upgrade. Keep site-specific file-based plugins on the image branch used by that site. A name collision between an existing dashboard-installed plugin and a newly image-managed plugin stops container startup so the operator can reconcile the files before retrying.

## Routine deployments

In Coolify, set the Moodle environment variables to runtime-only except `MOODLE_TAG`, which the image build uses. In Environment Variables Developer view, add `# coolify: buildtime=false` directly above each runtime-only value. Restart the application after runtime-only changes to reuse its image.

For code changes, leave build caching enabled. The PHP and system dependencies are installed before the Moodle release tag is used. The build also caches Composer downloads when a plugin or Moodle change reruns Composer. A new base image or a cleared builder cache can require a full build.

Keep the existing Coolify application and Compose volumes when redeploying. Moodle files in `moodledata` and dashboard-installed `blocks` and `local` plugins survive container replacement. Moodle core and Git-managed plugins ship in the versioned image, so deploying an update replaces their code and a rollback can restore the previous image. Commit code changes to Git. Keep the database on its existing persistent resource.

## Backups, upgrades and recovery

- Use the standalone Coolify database resource's scheduled database backups with offsite retention. Back up this application's three volumes as well. Use Coolify volume backups where available on your installation, or a host backup job. Verify a restore into a disposable application.
- To adopt a Moodle patch, set `MOODLE_TAG` to the explicit upstream release tag. Build and exercise it on staging. Use manual deployments for production changes. Preserve a reference to the exact previous image or build inputs and capture the matching database and volume backups before the upgrade.
- Pause the app's Coolify cron, run `moodle-cli maintenance --enable`, and block public traffic at the external proxy during the upgrade. Take the coordinated backups while cron and user writes are paused. Deploy, run `moodle-cli upgrade --non-interactive` once, and inspect the output. On success, run `moodle-cli maintenance --disable`, reopen proxy traffic and resume cron.
- For a failed schema upgrade, restore the previous image, database, and matching volumes together. Keep the site in maintenance until login, a course page, file access, and cron pass.

## Isolation check

Deploy both test apps on the same host. Verify their separate loopback routes and login pages. Install a block or local plugin on one and confirm it persists after redeploy and is absent from the second. Check that a web upload of another plugin type is rejected. Run cron and restore or upgrade on one site, and verify the other continues serving.
