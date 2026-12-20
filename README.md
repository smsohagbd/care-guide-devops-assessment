# Care Guide DevOps Assessment — Production-Ready Web Service

A small web service taken end to end: containerized, tested, scanned,
deployed by CI/CD to AWS EC2 (Terraform), run on Kubernetes, and observed
with a full Prometheus / Grafana / Loki stack.

**Author:** Sohag Hossain — Linux & DevOps Engineer
**Stack:** Python (standard library only), Docker, GitHub Actions, GHCR,
Terraform, Kubernetes, Prometheus, Grafana, Loki, Grafana Alloy,
Node Exporter, cAdvisor.

---

## Prerequisites

- Docker with the Compose plugin (`docker compose version`)
- Python 3.12+ (only for running tests outside Docker)
- `kubectl` + a local cluster (kind / minikube / k3d) for Step 4
- Terraform >= 1.9 and an AWS account for Step 3 (Free Tier is enough)

## Quick start (Step 1)

```bash
docker compose up --build
curl localhost:8080/          # {"message": "Hello from DevOps Task!", ...}
curl localhost:8080/health    # {"status": "ok", ...}
curl localhost:8080/metrics   # Prometheus text format
```

The app reads all configuration from environment variables
(`PORT`, `APP_NAME`, `APP_VERSION`, `ENVIRONMENT`, `LOG_LEVEL`), emits
structured JSON logs to stdout, and shuts down gracefully on SIGTERM.

Final image: `python:3.13.13-alpine3.23`, multi-stage, non-root
(uid 10001), HEALTHCHECK, OCI labels.
**Image size:** 45.3MB
`docker images care-guide-service` and record the size here
(expected roughly 50 MB; Alpine + stdlib-only app)._

### Tests

```bash
pip install -r requirements-dev.txt
pytest -q --cov=app --cov-report=term-missing
ruff check app tests
shellcheck scripts/system_health.sh
```

## Observability stack (Step 5)

```bash
cp .env.example .env        # set GRAFANA_ADMIN_PASSWORD
docker compose -f docker-compose.monitoring.yml up -d
open http://localhost:3000  # Grafana (only exposed port)
```

Generate some traffic so the dashboards have data:

```bash
docker compose -f docker-compose.monitoring.yml exec app \
  python -c "import urllib.request; [urllib.request.urlopen('http://localhost:8080/') for _ in range(50)]"
```

