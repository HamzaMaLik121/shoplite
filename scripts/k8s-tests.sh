#!/usr/bin/env bash
# Runs the 12 project tests and saves commands + output to docs/evidence/k8s-tests.md
# Needs the cluster deployed. Test 4 body can be overridden: ORDER_BODY='{...}' ./scripts/k8s-tests.sh
cd "$(dirname "$0")/.."
OUT=docs/evidence/k8s-tests.md
CLUSTER=${CLUSTER:-shoplite}
FRONTEND=${FRONTEND:-$(docker inspect -f '{{.NetworkSettings.Networks.kind.IPAddress}}' ${CLUSTER}-worker):30080}
ORDER_BODY=${ORDER_BODY:-'{"productId":1,"quantity":2}'}   # adjust to match OrderRequest.java
NEW_TAG=${NEW_TAG:-shop-frontend:1.0.1}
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

OLD=shop-frontend:1.0.0
export OLD
t 12a "Roll the frontend forward" 'sed -i "s/$OLD/$NEW_TAG/" k8s/30-frontend.yaml; kubectl apply -f k8s/30-frontend.yaml; kubectl rollout status -n shoplite deploy/frontend'
t 12b "Roll back"                 'kubectl rollout undo -n shoplite deploy/frontend; kubectl rollout status -n shoplite deploy/frontend'
sed -i "s/$NEW_TAG/$OLD/" k8s/30-frontend.yaml    # file back to the original tag
echo; echo "Saved to $OUT"
