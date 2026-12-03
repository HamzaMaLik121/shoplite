# ShopLite — Multi-Service DevOps Project

A containerized multi-service application deployed on AWS EC2 using Docker, Amazon ECR, GitHub Actions, and Nginx reverse proxy.

## Architecture

ShopLite consists of five containers:

| Container | Technology | Purpose |
|---|---|---|
| Frontend | React / Nginx | Web application and reverse proxy |
| Catalog | Node.js | Catalog API |
| Inventory | Go | Inventory API |
| Orders | Java / Spring Boot | Orders API |
| PostgreSQL | PostgreSQL 17 | Database |

### Docker Network Architecture

```text
                    Browser
                       |
                    Port 80
                       |
                +--------------+
                |   Frontend   |
                |     Nginx    |
                +--------------+
                       |
                 frontend-net
                /      |       \
           Catalog  Inventory  Orders
                \      |       /
                 backend-net
                   (internal)
                       |
                  PostgreSQL
```

- Frontend connects only to `frontend-net`.
- Catalog, Inventory, and Orders connect to both networks.
- PostgreSQL connects only to `backend-net`.
- `backend-net` is an internal Docker network.
- Only the frontend publishes a host port: `80`.
- PostgreSQL uses persistent Docker volume storage.

## Technology Stack

- Docker and Docker Compose
- AWS EC2
- Amazon Elastic Container Registry (ECR)
- GitHub Actions
- GitHub Actions OIDC authentication
- Nginx reverse proxy
- Node.js, Go, Java, React
- PostgreSQL
- Trivy image scanning

## AWS Deployment

| Setting | Value |
|---|---|
| AWS Region | `us-east-1` |
| ECR Repository | `shoplite` |
| EC2 Operating System | Ubuntu |
| Deployment Directory | `/opt/shoplite` |
| Application Port | `80` |

Images are stored in Amazon ECR and deployed to EC2 using GitHub Actions.

GitHub Actions authenticates to AWS through OIDC rather than storing long-lived AWS access keys in GitHub secrets.

Images are tagged using Git commit SHA values to support traceable deployments.

## Reverse Proxy Routes

Nginx routes incoming requests to the appropriate backend service.

| Route | Backend |
|---|---|
| `/api/catalog/` | `catalog:3000` |
| `/api/inventory/` | `inventory:8081` |
| `/api/orders/` | `orders:8082` |
| `/health` | Frontend health check |

## Health Checks

The following endpoints are available:

```text
/api/catalog/health
/api/inventory/health
/api/orders/health
/health
```

## Deployment Verification

The EC2 deployment has been tested.

| Verification | Result |
|---|---|
| Frontend container health | Healthy |
| Nginx configuration test | Passed |
| Frontend health endpoint | HTTP 200 |
| Catalog health endpoint | HTTP 200 |
| Inventory health endpoint | HTTP 200 |
| Orders health endpoint | HTTP 200 |
| Backend network isolation | Verified |
| PostgreSQL network placement | Verified |
| Only frontend host port published | Verified |

See [`docs/evidence/phase2.md`](docs/evidence/phase2.md) for deployment verification details.

## Repository Structure

```text
shoplite/
├── .github/
│   └── workflows/
│       ├── ci.yml
│       └── deploy.yml
├── frontend/
├── catalog-service/
├── inventory-service/
├── order-service/
├── db/
│   └── init.sql
├── scripts/
│   ├── up.sh
│   ├── down.sh
│   ├── push.sh
│   └── deploy.sh
├── docs/
│   └── evidence/
│       ├── phase1-tests.md
│       └── phase2.md
└── README.md
```

## Running Locally

Requirements:
- Docker
- Docker Compose

Start the application:

```bash
./scripts/up.sh
```

Stop the application:

```bash
./scripts/down.sh
```

## Security Notes

- Backend services are not directly published to host ports.
- PostgreSQL is isolated on an internal Docker network.
- GitHub Actions uses OIDC for AWS authentication.
- EC2 uses an IAM role to pull images from ECR.
- Application environment variables are kept outside the repository.

**Never commit `.env`, private SSH keys, AWS credentials, or other secrets.**

## Project Status

The application is deployed on AWS EC2. Frontend health, reverse proxy routing, backend health endpoints, and Docker network architecture have been verified.

Further evidence and remaining assignment checks are tracked in `docs/evidence/`.

## Kubernetes

Manifests live in `k8s/` (one file per component). Namespace: `shoplite`.

**1. Prepare the cluster** (kind + Calico, so NetworkPolicies are enforced)

    kind create cluster --name shoplite --config kind-shoplite.yaml --image kindest/node:v1.31.2
    kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/v3.28.2/manifests/calico.yaml
    kubectl -n kube-system rollout status ds/calico-node --timeout=180s
    export FRONTEND=$(docker inspect -f '{{.NetworkSettings.Networks.kind.IPAddress}}' shoplite-worker):30080

