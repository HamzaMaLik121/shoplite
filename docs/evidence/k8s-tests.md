# ShopLite on Kubernetes: test evidence

Cluster: minikube profile `shoplite`, Calico, 3 nodes, Kubernetes v1.37.0. Images: ECR `ap-southeast-2`, tag `ff5593e`.

## Test 1: everything is up
`kubectl get pods,svc,pvc,networkpolicy -n shoplite`: 9 Pods 1/1 Running; frontend NodePort `80:30080/TCP`; catalog, inventory, orders, postgres ClusterIP; PVC `data-postgres-0` Bound 1Gi; 7 NetworkPolicies.

## Test 2: app loads on the node port
`curl -I http://$FRONTEND` (192.168.49.2:30080): `HTTP/1.1 200 OK`.

## Test 3: API through the frontend
`curl http://$FRONTEND/api/catalog/products`: JSON list of Keyboard, Mouse, Monitor.

## Test 4: order end to end
POST `/api/orders/orders` returned `201`, order id 3, total 9000.00. Stock for product 1 dropped 16 to 14. (Earlier test orders had already been placed, so the stock started at 16, not 20.)

## Test 5: only the frontend is exposed
`kubectl get svc -A | grep NodePort`: one line, `shoplite frontend NodePort 80:30080/TCP`.

## Test 6: stray Pod cannot reach a backend
`wget: download timed out`.

## Test 7: frontend can reach a backend
`{"status":"ok"}`.

## Test 8: frontend cannot reach Postgres
`wget: download timed out`.

## Test 9: Postgres has no internet
`wget: bad address 'example.com'` (the egress policy also blocks DNS).

## Test 10: Pods heal themselves
Catalog Pods deleted; two new Pods appeared and the products API kept working.

## Test 11: data survives a Pod restart
After deleting `postgres-0`, the orders list returned orders 1, 2 and 3. Note: the live database was renamed once to `shopdb` (ALTER DATABASE) to fix a name mismatch from earlier setup; the data was intact.

## Test 12: rollout and rollback
Frontend image rolled forward to `380a991`, then `kubectl rollout undo` returned it to `ff5593e`. `rollout status` succeeded both times.
