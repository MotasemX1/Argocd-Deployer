# ArgoCD Deployer

Interactive Bash script to manage ArgoCD application deployments using `kubectl` only — no ArgoCD CLI required.

---

## Requirements

| Tool | Purpose |
|------|---------|
| `kubectl` | Cluster access |
| `envsubst` | Variable substitution in manifests (`gettext` package) |

---

## Usage

```bash
./deploy.sh
```

On startup you are prompted to choose a mode:

```
  1) Promote   — redeploy an existing cluster application with a new version
  2) Restore   — re-apply a local manifest (app is down or missing)
```

---

## Mode 1 — Promote

Use this when the application is running and you want to deploy a new version.

**Steps:**

1. **List apps** — fetches all ArgoCD applications from the cluster and displays name, namespace, sync status, and health with colour coding
2. **Pick app** — select by number; manifest file is resolved automatically as `<app-name>.yaml`
3. **Show status** — prints current chart, revision, sync, and health
4. **Confirm deletion** — requires typing the app name exactly to proceed
5. **Delete** — patches the `resources-finalizer.argocd.argoproj.io` finalizer then runs `kubectl delete`, which cascades and removes **all managed Kubernetes resources** (pods, services, configmaps, etc.) before the new version is applied
6. **Version prompt** — enter the new version (e.g. `1.67.0`); exported as `TARGETED_VERSION`
7. **Render & preview** — runs `envsubst` on the manifest template and shows a diff
8. **Apply** — `kubectl apply` on the rendered manifest (template file is never modified)
9. **Watch** — polls sync and health every 5 seconds until `Synced + Healthy` or 5-minute timeout

> **Why delete before apply?**
> ArgoCD does not always pick up changes to immutable fields (chart version, namespace, etc.) via a plain `apply`. Deleting first guarantees a clean slate and avoids stuck or partial sync states.

---

## Mode 2 — Restore

Use this when an application is already down or missing from the cluster and you want to re-apply it from a local manifest.

**Steps:**

1. **List local manifests** — shows all `.yaml` files in the current directory
2. **Pick file** — select by number; app name is derived from the filename
3. **Version prompt** — same as Promote (step 6 above)
4. **Render & preview** — `envsubst` substitution + diff preview
5. **Apply** — `kubectl apply`
6. **Watch** — polls until `Synced + Healthy`

No deletion step — the app is assumed to already be gone.

---

## Manifest convention

Name each manifest after its ArgoCD application:

```
dinarak-mpay.yaml
dinarak-wallet.yaml
dinarak-api.yaml
```

Use `${TARGETED_VERSION}` as a placeholder inside the YAML. The script substitutes it at deploy time without modifying the file on disk:

```yaml
spec:
  source:
    targetRevision: "${TARGETED_VERSION}"        # e.g. 1.67.0
    helm:
      parameters:
        - name: core.image.tag
          value: "v${TARGETED_VERSION}"          # e.g. v1.67.0
        - name: mpay.image.tag
          value: "v${TARGETED_VERSION}"
```

---

## Version format

Enter the version **without** the `v` prefix when prompted:

```
New version: 1.67.0
```

The script exports `TARGETED_VERSION=1.67.0`. The `v` prefix for image tags is embedded in the manifest template itself (`"v${TARGETED_VERSION}"`).

---

## Environment variable overrides

| Variable | Default | Description |
|----------|---------|-------------|
| `ARGOCD_NAMESPACE` | `argocd` | Namespace where ArgoCD is installed |
| `APP_YAML` | `<app-name>.yaml` | Override the manifest path |
| `DELETE_TIMEOUT` | `120` | Seconds to wait for cascading deletion |

```bash
ARGOCD_NAMESPACE=argocd-prod ./deploy.sh
```
