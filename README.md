# Jidoka-Based Self-Healing Container Platform

A Kubernetes platform that detects common failures and fixes them automatically. When a fix
keeps failing, it stops and hands the problem to a human.

**Stack:** k3s · Docker · Helm · Ansible · Prometheus · Alertmanager · Grafana · Python · Jenkins · Trivy

> **Jidoka** is a Toyota Production System principle: a machine detects a problem, fixes what it
> safely can, and *stops the line* instead of repeating a bad fix.

## How it works

```
jidoka-app pods ──metrics──▶ Prometheus ──alert (remediation label)──▶ Alertmanager
      ▲                                                                    │ webhook
      └──────── delete pod / restart / raise memory ◀── Remediator (Python) ◀┘
                                                            │
                                                            └── escalate to human (Slack / logs)
```

| Failure | Alert | Automatic fix |
|---|---|---|
| Pod deleted | – | Kubernetes recreates it (baseline) |
| Crash loop | `JidokaPodCrashLooping` | delete pod |
| Out of memory | `JidokaOOMKilled` | raise memory limit by 50% (max 512Mi) |
| Pod stuck not ready | `JidokaPodNotReady` | delete pod |
| Error rate above 5% | `JidokaHighErrorRate` | rolling restart |
| Node cordoned or pods Pending | `JidokaNodeCordoned`, `JidokaPodPending` | **escalate**: node issues need a human |

**Safety guard:** at most one fix per pod every 60 seconds. After 3 fixes on the same target,
automation for it stops and a human is alerted. `POST /release/<key>` resumes it.

## Project structure

```
app/            demo Flask service (health, metrics, chaos endpoints)
remediator/     Alertmanager webhook that applies fixes + unit tests
helm/jidoka/    Helm chart: app, remediator, RBAC, alert rules, Grafana dashboard
monitoring/     kube-prometheus-stack values (routes alerts to the remediator)
ansible/        one playbook: bare VM -> running platform
chaos/          chaos.sh: injects 6 failures and measures MTTR
Jenkinsfile     test, scan, deploy, smoke test, rollback
```

## Run it

Needs an Ubuntu 22.04/24.04 VM with 2 CPUs and 4 GB RAM. Set its IP in `ansible/inventory.ini`, then run:

```bash
ansible-galaxy collection install ansible.posix
GRAFANA_PASSWORD=yourpassword ansible-playbook -i ansible/inventory.ini ansible/playbook.yml
```

Open Grafana at `http://<vm-ip>:30300` and go to the **Jidoka Self-Healing Platform** dashboard.

Test self-healing on the VM:

```bash
./chaos/chaos.sh                 # all 6 scenarios, writes chaos/results.md
./chaos/chaos.sh readiness oom   # specific ones
kubectl -n jidoka logs deploy/remediator -f
```

Unit tests: `cd remediator && pip install -r requirements.txt pytest && python -m pytest`

## CI/CD

The Jenkins pipeline runs lint and unit tests, builds the images, scans them with Trivy (images and
Helm chart) and Bandit (Python code), then deploys with `helm --atomic` and runs a smoke test. If
anything fails after the deploy, it rolls back to the previous release. GitHub Actions runs the
tests on every push.

## Results

From `./chaos/chaos.sh`:

| Scenario | Handled by | MTTR (s) |
|---|---|---|
| pod-delete | Kubernetes | |
| crash-loop | delete_pod | |
| oom | increase_memory | |
| readiness | delete_pod | |
| errors | rollout_restart | |
| node-cordon | escalate to human | not auto-fixed (by design) |

## Limitations

- The remediator keeps its state in memory, so it runs as a single replica.
- The memory fix patches the live Deployment. Copy the new limit into `values.yaml` to keep it.
