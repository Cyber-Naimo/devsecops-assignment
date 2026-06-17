# Docker Multi-Host Infrastructure

## What This Is

Two Linux servers running as a Docker Swarm cluster.
Containers on different servers talk to each other by name (not IP).
Service discovery via Consul (HTTPS only).
Mac controls remote Docker securely over TLS.
Everything automated with Terraform and Ansible.
7 DevSecOps practices implemented on all services.

```
Your Mac
    |
    |  Port 2376 (TLS encrypted, mutual auth)
    |
Host 1: 10.245.0.11  (Swarm Manager)        Host 2: 10.245.0.12  (Swarm Worker)
  - nginx   (port 80)                          - backend (httpd, read-only fs)
  - consul  (port 8501 HTTPS)
  - redis   (non-root user)
    |                                               |
    +------- app-network (overlay, VXLAN encrypted)-------+
         containers find each other by NAME not IP
```

---

## IMPORTANT: Run These 3 Exports Every New Terminal

> Without these, docker and terraform commands run locally, not on the server.

```bash
export DOCKER_HOST=tcp://10.245.0.11:2376
export DOCKER_TLS_VERIFY=1
export DOCKER_CERT_PATH=~/.docker/certs
```

Check it works:
```bash
docker node ls
```

Expected:
```
HOSTNAME          STATUS    MANAGER STATUS
dnf-olms-dba-01   Ready     Leader     <- Host 1
dnf-olms-app-01   Ready               <- Host 2
```

If you see both nodes: ready. If error: re-run the 3 exports above.

---

## STEP 1 — Deploy with Terraform

```bash
# Set env vars first (see above)
cd ~/project/docker-platform/terraform/
```

First time only:
```bash
terraform init
```

Preview (no changes made):
```bash
terraform plan
```

Deploy everything:
```bash
terraform apply -auto-approve
```

Verify all 4 services show 1/1:
```bash
docker service ls
```

Expected:
```
NAME      REPLICAS   IMAGE                     PORTS
backend   1/1        httpd@sha256:...
consul    1/1        hashicorp/consul@sha256:  *:8501->8501/tcp
nginx     1/1        nginx@sha256:...          *:80->80/tcp
redis     1/1        redis@sha256:...
```

After terraform apply, apply security capability drops:
```bash
# nginx — drop dangerous caps, keep SETUID/SETGID for worker process privilege drop
docker service update \
  --cap-drop SYS_ADMIN --cap-drop NET_ADMIN --cap-drop SYS_PTRACE \
  --cap-drop MKNOD --cap-drop SYS_MODULE --cap-drop SYS_RAWIO \
  nginx

# redis — drop all caps (needs none)
docker service update --cap-drop ALL redis

# backend — drop all caps, add only NET_BIND_SERVICE for port 80
docker service update --cap-drop ALL --cap-add NET_BIND_SERVICE backend
```

What Terraform deployed:
| Resource | What it does |
|----------|-------------|
| app-network | Encrypted VXLAN overlay network across both servers |
| nginx | Web server pinned to Host 1, port 80, SHA256 image |
| backend | App server on Host 2, read-only filesystem, tmpfs for logs |
| redis | Cache, runs as non-root user (uid 999), SHA256 image |
| consul | Service discovery, HTTPS-only port 8501, SHA256 image |

---

## STEP 2 — Register Services with Consul

Run after every terraform apply (Consul starts fresh each time):

```bash
CA=~/project/docker-platform/tls/ca.pem

curl --cacert $CA -s -X PUT https://10.245.0.11:8501/v1/agent/service/register \
  -H "Content-Type: application/json" \
  -d '{"Name":"nginx","ID":"nginx-1","Address":"nginx","Port":80,"Tags":["web","frontend"]}' \
  && echo "nginx registered"

curl --cacert $CA -s -X PUT https://10.245.0.11:8501/v1/agent/service/register \
  -H "Content-Type: application/json" \
  -d '{"Name":"redis","ID":"redis-1","Address":"redis","Port":6379,"Tags":["cache","database"]}' \
  && echo "redis registered"

curl --cacert $CA -s -X PUT https://10.245.0.11:8501/v1/agent/service/register \
  -H "Content-Type: application/json" \
  -d '{"Name":"backend","ID":"backend-1","Address":"backend","Port":80,"Tags":["api","backend"]}' \
  && echo "backend registered"
```

