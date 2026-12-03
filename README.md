# HomeLab

Ansible for every box in the lab, run from the Mac. Every machine can be rebuilt from this repo.

| Host | Hardware | Role | How much Ansible manages |
|---|---|---|---|
| jarvis | Dell E5570, Ubuntu, i5 | Home Assistant, to-do page, assistant backend | Monitoring only (for now) |
| pi5 | Raspberry Pi 5 | Monitoring + Docker sandbox | Everything |
| pi400 | Raspberry Pi 400 | Backup Pi-hole, Tailscale subnet router | Everything |
| orbi | Raspberry Pi | Orbi board | SSH key + node_exporter only |
| scoreboard | Raspberry Pi | EPL / NHL scoreboard, flightboard | SSH key + node_exporter only |
| flighttracker | Raspberry Pi | Flight tracker antenna | SSH key + node_exporter only |
| pihole | Raspberry Pi | Primary DNS (Pi-hole) | SSH key + node_exporter only |

"Only" means no package upgrades, no SSH changes and no restarts on the boxes that already have a job.

## Layout

```
inventory/hosts.yml            every host, grouped by role
inventory/group_vars/          shared settings; secrets.yml stays out of git
playbooks/bootstrap.yml        first run: installs your SSH key everywhere
playbooks/site.yml             the whole lab, safe to re-run
roles/                         common, node_exporter, docker, tailscale, pihole_secondary
scripts/discover.sh            finds the Pis on your LAN
```

## Phase 1

### 1. Set up the repo on the Mac

```bash
brew install ansible
cd ~/Development/HomeLab
ansible-galaxy collection install -r requirements.yml
ls ~/.ssh/id_ed25519.pub || ssh-keygen -t ed25519   # key Ansible will install
git init && git add . && git commit -m "Initial homelab inventory"
gh repo create homelab --private --source . --push   # or create it on github.com
```

### 2. Wire everything and reserve IPs

