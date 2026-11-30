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
   cp inventory/group_vars/all/secrets.example.yml inventory/group_vars/all/secrets.yml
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

## Phase 2 (next)

- Prometheus, Grafana and Uptime Kuma on the Pi 5, scraping node_exporter on every host
- Caddy on Jarvis for friendly names like `ha.home` and `todo.home`
- restic backups to S3
- Bring Jarvis fully under Ansible