What runs: the app, **Prometheus** (scrapes app `/metrics`, Node Exporter,
cAdvisor; 7-day retention), **Grafana** (datasources and three dashboards
provisioned as code from `monitoring/grafana/`), **Loki** (7-day
retention), **Grafana Alloy** (discovers all Docker containers, parses the
app's JSON logs, ships to Loki), **Node Exporter** (host metrics) and
**cAdvisor** (per-container metrics). All image versions are pinned.
Only Grafana is exposed to the host; everything else stays on the
internal `monitoring` network. Grafana admin credentials come from
environment variables, never hardcoded.

Dashboards (provisioned, in the "Care Guide" folder):

- **Application** — request rate by path, error rate, latency
  p50/p95/p99, and a Loki logs panel next to the metrics.
- **Host** — CPU, memory, disk by mount, network throughput.
- **Containers** — per-container CPU, memory, and memory vs. limit.

> **Screenshots from a local run:**
> `docs/screenshots/application.png`, `docs/screenshots/host.png`,
> `docs/screenshots/containers.png`
>
> ![Application dashboard](docs/screenshots/application.png)
> ![Host dashboard](docs/screenshots/host.png)
> ![Containers dashboard](docs/screenshots/containers.png)

### "An error spike appears on the Application dashboard. How do you find the cause?"

1. On the **Application** dashboard, note when the error rate spiked and
   whether latency rose with it (slow dependency) or errors jumped alone
   (bad deploy / bad input).
2. Read the **Loki logs panel** in the same view, filtered to the spike
   window. Because logs are JSON, filter precisely:
   `{container=~".*app.*"} | json | status >= 400` — the `path` and
   `status` fields show which endpoint is failing.
3. Check the **Containers** dashboard: memory near its limit or CPU
   saturation points at resource exhaustion (and the
   `ContainerMemoryNearLimit` alert should already have fired).
4. Check the **Host** dashboard for disk/CPU pressure from neighbours.
5. Correlate with deploys: the image tag is the git SHA, so the failing
   version maps to an exact commit. If the spike started at a deploy,
   roll back first (below), investigate after.

### Alerting

Five Prometheus rules live in `monitoring/prometheus/alert.rules.yml`.
Reasoning: page on symptoms users feel, warn early on slow-burn
exhaustion, and use `for:` durations to ignore flaps.

| Alert | Condition | For | Why this threshold |
|---|---|---|---|
| AppInstanceDown | `up == 0` | 1m | Users affected now; 1m only guards scrape flaps |
| HighErrorRate | errors > 5% of requests | 5m | User-visible, not total outage; avoids one-blip pages |
| HostDiskUsageHigh | disk > 80% | 10m | Leaves time to clean up before writes fail at 100% |
| ContainerMemoryNearLimit | memory > 85% of limit | 5m | Next spike risks OOMKill; sustained = trend |
| HighRequestLatencyP95 | p95 > 500ms | 5m | Service normally answers in ms; 500ms is felt |

### Log label choices

Only `container` and `level` are Loki labels. High-cardinality fields
(`path`, `status`, `duration_ms`) stay in the JSON log line and are
filtered at query time (`| json | path="/health"`). Labels are indexed;
putting paths or IDs in labels would explode the index — this is the
single most common Loki mistake.

### Host access granted to exporters (and why)

- **Node Exporter** mounts the host root filesystem read-only
  (`/:/host:ro,rslave`, `pid: host`) — host CPU/memory/disk cannot be
  measured from inside a container namespace otherwise.
- **cAdvisor** runs privileged with read-only mounts of `/`, `/sys`,
  `/var/lib/docker` and `/dev/kmsg` — upstream requirement for reading
  cgroup statistics per container.
- **Alloy** mounts `/var/run/docker.sock` read-only for container
  discovery and log tailing. This is powerful (the socket is effectively
  root-equivalent), so in production I would prefer a socket proxy with
  read-only API filtering, or node-level log collection without Docker.

## CI/CD (Step 2)

- **`.github/workflows/ci.yml`** — on every pull request: ruff lint,
  pytest with coverage (report uploaded as an artifact), hadolint,
  shellcheck, image build, and a **Trivy scan that fails the pipeline on
  CRITICAL vulnerabilities**.
- **`.github/workflows/cd.yml`** — on push to `main` or a `v*.*.*` tag:
  multi-arch build (`linux/amd64` + `linux/arm64`) with layer caching,
  tagged with the **commit SHA** and the **semantic version** (from the
  `VERSION` file / git tag — never `latest` alone), pushed to **GHCR**
  using the built-in `GITHUB_TOKEN` (no long-lived registry password).
- **Deploy job** (opt-in, see below): SSH to the EC2 instance, pull the
  new SHA tag, restart the container, smoke-test `/health`, and
  **automatically roll back** to the previous tag if the smoke test
  fails. The previous tag is recorded in `/opt/care-guide/current_tag`.

> **Deploy evidence:** link/screenshot of a
> **CI/CD evidence:** green CI and CD runs are in the Actions tab;
> the image is published to GHCR as `1.0.0` and `sha-<commit>` tags.
> The EC2 deploy job is opt-in (`DEPLOY_ENABLED`) and was not run
> against a live EC2 instance for this submission.
### Secrets and variables

No secrets are hardcoded anywhere in this repository.

| Name | Kind | Purpose |
|---|---|---|
| `GITHUB_TOKEN` | built-in | Push images to GHCR (packages: write) |
| `DEPLOY_ENABLED` | variable | Set to `true` to enable the EC2 deploy job |
| `EC2_HOST` | secret | EC2 public IP / DNS |
| `EC2_USER` | secret | SSH user (`ec2-user` on Amazon Linux) |
| `EC2_SSH_KEY` | secret | Private key for the deploy key pair |
| `GRAFANA_ADMIN_PASSWORD` | local `.env` | Grafana admin (local stack only) |

For AWS itself I would prefer GitHub OIDC federation over long-lived
access keys; this pipeline needs no AWS keys at all because deployment is
SSH-based and the instance pulls a public GHCR image.

## Infrastructure as Code (Step 3, Terraform)

```bash
cd terraform
cp backend.hcl.example backend.hcl     # your S3 state bucket
cp envs/staging.tfvars.example staging.tfvars
terraform init -backend-config=backend.hcl
terraform fmt -check
terraform validate
terraform plan  -var-file=staging.tfvars
terraform apply -var-file=staging.tfvars   # Free Tier t3.micro
terraform output app_url
curl "$(terraform output -raw health_url)"
terraform destroy -var-file=staging.tfvars # destroy after testing
```

What it provisions: one EC2 instance (Amazon Linux 2023, encrypted root
volume, IMDSv2 required) in the default VPC; a security group opening
**only** the app port (SSH only if you pass a restricted CIDR); an IAM
instance profile scoped to writing **its own** CloudWatch log group plus
SSM core (so you can debug via Session Manager with no SSH port open);
user-data that installs Docker and runs the container with the `awslogs`
driver shipping to CloudWatch Logs with a defined retention period.
State lives in **S3 with locking**; `staging`/`production` are variable
files, so the same code provisions both. No static access keys anywhere.

> **Note:** the Terraform configuration is complete and validated
> with `terraform fmt`/`validate`; it was not applied to a live AWS
> account for this submission, so no apply output is claimed here.

## Kubernetes (Step 4)

```bash
kind create cluster --name care-guide
docker build -t care-guide-service:1.0.0 .
kind load docker-image care-guide-service:1.0.0 --name care-guide
# If using the local image, set image: care-guide-service:1.0.0 in k8s/deployment.yaml
kubectl apply -k k8s/
kubectl -n care-guide get pods,svc,hpa
kubectl -n care-guide port-forward svc/care-guide-app 8080:80
curl localhost:8080/health
```

Manifests (`k8s/`): Namespace, ConfigMap, Deployment (**2 replicas**,
rolling update `maxUnavailable: 0`, liveness + readiness probes on
`/health`, CPU/memory requests and limits, non-root + read-only root
filesystem + dropped capabilities + seccomp), ClusterIP Service, Ingress
(nginx class, host `care-guide.local`; port-forward is the documented
alternative), and a CPU-based **HPA** (2–5 replicas at 70%).

The Secret is **not** committed: `k8s/secret.example.yaml` is a template
excluded from kustomization. Create the real one imperatively:

```bash
kubectl -n care-guide create secret generic care-guide-secret \
  --from-literal=API_KEY='<real-value>'
```

### Zero-downtime rolling update and rollback

```bash
# Deploy a new version (watch pods: new ones become Ready before old stop)
kubectl -n care-guide set image deployment/care-guide-app \
  app=ghcr.io/smsohagbd/care-guide-service:1.0.1
kubectl -n care-guide rollout status deployment/care-guide-app

# Roll back if anything looks wrong
kubectl -n care-guide rollout undo deployment/care-guide-app
kubectl -n care-guide rollout status deployment/care-guide-app
kubectl -n care-guide rollout history deployment/care-guide-app
```

> **Note:** manifests are complete under `k8s/`; the rollout/undo
> commands above are the exact commands to run on a local
> kind/minikube cluster. No rollout output is claimed here.

### How this changes on EKS

- **Ingress:** AWS Load Balancer Controller (ALB) instead of nginx,
  with ACM certificates and external-dns.
- **Images:** ECR with IRSA-scoped pull permissions; nodes pull via IAM,
  no image-pull secrets.
- **Secrets:** AWS Secrets Manager + External Secrets Operator (or CSI
  driver) instead of imperative `kubectl create secret`.
- **IAM:** IRSA (IAM Roles for Service Accounts) so pods get scoped AWS
  permissions without node-wide credentials.
- **Scaling:** Karpenter / Cluster Autoscaler for nodes; HPA stays, fed
  by metrics-server or Prometheus Adapter for custom metrics.
- **Observability:** kube-prometheus-stack Helm chart in-cluster, or
  Amazon Managed Prometheus/Grafana; logs to CloudWatch via Fluent Bit.
- **Availability:** spread replicas across AZs with topology spread
  constraints and a PodDisruptionBudget.

## Linux automation script (Step 6)

```bash
./scripts/system_health.sh                 # human-readable report
./scripts/system_health.sh --json          # machine-readable
./scripts/system_health.sh --cpu 90 --mem 85 --disk 80
echo $?                                     # 0 ok, 1 warning, 2 critical
./scripts/system_health.sh --help
```

Collects CPU, memory, disk for **all** mounted filesystems, load average
and the top 5 processes by memory; appends a timestamped line to
`health_log.txt` with size-based rotation (1 MiB, one backup); prints
`[WARNING]`/`[CRITICAL]` when thresholds are exceeded; `set -euo
pipefail` and shellcheck-clean. Scheduling examples:
`scripts/crontab.example` (every 5 minutes) and
`scripts/system-health.service` + `.timer` (systemd).

## Architecture

```mermaid
flowchart LR
    Dev[Developer] -->|push / PR| GH[GitHub]
    GH -->|PR: lint, test, hadolint, shellcheck, Trivy| CI[CI workflow]
    GH -->|push main| CD[CD workflow]
    CD -->|multi-arch image, SHA + semver tags| GHCR[(GHCR)]
    CD -->|SSH deploy + smoke test + auto-rollback| EC2[EC2 instance]
    TF[Terraform] -->|provisions| EC2
    EC2 -->|container logs| CW[CloudWatch Logs]
    GHCR -->|pull| EC2
    GHCR -->|pull| K8S[Kubernetes Deployment<br/>2 replicas, HPA, probes]
    subgraph Local observability
        APP[App /metrics + JSON logs]
        PROM[Prometheus] -->|scrape| APP
        PROM -->|scrape| NE[Node Exporter]
        PROM -->|scrape| CAD[cAdvisor]
        ALLOY[Grafana Alloy] -->|container logs| LOKI[Loki]
        GRAF[Grafana dashboards] --> PROM
        GRAF --> LOKI
    end
```

## Design decisions

- **Standard-library Python, no framework.** The service is three
  endpoints; a framework would add dependencies, image size and CVE
  surface for nothing. Every line is explainable, and the image stays
  small. Trade-off: no async framework features — irrelevant here.
- **Alpine over distroless.** Distroless is smaller and has no shell
  (better security), but Alpine keeps a shell for debugging during an
  assessment and still yields a small image. In production with a mature
  team I would choose distroless.
- **EC2 over ECS/EKS for the deploy target.** The task asks for EC2, and
  a single container does not justify cluster cost/complexity. The same
  image runs unchanged on Kubernetes (Step 4), so nothing is thrown away.
- **GHCR over Docker Hub/ECR.** No extra account, the built-in
  `GITHUB_TOKEN` authenticates pushes, and public images pull without
  credentials on EC2/kind. ECR would win if everything lived in AWS.
- **SHA + semver tags, never `latest` alone.** A SHA tag is immutable
  and maps a running container to an exact commit; semver is the
  human-readable release. Rollback is just "run the previous SHA tag".
- **Secrets:** GitHub secrets for deploy, environment variables locally,
  imperative Kubernetes Secret (template only in git), IAM roles instead
  of access keys on AWS.
- **Log labels:** only `container` + `level` (see above) to keep Loki's
  index small.

## Deployment and rollback strategy

1. Merge to `main` → CD builds and pushes `sha-<commit>` + semver tags.
2. Deploy job SSHes to EC2, records the current tag, pulls and starts
   the new tag, then smoke-tests `/health` for up to 30s.
3. Smoke test fails → the previous tag is restarted automatically and
   the workflow fails loudly. No human in the loop at 3am.
4. Manual rollback is the same move by hand:
   `docker run -d ... ghcr.io/smsohagbd/care-guide-service:sha-<old>`,
   or on Kubernetes `kubectl rollout undo`.
5. Terraform changes go through `plan` review; state locking prevents
   two applies racing.

## Security considerations

- Non-root containers everywhere, read-only root filesystems, all Linux
  capabilities dropped, `no-new-privileges`, seccomp RuntimeDefault on
  Kubernetes.
- Trivy gate in CI fails on CRITICAL CVEs; base images pinned to exact
  versions; all monitoring images pinned.
- No hardcoded secrets; `.env`, `backend.hcl`, real `secret.yaml` are
  git-ignored; templates show shape only.
- AWS: least-privilege IAM (own log group only), IMDSv2 required,
  encrypted EBS, security group opens only the app port, SSH optional
  and CIDR-restricted, SSM preferred.
- Network: only Grafana exposed locally; Prometheus/Loki/exporters are
  internal-only. Grafana sign-up and anonymous access disabled.
- Known trade-offs, documented above: Alloy's Docker socket and
  cAdvisor's privileged mode are required for local observability and
  would be tightened in production.

## AWS cost estimate (production, rough, ap-southeast-1)

| Item | Monthly |
|---|---|
| EC2 t3.small (on-demand) | ~$15 |
| EBS gp3 20 GB | ~$1.60 |
| CloudWatch Logs (ingest + storage, 30d) | ~$1–3 |
| Data transfer out (small) | ~$1 |
| S3 state bucket | < $0.10 |
| **Total** | **~$19–21 / month** |

Staging on t3.micro fits the Free Tier (~$0 for 12 months). EKS would
add ~$73/month for the control plane alone, which is why it is not the
default for one small service.

## What I would improve with more time

- Alertmanager routing alerts to Slack/Discord, with runbook links.
- kube-prometheus-stack on the cluster + Grafana dashboards for pods.
- OpenTelemetry tracing (Tempo) to follow a request end to end.
- Helm chart with staging/production values instead of raw manifests.
- Cosign image signing + SBOM generation in the pipeline.
- Ansible playbook for server hardening and health-script deployment.
- Blue/green or canary deploys behind an ALB instead of in-place restart.
- A real domain with HTTPS (ACM/Let's Encrypt) in front of the service.

## AI tools note

AI tools were used during this task, as the brief allows: an AI
assistant helped draft and review parts of the code, configuration and
documentation. Every part was reviewed, tested locally where possible,
and I can explain the design decisions and how each component works.
