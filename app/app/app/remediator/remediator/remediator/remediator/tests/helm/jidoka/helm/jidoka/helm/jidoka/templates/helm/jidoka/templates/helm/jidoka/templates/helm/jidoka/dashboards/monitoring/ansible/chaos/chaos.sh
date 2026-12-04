#!/usr/bin/env bash
# Inject 6 failures into jidoka-app and measure how long each takes to recover (MTTR).
# MTTR = time from fault injection until all replicas are Ready again and the service returns HTTP 200.
# Usage: ./chaos/chaos.sh [scenario...]   (default: all)
set -uo pipefail

NS=jidoka
DEPLOY=jidoka-app
TIMEOUT=240
RESULTS=chaos/results.md

pods()      { kubectl -n $NS get pods -l app=$DEPLOY --field-selector=status.phase=Running -o name | cut -d/ -f2; }
first_pod() { pods | head -1; }
nodes()     { kubectl get nodes -o jsonpath='{.items[*].metadata.name}'; }
chaos()     { kubectl -n $NS exec "$1" -- python -c \
                "import urllib.request as u; u.urlopen(u.Request('http://localhost:8000/chaos/$2', method='POST'))" \
                >/dev/null 2>&1 || true; }

healthy() {
  local want ready
  want=$(kubectl -n $NS get deploy $DEPLOY -o jsonpath='{.spec.replicas}')
  ready=$(kubectl -n $NS get deploy $DEPLOY -o jsonpath='{.status.readyReplicas}')
  [[ "$ready" == "$want" ]] || return 1
  [[ $(kubectl -n $NS get pods -l app=$DEPLOY --no-headers | wc -l) == "$want" ]] || return 1
  # 20 requests through the Service must all succeed
  kubectl -n $NS exec "$(first_pod)" -- python -c "
import urllib.request as u
for _ in range(20): assert u.urlopen('http://$DEPLOY/', timeout=3).status == 200" >/dev/null 2>&1
}

wait_recovery() {   # prints seconds taken, or FAIL
  local start=$SECONDS
  sleep 5
  until healthy; do
    (( SECONDS - start > TIMEOUT )) && { echo FAIL; return; }
    sleep 2
  done
  echo $(( SECONDS - start ))
}

# ---------------- scenarios ----------------
pod-delete()  { kubectl -n $NS delete pod "$(first_pod)" --wait=false; }
crash-loop()  { local p; p=$(first_pod); for _ in 1 2 3; do chaos "$p" crash; sleep 15; done; }
oom()         { chaos "$(first_pod)" "leak?mb=250"; }
readiness()   { chaos "$(first_pod)" unready; }
errors()      { for p in $(pods); do chaos "$p" "errors?rate=0.6"; done; }
node-cordon() { kubectl cordon $(nodes); kubectl -n $NS delete pod "$(first_pod)" --wait=false; }

declare -A EXPECTED=(
  [pod-delete]="Kubernetes (baseline)"   [crash-loop]="remediator: delete_pod"
  [oom]="remediator: increase_memory"    [readiness]="remediator: delete_pod"
  [errors]="remediator: rollout_restart" [node-cordon]="escalate to human"
)
if (( $# )); then SCENARIOS=("$@"); else SCENARIOS=(pod-delete crash-loop oom readiness errors node-cordon); fi

echo -e "| Scenario | Expected handling | MTTR (s) |\n|---|---|---|" > $RESULTS
recovered=0
for s in "${SCENARIOS[@]}"; do
  echo ">> $s: waiting for steady state"; until healthy; do sleep 3; done
  echo ">> $s: injecting fault"; $s
  mttr=$(wait_recovery)
  echo ">> $s: $mttr"
  [[ $mttr != FAIL ]] && ((recovered++))
  echo "| $s | ${EXPECTED[$s]} | $mttr |" >> $RESULTS
  [[ $s == node-cordon ]] && kubectl uncordon $(nodes)
  for p in $(pods); do chaos "$p" reset; done
  sleep 60   # let alerts resolve before the next scenario
done
echo -e "\nRecovered automatically: $recovered/${#SCENARIOS[@]}" >> $RESULTS
cat $RESULTS
