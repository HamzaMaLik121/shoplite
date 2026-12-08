#!/usr/bin/env bash
# Creates the ShopLite Kubernetes tree. Run from ~/shoplite. Applies nothing.
set -euo pipefail
[ -f db/init.sql ] || { echo "Run this from ~/shoplite (db/init.sql not found)"; exit 1; }
mkdir -p k8s docs/evidence scripts

# ---------------- kind cluster config ----------------
cat > kind-shoplite.yaml <<'YAML'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
networking:
  disableDefaultCNI: true
  podSubnet: 192.168.0.0/16
nodes:
  - role: control-plane
  - role: worker
  - role: worker
YAML

# ---------------- k8s/00-namespace.yaml ----------------
cat > k8s/00-namespace.yaml <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: shoplite
YAML

# ---------------- k8s/01-config.yaml ----------------
cat > k8s/01-config.yaml <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: shoplite-config
  namespace: shoplite
data:
  DB_HOST: postgres
  DB_PORT: "5432"
  DB_NAME: shopdb
  CATALOG_URL: http://catalog:3000
  INVENTORY_URL: http://inventory:8081
YAML

# ---------------- k8s/10-postgres.yaml (init.sql embedded from db/init.sql) ----------------
{
cat <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: postgres-init
  namespace: shoplite
data:
  init.sql: |
YAML
sed 's/^/    /' db/init.sql
cat <<'YAML'
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: postgres
  namespace: shoplite
spec:
  serviceName: postgres
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
        - name: postgres
          image: postgres:17-alpine
          ports:
            - containerPort: 5432
          env:
            - name: POSTGRES_USER
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: POSTGRES_USER}
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: POSTGRES_PASSWORD}
            - name: POSTGRES_DB
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: POSTGRES_DB}
            - name: PGDATA
              value: /var/lib/postgresql/data/pgdata
          readinessProbe:
            exec:
              command: ["sh", "-c", "pg_isready -U \"$POSTGRES_USER\" -d \"$POSTGRES_DB\""]
            periodSeconds: 10
          resources: {requests: {cpu: 100m, memory: 256Mi}, limits: {cpu: 500m, memory: 512Mi}}
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql/data
            - name: init
              mountPath: /docker-entrypoint-initdb.d
      volumes:
        - name: init
          configMap:
            name: postgres-init
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 1Gi
---
apiVersion: v1
kind: Service
metadata:
  name: postgres
  namespace: shoplite
spec:
  type: ClusterIP
  selector:
    app: postgres
  ports:
    - port: 5432
      targetPort: 5432
YAML
} > k8s/10-postgres.yaml

# ---------------- k8s/20-catalog.yaml ----------------
cat > k8s/20-catalog.yaml <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: catalog
  namespace: shoplite
spec:
  replicas: 2
  selector:
    matchLabels:
      app: catalog
  template:
    metadata:
      labels:
        app: catalog
    spec:
      imagePullSecrets:
        - name: ecr-pull
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
      initContainers:
        - name: wait-for-postgres
          image: busybox:1.37
          command: ["sh", "-c", "until nc -z postgres 5432; do echo waiting for postgres; sleep 2; done"]
          resources: {requests: {cpu: 10m, memory: 8Mi}, limits: {cpu: 50m, memory: 16Mi}}
      containers:
        - name: catalog
          image: 418059030300.dkr.ecr.us-east-1.amazonaws.com/shoplite:catalog-a1af25ad7a1fd86060f0e6a57f970b1812675bec
          ports:
            - containerPort: 3000
          envFrom:
            - configMapRef:
                name: shoplite-config
          env:
            - name: DB_USER
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: DB_USER}
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: DB_PASSWORD}
          readinessProbe: {httpGet: {path: /health, port: 3000}, periodSeconds: 10}
          livenessProbe: {httpGet: {path: /health, port: 3000}, initialDelaySeconds: 10, periodSeconds: 20}
          resources: {requests: {cpu: 50m, memory: 64Mi}, limits: {cpu: 250m, memory: 256Mi}}
---
apiVersion: v1
kind: Service
metadata:
  name: catalog
  namespace: shoplite
spec:
  type: ClusterIP
  selector:
    app: catalog
  ports:
    - port: 3000
      targetPort: 3000
YAML

# ---------------- k8s/21-inventory.yaml ----------------
cat > k8s/21-inventory.yaml <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: inventory
  namespace: shoplite
