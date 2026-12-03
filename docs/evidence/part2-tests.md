# ShopLite Part 2 - test evidence

LB=172.20.255.200

## Test 1 - Traefik has an external address
```
$ kubectl get svc -n traefik traefik
NAME      TYPE           CLUSTER-IP      EXTERNAL-IP      PORT(S)                      AGE
traefik   LoadBalancer   10.96.134.128   172.20.255.200   80:30090/TCP,443:31012/TCP   24h
```

## Test 2 - The app loads through the load balancer
```
$ curl -I -H 'Host: shoplite.test' http://$LB
  % Total    % Received % Xferd  Average Speed  Time    Time    Time   Current
                                 Dload  Upload  Total   Spent   Left   Speed
  0      0   0      0   0      0      0      0                              0  0    411   0      0   0      0      0      0                              0  0    411   0      0   0      0      0      0                              0  0    411   0      0   0      0      0      0                              0
HTTP/1.1 200 OK
Accept-Ranges: bytes
Content-Length: 411
Content-Type: text/html
Date: Thu, 03 Dec 2026 05:30:20 GMT
Etag: "6b0d2de8-19b"
Last-Modified: Mon, 30 Nov 2026 08:03:52 GMT
Server: nginx/1.27.5

```

## Test 3 - Other host names are refused
```
$ curl -i http://$LB
  % Total    % Received % Xferd  Average Speed  Time    Time    Time   Current
                                 Dload  Upload  Total   Spent   Left   Speed
  0      0   0      0   0      0      0      0                              0100     19 100     19   0      0  22619      0                              0100     19 100     19   0      0  18251      0                              0100     19 100     19   0      0  17657      0                              0
HTTP/1.1 404 Not Found
Content-Type: text/plain; charset=utf-8
X-Content-Type-Options: nosniff
Date: Thu, 03 Dec 2026 05:30:20 GMT
Content-Length: 19

404 page not found
```

## Test 4 - Nothing in ShopLite has a node port
```
$ kubectl get svc -n shoplite
NAME        TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)    AGE
catalog     ClusterIP   10.96.239.100   <none>        3000/TCP   2d17h
frontend    ClusterIP   10.96.26.61     <none>        80/TCP     2d17h
inventory   ClusterIP   10.96.91.136    <none>        8081/TCP   2d17h
orders      ClusterIP   10.96.84.221    <none>        8082/TCP   2d17h
postgres    ClusterIP   10.96.68.171    <none>        5432/TCP   2d17h
```

## Test 5 - Traffic is spread across frontend Pods
```
$ for i in $(seq 1 50); do curl -s -o /dev/null -H "Host: shoplite.test" http://$LB/; done
kubectl logs -n shoplite -l app=frontend --prefix --since=3m | grep "GET / " | grep -v kube-probe | cut -d" " -f1 | sort | uniq -c
     10 [pod/frontend-c5d857c57-qzq9t/frontend]
     10 [pod/frontend-c5d857c57-tm7q8/frontend]
```

## Test 6 - Metrics work
```
$ kubectl top pods -n shoplite
NAME                         CPU(cores)   MEMORY(bytes)   
catalog-7c89fdb8cb-8xcs9     1m           30Mi            
catalog-7c89fdb8cb-skbqj     1m           26Mi            
frontend-c5d857c57-qzq9t     1m           3Mi             
frontend-c5d857c57-tm7q8     1m           3Mi             
inventory-7898c5f9b8-hwbm7   1m           2Mi             
inventory-7898c5f9b8-l85df   1m           3Mi             
orders-7cc44cdf6d-f96xw      2m           133Mi           
orders-7cc44cdf6d-xwrbm      2m           124Mi           
postgres-0                   3m           38Mi            
```

## Test 7 - Autoscalers are watching
```
$ kubectl get hpa -n shoplite
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         2          11m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          11m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          11m
orders      Deployment/orders      cpu: 0%/60%   2         5         2          11m
```

