#!/usr/bin/env bash
# ShopLite Part 2: MetalLB + Traefik LoadBalancer + Ingress, metrics-server, HPAs, loadgen, nightly backup.
# Safe to re-run:  ./scripts/part2-up.sh
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(kubectl config current-context)" = "kind-shoplite" ] || { echo "Switch to the kind-shoplite context first"; exit 1; }
free -h | head -2
mkdir -p k8s/metallb k8s/ops docs/evidence

# ---------- 1. Edit the Part 1 manifests ----------
# frontend Service becomes ClusterIP (no node port); HPAs own the replica counts
sed -i '/^  type: NodePort$/d; /^      nodePort: 30080$/d' k8s/30-frontend.yaml
sed -i '/^  replicas: 2$/d' k8s/20-catalog.yaml k8s/21-inventory.yaml k8s/22-orders.yaml k8s/30-frontend.yaml
# resource sizes from the brief (init containers, which use cpu 10m, are left alone)
setres() { sed -i -E "/cpu: 10m/! s#^( *)resources: .*#\1resources: {requests: {cpu: $2, memory: $3}, limits: {cpu: $4, memory: $5}}#" "$1"; }
setres k8s/30-frontend.yaml  50m  64Mi  200m  128Mi
setres k8s/20-catalog.yaml   100m 128Mi 500m  256Mi
setres k8s/21-inventory.yaml 50m  32Mi  250m  64Mi
setres k8s/22-orders.yaml    250m 512Mi 1000m 768Mi
setres k8s/10-postgres.yaml  250m 256Mi 500m  512Mi

# ---------- 2. NetworkPolicies (rewritten) ----------
cat > k8s/50-network-policies.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: shoplite
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
# frontend port 80: only Pods in the traefik namespace
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend-from-traefik
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: frontend}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: traefik
      ports:
        - port: 80
---
# the load generator may reach the frontend on port 80
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-loadgen-to-frontend
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: frontend}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector:
            matchLabels: {app: loadgen}
      ports:
        - port: 80
---
# ...and loadgen may reach nothing else (plus DNS)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: loadgen-egress
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: loadgen}
  policyTypes: [Egress]
  egress:
    - to:
        - podSelector:
            matchLabels: {app: frontend}
      ports:
        - port: 80
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - {port: 53, protocol: UDP}
        - {port: 53, protocol: TCP}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-catalog
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: catalog}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {app: frontend}}
        - podSelector: {matchLabels: {app: orders}}
      ports:
        - port: 3000
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-inventory
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: inventory}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {app: frontend}}
        - podSelector: {matchLabels: {app: orders}}
      ports:
        - port: 8081
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-orders
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: orders}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {app: frontend}}
      ports:
        - port: 8082
---
# postgres: the three backends and the backup / restore Pods
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-postgres
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: postgres}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {app: catalog}}
        - podSelector: {matchLabels: {app: inventory}}
        - podSelector: {matchLabels: {app: orders}}
        - podSelector: {matchLabels: {app: db-backup}}
      ports:
        - port: 5432
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: postgres-no-egress
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: postgres}
  policyTypes: [Egress]
EOF

# ---------- 3. New manifests ----------
cat > k8s/40-ingress.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shoplite
  namespace: shoplite
spec:
  ingressClassName: traefik
  rules:
    - host: shoplite.test
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: frontend
                port:
                  number: 80
EOF

{
for d in frontend catalog inventory orders; do
cat <<EOF
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: $d
  namespace: shoplite
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: $d
  minReplicas: 2
  maxReplicas: 5
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 60
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 60
EOF
if [ "$d" = orders ]; then printf '    scaleUp:\n      stabilizationWindowSeconds: 120\n'; fi
echo '---'
done
} > k8s/60-hpa.yaml

cat > k8s/70-loadgen.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: loadgen-config
  namespace: shoplite
data:
  # catalog: /api/catalog/products   inventory: /api/inventory/stock/1   orders: /api/orders/orders
  TARGET_URL: http://frontend/api/catalog/products
  HOST_HEADER: shoplite.test
  CONCURRENCY: "30"
  DURATION: "900"
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: loadgen
  namespace: shoplite
