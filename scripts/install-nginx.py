#!/usr/bin/env python3
"""Verify the shared HTTPS include; optionally update only the dashboard snippet."""
import argparse
import datetime
import os
from pathlib import Path
import re
import shutil
import subprocess

LIVE = Path('/etc/nginx/conf.d/newrequestform.conf')
SNIPPET = Path('/etc/nginx/snippets/optimizelydashboard.locations.conf')
INCLUDE = '  include /etc/nginx/snippets/optimizelydashboard.locations.conf;'
ANCHOR = '  # Root app: newrequestform on :3000'


def verify_include(text):
    includes = list(re.finditer(r'^\s*include\s+/etc/nginx/snippets/optimizelydashboard\.locations\.conf;\s*$', text, re.M))
    if len(includes) != 1 or text.count(ANCHOR) != 1:
        raise ValueError('Expected shared Nginx config anchor was not found exactly once.')
    before = text[:text.index(ANCHOR)]
    block = before[before.rfind('server {'):]
    if (includes[0].start() < before.rfind('server {') or includes[0].start() >= len(before)
            or not re.search(r'listen\s+443\s+ssl', block)
            or 'server_name usifhqtsagrqt01.melaleuca.net;' not in block
            or re.search(r'location\s+(?:=\s+|\^~\s+)?/campaign-monitor', text)):
        raise ValueError('Expected the dashboard include in the existing HTTPS server, with no duplicate route.')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--apply', action='store_true', help='Install, validate and reload; otherwise only check.')
    args = parser.parse_args()
    if os.geteuid() != 0:
        raise SystemExit('Run with sudo to check the host Nginx configuration.')
    verify_include(LIVE.read_text())
    template = Path(__file__).resolve().parent.parent / 'deploy/nginx.locations.conf'
    proposed = template.read_bytes()
    if SNIPPET.exists() and not SNIPPET.read_text().startswith('# Managed by the optimizelydashboard repository.'):
        raise SystemExit('The snippet path is already owned by another configuration.')
    nginx = shutil.which('nginx') or '/usr/sbin/nginx'
    subprocess.run([nginx, '-t'], check=True)
    if SNIPPET.exists() and SNIPPET.read_bytes() == proposed:
        print('Dashboard snippet already matches. No changes needed.')
        return
    print('Will update:' if args.apply else 'Would update:', SNIPPET)
    if not args.apply:
        print('No changes made. Use --apply to install.')
        return
    backup = Path('/var/backups/optimizelydashboard') / datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')
    backup.mkdir(parents=True, mode=0o700)
    original = backup / SNIPPET.name
    if SNIPPET.exists():
        shutil.copy2(SNIPPET, original)
    print('Backups:', backup)
    try:
        SNIPPET.parent.mkdir(parents=True, exist_ok=True)
        SNIPPET.write_bytes(proposed)
        SNIPPET.chmod(0o644)
        subprocess.run([nginx, '-t'], check=True)
        subprocess.run(['systemctl', 'reload', 'nginx'], check=True)
    except Exception:
        if original.exists():
            shutil.copy2(original, SNIPPET)
        else:
            SNIPPET.unlink(missing_ok=True)
        print('Restored previous files. Checking and reloading the previous configuration.')
        subprocess.run([nginx, '-t'], check=True)
        subprocess.run(['systemctl', 'reload', 'nginx'], check=True)
        raise
    print('Dashboard route installed. Other application locations were preserved.')


if __name__ == '__main__':
    main()
