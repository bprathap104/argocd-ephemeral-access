# Helm install — Argo CD + Ephemeral Access

Helm-based install for the homelab stack. Identity (**OpenLDAP + Keycloak**) is still configured separately — see [identity stack configuration](../docs/important/identity-stack-configuration.md).

| Chart | Source | Purpose |
|-------|--------|---------|
| **argo-cd** | [argo-helm](https://github.com/argoproj/argo-helm/tree/main/charts/argo-cd) | Argo CD + OIDC/RBAC/extension UI |
| **argocd-ephemeral-access** | `helm/argocd-ephemeral-access/` (local) | Backend, controller, RoleTemplate, AccessBinding, demo app |

## What each chart configures

### Official `argo-cd` chart (`helm/argo-cd/values-homelab-ephemeral.yaml`)

| Manual step (old guide) | Helm values key |
|-------------------------|-----------------|
| OIDC Keycloak + `ArgoCDClaim` | `configs.cm.oidc.config` |
| `extension.config.ephemeral` backend URL | `configs.cm.extension.config.ephemeral` |
| Extension proxy | `configs.params.server.enable.proxy.extension` |
| RBAC groups + ephemeral invoke + `email` scope | `configs.rbac` |
| UI extension init container | `server.extensions` |
| NodePort + hostAliases for Kind | `server.service`, `global.hostAliases` |
| Argo CD v3.4.4 | `global.image.tag` |

### Local `argocd-ephemeral-access` chart

| Manual step (old guide) | Helm template |
|-------------------------|---------------|
| `install.yaml` (backend/controller) | `deployments.yaml`, `services.yaml`, `rbac.yaml` |
| CRDs | `crds/` (installed before other chart resources; use `--skip-crds` if already present) |
| RoleTemplate `elevated-write` | `role-template.yaml` |
| AccessBinding `readonly-elevated-access` | `access-binding.yaml` |
| Demo AppProject + Application | `demo.yaml` (optional, `demo.enabled`) |

## Prerequisites

- Kind cluster (or other Kubernetes)
- OpenLDAP + Keycloak with `ArgoCDClaim` and users `jane` / `john`
- `helm` 3.x, `kubectl`, `curl`
- Keycloak OIDC client secret for Argo CD client `argocd`

## Install order

### 1. Identity stack (unchanged)

```bash
# From repo root — OpenLDAP, Keycloak, LDAP users/groups
./kind/setup.sh   # or follow identity-stack-configuration.md
```

Export the Keycloak client secret:

```bash
source kind/.generated/keycloak.env   # if using setup.sh
# Or: source .env  (ARGOCD_CLIENT_SECRET — plaintext, not base64)
export KEYCLOAK_CLIENT_SECRET="${ARGOCD_CLIENT_SECRET}"
```

### 2. Argo CD (official Helm chart)

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update

helm upgrade --install argocd argo/argo-cd \
  -n argocd --create-namespace \
  -f helm/argo-cd/values-homelab-ephemeral.yaml \
  --set-json 'configs.secret.extra={"oidc.keycloak.clientSecret":"'"${KEYCLOAK_CLIENT_SECRET}"'"}'
```

`configs.secret.extra` must be a **flat** map (`oidc.keycloak.clientSecret` as the key name).
Avoid `--set configs.secret.extra.oidc.keycloak.clientSecret=...` — Helm nests that into a map and the chart fails with `wrong type for value; expected string; got map`.

Adjust `global.hostAliases[0].ip` in the values file if your Kind Docker gateway is not `172.17.0.1`.

### 3. Ephemeral-access (local chart) — **required for Request Access**

Argo CD proxies elevation requests to `http://backend.argocd-ephemeral-access.svc`. Without this chart you will see **502** on **Request Access**.

CRDs in `crds/` are applied by Helm **before** RoleTemplate, AccessBinding, and workloads.

```bash
helm upgrade --install ephemeral-access ./helm/argocd-ephemeral-access \
  -n argocd-ephemeral-access --create-namespace
```

Disable the demo guestbook app:

```bash
helm upgrade --install ephemeral-access ./helm/argocd-ephemeral-access \
  -n argocd-ephemeral-access --create-namespace \
  --set demo.enabled=false
```

### 4. Verify

```bash
kubectl get pods -n argocd
kubectl get pods -n argocd-ephemeral-access
kubectl get roletemplates,accessbindings -n argocd-ephemeral-access
```

Log in as **jane**, open **guestbook** (project `demo`), request **Elevated Write**.

## Troubleshooting

### Request Access returns 502

Argo CD could not reach the ephemeral-access backend. Check:

```bash
kubectl get pods,svc -n argocd-ephemeral-access
kubectl logs -n argocd deploy/argocd-server -c server --tail=20 | grep -i proxy
```

| Symptom in server logs | Fix |
|------------------------|-----|
| `lookup backend.argocd-ephemeral-access.svc: no such host` | Install step 3: `helm upgrade --install ephemeral-access ./helm/argocd-ephemeral-access -n argocd-ephemeral-access --create-namespace` |
| `connection refused` | Wait for `backend` pod `Ready`; check `kubectl logs -n argocd-ephemeral-access deploy/backend` |

## Customize

### CRDs already installed

```bash
helm upgrade --install ephemeral-access ./helm/argocd-ephemeral-access \
  -n argocd-ephemeral-access --create-namespace \
  --skip-crds
```

### Elevation duration

```bash
helm upgrade ephemeral-access ./helm/argocd-ephemeral-access \
  -n argocd-ephemeral-access \
  --set backend.config.backend.defaultAccessDuration=30m
```

### Different readonly LDAP group

```bash
helm upgrade ephemeral-access ./helm/argocd-ephemeral-access \
  -n argocd-ephemeral-access \
  --set accessBinding.subjects[0]=your-readonly-group
```

### Kind gateway IP

```bash
# Detect gateway (same as kind/setup.sh)
docker network inspect kind -f '{{(index .IPAM.Config 0).Gateway}}'
```

Set that IP under `global.hostAliases` in `helm/argo-cd/values-homelab-ephemeral.yaml`.

## Uninstall

```bash
helm uninstall ephemeral-access -n argocd-ephemeral-access
helm uninstall argocd -n argocd
# CRDs from chart crds/ are not removed by helm uninstall. Delete manually if needed:
# kubectl delete crd accessbindings.ephemeral-access.argoproj-labs.io \
#   accessrequests.ephemeral-access.argoproj-labs.io roletemplates.ephemeral-access.argoproj-labs.io
```

## Files

```
helm/
├── README.md
├── argo-cd/
│   └── values-homelab-ephemeral.yaml    # overlay for argo/argo-cd chart
└── argocd-ephemeral-access/
    ├── Chart.yaml
    ├── values.yaml
    ├── crds/                           # CRDs (installed first by Helm)
    └── templates/
```

Full guide: [docs/important/argocd-ephemeral-access.md](../docs/important/argocd-ephemeral-access.md)
