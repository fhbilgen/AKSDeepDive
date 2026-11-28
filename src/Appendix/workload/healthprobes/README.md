# Kubernetes Health Probes – Live Demo

**Idea:** run two identical apps side by side, one **without** probes and one **with** them. Inject the same failures into both and let the audience watch what Kubernetes does, live.

- No image to build: the app is one Python file (standard library only) mounted from a ConfigMap into `python:3.12-slim`.
- Works on any cluster: AKS, kind, minikube, Docker Desktop.
- All commands are plain `kubectl`, so they work the same in PowerShell, cmd or bash.
- Runtime: about 15 minutes (4 acts of 3–4 minutes each).

## Files

| File | Purpose |
|---|---|
| `app.py` | Demo app with `/healthz`, `/readyz` and `/startupz`, plus failure injection (`break`, `unready`, `ready`, `status`) |
| `k8s/probes.yaml` | Deployment + Service **with** startup, liveness and readiness probes (3 replicas) |
| `k8s/no-probes.yaml` | The same Deployment + Service **without** probes |
| `k8s/traffic.yaml` | Two client pods that call each Service twice a second and print who answered |

The app has a simulated **20-second startup** (`STARTUP_DELAY`). While it's starting, `/` returns 503. Its state is kept in memory, so a container restart fixes a "broken" pod, which is exactly the self-healing you want the audience to see.

## Setup (do this before the session)

```powershell
cd probe-demo
kubectl create namespace probe-demo
kubectl config set-context --current --namespace=probe-demo

kubectl create configmap probe-demo-app --from-file=app.py -n probe-demo
kubectl apply -f probes.yaml -f no-probes.yaml -f traffic.yaml -n probe-demo
kubectl get pods -w -n probe-demo        # wait until all 8 pods are Running (images get pulled once)
```

### Screen layout (the most important part of the demo)

Split the terminal (Windows Terminal: `Alt+Shift+D`) into 4 panes with a large font:

| Pane | Command | What the audience sees |
|---|---|---|
| 1 (top left) | `kubectl get pods -l demo=probes -w -n probe-demo` | READY column, STATUS, **RESTARTS** |
| 2 (top right) | `kubectl logs -f traffic-noprobe -n probe-demo` | Traffic to the app **without** probes |
| 3 (bottom right) | `kubectl logs -f traffic-probe -n probe-demo` | Traffic to the app **with** probes |
| 4 (bottom left) | your commands | Failure injection |

Optional 5th view: `kubectl get endpoints probe-demo -w` shows pod IPs leaving and rejoining the Service.

Traffic output looks like this:

```
09:12:01  probe-demo-7d9c5-abcde: OK
09:12:02  probe-demo-7d9c5-fghij: OK
09:12:02  !!! ERROR  wget: server returned error: HTTP/1.1 500 Internal Server Error
```

## Act 1 – Without probes, Kubernetes is blind (≈3 min)

```powershell
kubectl exec -n probe-demo deploy/probe-demo-noprobe -- python /app/app.py break 
```

- **Pane 2:** about one in three requests now fail with `!!! ERROR ... 500`, and **it never stops**.
- **Pane 1:** the pod still shows `1/1 Running`, with 0 restarts.
- **Talk track:** *"The process is running, so as far as Kubernetes knows everything is fine. Our users disagree."*

## Act 2 – Liveness probe = self-healing (≈3 min)

```powershell
kubectl exec -n probe-demo deploy/probe-demo -- python /app/app.py break
kubectl logs -f deploy/probe-demo -n probe-demo     # optional: watch /healthz -> 500
```

- **Pane 3:** errors for about 9 seconds (3 failures × 3s period).
- **Pane 1:** **RESTARTS goes from 0 to 1**, the pod briefly shows `0/1` (the startup probe runs again), and then it's back.
- **Pane 3:** errors stop on their own. Nobody was paged.
- Show the evidence: `kubectl describe pod <pod>` → Events: *"Liveness probe failed: HTTP probe failed with statuscode: 500"* and *"Container app failed liveness probe, will be restarted"*.
- **Talk track:** *"The liveness probe answers 'Is it broken?' The fix is a restart."*

## Act 3 – Readiness probe = take the pod out of traffic, don't kill it (≈3 min)

```powershell
kubectl exec -n probe-demo deploy/probe-demo -- python /app/app.py unready
```

- **Pane 1:** the pod goes to **`0/1` Running**, but **RESTARTS doesn't change**.
- **Pane 3:** that pod's name **disappears** from the traffic within about 2 seconds, with **zero errors**.
- Optional pane: its IP disappears from `kubectl get endpoints probe-demo`.

```powershell EXECUTE ON THE SAME POD THAT BECAME UNREADY !!!!!
kubectl exec -n probe-demo deploy/probe-demo -- python /app/app.py ready     # it comes back
```

- **Talk track:** *"Readiness answers 'Can you take traffic right now?' Think of warm-up, overload or a dependency being down. The pod stays alive and simply sits out. That's why dependency checks belong here and not in liveness."*

> Tip: `kubectl exec deploy/...` picks the first pod. Use `kubectl exec <pod-name> -- python /app/app.py status` to check or target a specific pod.

## Act 4 – Startup and readiness probes = zero-downtime rollouts (≈4 min)

Restart both deployments at the same time. Each new pod needs 20 seconds to start.

```powershell
kubectl rollout restart deploy/probe-demo-noprobe deploy/probe-demo -n probe-demo 
```

- **Pane 2 (no probes):** a burst of `503 still starting...` errors. New pods are treated as ready the moment the process starts, and old pods are removed too early.
- **Pane 3 (with probes):** **no errors**. New pods stay `0/1` until `/startupz` and `/readyz` pass, and the rollout only moves on once each one is ready.
- **Talk track:** *"Same app, same rollout. The only difference is a few lines of YAML."*

### Bonus – a startup probe that's too short

```powershell
kubectl set env deploy/probe-demo STARTUP_DELAY=60   # app now needs 60s, probe allows 40s
kubectl get pods -l app=probe-demo -w -n probe-demo                # new pod: killed, restarted, CrashLoopBackOff
kubectl rollout undo deploy/probe-demo -n probe-demo               # the old pods kept serving the whole time
```

This shows that the startup budget is `failureThreshold × periodSeconds`. It also shows that a bad rollout doesn't take the service down, because the old ReplicaSet keeps running.

## Reset between rehearsals

```powershell
kubectl rollout restart deploy/probe-demo-noprobe deploy/probe-demo -n probe-demo 
```

## Cleanup

```powershell
kubectl delete namespace probe-demo
```

## Presenter tips

- **Pre-pull the images** (`python:3.12-slim`, `busybox:1.36`) by running the setup once beforehand. Waiting on pulls on stage kills momentum.
- Keep the timings short (the values in `probes.yaml`) so effects show up within seconds. Production values are usually more relaxed.
- Show the probe YAML in `k8s/probes.yaml` **after** Act 1, so the audience has felt the problem before they see the fix.
- Messaging summary: **Liveness → restart**, **Readiness → remove from traffic**, **Startup → protect slow starts**.
- Running locally on Windows: Docker Desktop's built-in Kubernetes or `kind` works fine. On AKS, run the same commands against your cluster.
