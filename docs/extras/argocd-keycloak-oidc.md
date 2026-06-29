# ArgoCD + Keycloak OIDC with OpenLDAP

Step-by-step guide to configure ArgoCD on Kind to authenticate users through Keycloak, with users federated from OpenLDAP.

For a conceptual overview of what ArgoCD needs from identity providers and how **AD + Okta** maps to this **OpenLDAP + Keycloak** stack, see [ArgoCD identity requirements (AD/Okta → OSS)](./argocd-identity-requirements.md).

For a consolidated **configuration checklist** (OpenLDAP, Keycloak, and ArgoCD settings in one place), see [Identity stack configuration reference](./identity-stack-configuration.md).

This matches the stack in this repository:

| Component | URL |
|-----------|-----|
| Keycloak | http://keycloak.local:8180 |
| OpenLDAP | ldap://localhost:389 |
| phpLDAPadmin | http://localhost:8090 |
| ArgoCD (Kind) | https://argocd.local:8443 |
| LDAP test users | `john` / `jane` (password: `password`) |
| LDAP group | `developers` |

---

## How the pieces fit together

```mermaid
sequenceDiagram
    participant Browser
    participant ArgoCD
    participant Keycloak
    participant OpenLDAP

    Browser->>ArgoCD: Open UI, click "Login via Keycloak"
    ArgoCD->>Browser: Redirect to Keycloak login
    Browser->>Keycloak: Enter john / password
    Keycloak->>OpenLDAP: Validate credentials
    OpenLDAP-->>Keycloak: OK + group membership
    Keycloak-->>Browser: ID token (with groups claim)
    Browser->>ArgoCD: Callback with auth code
    ArgoCD->>Keycloak: Exchange code for token
    Keycloak-->>ArgoCD: Token (issuer, groups, etc.)
    ArgoCD->>ArgoCD: Map groups to RBAC roles
    ArgoCD-->>Browser: Logged in
```

- **OpenLDAP** stores users and groups.
- **Keycloak** federates LDAP users and acts as the OIDC provider.
- **ArgoCD** trusts Keycloak and maps LDAP groups (e.g. `developers`) to ArgoCD roles.

---

## Part 1: Prerequisites

### 1.1 Start the identity stack

```bash
cd /home/prathap/Projects/tools
docker compose up -d openldap keycloak keycloak-db phpldapadmin
```

### 1.2 Add hostnames

Your browser and ArgoCD must use **stable hostnames**, not raw IPs.

Add to `/etc/hosts`:

```
127.0.0.1 keycloak.local
127.0.0.1 argocd.local
```

**Why:** Keycloak puts the issuer URL (`iss` claim) in tokens. ArgoCD must use the **same issuer URL** for discovery and validation. Using `localhost` in some places and an IP in others breaks login.

### 1.3 Verify LDAP users exist

Open http://localhost:8090 (phpLDAPadmin):

- **Login DN:** `cn=admin,dc=example,dc=com`
- **Password:** `adminpassword`

Confirm under `ou=people,dc=example,dc=com`:

- `uid=john`
- `uid=jane`

And under `ou=groups,dc=example,dc=com`:

- `cn=developers` (members: john, jane)


### 1.4 LDAP directory naming (DN, dc, ou, cn)

OpenLDAP stores entries in a **tree**. Each entry has a **Distinguished Name (DN)** — its full path from the root, built from **RDN** segments (the `attribute=value` pairs separated by commas).

Example group DN from this stack:

```text
cn=developers,ou=groups,dc=example,dc=com
│              │          └─ domain root
│              └─ organizational folder
└─ group name
```

| Part | Stands for | Role in this repo | Example |
|------|------------|-------------------|---------|
| **`dc`** | Domain Component | Root of the tree; from domain `example.com` | `dc=example,dc=com` |
| **`ou`** | Organizational Unit | Container (folder) — not a login identity | `ou=people`, `ou=groups` |
| **`cn`** | Common Name | Name of an entry — used for **groups** here | `cn=developers` |
| **`uid`** | User ID | Login name for **users** (not `cn` in this repo) | `uid=john` |

Directory layout:

```text
dc=example,dc=com
├── cn=admin              ← Keycloak/phpLDAPadmin bind (superuser)
├── cn=readonly           ← Keycloak LDAP federation read bind
├── ou=people             ← ou = container
│   ├── uid=john          ← user (login: john)
│   └── uid=jane
└── ou=groups             ← ou = container
    └── cn=developers     ← group (ArgoCD RBAC maps this name)
```