## Test 8 - Scale up under load
```
$ kubectl -n shoplite scale deployment loadgen --replicas=1
for i in $(seq 1 30); do
  echo "--- $(date +%T)"; kubectl get hpa -n shoplite
  R=$(kubectl -n shoplite get hpa catalog -o jsonpath="{.status.currentReplicas}")
  [ "${R:-2}" -gt 2 ] && break
  sleep 15
done
sleep 45; kubectl get hpa,pods -n shoplite
deployment.apps/loadgen scaled
--- 05:30:20
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         2          11m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          11m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          11m
orders      Deployment/orders      cpu: 0%/60%   2         5         2          11m
--- 05:30:36
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         2          11m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          11m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          11m
orders      Deployment/orders      cpu: 0%/60%   2         5         2          11m
--- 05:30:51
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 61%/60%   2         5         2          12m
frontend    Deployment/frontend    cpu: 38%/60%   2         5         2          12m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          12m
orders      Deployment/orders      cpu: 0%/60%    2         5         2          12m
--- 05:31:06
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 79%/60%   2         5         2          12m
frontend    Deployment/frontend    cpu: 64%/60%   2         5         2          12m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          12m
orders      Deployment/orders      cpu: 0%/60%    2         5         2          12m
--- 05:31:21
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 71%/60%   2         5         3          12m
frontend    Deployment/frontend    cpu: 65%/60%   2         5         2          12m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          12m
orders      Deployment/orders      cpu: 0%/60%    2         5         2          12m
NAME                                            REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/catalog     Deployment/catalog     cpu: 50%/60%   2         5         3          13m
horizontalpodautoscaler.autoscaling/frontend    Deployment/frontend    cpu: 64%/60%   2         5         2          13m
horizontalpodautoscaler.autoscaling/inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          13m
horizontalpodautoscaler.autoscaling/orders      Deployment/orders      cpu: 1%/60%    2         5         2          13m

NAME                             READY   STATUS    RESTARTS   AGE
pod/catalog-7c89fdb8cb-8xcs9     1/1     Running   0          13m
pod/catalog-7c89fdb8cb-9569z     1/1     Running   0          73s
pod/catalog-7c89fdb8cb-skbqj     1/1     Running   0          13m
pod/frontend-c5d857c57-qzq9t     1/1     Running   0          13m
pod/frontend-c5d857c57-tm7q8     1/1     Running   0          13m
pod/inventory-7898c5f9b8-hwbm7   1/1     Running   0          13m
pod/inventory-7898c5f9b8-l85df   1/1     Running   0          13m
pod/loadgen-8ff5d797b-k9flj      1/1     Running   0          107s
pod/orders-7cc44cdf6d-f96xw      1/1     Running   0          13m
pod/orders-7cc44cdf6d-xwrbm      1/1     Running   0          13m
pod/postgres-0                   1/1     Running   0          13m
```

## Test 9 - Scale down
```
$ kubectl -n shoplite scale deployment loadgen --replicas=0
for i in $(seq 1 40); do
  echo "--- $(date +%T)"; kubectl get hpa -n shoplite
  R=$(kubectl -n shoplite get hpa catalog -o jsonpath="{.status.currentReplicas}")
  [ "${R:-5}" -le 2 ] && break
  sleep 15
done
kubectl get hpa -n shoplite
deployment.apps/loadgen scaled
--- 05:32:07
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 50%/60%   2         5         3          13m
frontend    Deployment/frontend    cpu: 64%/60%   2         5         2          13m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          13m
orders      Deployment/orders      cpu: 1%/60%    2         5         2          13m
--- 05:32:22
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 50%/60%   2         5         3          13m
frontend    Deployment/frontend    cpu: 63%/60%   2         5         2          13m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          13m
orders      Deployment/orders      cpu: 0%/60%    2         5         2          13m
--- 05:32:37
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 51%/60%   2         5         3          13m
frontend    Deployment/frontend    cpu: 63%/60%   2         5         2          13m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          13m
orders      Deployment/orders      cpu: 0%/60%    2         5         2          13m
--- 05:32:52
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 53%/60%   2         5         3          14m
frontend    Deployment/frontend    cpu: 63%/60%   2         5         2          14m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          14m
orders      Deployment/orders      cpu: 0%/60%    2         5         2          14m
--- 05:33:08
NAME        REFERENCE              TARGETS        MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 22%/60%   2         5         3          14m
frontend    Deployment/frontend    cpu: 4%/60%    2         5         2          14m
inventory   Deployment/inventory   cpu: 2%/60%    2         5         2          14m
orders      Deployment/orders      cpu: 1%/60%    2         5         2          14m
--- 05:33:23
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         3          14m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          14m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          14m
orders      Deployment/orders      cpu: 0%/60%   2         5         2          14m
--- 05:33:38
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         3          15m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          15m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          15m
orders      Deployment/orders      cpu: 1%/60%   2         5         2          15m
--- 05:33:53
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         3          15m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          15m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          15m
orders      Deployment/orders      cpu: 1%/60%   2         5         2          15m
--- 05:34:08
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         2          15m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          15m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          15m
orders      Deployment/orders      cpu: 0%/60%   2         5         2          15m
NAME        REFERENCE              TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
catalog     Deployment/catalog     cpu: 1%/60%   2         5         2          15m
frontend    Deployment/frontend    cpu: 2%/60%   2         5         2          15m
inventory   Deployment/inventory   cpu: 2%/60%   2         5         2          15m
orders      Deployment/orders      cpu: 0%/60%   2         5         2          15m
```

