# Argo CD Ephemeral Access — Complete Setup Guide

Single guide to configure [argoproj-labs/argocd-ephemeral-access](https://github.com/argoproj-labs/argocd-ephemeral-access) on the homelab stack **OpenLDAP → Keycloak → Argo CD**, restricted to the **`argocdaz-am-readonly`** group only.

For full OpenLDAP / Keycloak installation, see [identity stack configuration](./identity-stack-configuration.md). This document assumes that stack is in place and focuses on **what the identity layer must provide** plus **every Argo CD step** for ephemeral access.

| Item | Value |
|------|-------|
| Argo CD URL | https://argocd.local:8443 |
| Keycloak realm | `tools` |
| OIDC client | `argocd` |
| RBAC claim | `ArgoCDClaim` (+ `email` in Argo CD scopes) |
| Read-only user | `jane` → LDAP group `argocdaz-am-readonly` |
| Admin user | `john` → LDAP group `argocdaz-am-admin` (no ephemeral access) |
| Argo CD version | **v3.4.4** |
| Extension version | **v1.1.0** |
| Manifests | [`kind/ephemeral-access/`](../../kind/ephemeral-access/) |

---

## What ephemeral access does

Read-only users can request **short-lived write access** on a specific Application (sync, actions, delete pods). Flow:

1. User opens an Application in the Argo CD UI and clicks **Request Access**
2. Extension backend creates an `AccessRequest` CR
3. Controller adds a temporary role + policies to the AppProject and binds the user's **email**
4. Permissions expire automatically; controller removes the binding

```mermaid
flowchart LR
    LDAP["OpenLDAP\ngroups"]
    KC["Keycloak\nArgoCDClaim + email"]
    Jane["jane\nreadonly"]
    UI["Argo CD UI"]
    BE["ephemeral backend"]
    Ctrl["controller"]
    Proj["AppProject role"]

    LDAP --> KC --> Jane
    Jane --> UI --> BE --> Ctrl --> Proj
```

---

## Part A — Identity prerequisites (OpenLDAP + Keycloak)

Complete these **before** installing ephemeral access. If you used [`kind/setup.sh`](../../kind/setup.sh) and [`kind/keycloak-config.sh`](../../kind/keycloak-config.sh), most of this is already done.

### A.1 OpenLDAP groups and users

| LDAP group | Member | Argo CD role |
|------------|--------|--------------|
| `argocdaz-am-admin` | `john` | `role:admin` |
| `argocdaz-am-readonly` | `jane` | `role:readonly` |

Bootstrap LDIF: [`ldap/bootstrap/50-users.ldif`](../../ldap/bootstrap/50-users.ldif).

Verify:

```bash
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -b "ou=groups,dc=example,dc=com" "(cn=argocdaz-am*)" cn member
```

### A.2 Keycloak

| Requirement | Value |
|-------------|-------|
| User federation | OpenLDAP synced |
| Client | `argocd` (OIDC) |
| Client scope | `ArgoCDClaim` (default on client) |
| Mapper | Group Membership → claim name **`ArgoCDClaim`** (not `groups`) |
| OIDC scopes requested by Argo CD | `openid`, `profile`, `email`, `ArgoCDClaim` |

Verify discovery includes `ArgoCDClaim`:

```bash
curl -s http://keycloak.local:8180/realms/tools/.well-known/openid-configuration \
  | python3 -c "import sys,json; print('ArgoCDClaim' in json.load(sys.stdin).get('scopes_supported',[]))"
```

### A.3 Argo CD OIDC (`argocd-cm`)

Argo CD must already log in via Keycloak. Minimum `argocd-cm` OIDC fragment:

```yaml
data:
  url: https://argocd.local:8443
  oidc.config: |
    name: Keycloak
    issuer: http://keycloak.local:8180/realms/tools
    clientID: argocd
    clientSecret: $oidc.keycloak.clientSecret
    requestedScopes: ["openid", "profile", "email", "ArgoCDClaim"]
    requestedIDTokenClaims:
      ArgoCDClaim:
        essential: true
```

Verify login works for `jane` and `john` before continuing.

### A.4 Argo CD RBAC baseline (`argocd-rbac-cm`)

Ephemeral access needs **three** settings in `argocd-rbac-cm`. Apply the **complete** patch in [Step 4](#step-4--configure-argocd-rbac) — do not use `scopes: '[ArgoCDClaim]'` alone.

| # | Setting | Purpose |
|---|---------|---------|
| 1 | `g, argocdaz-am-readonly, role:readonly` | Jane is read-only by default |
| 2 | `p, role:readonly, extensions, invoke, ephemeral, allow` | Jane can open extension UI (avoids **401**) |
| 3 | `scopes: '[email, ArgoCDClaim]'` | Elevated AppProject role binds to `jane@example.com` |

After login, **User Info** in Argo CD should show:

| User | `ArgoCDClaim` | RBAC groups |
|------|---------------|-------------|
| `jane` | `["argocdaz-am-readonly"]` | `jane@example.com`, `argocdaz-am-readonly` |
| `john` | `["argocdaz-am-admin"]` | `john@example.com`, `argocdaz-am-admin` |

### A.5 Version compatibility

| Argo CD | Ephemeral access extension |
|---------|----------------------------|
| **v3.4.x** (this lab) | **v1.1.0** only |
| v3.5+ | v1.2.0+ |

Do **not** install extension v1.2.0 on Argo CD 3.4.4.

### Identity checklist

- [ ] OpenLDAP groups `argocdaz-am-admin` / `argocdaz-am-readonly` with `john` / `jane`
- [ ] Keycloak `ArgoCDClaim` scope + mapper on client `argocd`
- [ ] Argo CD OIDC login works
- [ ] ID token contains `ArgoCDClaim` and `email` for test users
- [ ] `kubectl` context is `kind-tools`

---

## Part B — Configure ephemeral access on Argo CD

Run these steps in order from the repository root.

### Step 1 — Demo AppProject and Application

Ephemeral access does **not** work on Applications in the `default` project.

```bash
kubectl create ns guestbook --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f kind/ephemeral-access/manifests/sample-appproject.yaml
kubectl apply -f kind/ephemeral-access/manifests/sample-application.yaml
```

Confirm Application **`guestbook`** appears under project **`demo`** in the UI.

---

### Step 2 — Install backend and controller (v1.1.0)

```bash
kubectl apply -f https://github.com/argoproj-labs/argocd-ephemeral-access/releases/download/v1.1.0/install.yaml

kubectl rollout status deployment/backend -n argocd-ephemeral-access --timeout=180s
kubectl rollout status deployment/controller -n argocd-ephemeral-access --timeout=180s

kubectl get pods -n argocd-ephemeral-access
kubectl get crd | grep ephemeral-access
```

Namespace: `argocd-ephemeral-access`.

---

### Step 3 — Enable extension proxy

```bash
kubectl patch configmap argocd-cmd-params-cm -n argocd --type merge -p '{
  "data": {
    "server.enable.proxy.extension": "true"
  }
}'
```

---

### Step 4 — Configure Argo CD RBAC

Grant ephemeral access **only** to `role:readonly`. Do **not** add the invoke policy to `role:admin`.

**Important:** Always patch the **full** `policy.csv` and `scopes` together. Patching only `scopes` replaces `policy.csv` and drops the invoke line → **401 Unauthorized**.

```bash
kubectl patch configmap argocd-rbac-cm -n argocd --type merge -p "$(cat <<'EOF'
{
  "data": {
    "policy.default": "role:readonly",
    "scopes": "[email, ArgoCDClaim]",
    "policy.csv": "g, argocdaz-am-admin, role:admin\ng, argocdaz-am-readonly, role:readonly\np, role:readonly, extensions, invoke, ephemeral, allow\n"
  }
}
EOF
)"
```

Verify:

```bash
kubectl get configmap argocd-rbac-cm -n argocd -o yaml | grep -E 'scopes|ephemeral|argocdaz'
```

Expected:

- `scopes: '[email, ArgoCDClaim]'`
- `p, role:readonly, extensions, invoke, ephemeral, allow`

---

### Step 5 — Point Argo CD at the backend

```bash
kubectl patch configmap argocd-cm -n argocd --type merge -p "$(cat <<'EOF'
{
  "data": {
    "extension.config.ephemeral": "services:\n- url: http://backend.argocd-ephemeral-access.svc\n"
  }
}
EOF
)"
```

---

### Step 6 — Install UI extension on argocd-server

```bash
kubectl patch deployment argocd-server -n argocd \
  --patch-file kind/ephemeral-access/patch-argocd-server-extension.yaml

kubectl rollout status deployment/argocd-server -n argocd --timeout=300s
kubectl logs -n argocd deployment/argocd-server -c extension-ephemeral-access
```

---

### Step 7 — RoleTemplate and AccessBinding

```bash
kubectl apply -f kind/ephemeral-access/manifests/role-template-elevated-write.yaml
kubectl apply -f kind/ephemeral-access/manifests/access-binding-readonly.yaml

kubectl get roletemplates,accessbindings -n argocd-ephemeral-access
```

**RoleTemplate `elevated-write`** — grants sync, actions, and delete on the target app.

For **Argo CD v3.x**, use fine-grained delete (four segments after `delete/`):

| Policy action | Allows |
|---------------|--------|
| `sync` | Sync application |
| `action/*` | UI actions (restart, etc.) |
| `delete/*/Pod/*/*` | Delete Pods |
| `delete/*/*/*/*` | Delete any managed resource |

**AccessBinding** — only `argocdaz-am-readonly` may request elevation:

```yaml
spec:
  friendlyName: Elevated Write
  subjects:
    - argocdaz-am-readonly
  roleTemplateRef:
    name: elevated-write
```

The backend matches `subjects` against **`ArgoCDClaim`** values from the token. `john` (`argocdaz-am-admin`) is excluded.

---

### Step 8 — Restart argocd-server

```bash
kubectl rollout restart deployment/argocd-server -n argocd
kubectl rollout status deployment/argocd-server -n argocd --timeout=180s
```

---

### Step 9 — Test

**As `jane` (readonly):**

1. Open https://argocd.local:8443 → **LOG IN VIA KEYCLOAK**
2. User Info: groups `jane@example.com` + `argocdaz-am-readonly`
3. Open Application **`guestbook`** (project `demo`)
4. Request **Elevated Write** — must **not** return 401
5. While active, on cluster:

```bash
kubectl get appproject demo -n argocd -o yaml | grep -A25 'ephemeral-elevated'
```

Expect `groups: [jane@example.com]` and `delete/*/Pod/*/*` policies.

6. Sync and delete a Pod should work
7. After expiry, `groups` is removed from the AppProject role

**As `john` (admin):** no ephemeral UI; full admin access instead.

---

## Complete configuration reference

### `argocd-rbac-cm` (required for ephemeral access)

```yaml
data:
  policy.default: role:readonly
  scopes: '[email, ArgoCDClaim]'
  policy.csv: |
    g, argocdaz-am-admin, role:admin
    g, argocdaz-am-readonly, role:readonly
    p, role:readonly, extensions, invoke, ephemeral, allow
```

### `argocd-cm` (extension backend)

```yaml
data:
  extension.config.ephemeral: |
    services:
    - url: http://backend.argocd-ephemeral-access.svc
```

### `argocd-cmd-params-cm`

```yaml
data:
  server.enable.proxy.extension: "true"
```

### End-to-end matrix

| Layer | Setting | Value |
|-------|---------|-------|
| OpenLDAP | Read-only group | `argocdaz-am-readonly` → `jane` |
| OpenLDAP | Admin group | `argocdaz-am-admin` → `john` |
| Keycloak | Token claim | `ArgoCDClaim: ["argocdaz-am-readonly"]` |
| Keycloak | Email in token | `jane@example.com` (via `profile` / `email` scope) |
| Argo CD | `scopes` | `[email, ArgoCDClaim]` |
| Argo CD | Extension invoke | `p, role:readonly, extensions, invoke, ephemeral, allow` |
| Argo CD | Backend URL | `http://backend.argocd-ephemeral-access.svc` |
| AccessBinding | `subjects` | `argocdaz-am-readonly` only |
| RoleTemplate | Elevated permissions | sync, action/*, delete/*/Pod/*/*, delete/*/*/*/* |

---

## Optional — elevation duration

Default elevated access duration: **4 hours** (`backend-cm`).

Example — 30 minutes:

```bash
kubectl patch configmap backend-cm -n argocd-ephemeral-access --type merge -p '{
  "data": { "backend.defaultAccessDuration": "30m" }
}'
kubectl rollout restart deployment/backend -n argocd-ephemeral-access
```

---

## Verification commands

```bash
kubectl get pods -n argocd-ephemeral-access
kubectl get configmap argocd-cmd-params-cm -n argocd \
  -o jsonpath='{.data.server\.enable\.proxy\.extension}'; echo
kubectl get configmap argocd-cm -n argocd \
  -o jsonpath='{.data.extension\.config\.ephemeral}'; echo
kubectl get configmap argocd-rbac-cm -n argocd -o yaml | grep -E 'scopes|ephemeral|argocdaz'
kubectl get roletemplates,accessbindings -n argocd-ephemeral-access
kubectl get accessrequests -A
```

---

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| **401 Unauthorized** when requesting elevation | Missing `p, role:readonly, extensions, invoke, ephemeral, allow` | Re-apply [Step 4](#step-4--configure-argocd-rbac) full patch; log out/in |
| Groups correct but still 401 | Invoke line dropped from `policy.csv` | `kubectl get cm argocd-rbac-cm -n argocd -o yaml` — confirm ephemeral `p` line |
| Sync/delete fail while UI shows elevation | `scopes` missing `email` | `scopes: '[email, ArgoCDClaim]'`; re-request elevation |
| `Unable to delete resource` | Argo CD 3.x delete RBAC | RoleTemplate needs `delete/*/Pod/*/*` and `delete/*/*/*/*`; re-request |
| No ephemeral UI | App in `default` project | Use named AppProject (`demo`) |
| jane cannot request | Wrong token claim | `ArgoCDClaim` must include `argocdaz-am-readonly` |
| john sees ephemeral UI | Invoke policy on admin | Only add invoke policy to `role:readonly` |

Server log for 401:

```bash
kubectl logs -n argocd deployment/argocd-server -c argocd-server | grep -i 'unauthorized extension'
```

`permission denied: extensions, invoke, ephemeral` → invoke policy missing.

Backend / controller logs:

```bash
kubectl logs -n argocd-ephemeral-access deployment/backend -f
kubectl logs -n argocd-ephemeral-access deployment/controller -f
```

---

## Uninstall

```bash
kubectl delete -f kind/ephemeral-access/manifests/access-binding-readonly.yaml --ignore-not-found
kubectl delete -f kind/ephemeral-access/manifests/role-template-elevated-write.yaml --ignore-not-found
kubectl delete -f https://github.com/argoproj-labs/argocd-ephemeral-access/releases/download/v1.1.0/install.yaml
kubectl rollout restart deployment/argocd-server -n argocd
```

Remove `extension.config.ephemeral` from `argocd-cm` and revert `argocd-rbac-cm` if no longer needed.

---

## Related files

| Path | Purpose |
|------|---------|
| [`kind/ephemeral-access/manifests/`](../../kind/ephemeral-access/manifests/) | Sample app, RoleTemplate, AccessBinding |
| [`kind/ephemeral-access/patch-argocd-server-extension.yaml`](../../kind/ephemeral-access/patch-argocd-server-extension.yaml) | UI extension init container |
| [`kind/setup.sh`](../../kind/setup.sh) | Automated identity + Argo CD OIDC/RBAC |
| [`identity-stack-configuration.md`](./identity-stack-configuration.md) | Full OpenLDAP / Keycloak / Argo CD OIDC guide |