spec:
  replicas: 2
  selector:
    matchLabels:
      app: inventory
  template:
    metadata:
      labels:
        app: inventory
    spec:
      imagePullSecrets:
        - name: ecr-pull
      securityContext:
        runAsNonRoot: true
        runAsUser: 65532
      initContainers:
        - name: wait-for-postgres
          image: busybox:1.37
          command: ["sh", "-c", "until nc -z postgres 5432; do echo waiting for postgres; sleep 2; done"]
          resources: {requests: {cpu: 10m, memory: 8Mi}, limits: {cpu: 50m, memory: 16Mi}}
      containers:
        - name: inventory
          image: 418059030300.dkr.ecr.us-east-1.amazonaws.com/shoplite:inventory-a1af25ad7a1fd86060f0e6a57f970b1812675bec
          ports:
            - containerPort: 8081
          envFrom:
            - configMapRef:
                name: shoplite-config
          env:
            - name: DB_USER
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: DB_USER}
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: DB_PASSWORD}
          readinessProbe: {httpGet: {path: /health, port: 8081}, periodSeconds: 10}
          livenessProbe: {httpGet: {path: /health, port: 8081}, initialDelaySeconds: 10, periodSeconds: 20}
          resources: {requests: {cpu: 25m, memory: 32Mi}, limits: {cpu: 200m, memory: 128Mi}}
---
apiVersion: v1
kind: Service
metadata:
  name: inventory
  namespace: shoplite
spec:
  type: ClusterIP
  selector:
    app: inventory
  ports:
    - port: 8081
      targetPort: 8081
YAML

# ---------------- k8s/22-orders.yaml ----------------
cat > k8s/22-orders.yaml <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: orders
  namespace: shoplite
spec:
  replicas: 2
  selector:
    matchLabels:
      app: orders
  template:
    metadata:
      labels:
        app: orders
    spec:
      imagePullSecrets:
        - name: ecr-pull
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
      initContainers:
        - name: wait-for-postgres
          image: busybox:1.37
          command: ["sh", "-c", "until nc -z postgres 5432; do echo waiting for postgres; sleep 2; done"]
          resources: {requests: {cpu: 10m, memory: 8Mi}, limits: {cpu: 50m, memory: 16Mi}}
      containers:
        - name: orders
          image: 418059030300.dkr.ecr.us-east-1.amazonaws.com/shoplite:orders-a1af25ad7a1fd86060f0e6a57f970b1812675bec
          ports:
            - containerPort: 8082
          envFrom:
            - configMapRef:
                name: shoplite-config
          env:
            - name: DB_USER
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: DB_USER}
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef: {name: shoplite-db, key: DB_PASSWORD}
            - name: JAVA_TOOL_OPTIONS
              value: "-XX:MaxRAMPercentage=75"
          startupProbe: {httpGet: {path: /health, port: 8082}, periodSeconds: 5, failureThreshold: 30}
          readinessProbe: {httpGet: {path: /health, port: 8082}, periodSeconds: 10}
          livenessProbe: {httpGet: {path: /health, port: 8082}, periodSeconds: 20}
          resources: {requests: {cpu: 100m, memory: 384Mi}, limits: {cpu: 500m, memory: 768Mi}}
---
apiVersion: v1
kind: Service
metadata:
  name: orders
  namespace: shoplite
spec:
  type: ClusterIP
  selector:
    app: orders
  ports:
    - port: 8082
      targetPort: 8082
YAML

# ---------------- k8s/30-frontend.yaml ----------------
cat > k8s/30-frontend.yaml <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: shoplite
spec:
  replicas: 2
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      imagePullSecrets:
        - name: ecr-pull
      securityContext:
        runAsNonRoot: true
        runAsUser: 101
        sysctls:
          - name: net.ipv4.ip_unprivileged_port_start
            value: "0"
      containers:
        - name: frontend
          image: 418059030300.dkr.ecr.us-east-1.amazonaws.com/shoplite:frontend-ff5593e91e2b637efa9f120ef8dc8772ea93f712
          ports:
            - containerPort: 80
          readinessProbe: {httpGet: {path: /, port: 80}, periodSeconds: 10}
          livenessProbe: {httpGet: {path: /, port: 80}, initialDelaySeconds: 10, periodSeconds: 20}
          resources: {requests: {cpu: 25m, memory: 32Mi}, limits: {cpu: 100m, memory: 64Mi}}
          volumeMounts:
            - {name: cache, mountPath: /var/cache/nginx}
            - {name: run, mountPath: /var/run}
      volumes:
        - name: cache
          emptyDir: {}
        - name: run
          emptyDir: {}
---
apiVersion: v1
kind: Service
metadata:
  name: frontend
  namespace: shoplite
spec:
  type: NodePort
  selector:
    app: frontend
  ports:
    - port: 80
      targetPort: 80
      nodePort: 30080
YAML

# ---------------- k8s/50-network-policies.yaml ----------------
cat > k8s/50-network-policies.yaml <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: shoplite
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend-from-anywhere
  namespace: shoplite
spec:
  podSelector:
    matchLabels: {app: frontend}
  policyTypes: [Ingress]
  ingress:
    - ports:
        - port: 80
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
YAML

# ---------------- docs/secrets.example.yaml (dummy values, outside k8s/) ----------------
cat > docs/secrets.example.yaml <<'YAML'
apiVersion: v1
kind: Secret
metadata:
  name: shoplite-db
  namespace: shoplite