Verify all 3 registered:
```bash
curl --cacert ~/project/docker-platform/tls/ca.pem \
  https://10.245.0.11:8501/v1/catalog/services
```

Expected:
```json
{
    "backend": ["api","backend"],
    "consul":  [],
    "nginx":   ["web","frontend"],
    "redis":   ["cache","database"]
}
```

Note: consul shows [] — correct, Consul does not tag itself.

---

## STEP 3 — Verify Everything

### 3a. Nginx reachable
```bash
curl http://10.245.0.11
```
Expected: nginx welcome page HTML.

### 3b. Cross-host container DNS (Host 1 container resolves Host 2 container)
```bash
ssh -i ~/.ssh/docker_infra_rsa admin-dnf@10.245.0.11
```
```bash
NGINX_ID=$(sudo docker ps --filter name=nginx --format '{{.ID}}')
sudo docker exec $NGINX_ID getent hosts redis
sudo docker exec $NGINX_ID getent hosts backend
exit
```
Expected: both lines return an overlay IP address.
This proves nginx (Host 1) resolves redis and backend (Host 2) by name over the encrypted overlay.

### 3c. Consul DNS from Mac
```bash
dig @10.245.0.11 -p 8600 nginx.service.consul
```
Expected: ANSWER SECTION with a result.

### 3d. Consul API (HTTPS)
```bash
curl --cacert ~/project/docker-platform/tls/ca.pem \
  https://10.245.0.11:8501/v1/catalog/services
```

### 3e. Consul UI in browser
Open: https://10.245.0.11:8501
Browser shows cert warning (self-signed) — click Advanced then Proceed.
You will see 4 services in the UI.

### 3f. Confirm HTTP is dead (security)
```bash
curl --max-time 3 http://10.245.0.11:8500
```
Expected: Connection refused. Correct — HTTP disabled.

### 3g. Verify capability drops
```bash
docker service inspect nginx --format '{{json .Spec.TaskTemplate.ContainerSpec.CapabilityDrop}}'
docker service inspect redis --format '{{json .Spec.TaskTemplate.ContainerSpec.CapabilityDrop}}'
docker service inspect backend --format '{{json .Spec.TaskTemplate.ContainerSpec.CapabilityDrop}}'
```
Expected: nginx shows 6 dropped caps, redis/backend show ["CAP_ALL"].

### 3h. Verify overlay encryption
```bash
docker network inspect app-network --format '{{json .Options}}'
```
Expected: `{"com.docker.network.driver.overlay.vxlanid_list":"...","encrypted":""}` — the "encrypted" key confirms VXLAN traffic is encrypted.

### 3i. Verify Swarm autolock
```bash
docker swarm unlock-key
```
Expected: shows the unlock key. This means the Swarm is locked — if the manager restarts, you must run `docker swarm unlock` with the saved key.

---

## STEP 4 — Full Reset (Destroy and Redeploy)

```bash
cd ~/project/docker-platform/terraform/

# Remove all services and network
terraform destroy -auto-approve

# Check clean
docker service ls   # should be empty

# Recreate everything
terraform apply -auto-approve

# Apply cap-drops (repeat from STEP 1)

# Re-register Consul (repeat STEP 2)
```

Note: terraform destroy/apply manages services and the overlay network only.
The Swarm cluster (nodes joined together) is NOT removed by terraform destroy.

---

## DevSecOps — 7 Security Practices Implemented

### 1. Image Pinning (SHA256 digests)
All images use `image@sha256:...` instead of `:latest` or `:tag`.

