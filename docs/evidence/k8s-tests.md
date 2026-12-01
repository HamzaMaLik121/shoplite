# ShopLite on Kubernetes - test evidence
Frontend: http://172.20.0.4:30080

## Test 1 - Everything is up
```
$ kubectl get pods,svc,pvc,networkpolicy -n shoplite
NAME                             READY   STATUS    RESTARTS   AGE
pod/catalog-857c85b47c-76ssb     1/1     Running   0          14h
pod/catalog-857c85b47c-k7jgt     1/1     Running   0          14h
pod/frontend-668547497-p5fzl     1/1     Running   0          13h
pod/frontend-668547497-t5d9v     1/1     Running   0          13h
pod/inventory-5bb5855455-jvj8n   1/1     Running   0          14h
pod/inventory-5bb5855455-wvb5d   1/1     Running   0          14h
pod/orders-cbbf56df5-dh82j       1/1     Running   0          14h
pod/orders-cbbf56df5-k97w8       1/1     Running   0          14h
pod/postgres-0                   1/1     Running   0          14h

NAME                TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)        AGE
service/catalog     ClusterIP   10.96.239.100   <none>        3000/TCP       14h
service/frontend    NodePort    10.96.26.61     <none>        80:30080/TCP   14h
service/inventory   ClusterIP   10.96.91.136    <none>        8081/TCP       14h
service/orders      ClusterIP   10.96.84.221    <none>        8082/TCP       14h
service/postgres    ClusterIP   10.96.68.171    <none>        5432/TCP       14h

NAME                                    STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
persistentvolumeclaim/data-postgres-0   Bound    pvc-c5b8c570-41e9-4e5f-9668-62d0ef475260   1Gi        RWO            standard       <unset>                 14h

NAME                                                           POD-SELECTOR    AGE
networkpolicy.networking.k8s.io/allow-catalog                  app=catalog     14h
networkpolicy.networking.k8s.io/allow-frontend-from-anywhere   app=frontend    14h
networkpolicy.networking.k8s.io/allow-inventory                app=inventory   14h
networkpolicy.networking.k8s.io/allow-orders                   app=orders      14h
networkpolicy.networking.k8s.io/allow-postgres                 app=postgres    14h
networkpolicy.networking.k8s.io/default-deny-ingress           <none>          14h
networkpolicy.networking.k8s.io/postgres-no-egress             app=postgres    14h
```

## Test 2 - App loads on the node port
```
$ curl -I http://$FRONTEND
  % Total    % Received % Xferd  Average Speed  Time    Time    Time   Current
                                 Dload  Upload  Total   Spent   Left   Speed
  0      0   0      0   0      0      0      0                              0  0    411   0      0   0      0      0      0                              0  0    411   0      0   0      0      0      0                              0  0    411   0      0   0      0      0      0                              0
HTTP/1.1 200 OK
Server: nginx/1.27.5
Date: Tue, 01 Dec 2026 02:46:13 GMT
Content-Type: text/html
Content-Length: 411
Last-Modified: Mon, 30 Nov 2026 08:03:52 GMT
Connection: keep-alive
ETag: "6b0d2de8-19b"
Accept-Ranges: bytes

```

## Test 3 - Catalog API via frontend
```
$ curl -s http://$FRONTEND/api/catalog/products
[{"id":1,"name":"Keyboard","price":4500},{"id":2,"name":"Mouse","price":1800},{"id":3,"name":"Monitor","price":32000}]```

## Test 4 - Order works end to end
```
$ curl -s -i -X POST http://$FRONTEND/api/orders/orders -H "Content-Type: application/json" -d "$ORDER_BODY"
HTTP/1.1 201 
Server: nginx/1.27.5
Date: Tue, 01 Dec 2026 02:46:16 GMT
Content-Type: application/json
Transfer-Encoding: chunked
Connection: keep-alive

{"id":1,"productId":1,"quantity":2,"total":9000.00,"createdAt":"2026-12-01T02:46:16.078368"}```

