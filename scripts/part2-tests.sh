#!/usr/bin/env bash
# ShopLite Part 2: runs tests 1-12 and saves commands + output to docs/evidence/part2-tests.md (takes ~15 min)
cd "$(dirname "$0")/.."
OUT=docs/evidence/part2-tests.md
mkdir -p docs/evidence
export LB=$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
{ echo "# ShopLite Part 2 - test evidence"; echo; echo "LB=$LB"; } > "$OUT"
t() { { echo; echo "## Test $1 - $2"; echo '```'; echo "\$ $3"; eval "$3" 2>&1; echo '```'; } | tee -a "$OUT"; }

T5='for i in $(seq 1 50); do curl -s -o /dev/null -H "Host: shoplite.test" http://$LB/; done
kubectl logs -n shoplite -l app=frontend --prefix --since=3m | grep "GET / " | grep -v kube-probe | cut -d" " -f1 | sort | uniq -c'

T8='kubectl -n shoplite scale deployment loadgen --replicas=1
for i in $(seq 1 30); do
  echo "--- $(date +%T)"; kubectl get hpa -n shoplite
  R=$(kubectl -n shoplite get hpa catalog -o jsonpath="{.status.currentReplicas}")
  [ "${R:-2}" -gt 2 ] && break
  sleep 15
done
sleep 45; kubectl get hpa,pods -n shoplite'

T9='kubectl -n shoplite scale deployment loadgen --replicas=0
for i in $(seq 1 40); do
  echo "--- $(date +%T)"; kubectl get hpa -n shoplite
  R=$(kubectl -n shoplite get hpa catalog -o jsonpath="{.status.currentReplicas}")
  [ "${R:-5}" -le 2 ] && break
  sleep 15
done
kubectl get hpa -n shoplite'

T10='kubectl -n shoplite delete job db-backup-now --ignore-not-found
kubectl -n shoplite create job --from=cronjob/db-backup db-backup-now
kubectl -n shoplite wait --for=condition=complete job/db-backup-now --timeout=180s
kubectl -n shoplite get job db-backup-now
kubectl -n shoplite logs job/db-backup-now'

T11='kubectl -n shoplite delete job restore-check --ignore-not-found
kubectl apply -f k8s/ops/restore-check.yaml
kubectl -n shoplite wait --for=condition=complete job/restore-check --timeout=180s
kubectl -n shoplite logs job/restore-check'

T12='for i in 1 2 3 4 5 6 7 8; do
  kubectl -n shoplite delete job db-backup-run-$i --ignore-not-found >/dev/null
  kubectl -n shoplite create job --from=cronjob/db-backup db-backup-run-$i
  kubectl -n shoplite wait --for=condition=complete job/db-backup-run-$i --timeout=180s
done
kubectl -n shoplite logs job/db-backup-run-8'

t 1  "Traefik has an external address"        'kubectl get svc -n traefik traefik'
t 2  "The app loads through the load balancer" "curl -I -H 'Host: shoplite.test' http://\$LB"
t 3  "Other host names are refused"            'curl -i http://$LB'
t 4  "Nothing in ShopLite has a node port"     'kubectl get svc -n shoplite'
t 5  "Traffic is spread across frontend Pods"  "$T5"
t 6  "Metrics work"                            'kubectl top pods -n shoplite'
t 7  "Autoscalers are watching"                'kubectl get hpa -n shoplite'
t 8  "Scale up under load"                     "$T8"
t 9  "Scale down"                              "$T9"
t 10 "A backup runs"                           "$T10"
t 11 "The backup restores"                     "$T11"
t 12 "Old backups are removed (8 more runs)"   "$T12"
kubectl -n shoplite delete job db-backup-now restore-check db-backup-run-{1..8} --ignore-not-found >/dev/null 2>&1
echo; echo "Saved to $OUT"