1. Plug every box into the switch.
2. Run `./scripts/discover.sh 192.168.1` (use your LAN's first three octets) to list the Pis with their IPs and MACs.
3. In the eero app: Settings > Network settings > Reservations & port forwarding, add a reservation for each one.
4. Put those IPs in `inventory/hosts.yml`, and set `lan_cidr` and `ansible_user` in `inventory/group_vars/all/main.yml`.

### 3. Reflash the Pi 5 and Pi 400 onto USB SSDs

In Raspberry Pi Imager, choose Raspberry Pi OS Lite (64-bit). Under OS customisation:

- Hostname: `pi5` / `pi400`
- Username: the same as `ansible_user`
- Enable SSH, with "Allow public-key authentication only" and your `~/.ssh/id_ed25519.pub` pasted in

Both boards boot from USB out of the box on current firmware.

### 4. Bootstrap every host and add monitoring

```bash
ansible all -m ping                                   # who answers already?
ansible-playbook playbooks/bootstrap.yml -k -K        # installs your key where it's missing
ansible all -m ping                                   # every host should now say pong
ansible-playbook playbooks/site.yml --limit 'all:!pi400' --check --diff   # dry run
ansible-playbook playbooks/site.yml --limit 'all:!pi400'
```

Check: `curl http://<any-host>:9100/metrics | head` should return metrics from every box.

### 5. Tailscale and the backup Pi-hole on the Pi 400

1. Check the primary runs Pi-hole v6: `ssh pihole pihole -v`. The sync job needs v6.
2. Generate an auth key in the Tailscale admin console (Settings > Keys).
3. Create the secrets file:
   ```bash
   cp secrets.example.yml inventory/group_vars/all/secrets.yml
   # fill in the three values, then:
   ansible-vault encrypt inventory/group_vars/all/secrets.yml
   ```
4. Run it:
   ```bash
   ansible-playbook playbooks/site.yml --limit pi400 --ask-vault-pass
   ```
5. In the Tailscale admin console, approve the pi400 subnet route.
6. In the router's DHCP settings, set DNS to the primary Pi-hole first and the Pi 400 second.

Check: `dig @<pi400-ip> example.com` answers. With Wi-Fi off on your phone and Tailscale on, `http://<jarvis-ip>:8123` opens Home Assistant.

## Phase 2: monitoring on the Pi 5

`roles/monitoring` runs three containers on the Pi 5:

| Service | URL | What it's for |
|---|---|---|
| Grafana | http://192.168.4.39:3000 | Dashboards. First login `admin` / `admin`, then set a password. The **Home Lab > Node Exporter Full** dashboard shows every box. |
| Prometheus | http://192.168.4.39:9090 | Collects metrics from node_exporter on every host in the inventory. Status > Targets shows which are up. |
| Uptime Kuma | http://192.168.4.39:3001 | Up/down checks and alerts. Create the admin account on first visit. |

```bash
ansible-playbook playbooks/site.yml -K --limit pi5 --check --diff
ansible-playbook playbooks/site.yml -K --limit pi5
```

A new box is scraped automatically once it is in `inventory/hosts.yml` with a real IP and this play re-runs.

Suggested Uptime Kuma monitors (add in its web UI):

| Name | Type | Target |
|---|---|---|
| Home Assistant | HTTP | http://192.168.4.54:8123 |
| Pi-hole primary | DNS | resolver 192.168.4.48, host example.com |
| Pi-hole backup | DNS | resolver 192.168.4.27, host example.com |
| Grafana | HTTP | http://192.168.4.39:3000 |
| Each Pi | Ping | its IP |

## Phase 3: nightly backups to S3

`roles/backup` backs up Jarvis to S3 every night at about 3:15 with [restic](https://restic.net):
encrypted on Jarvis before upload, deduplicated, and only changes are sent after the first run.

| What | How |
|---|---|
| Home Assistant config (minus the history database and HA's own backup archives) | Folder copy |
| Homebase uploads, dashboard data | Folder copy |
| Homebase Postgres, MySQL (includes Cludstok) | Dumped from the containers first, then backed up |

Kept: 7 daily, 4 weekly, 6 monthly. Sundays also verify 5% of the stored data.
If a run fails or doesn't happen, the Uptime Kuma push monitor goes red and your phone is alerted.

### Setup

1. **Create the bucket and backup user** (AWS CLI, from this folder):
   ```bash
   aws cloudformation deploy --region us-east-2 --stack-name homelab-backup \
     --template-file aws/backup-bucket.yml --capabilities CAPABILITY_NAMED_IAM
   aws cloudformation describe-stacks --region us-east-2 --stack-name homelab-backup \
     --query "Stacks[0].Outputs[?OutputKey=='BucketName'].OutputValue" --output text
   aws iam create-access-key --user-name homelab-backup
   ```
2. Put the bucket name in `backup_s3_bucket` in `inventory/group_vars/all/main.yml`.
3. **Uptime Kuma:** Add New Monitor > type **Push**, name "Jarvis backup", Heartbeat Interval `90000`
   seconds (25 hours). Copy its Push URL.
4. **Secrets:** `EDITOR="code --wait" ansible-vault edit inventory/group_vars/all/secrets.yml` and add
   the lines from `secrets.example.yml` under "Backups": a long random `restic_password` (also save it
   in your password manager; without it the backups can't be restored), the two access key values, and
   the push URL.
5. **Install and run the first backup:**
   ```bash
   ansible-playbook playbooks/site.yml -K --limit jarvis
   ssh cteater@192.168.4.54 'sudo systemctl start homelab-backup; sudo journalctl -u homelab-backup -n 30 --no-pager'
   ```

### Restoring

On Jarvis, `sudo homelab-restic` runs any restic command against the repository:

```bash
sudo homelab-restic snapshots                         # list backups
sudo homelab-restic ls latest /home/cteater/homeassistant/config
sudo homelab-restic restore latest --target /tmp/restore --include /home/cteater/homeassistant/config
```

Database dumps restore from `/var/backups/homelab-dumps` in a snapshot, e.g.
`gunzip -c homebase-postgres.sql.gz | docker exec -i homebase-postgres-1 psql -U postgres`.

## Phase 4: friendly HTTPS names

Caddy on Jarvis serves `https://<name>.lab.christeater.com` for every service in `caddy_sites`
(`inventory/host_vars/jarvis.yml`), with one Let's Encrypt wildcard certificate. The certificate is
issued over Route 53 DNS, so nothing is opened to the internet, and the names only resolve at home
(Pi-hole) and on Tailscale.

| Name | Goes to |
|---|---|
| ha | Home Assistant, Jarvis :8123 |
| todo, homebase, dashboard, cludstok | Jarvis :3000, :8200, :8080, :3001 |
| grafana, kuma, prometheus | Pi 5 :3000, :3001, :9090 |
| pihole, pihole2 | 192.168.4.48, 192.168.4.27 |

To add a name: add a line to `caddy_sites`, then `ansible-playbook playbooks/site.yml -K --limit jarvis`.
No DNS change is needed.

### Setup

1. **Route 53 user for certificates** (from this folder):
   ```bash
   ZONE=$(aws route53 list-hosted-zones-by-name --dns-name christeater.com \
     --query "HostedZones[0].Id" --output text | sed 's|/hostedzone/||')
   aws cloudformation deploy --region us-east-2 --stack-name homelab-caddy-dns \
     --template-file aws/caddy-dns.yml --capabilities CAPABILITY_NAMED_IAM \
     --parameter-overrides HostedZoneId=$ZONE
   aws iam create-access-key --user-name homelab-caddy-dns
   ```
2. **Secrets:** `EDITOR="code --wait" ansible-vault edit inventory/group_vars/all/secrets.yml` and add
   `caddy_aws_access_key_id` and `caddy_aws_secret_access_key` from step 1.
3. **Home Assistant must trust Caddy.** In `/home/cteater/homeassistant/config/configuration.yaml`, the
   `http:` section needs Jarvis's address in `trusted_proxies` (keep any entries already there):
   ```yaml
   http:
     use_x_forwarded_for: true
     trusted_proxies:
       - 127.0.0.1        # tailscale serve
       - ::1
       - 192.168.4.54     # Caddy
   ```
   Then restart Home Assistant (Settings > System > Restart).
4. **Primary Pi-hole answers the lab names.** Check for existing custom lines first; if this prints
   anything other than `[]`, add the new line to that list instead of replacing it:
   ```bash
   ssh ttr@192.168.4.48 'sudo pihole-FTL --config misc.dnsmasq_lines'
   ssh ttr@192.168.4.48 "sudo pihole-FTL --config misc.dnsmasq_lines '[\"address=/lab.christeater.com/192.168.4.54\"]'"
   ```
   The backup Pi-hole gets the same setting from Ansible.
5. **Apply:**
   ```bash
   ansible-playbook playbooks/site.yml -K --limit jarvis,pi400,pi5
   ```
   The first run builds the Caddy image on Jarvis, which takes a few minutes.
6. **Tailscale names away from home:** Tailscale admin console > DNS > Nameservers > Add nameserver >
   Custom: `192.168.4.48`, turn on **Restrict to domain**, domain `lab.christeater.com`. Add `192.168.4.27`
   the same way.
7. **Check:** `dig +short ha.lab.christeater.com @192.168.4.48` prints `192.168.4.54`, and
   `https://ha.lab.christeater.com` opens with a valid certificate. If not, run
   `ssh cteater@192.168.4.54 'docker logs caddy --tail 30'`.

## Phase 5: morning video briefing

`roles/briefing` builds a ~1-minute narrated video on Jarvis every morning at 7:15 and puts a
"Morning video" link on the Second Brain Today tab. It covers last night's backup, anything down or
low on disk (from Prometheus on the Pi 5), anything the overnight self-heal fixed, today's top 3
tasks, open agent questions and a lunch pick. Videos live in a private Second Brain bucket and
delete themselves after 14 days.

| Piece | Where |
|---|---|
| Lab check, narration (Piper), slides + video (ffmpeg), upload | `/usr/local/bin/homelab-briefing` on Jarvis |
| Script, storage, the Today-tab link | Second Brain API (`/briefing/*`, PRD F12) |

### Setup

1. Deploy Second Brain first (`sam deploy`, then `npm run web:deploy`); it creates the video bucket.
2. Put the stack's `ApiUrl` in `briefing_api_url` in `inventory/host_vars/jarvis.yml`.
3. **Secrets:** `EDITOR="code --wait" ansible-vault edit inventory/group_vars/all/secrets.yml` and add
   `briefing_sb_api_key` (the same x-api-key the web page uses). Optional: an Uptime Kuma Push monitor
   ("Morning video", Heartbeat Interval `90000`) and its URL as `briefing_kuma_push_url`.
4. **Install and make one now:**
   ```bash
   ansible-playbook playbooks/site.yml -K --limit jarvis
   ssh cteater@192.168.4.54 'sudo systemctl start homelab-briefing; sudo journalctl -u homelab-briefing -n 20 --no-pager'
   ```
   Then open the Today tab. To render without uploading: `sudo homelab-briefing --dry-run --out /tmp`.

### Post-its from the lab

Anything worth knowing that needs no answer can go on the Second Brain Today tab's post-it board:
`sudo homelab-note "Restarted Uptime Kuma after it hung"` (add `--days 2` to change the default 7-day
life). The morning job also sticks one note whenever something is down, low on disk, or the backup
failed, so it's still there after you've watched the video. Future self-heal scripts should use it too.

## Later

- Restart-and-verify: a pre-dawn check that restarts failed services, re-checks 10 minutes later,
  writes what it fixed to `/var/lib/homelab-briefing/fixed.json` (the morning video reads it) and
  alerts the phone only for what's still broken
- Disk-space keeper: hold free space above a threshold on Jarvis and the Pis; stage cleanups and ask
  before deleting anything

- Back up the Pi 5 (Grafana, Uptime Kuma) and the primary Pi-hole
- Bring Jarvis fully under Ansible
- Move Uptime Kuma checks to the new names