## Test 5 - Only the frontend is exposed
```
$ kubectl get svc -A | grep NodePort
shoplite      frontend     NodePort    10.96.26.61     <none>        80:30080/TCP             14h
```

## Test 6 - Stray pod cannot reach a backend
```
$ kubectl run tmp -n shoplite --rm -i --image=busybox:1.37 --restart=Never -- wget -T 3 -qO- http://catalog:3000/health
All commands and output from this session will be recorded in container logs, including credentials and sensitive information passed through the command prompt.
If you don't see a command prompt, try pressing enter.
wget: download timed out
pod "tmp" deleted from shoplite namespace
pod shoplite/tmp terminated (Error)
```

## Test 7 - Frontend can reach a backend
```
$ kubectl exec -n shoplite deploy/frontend -- wget -qO- http://catalog:3000/health
{"status":"ok"}```

## Test 8 - Frontend cannot reach postgres
```
$ kubectl exec -n shoplite deploy/frontend -- wget -T 3 -qO- http://postgres:5432
wget: download timed out
command terminated with exit code 1
```

## Test 9 - Postgres has no internet
```
$ kubectl exec -n shoplite postgres-0 -- wget -T 5 -qO- https://example.com
wget: bad address 'example.com'
command terminated with exit code 1
```

## Test 10 - Pods heal themselves
```
$ kubectl delete pod -n shoplite -l app=catalog; sleep 20; kubectl get pods -n shoplite -l app=catalog; curl -s http://$FRONTEND/api/catalog/products
pod "catalog-857c85b47c-76ssb" deleted from shoplite namespace
pod "catalog-857c85b47c-k7jgt" deleted from shoplite namespace
NAME                       READY   STATUS    RESTARTS   AGE
catalog-857c85b47c-wv996   1/1     Running   0          21s
catalog-857c85b47c-xc5vh   1/1     Running   0          21s
[{"id":1,"name":"Keyboard","price":4500},{"id":2,"name":"Mouse","price":1800},{"id":3,"name":"Monitor","price":32000}]```

## Test 11 - Data survives a postgres restart
```
$ kubectl delete pod -n shoplite postgres-0; sleep 5; kubectl wait -n shoplite --for=condition=ready pod/postgres-0 --timeout=180s; curl -s http://$FRONTEND/api/orders/orders
pod "postgres-0" deleted from shoplite namespace
pod/postgres-0 condition met
[{"id":1,"productId":1,"quantity":2,"total":9000.00,"createdAt":"2026-12-01T02:46:16.078368"}]```

## Test 12a - Roll the frontend forward
```
$ sed -i "s/$OLD/$NEW_TAG/" k8s/30-frontend.yaml; kubectl apply -f k8s/30-frontend.yaml; kubectl rollout status -n shoplite deploy/frontend
deployment.apps/frontend configured
service/frontend unchanged
Waiting for deployment "frontend" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "frontend" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "frontend" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "frontend" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "frontend" rollout to finish: 1 old replicas are pending termination...
deployment "frontend" successfully rolled out
```

## Test 12b - Roll back
```
$ kubectl rollout undo -n shoplite deploy/frontend; kubectl rollout status -n shoplite deploy/frontend
Warning: resource deployments/frontend was previously managed with 'kubectl apply'. Rolling back will not update the kubectl.kubernetes.io/last-applied-configuration annotation, which may cause unexpected behavior on future 'kubectl apply' operations. Consider using 'kubectl apply' with your previous configuration file instead.
deployment.apps/frontend rolled back
Waiting for deployment spec update to be observed...
Waiting for deployment "frontend" rollout to finish: 0 out of 2 new replicas have been updated...
Waiting for deployment "frontend" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "frontend" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "frontend" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "frontend" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "frontend" rollout to finish: 1 old replicas are pending termination...
deployment "frontend" successfully rolled out
```