**How this maps to Keycloak** (Part 2.2):

| Keycloak setting | LDAP value | Meaning |
|------------------|------------|---------|
| Bind DN | `cn=readonly,dc=example,dc=com` | Service account to search LDAP |
| Users DN | `ou=people,dc=example,dc=com` | Where user entries live |
| Groups DN | `ou=groups,dc=example,dc=com` | Where group entries live |
| Username LDAP attribute | `uid` | Login field (`john`, not full DN) |
| Group name LDAP attribute | `cn` | Group name in token (`developers`) |

A **DN** is the full path (e.g. `uid=john,ou=people,dc=example,dc=com`). Keycloak and users typically interact with the short **username** (`john`) or **group name** (`developers`), not the full DN.

More detail: [OpenLDAP vs Active Directory](./openldap-vs-active-directory.md) · [OpenLDAP user and group CLI](./openldap-users-groups.md)

---

## Part 2: Configure Keycloak

Open http://keycloak.local:8180/admin

- **Login:** `admin` / `adminpassword`

### 2.1 Create a realm

A **realm** is an isolated tenant (users, clients, settings).

1. Top-left dropdown → **Create realm**
2. Realm name: `tools`
3. Click **Create**

Work inside the `tools` realm from here on.

### 2.2 Connect OpenLDAP (User Federation)

This tells Keycloak to authenticate users against LDAP.

1. Go to **User federation** → **Add provider** → **ldap**

| Setting | Value | Why |
|---------|-------|-----|
| UI display name | `ldap` | Label only |
| Vendor | `Other` | OpenLDAP is not Active Directory |
| Connection URL | `ldap://openldap:389` | Docker service name (Keycloak and OpenLDAP share the compose network) |
| Bind type | `simple` | Standard LDAP bind |
| Bind DN | `cn=readonly,dc=example,dc=com` | Read-only account from compose setup |
| Bind credentials | `readonlypassword` | From `.env` |
| Edit mode | `READ_ONLY` | Users live in LDAP, not Keycloak |
| Users DN | `ou=people,dc=example,dc=com` | Where users are stored |
| Username LDAP attribute | `uid` | Login name = `john`, not full DN |
| RDN LDAP attribute | `uid` | Relative DN component |
| UUID LDAP attribute | `entryUUID` | Stable user ID for sync |
| User object classes | `inetOrgPerson, organizationalPerson` | Matches bootstrap LDIF |
| Search scope | `Subtree` | Search nested OUs |

**LDAP groups** (Advanced settings):

| Setting | Value |
|---------|-------|
| Groups DN | `ou=groups,dc=example,dc=com` |
| Group name LDAP attribute | `cn` |
| Group object classes | `groupOfNames` |
| Membership LDAP attribute | `member` |
| Mode | `READ_ONLY` |
| User roles retrieve strategy | `Load groups by member attribute` |

3. Click **Save**
4. Click **Synchronize all users**

**Verify:** **Users** → search `john` — you should see federated LDAP users.

### 2.3 Create the ArgoCD OIDC client

An OIDC **client** represents ArgoCD as an app that Keycloak authenticates.

1. **Clients** → **Create client**

**General settings:**

| Field | Value |
|-------|-------|
| Client type | OpenID Connect |
| Client ID | `argocd` |

**Capability config:**

| Field | Value |
|-------|-------|
| Client authentication | ON (confidential client) |
| Standard flow | ON (authorization code flow) |
| Direct access grants | OFF |

**Login settings:**

| Field | Value |
|-------|-------|
| Valid redirect URIs | `https://argocd.local:8443/auth/callback` |
| Web origins | `https://argocd.local:8443` |

2. Click **Save**

**Get the client secret:**

1. Open client `argocd` → **Credentials** tab
2. Copy the **Client secret** (needed for ArgoCD later)

**Why the redirect URI:** After login, Keycloak sends the browser back to ArgoCD at `/auth/callback` with an authorization code. It must match exactly.

### 2.4 Add groups to the token

ArgoCD RBAC uses **groups** from the ID token. By default Keycloak does not include them.

1. Client `argocd` → **Client scopes** → open **`argocd-dedicated`**
2. **Configure a new mapper** → **Group Membership**
3. Configure:

| Field | Value |
|-------|-------|
| Name | `groups` |
| Token Claim Name | `groups` |
| Full group path | OFF |
| Add to ID token | ON |
| Add to access token | ON |
| Add to userinfo | ON |

4. Save

**Critical:** The mapper must live on the **`argocd-dedicated`** client scope (not only the realm `groups` scope). Without it, the ID token may omit `groups` even when john appears in the `developers` group in Keycloak.

**Verify later:** log in as `john`, decode the ID token at https://jwt.io — you should see `"groups": ["developers"]`.

**ArgoCD admin UI:** Projects, Clusters, and Repositories are under the **gear icon (Settings)** in the left sidebar — visible only with `role:admin` (via the `developers` group).

---

## Part 3: Install ArgoCD on Kind

### 3.1 Create the Kind cluster

The file `kind/kind-config.yaml` maps:

- host `8443` → ArgoCD HTTPS NodePort `30443`
- host `8080` → ArgoCD HTTP NodePort `30080`

```bash
kind create cluster --config kind/kind-config.yaml
kubectl config use-context kind-tools
```

### 3.2 Install ArgoCD

```bash
kubectl create namespace argocd
kubectl create -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl rollout status deployment/argocd-server -n argocd
```

### 3.3 Expose ArgoCD via NodePort

```bash
kubectl patch svc argocd-server -n argocd --type merge -p '{
  "spec": {
    "type": "NodePort",
    "ports": [
      {"name": "http",  "port": 80,  "targetPort": 8080, "nodePort": 30080, "protocol": "TCP"},
      {"name": "https", "port": 443, "targetPort": 8080, "nodePort": 30443, "protocol": "TCP"}
    ]
  }
}'
```

Open https://argocd.local:8443 (accept the self-signed certificate warning).

---

## Part 4: Configure ArgoCD for OIDC

ArgoCD uses three Kubernetes objects:

| Object | Purpose |
|--------|---------|
| `argocd-cm` | OIDC provider config + public URL |
| `argocd-secret` | Client secret (sensitive) |
| `argocd-rbac-cm` | Map Keycloak groups → ArgoCD roles |

### 4.1 Set the ArgoCD URL and OIDC config

```bash
kubectl edit configmap argocd-cm -n argocd
```

Add or update under `data:`:

```yaml
data:
  url: https://argocd.local:8443
  oidc.config: |
    name: Keycloak
    issuer: http://keycloak.local:8180/realms/tools
    clientID: argocd
    clientSecret: $oidc.keycloak.clientSecret
    requestedScopes:
      - openid
      - profile
      - email
      - ArgoCDClaim
    requestedIDTokenClaims:
      ArgoCDClaim:
        essential: true
```

**Field meanings:**

- `url` — must match what users open in the browser
- `issuer` — Keycloak realm URL; ArgoCD fetches `.well-known/openid-configuration` from here
- `clientID` — must match the Keycloak client
- `clientSecret: $oidc.keycloak.clientSecret` — reference to a key in `argocd-secret`, not the raw secret inline
- `groups` scope/claim — needed for RBAC

### 4.2 Store the client secret

```bash
# Replace with your actual secret from Keycloak
CLIENT_SECRET='your-keycloak-client-secret'

kubectl patch secret argocd-secret -n argocd \
  -p "{\"data\":{\"oidc.keycloak.clientSecret\":\"$(echo -n $CLIENT_SECRET | base64)\"}}"
```

**Why a separate secret:** Keeps credentials out of ConfigMaps (which are often logged or stored in Git).

### 4.3 Configure RBAC (LDAP group → ArgoCD role)

```bash
kubectl edit configmap argocd-rbac-cm -n argocd
```

Example — give LDAP group `developers` admin access:

```yaml
data:
  policy.default: role:readonly
  policy.csv: |
    g, developers, role:admin
  scopes: '[groups]'
```

**Meaning:**

- `g, developers, role:admin` — Keycloak group `developers` → ArgoCD `admin` role
- `policy.default: role:readonly` — users without a mapped group get read-only access
- `scopes: '[groups]'` — tell ArgoCD to read groups from the token

### 4.4 Restart ArgoCD server

```bash
kubectl rollout restart deployment/argocd-server -n argocd
kubectl rollout status deployment/argocd-server -n argocd
```

---

## Part 5: Fix networking (common local Kind issue)