spec:
  replicas: 0
  selector:
    matchLabels:
      app: loadgen
  template:
    metadata:
      labels:
        app: loadgen
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 65534
      containers:
        - name: loadgen
          image: busybox:1.37
          command: ["sh", "-c"]
          args:
            - |
              END=$(( $(date +%s) + DURATION ))
              echo "load: $TARGET_URL x$CONCURRENCY for ${DURATION}s"
              i=0
              while [ "$i" -lt "$CONCURRENCY" ]; do
                ( while [ "$(date +%s)" -lt "$END" ]; do
                    wget -q -T 5 --header "Host: $HOST_HEADER" -O /dev/null "$TARGET_URL" || true
                  done ) &
                i=$((i+1))
              done
              wait
              echo "load finished, idling"
              sleep 2147483647
          envFrom:
            - configMapRef:
                name: loadgen-config
          resources:
            requests: {cpu: 100m, memory: 32Mi}
            limits: {cpu: 500m, memory: 128Mi}
EOF

cat > k8s/80-db-backup.yaml <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: db-backups
  namespace: shoplite
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: db-backup
  namespace: shoplite
spec:
  schedule: "0 2 * * *"
  timeZone: "Asia/Karachi"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 2
      template:
        metadata:
          labels:
            app: db-backup
        spec:
          restartPolicy: Never
          securityContext:
            runAsNonRoot: true
            runAsUser: 70
            runAsGroup: 70
            fsGroup: 70
          containers:
            - name: db-backup
              image: postgres:17-alpine
              env:
                - {name: PGHOST, value: postgres}
                - {name: TZ, value: Asia/Karachi}
                - name: PGUSER
                  valueFrom:
                    secretKeyRef: {name: shoplite-db, key: POSTGRES_USER}
                - name: PGPASSWORD
                  valueFrom:
                    secretKeyRef: {name: shoplite-db, key: POSTGRES_PASSWORD}
                - name: PGDATABASE
                  valueFrom:
                    secretKeyRef: {name: shoplite-db, key: POSTGRES_DB}
              command: ["sh", "-c"]
              args:
                - |
                  set -e
                  TS=$(date +%Y-%m-%d-%H%M%S)
                  pg_dump -f /tmp/dump.sql
                  gzip -c /tmp/dump.sql > /backups/shopdb-$TS.sql.gz
                  rm -f /tmp/dump.sql
                  ls -1t /backups/shopdb-*.sql.gz | tail -n +8 | xargs -r rm -f
                  echo "backups kept:"; ls -l /backups
              resources:
                requests: {cpu: 50m, memory: 64Mi}
                limits: {cpu: 200m, memory: 128Mi}
              volumeMounts:
                - {name: backups, mountPath: /backups}
          volumes:
            - name: backups
              persistentVolumeClaim:
                claimName: db-backups
EOF

# restore check Job: run by hand (test 11), not applied by `kubectl apply -f k8s/`
cat > k8s/ops/restore-check.yaml <<'EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: restore-check
  namespace: shoplite
spec:
  backoffLimit: 0
  template:
    metadata:
      labels:
        app: db-backup
    spec:
      restartPolicy: Never
      securityContext:
        runAsNonRoot: true
        runAsUser: 70
        runAsGroup: 70
      containers:
        - name: restore
          image: postgres:17-alpine
          env:
            - {name: PGHOST, value: postgres}
            - name: PGUSER
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: POSTGRES_USER}
            - name: PGPASSWORD
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: POSTGRES_PASSWORD}
            - name: PGDATABASE
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: POSTGRES_DB}
          command: ["sh", "-c"]
          args:
            - |
              set -e
              F=$(ls -1t /backups/shopdb-*.sql.gz | head -1)
              echo "restoring $F into restore_check"
              psql -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS restore_check" -c "CREATE DATABASE restore_check"
              gunzip -c "$F" | psql -d restore_check -v ON_ERROR_STOP=1 -q
              echo "orders in restore_check: $(psql -d restore_check -t -A -c 'select count(*) from orders')"
              echo "orders in shopdb:        $(psql -d shopdb -t -A -c 'select count(*) from orders')"
          resources:
            requests: {cpu: 50m, memory: 64Mi}
            limits: {cpu: 200m, memory: 128Mi}
          volumeMounts:
            - {name: backups, mountPath: /backups, readOnly: true}
      volumes:
        - name: backups
          persistentVolumeClaim:
            claimName: db-backups