Why: a tag like `nginx:alpine` can silently change to a different (malicious) image. A SHA256 digest is immutable — the exact same bytes every time.

See: [terraform/variables.tf](terraform/variables.tf)

### 2. Resource Limits
Every service has CPU and memory limits:
- nginx, redis, backend: 0.5 CPU / 256 MB limit, 0.1 CPU / 64 MB reservation
- consul: 0.5 CPU / 512 MB limit (needs more memory)

Why: without limits, one misbehaving container can starve all others on the host (denial-of-service by resource exhaustion).

### 3. Health Checks
Every service has a health check:
- nginx: `wget -qO- http://localhost/` every 15s
- redis: `redis-cli ping` every 10s
- backend: `wget -qO- http://localhost/` every 15s
- consul: `wget --no-check-certificate -qO- https://localhost:8501/v1/status/leader` every 15s

Why: Swarm automatically restarts unhealthy containers. Without health checks, a crashed process inside a running container goes undetected.

### 4. Non-Root Container User
Redis runs as user `redis` (uid 999), not root.

Why: if an attacker exploits a vulnerability inside the container, they get uid 999 — not root. They cannot write to most filesystem paths or escalate privileges.

### 5. Read-Only Filesystem (backend)
Backend (httpd) has `read_only = true` with tmpfs mounts at:
- `/usr/local/apache2/logs` — httpd must write logs here
- `/tmp` — temporary files

Why: malware that achieves code execution cannot write a backdoor to disk. The container disk is read-only. Only the tmpfs paths (in RAM, ephemeral) are writable.

nginx: read-only skipped — nginx modifies `/etc/nginx/conf.d` at startup in Swarm mode, causing container cycling. Backend is the more valuable target (runs app code), so it gets this protection.

### 6. Linux Capability Dropping
Containers start with ~14 Linux capabilities by default. Most are unnecessary.

Applied after terraform apply:
```
nginx:   drop SYS_ADMIN, NET_ADMIN, SYS_PTRACE, MKNOD, SYS_MODULE, SYS_RAWIO
redis:   drop ALL
backend: drop ALL, add NET_BIND_SERVICE (needed for port 80)
consul:  runs as root for config — capabilities left at default (pinned image mitigates)
```

Why: capabilities like `SYS_ADMIN` let a container escape to the host. `SYS_PTRACE` lets it spy on other processes. Dropping them limits blast radius of container compromise.

nginx drops targeted set (not ALL) because nginx master process uses SETUID/SETGID to drop itself to worker user. Dropping those breaks nginx.

### 7. CIS Docker Benchmark (docker-bench-security)
Ran `docker/docker-bench-security` directly on the host (TLS blocks running it as a container).

Findings acted upon:
- **Overlay network encryption**: app-network created with `--opt encrypted` flag. VXLAN packets between Host 1 and Host 2 are now AES-encrypted at the network layer.
- **Swarm autolock**: enabled with `docker swarm update --autolock=true`. Manager's Raft encryption key is now protected — if the manager restarts, it cannot rejoin the swarm without the unlock key.

Unlock key saved at: `secrets/swarm-unlock-key.txt`

To unlock after manager restart:
```bash
docker swarm unlock
# paste key from secrets/swarm-unlock-key.txt
```

---

## Ansible — Fresh Server Setup (only for brand new servers)

Skip this section if servers are already configured.

```bash
cd ~/project/docker-platform/ansible/
```

Step A — Configure Docker + Firewall + TLS on both servers:
```bash
ansible-playbook -i inventory.ini docker-install.yml
```
Opens firewall ports, copies TLS certs, enables Docker TLS on port 2376.

Step B — Initialize Swarm:
```bash
ansible-playbook -i inventory.ini swarm-init.yml
```
Inits Swarm on Host 1, gets join token, joins Host 2 as worker, creates overlay network.