**Problem:** ArgoCD runs **inside** Kind. Your browser reaches Keycloak at `keycloak.local:8180`, but the ArgoCD **pod** may not resolve that hostname to your host machine.

**Symptom:** "Login via Keycloak" fails with issuer or discovery errors in `argocd-server` logs.

**Fix:** Point `keycloak.local` inside the ArgoCD pod to the Docker bridge gateway (where host port 8180 is published):

```bash
# Find gateway IP of the compose network
GATEWAY=$(docker network inspect tools_tools --format '{{range .IPAM.Config}}{{.Gateway}}{{end}}')
echo $GATEWAY   # e.g. 172.19.0.1

kubectl patch deployment argocd-server -n argocd --type=json -p="[
  {\"op\":\"add\",\"path\":\"/spec/template/spec/hostAliases\",\"value\":[
    {\"ip\":\"$GATEWAY\",\"hostnames\":[\"keycloak.local\"]}
  ]}
]"

kubectl rollout restart deployment/argocd-server -n argocd
```

**Why this works:**

- **Browser:** `keycloak.local` → `/etc/hosts` → `127.0.0.1:8180`
- **ArgoCD pod:** `keycloak.local` → `hostAliases` → `$GATEWAY:8180` → host-published Keycloak
- Same hostname and issuer URL in tokens — OIDC validation succeeds

---

## Part 6: Test the login flow

1. Open https://argocd.local:8443
2. Click **LOG IN VIA KEYCLOAK** (not the local admin form)
3. On the Keycloak login page, sign in as `john` / `password`
4. You should land back in ArgoCD as an authenticated user with admin rights (via the `developers` group)

**Optional checks:**

```bash
# ArgoCD server logs
kubectl logs -n argocd deployment/argocd-server -f

# Confirm LDAP user exists in Keycloak
# Keycloak Admin → realm tools → Users → john
```

**Local admin fallback** (break-glass, not OIDC):

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath="{.data.password}" | base64 -d; echo
```

---

## Part 7: Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Redirect URI mismatch | Keycloak client redirect ≠ ArgoCD callback | Set `https://argocd.local:8443/auth/callback` exactly |
| Invalid issuer | `issuer` in `argocd-cm` ≠ token `iss` claim | Use `http://keycloak.local:8180/realms/tools` everywhere |
| Failed to query provider | ArgoCD pod can't reach Keycloak | Add `hostAliases` (Part 5) |
| Login works but no permissions / missing Settings sidebar | No `groups` in ID token or wrong RBAC `scopes` | Token needs `"groups": ["developers"]`; set `scopes: '[groups]'` in `argocd-rbac-cm`; add LDAP group mapper + group scope mapper in Keycloak |
| `developers` has no admin | RBAC not mapping groups | Check `argocd-rbac-cm` has `scopes: '[groups]'` and `g, developers, role:admin` |
| `invalid_scope` / Invalid scopes `groups` | No `groups` client scope in Keycloak | Create client scope `groups` and add as default on `argocd` client (or run `kind/keycloak-config.sh`) |
| `unauthorized_client` / Invalid client credentials | `argocd-secret` client secret ≠ Keycloak `argocd` client | Sync from `.env`: `bash kind/sync-argocd-client-secret.sh` |
| Invalid username or password (Keycloak) | LDAP user missing or `ldapadd` failed | `posixAccount` needs `homeDirectory`; load [`ldap/bootstrap/50-users.ldif`](../ldap/bootstrap/50-users.ldif), then **Synchronize all users** in Keycloak |
| LDAP auth fails | Wrong bind DN or users DN | Re-check federation settings against phpLDAPadmin tree |

---

## Summary checklist

- [ ] OpenLDAP users/groups visible in phpLDAPadmin
- [ ] Keycloak realm `tools` created
- [ ] LDAP user federation configured and synced
- [ ] OIDC client `argocd` with correct redirect URI
- [ ] Groups mapper adds `groups` to ID token
- [ ] ArgoCD installed and exposed on https://argocd.local:8443
- [ ] `argocd-cm` has `url` + `oidc.config`
- [ ] `argocd-secret` has `oidc.keycloak.clientSecret`
- [ ] `argocd-rbac-cm` maps `developers` → `role:admin`
- [ ] `hostAliases` lets ArgoCD pod reach Keycloak
- [ ] Login as `john` via Keycloak works