EOF

# ---------- 4. MetalLB ----------
SUBNET=$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.' | head -1)
BASE=$(echo "$SUBNET" | cut -d. -f1-2)
echo "kind network $SUBNET -> MetalLB pool $BASE.255.200-$BASE.255.210"
cat > k8s/metallb/metallb-config.yaml <<EOF
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: shoplite-pool
  namespace: metallb-system
spec:
  addresses:
    - $BASE.255.200-$BASE.255.210
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: shoplite-l2
  namespace: metallb-system
spec:
  ipAddressPools:
    - shoplite-pool
EOF
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.14.9/config/manifests/metallb-native.yaml
kubectl -n metallb-system rollout status deploy/controller --timeout=180s
kubectl -n metallb-system rollout status ds/speaker --timeout=180s
for i in $(seq 1 12); do kubectl apply -f k8s/metallb/ && break || { echo "waiting for the MetalLB webhook..."; sleep 5; }; done
kubectl -n metallb-system get ipaddresspool shoplite-pool

# ---------- 5. Traefik as a LoadBalancer ----------
helm repo add traefik https://traefik.github.io/charts >/dev/null 2>&1 || true
helm repo update >/dev/null
if helm search repo traefik/traefik --versions | awk '{print $2}' | grep -qx 42.3.0; then VER=(--version 42.3.0); else echo "WARNING: chart 42.3.0 not found, using the latest"; VER=(); fi
helm upgrade --install traefik traefik/traefik "${VER[@]}" -n traefik --create-namespace \
  --set service.spec.type=LoadBalancer --wait --timeout 4m
LB=""
for i in $(seq 1 40); do
  LB=$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
  [ -n "$LB" ] && break; sleep 3
done
[ -n "$LB" ] || { echo "Traefik got no EXTERNAL-IP"; exit 1; }
echo "LB=$LB"
sudo sed -i '/ shoplite.test$/d' /etc/hosts
echo "$LB shoplite.test" | sudo tee -a /etc/hosts >/dev/null

# ---------- 6. metrics-server (kind needs --kubelet-insecure-tls) ----------
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml
kubectl -n kube-system get deploy metrics-server -o jsonpath='{.spec.template.spec.containers[0].args}' | grep -q kubelet-insecure-tls || \
  kubectl -n kube-system patch deployment metrics-server --type=json \
    -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
kubectl -n kube-system rollout status deploy/metrics-server --timeout=180s
for i in $(seq 1 30); do kubectl top nodes >/dev/null 2>&1 && break; sleep 5; done

# ---------- 7. Clean up the earlier Ingress experiment, then deploy ----------
kubectl -n shoplite delete ingress shoplite --ignore-not-found || true
kubectl -n shoplite delete middleware.traefik.io strip-api --ignore-not-found 2>/dev/null || true
kubectl -n shoplite delete networkpolicy allow-traefik-to-backends --ignore-not-found || true
[ -d ingress ] && mv ingress "$HOME/ingress-practice-backup-$(date +%s)" || true
kubectl apply -f k8s/
kubectl -n shoplite delete networkpolicy allow-frontend-from-anywhere --ignore-not-found
for d in postgres; do kubectl -n shoplite rollout status statefulset/$d --timeout=240s; done
for d in catalog inventory orders frontend; do kubectl -n shoplite rollout status deploy/$d --timeout=300s; done

# ---------- 8. README section (added once) ----------
if ! grep -q '^## Kubernetes Part 2' README.md; then
cat >> README.md <<'EOF'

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
EOF
fi

echo; echo "===== DONE ====="
kubectl get svc -n traefik traefik
kubectl get svc,ingress,hpa,cronjob,pvc -n shoplite
curl -s -o /dev/null -w 'http://shoplite.test -> %{http_code}\n' http://shoplite.test/ || true
echo "Next: ./scripts/part2-tests.sh"
