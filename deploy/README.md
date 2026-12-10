# Server deployment

- URL: https://usifhqtsagrqt01.melaleuca.net/campaign-monitor/
- PM2 process: `optimizely-dashboard` as `brand`, bound to `127.0.0.1:17821`.
- Git checkout: `/home/brand/apps/optimizelydashboard`.
- Release worktrees: `/home/brand/optimizelydashboard-releases`.
- Shared config and runtime state: `/home/brand/optimizelydashboard-shared/.env` and `data/`.

There is no database migration, npm install, or build. The host needs Node 22.19+, Git, Python 3.8+, PM2 and flock. Deploy code as brand; sudo is only for separate Nginx administration.

## One-time migration of the running checkout

Do this in a short maintenance window, with only the dashboard PM2 process stopped. First verify that its PM2 working directory is `/home/brand/apps/optimizelydashboard`. If the shared destination already exists or either source path is already a symlink, stop and review rather than overwriting it.

1. Create the shared directory with mode 700. With the dashboard stopped, back up its ignored `.env` and `data/` privately outside the checkout, then copy them into the shared directory. Set the shared `.env` to mode 600. If the old data directory does not exist, create an empty writable shared `data/`. Never print the token. Saved annotations are not recoverable from Optimizely; keep a separate backup.
2. Move the original ignored paths to private, uniquely named backup paths and make `.env` and `data` symlinks in the old checkout to the new shared paths. This keeps the old build usable for rollback. If `.env` declares a seed export, use an absolute path. The new release no longer loads anything from the parent directory.
3. Restart only `optimizely-dashboard` from its existing checkout and confirm HTTPS before preparing a release. Do not move the server checkout.

## Prepare and activate

Once the deployment code is on main, fetch and choose an approved commit. You can run its release script without pulling into the live checkout:

```bash
cd /home/brand/apps/optimizelydashboard
git fetch origin main
git log -1 --oneline origin/main
revision=REPLACE_WITH_APPROVED_SHA
tools_dir=$(mktemp -d /home/brand/optimizely-deploy.XXXXXXXX)
git show "${revision}:scripts/deploy-release.sh" > "$tools_dir/deploy-release.sh"
bash "$tools_dir/deploy-release.sh" prepare "$revision"
```

Preparation creates a detached release, runs tests, and links to the shared paths. It does not restart PM2. In the same SSH session, use the path it printed:

```bash
bash "$tools_dir/deploy-release.sh" activate /path/to/prepared-release --apply
```

Activation briefly restarts only the dashboard. It checks loopback and waits for all campaign projects to have a recent snapshot with no reported sync error. A fresh existing snapshot can satisfy that check. If startup or sync fails, it attempts to restore the previous build and verifies the restore on loopback. Activation does not make an HTTPS request from the server. Verify the public URL in your browser before saving PM2; if it fails after a successful activation, use the manual rollback below. There is no routine Nginx reload or automatic PM2 save.

For a manual rollback:

```bash
bash "$tools_dir/deploy-release.sh" rollback /path/to/previous-release --apply
```

Rollback validates that the app serves on loopback even if Optimizely is unavailable. Verify HTTPS separately from your browser. Releases share on-disk state; keep a tested backup and review compatibility before activating any future release that changes annotation format.

## Verify, persist, and monitor

Check the HTTPS dashboard in a browser, including the US/CA, MX, and EU projects, annotations, and exports. Confirm systemd boot restoration and review the whole PM2 list before saving it (the dump includes **all** apps managed as brand):

```bash
systemctl is-enabled pm2-brand
systemctl is-active pm2-brand
pm2 list
# Only after both systemctl checks pass and the full list is correct:
pm2 save
```

If the service is failed, check `journalctl -u pm2-brand -b`. An online process in PM2 is not proof that systemd boot restoration works.

Run these separately from a monitor on the corporate network and alert on repeated nonzero exits. The first check detects app/proxy failures; the second detects failed or stale Optimizely sync even when cached data is still served:

```bash
node scripts/check-health.js http https://usifhqtsagrqt01.melaleuca.net/campaign-monitor/
node scripts/check-health.js sync https://usifhqtsagrqt01.melaleuca.net/campaign-monitor/
```

The sync alert tolerates five minutes beyond the configured cache lifetime. Configure normal corporate CA trust for Node (for example, point `NODE_EXTRA_CA_CERTS` to the trusted PEM bundle if needed); do not disable certificate verification.

## Nginx (only when the route changes)

The HTTPS virtual host owns the include of `/etc/nginx/snippets/optimizelydashboard.locations.conf`. Code deployment never changes that host config or the CMS Smartling checkout. The snippet redirects the bare path to the trailing-slash URL and strips the prefix for the loopback upstream.

From an approved checkout, an administrator can run `sudo python3 scripts/install-nginx.py` to check the installation, or pass `--apply` to change **only the snippet**. The helper refuses to add a missing include; manage the shared host configuration separately. It backs up any changed snippet and restores it if Nginx validation or reload fails.