Step C — Register services with Consul:
```bash
ansible-playbook -i inventory.ini consul.yml
```
Registers nginx, redis, backend via HTTPS API.

---

## SSH Access

```bash
# Password login
ssh admin-dnf@10.245.0.11
# Enter your SSH password when prompted

# Key login (no password prompt)
ssh -i ~/.ssh/docker_infra_rsa admin-dnf@10.245.0.11
ssh -i ~/.ssh/docker_infra_rsa admin-dnf@10.245.0.12
```

---

## Firewall Ports

Port  | Protocol | Purpose                  | Host
------|----------|--------------------------|-------
22    | TCP      | SSH                      | Both
80    | TCP      | Nginx                    | Both
2376  | TCP      | Docker API (TLS only)    | Both
2377  | TCP      | Swarm manager            | Host 1
7946  | TCP/UDP  | Swarm node discovery     | Both
4789  | UDP      | Overlay (VXLAN)          | Both
8501  | TCP      | Consul HTTPS API + UI    | Host 1
8600  | UDP      | Consul DNS               | Host 1

---

## TLS Certificate Files

```
tls/
+-- ca.pem                  Certificate Authority (used by curl --cacert)
+-- ca-key.pem              CA private key (keep secret)
+-- server-cert.pem         Docker daemon cert (on Host 1 at /etc/docker/certs/)
+-- server-key.pem          Docker daemon private key (on Host 1)
+-- cert.pem                Mac client cert  -> ~/.docker/certs/
+-- key.pem                 Mac client key   -> ~/.docker/certs/
+-- consul-server-cert.pem  Consul HTTPS cert (on Host 1 at /etc/consul/certs/)
+-- consul-server-key.pem   Consul HTTPS private key (on Host 1)
```

---

## Security Summary

| Control | Implementation |
|---------|---------------|
| Docker API | TLS mutual auth, port 2376 only — plain 2375 never opened |
| Consul | HTTPS port 8501 only — HTTP 8500 disabled |
| Overlay network | VXLAN encrypted (AES) — inter-host container traffic unreadable |
| Swarm | Autolock enabled — Raft key protected at rest |
| Images | All pinned to SHA256 — supply chain tamper-proof |
| Resources | CPU + memory limits on all services — no runaway containers |
| Health checks | All services — Swarm auto-restarts unhealthy containers |
| Users | Redis runs non-root — attacker gets uid 999, not root |
| Filesystem | Backend read-only + tmpfs — malware cannot write to disk |
| Capabilities | Dangerous caps dropped on all services |
| SSH | Password + key both enabled |
| Firewall | Only required ports open |
| TLS minimum | TLSv1.2 |

---

## Common Errors

**Error: cert_path must not be specified**
Cause: DOCKER_CERT_PATH not set before running terraform.
Fix:
```bash
export DOCKER_HOST=tcp://10.245.0.11:2376
export DOCKER_TLS_VERIFY=1
export DOCKER_CERT_PATH=~/.docker/certs
terraform plan
```

**Error: This node is not a swarm manager**
Cause: DOCKER_HOST not set — terraform/docker running against local machine.
Fix: run the 3 exports above.

**Error: network with name app-network already exists**
Cause: terraform state lost after manual network recreation.
Fix:
```bash
NET_ID=$(docker network ls --filter name=app-network --format '{{.ID}}')
terraform import docker_network.app_network $NET_ID
terraform apply -auto-approve
```

**Consul returns empty {} after terraform apply**
Cause: Consul was recreated fresh — needs re-registration.
Fix: run STEP 2 again.

**Connection refused on terraform plan**
Cause: VPN disconnected or server down.
Fix: check VPN, then test: `ssh -i ~/.ssh/docker_infra_rsa admin-dnf@10.245.0.11`

**Manager restart — Swarm not rejoining**
Cause: autolock is enabled.
Fix:
```bash
docker swarm unlock
# paste key from secrets/swarm-unlock-key.txt
```