**2. Create the Secrets** (real values never go in Git; shapes are in `docs/secrets.example.yaml`)

    kubectl apply -f k8s/00-namespace.yaml
    kubectl -n shoplite create secret generic shoplite-db \
      --from-literal=POSTGRES_USER=shop --from-literal=POSTGRES_PASSWORD='<password>' \
      --from-literal=POSTGRES_DB=shopdb --from-literal=DB_USER=shop --from-literal=DB_PASSWORD='<password>'
    kubectl -n shoplite create secret docker-registry ecr-pull \
      --docker-server=418059030300.dkr.ecr.us-east-1.amazonaws.com --docker-username=AWS \
      --docker-password="$(aws ecr get-login-password --region us-east-1)"

The `ecr-pull` password expires after 12 hours. To recreate it:

    kubectl -n shoplite delete secret ecr-pull
    kubectl -n shoplite create secret docker-registry ecr-pull \
      --docker-server=418059030300.dkr.ecr.us-east-1.amazonaws.com --docker-username=AWS \
      --docker-password="$(aws ecr get-login-password --region us-east-1)"

**3. Deploy**

    kubectl apply -f k8s/
    kubectl get pods -n shoplite -w

**4. Open the shop**

On the VM: `http://$FRONTEND`. From a laptop:

    ssh -N -L 8080:<FRONTEND-IP>:30080 ubuntu@<VM-IP>

then browse to http://localhost:8080.

**5. Tests**

    ./scripts/k8s-tests.sh      # writes docs/evidence/k8s-tests.md

**6. Tear down**

    kubectl delete namespace shoplite
    kind delete cluster --name shoplite

## Kubernetes Part 2: load balancing, autoscaling, backups

One command sets everything up (MetalLB, Traefik as a LoadBalancer, metrics-server, the manifests):

    ./scripts/part2-up.sh

- **Load balancer:** MetalLB gives Traefik an EXTERNAL-IP from the pool in `k8s/metallb/`. The Ingress `shoplite` sends host `shoplite.test`, path `/`, to the frontend. No ShopLite Service has a node port.
- **Open the shop on the VM:** the script adds `<EXTERNAL-IP> shoplite.test` to `/etc/hosts`. From a laptop: `ssh -N -L 8080:<EXTERNAL-IP>:80 user@VM`, add `127.0.0.1 shoplite.test` to the laptop's hosts file, then open http://shoplite.test:8080
- **metrics-server:** installed by the script with `--kubelet-insecure-tls` (needed on kind). Check with `kubectl top pods -n shoplite`.
- **Autoscaling:** `k8s/60-hpa.yaml` has one HPA each for frontend, catalog, inventory and orders (2 to 5 Pods, 60% CPU, 60 s scale-down window). There is no HPA for Postgres: extra Pods would each be a separate database with its own volume, not copies of one, so scaling a database needs replication, not more Pods.
- **Load test:** edit `TARGET_URL` in `k8s/70-loadgen.yaml`, run `kubectl apply -f k8s/`, then `kubectl scale deployment loadgen -n shoplite --replicas=1`, watch with `kubectl get hpa -n shoplite -w`, and stop with `--replicas=0`.
- **Backups:** the CronJob `db-backup` runs at 02:00 Asia/Karachi, writes `shopdb-<date>-<time>.sql.gz` to the `db-backups` PVC and keeps the newest 7. Trigger by hand: `kubectl create job --from=cronjob/db-backup db-backup-now -n shoplite`. Restore check: `kubectl apply -f k8s/ops/restore-check.yaml` (loads the newest dump into `restore_check` and compares the `orders` counts).
- **Tests:** `./scripts/part2-tests.sh` writes `docs/evidence/part2-tests.md`.

## Helm chart

`charts/shoplite/` installs everything in `k8s/` plus the Part 2 objects (HPAs, Ingress, NetworkPolicies, load generator, nightly backup). The Secrets are still created by hand, and MetalLB, Traefik and metrics-server are cluster add-ons installed once by `scripts/part2-up.sh`.

    kubectl create namespace shoplite
    kubectl -n shoplite create secret generic shoplite-db ...   # as in the Kubernetes section
    helm lint charts/shoplite -f charts/shoplite/values-local.yaml
    helm install shoplite charts/shoplite -n shoplite -f charts/shoplite/values-local.yaml --wait
    helm upgrade shoplite charts/shoplite -n shoplite -f charts/shoplite/values-local.yaml --set hpa.maxReplicas=4
    helm rollback shoplite 1 -n shoplite

Values: image repository and tag per service, `imagePullSecret.enabled`, `hpa.*`, `*.resources`, `ingress.className` and `ingress.host`, `backup.schedule` and `backup.keep`, `loadgen.*`. `values-local.yaml` holds the settings for the local kind cluster (local images, no pull Secret).