type: Opaque
stringData:
  POSTGRES_USER: shop
  POSTGRES_PASSWORD: change-me
  POSTGRES_DB: shopdb
  DB_USER: shop
  DB_PASSWORD: change-me
---
apiVersion: v1
kind: Secret
metadata:
  name: ecr-pull
  namespace: shoplite
type: kubernetes.io/dockerconfigjson
stringData:
  .dockerconfigjson: '{"auths":{"418059030300.dkr.ecr.us-east-1.amazonaws.com":{"username":"AWS","password":"<output of aws ecr get-login-password>"}}}'
YAML

# ---------------- docs/evidence/k8s-tests.md (filled by scripts/k8s-tests.sh) ----------------
cat > docs/evidence/k8s-tests.md <<'MD'
# ShopLite on Kubernetes - test evidence

Run `./scripts/k8s-tests.sh` on the VM after deploying. It overwrites this file
with the commands and output of all 12 tests.
MD

# ---------------- scripts/k8s-tests.sh ----------------
cat > scripts/k8s-tests.sh <<'SH'
#!/usr/bin/env bash
# Runs the 12 project tests and saves commands + output to docs/evidence/k8s-tests.md
# Needs the cluster deployed. Test 4 body can be overridden: ORDER_BODY='{...}' ./scripts/k8s-tests.sh
cd "$(dirname "$0")/.."
OUT=docs/evidence/k8s-tests.md
CLUSTER=${CLUSTER:-shoplite}
FRONTEND=${FRONTEND:-$(docker inspect -f '{{.NetworkSettings.Networks.kind.IPAddress}}' ${CLUSTER}-worker):30080}
ORDER_BODY=${ORDER_BODY:-'{"productId":1,"quantity":2}'}   # adjust to match OrderRequest.java
NEW_TAG=${NEW_TAG:-frontend-a1af25ad7a1fd86060f0e6a57f970b1812675bec}
export FRONTEND ORDER_BODY NEW_TAG

echo "# ShopLite on Kubernetes - test evidence" > $OUT
echo "Frontend: http://$FRONTEND" >> $OUT
t() { { echo; echo "## Test $1 - $2"; echo '```'; echo "\$ $3"; eval "$3" 2>&1; echo '```'; } | tee -a $OUT; }

t 1  "Everything is up"            'kubectl get pods,svc,pvc,networkpolicy -n shoplite'
t 2  "App loads on the node port"  'curl -I http://$FRONTEND'
t 3  "Catalog API via frontend"    'curl -s http://$FRONTEND/api/catalog/products'
t 4  "Order works end to end"      'curl -s -i -X POST http://$FRONTEND/api/orders/orders -H "Content-Type: application/json" -d "$ORDER_BODY"'
t 5  "Only the frontend is exposed" 'kubectl get svc -A | grep NodePort'
t 6  "Stray pod cannot reach a backend" 'kubectl run tmp -n shoplite --rm -i --image=busybox:1.37 --restart=Never -- wget -T 3 -qO- http://catalog:3000/health'
t 7  "Frontend can reach a backend" 'kubectl exec -n shoplite deploy/frontend -- wget -qO- http://catalog:3000/health'
t 8  "Frontend cannot reach postgres" 'kubectl exec -n shoplite deploy/frontend -- wget -T 3 -qO- http://postgres:5432'
t 9  "Postgres has no internet"    'kubectl exec -n shoplite postgres-0 -- wget -T 5 -qO- https://example.com'
t 10 "Pods heal themselves"        'kubectl delete pod -n shoplite -l app=catalog; sleep 20; kubectl get pods -n shoplite -l app=catalog; curl -s http://$FRONTEND/api/catalog/products'
t 11 "Data survives a postgres restart" 'kubectl delete pod -n shoplite postgres-0; sleep 5; kubectl wait -n shoplite --for=condition=ready pod/postgres-0 --timeout=180s; curl -s http://$FRONTEND/api/orders/orders'

OLD=$(grep -o 'frontend-[0-9a-f]\{40\}' k8s/30-frontend.yaml | head -1)
export OLD
t 12a "Roll the frontend forward" 'sed -i "s/$OLD/$NEW_TAG/" k8s/30-frontend.yaml; kubectl apply -f k8s/30-frontend.yaml; kubectl rollout status -n shoplite deploy/frontend'
t 12b "Roll back"                 'kubectl rollout undo -n shoplite deploy/frontend; kubectl rollout status -n shoplite deploy/frontend'
sed -i "s/$NEW_TAG/$OLD/" k8s/30-frontend.yaml    # file back to the original tag
echo; echo "Saved to $OUT"
SH
chmod +x scripts/k8s-tests.sh

# ---------------- README.md: add Kubernetes section once ----------------
if ! grep -q '^## Kubernetes' README.md; then
cat >> README.md <<'MD'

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
MD
fi

echo "Created:"; find k8s docs scripts kind-shoplite.yaml -type f | sort
SH_END_MARKER=1