## Test 10 - A backup runs
```
$ kubectl -n shoplite delete job db-backup-now --ignore-not-found
kubectl -n shoplite create job --from=cronjob/db-backup db-backup-now
kubectl -n shoplite wait --for=condition=complete job/db-backup-now --timeout=180s
kubectl -n shoplite get job db-backup-now
kubectl -n shoplite logs job/db-backup-now
job.batch/db-backup-now created
job.batch/db-backup-now condition met
NAME            STATUS     COMPLETIONS   DURATION   AGE
db-backup-now   Complete   1/1           4s         4s
backups kept:
total 28
-rw-r--r--    1 postgres postgres      1233 Dec  3 10:27 shopdb-2026-12-03-102750.sql.gz
-rw-r--r--    1 postgres postgres      1228 Dec  3 10:27 shopdb-2026-12-03-102754.sql.gz
-rw-r--r--    1 postgres postgres      1232 Dec  3 10:27 shopdb-2026-12-03-102758.sql.gz
-rw-r--r--    1 postgres postgres      1230 Dec  3 10:28 shopdb-2026-12-03-102802.sql.gz
-rw-r--r--    1 postgres postgres      1230 Dec  3 10:28 shopdb-2026-12-03-102806.sql.gz
-rw-r--r--    1 postgres postgres      1232 Dec  3 10:28 shopdb-2026-12-03-102811.sql.gz
-rw-r--r--    1 postgres postgres      1231 Dec  3 10:34 shopdb-2026-12-03-103409.sql.gz
```

## Test 11 - The backup restores
```
$ kubectl -n shoplite delete job restore-check --ignore-not-found
kubectl apply -f k8s/ops/restore-check.yaml
kubectl -n shoplite wait --for=condition=complete job/restore-check --timeout=180s
kubectl -n shoplite logs job/restore-check
job.batch/restore-check created
job.batch/restore-check condition met
restoring /backups/shopdb-2026-12-03-103409.sql.gz into restore_check
DROP DATABASE
CREATE DATABASE
 set_config 
------------
 
(1 row)

 setval 
--------
      4
(1 row)

 setval 
--------
      3
(1 row)

orders in restore_check: 4
orders in shopdb:        4
```

## Test 12 - Old backups are removed (8 more runs)
```
$ for i in 1 2 3 4 5 6 7 8; do
  kubectl -n shoplite delete job db-backup-run-$i --ignore-not-found >/dev/null
  kubectl -n shoplite create job --from=cronjob/db-backup db-backup-run-$i
  kubectl -n shoplite wait --for=condition=complete job/db-backup-run-$i --timeout=180s
done
kubectl -n shoplite logs job/db-backup-run-8
job.batch/db-backup-run-1 created
job.batch/db-backup-run-1 condition met
job.batch/db-backup-run-2 created
job.batch/db-backup-run-2 condition met
job.batch/db-backup-run-3 created
job.batch/db-backup-run-3 condition met
job.batch/db-backup-run-4 created
job.batch/db-backup-run-4 condition met
job.batch/db-backup-run-5 created
job.batch/db-backup-run-5 condition met
job.batch/db-backup-run-6 created
job.batch/db-backup-run-6 condition met
job.batch/db-backup-run-7 created
job.batch/db-backup-run-7 condition met
job.batch/db-backup-run-8 created
job.batch/db-backup-run-8 condition met
backups kept:
total 28
-rw-r--r--    1 postgres postgres      1228 Dec  3 10:34 shopdb-2026-12-03-103421.sql.gz
-rw-r--r--    1 postgres postgres      1231 Dec  3 10:34 shopdb-2026-12-03-103424.sql.gz
-rw-r--r--    1 postgres postgres      1229 Dec  3 10:34 shopdb-2026-12-03-103428.sql.gz
-rw-r--r--    1 postgres postgres      1231 Dec  3 10:34 shopdb-2026-12-03-103432.sql.gz
-rw-r--r--    1 postgres postgres      1229 Dec  3 10:34 shopdb-2026-12-03-103436.sql.gz
-rw-r--r--    1 postgres postgres      1228 Dec  3 10:34 shopdb-2026-12-03-103440.sql.gz
-rw-r--r--    1 postgres postgres      1231 Dec  3 10:34 shopdb-2026-12-03-103444.sql.gz
```
