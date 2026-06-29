# Identity Stack Configuration Reference

Complete configuration reference for **OpenLDAP → Keycloak → ArgoCD** in this repository. Use this as a checklist when setting up manually or troubleshooting a working homelab stack.

| Guide type | Document |
|------------|----------|
| Step-by-step setup | [ArgoCD + Keycloak OIDC with OpenLDAP](./argocd-keycloak-oidc.md) |
| LDAP CLI operations | [OpenLDAP user and group management](./openldap-users-groups.md) |
| Conceptual overview | [ArgoCD identity requirements (AD/Okta → OSS)](./argocd-identity-requirements.md) |
| AD vs OpenLDAP terms | [OpenLDAP vs Active Directory](./openldap-vs-active-directory.md) |

Automated setup: [`kind/setup.sh`](../kind/setup.sh) · Keycloak only: [`kind/keycloak-config.sh`](../kind/keycloak-config.sh)

**Updated RBAC pattern:** For custom claim **`ArgoCDClaim`** with LDAP groups prefixed **`argocdaz-am-*`**, see [Alternative setup: ArgoCDClaim](#alternative-setup-argocdclaim-with-argocdaz-am-groups) at the end of this document. The sections above document the original **`groups`** claim setup.

**Ephemeral elevated access** (argoproj-labs) for `argocdaz-am-readonly` only: [Argo CD Ephemeral Access guide](./argocd-ephemeral-access.md).

---

## Architecture

```mermaid
flowchart LR
    LDAP["OpenLDAP\nusers + groups"]
    KC["Keycloak\nOIDC IdP"]
    ArgoCD["ArgoCD\nRBAC"]

    LDAP -->|"User federation"| KC
    KC -->|"ID token + groups claim"| ArgoCD
```

| Layer | Responsibility |
|-------|------------------|
| **OpenLDAP** | Source of truth for users (`uid`) and groups (`cn`) |
| **Keycloak** | LDAP federation, OIDC issuer, **`groups` claim in ID token** |
| **ArgoCD** | Trust Keycloak OIDC, map `developers` group → `role:admin` |

---

## Environment variables (`.env`)

Copy [`.env.example`](../.env.example) to `.env`. Values used across the stack:

| Variable | Default | Used by |
|----------|---------|---------|
| `LDAP_DOMAIN` | `example.com` | OpenLDAP base DN, Keycloak LDAP DNs |
| `LDAP_ADMIN_PASSWORD` | `adminpassword` | OpenLDAP admin, phpLDAPadmin |
| `LDAP_READONLY_USER_PASSWORD` | `readonlypassword` | Keycloak LDAP bind |
| `KEYCLOAK_HOSTNAME` | `keycloak.local` | Issuer URL, hostAliases |
| `KEYCLOAK_HTTP_PORT` | `8180` | Keycloak, issuer URL |
| `KEYCLOAK_REALM` | `tools` | Keycloak realm, issuer path |
| `KEYCLOAK_ADMIN_USER` / `KEYCLOAK_ADMIN_PASSWORD` | `admin` / `adminpassword` | Keycloak admin console |
| `ARGOCD_HOSTNAME` | `argocd.local` | ArgoCD URL |
| `ARGOCD_URL` | `https://argocd.local:8443` | ArgoCD public URL, OIDC redirect |
| `ARGOCD_CLIENT_SECRET` | `argocd-client-secret-change-me` | Keycloak client + `argocd-secret` |
| `KIND_CLUSTER_NAME` | `tools` | Kind cluster name |

**Hosts file** (required):

```text
127.0.0.1 keycloak.local
127.0.0.1 argocd.local
```

---

## OpenLDAP configuration

### Docker Compose

Service: `openldap` (image `osixia/openldap:1.5.0`)

| Setting | Value |
|---------|-------|
| Port | `389` (LDAP), `636` (LDAPS) |
| Domain | `LDAP_DOMAIN` → base DN `dc=example,dc=com` |
| Admin DN | `cn=admin,dc=example,dc=com` |
| Read-only DN | `cn=readonly,dc=example,dc=com` |
| Bootstrap LDIF | [`ldap/bootstrap/`](../ldap/bootstrap/) mounted at container startup |

Start:

```bash
docker compose up -d openldap phpldapadmin
```

### Directory layout

```text
dc=example,dc=com
├── cn=admin
├── cn=readonly
├── ou=people
│   ├── uid=john
│   └── uid=jane
└── ou=groups
    ├── cn=developers           # legacy groups-claim setup
    ├── cn=argocdaz-am-admin    # ArgoCDClaim setup (john)
    └── cn=argocdaz-am-readonly # ArgoCDClaim setup (jane)
```

| DN component | Purpose |
|--------------|---------|
| `ou=people` | User entries |
| `ou=groups` | Group entries |
| `uid=john` | Login name (Keycloak username attribute) |
| `cn=developers` | Group name (ArgoCD RBAC input) |

### User entry requirements

Users must include **`homeDirectory`** and **`loginShell`** when using `posixAccount` — the OpenLDAP image rejects entries without them.

Example ([`ldap/bootstrap/50-users.ldif`](../ldap/bootstrap/50-users.ldif)):

```ldif
dn: uid=john,ou=people,dc=example,dc=com
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
uid: john
sn: Doe
givenName: John
cn: John Doe
displayName: John Doe
uidNumber: 10000
gidNumber: 10000
homeDirectory: /home/john
loginShell: /bin/bash
userPassword: password
mail: john@example.com
```

```bash
docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  < ldap/bootstrap/50-users.ldif
```

### Group entry requirements

Groups use `groupOfNames` — **at least one `member`** is required at creation.

```ldif
dn: cn=developers,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: developers
member: uid=john,ou=people,dc=example,dc=com
member: uid=jane,ou=people,dc=example,dc=com
```

### OpenLDAP checklist

- [ ] Base DN matches `LDAP_DOMAIN` (`example.com` → `dc=example,dc=com`)
- [ ] Users under `ou=people,dc=example,dc=com`
- [ ] Groups under `ou=groups,dc=example,dc=com`
- [ ] Users have `homeDirectory` + `loginShell` (posixAccount)
- [ ] Group `developers` includes intended members
- [ ] `cn=readonly,dc=example,dc=com` can read users and groups
- [ ] Test bind: `uid=john` / `password` works

---

## Keycloak configuration

### Admin access

| | Value |
|---|-------|
| URL | http://keycloak.local:8180/admin |
| Master realm login | `admin` / `adminpassword` |
| Work in realm | **`tools`** (not `master`) |

### Realm

| Setting | Value |
|---------|-------|
| Realm name | `tools` |
| Issuer URL | `http://keycloak.local:8180/realms/tools` |

### LDAP user federation

**User federation** → **ldap** (Vendor: **Other**)

| Setting | Value |
|---------|-------|
| Connection URL | `ldap://openldap:389` |
| Bind DN | `cn=readonly,dc=example,dc=com` |
| Bind credentials | `readonlypassword` (from `.env`) |
| Edit mode | `READ_ONLY` |
| Users DN | `ou=people,dc=example,dc=com` |
| Username LDAP attribute | `uid` |
| RDN LDAP attribute | `uid` |
| UUID LDAP attribute | `entryUUID` |
| User object classes | `inetOrgPerson, organizationalPerson` |
| Search scope | `Subtree` |

**LDAP groups** (advanced):

| Setting | Value |
|---------|-------|
| Groups DN | `ou=groups,dc=example,dc=com` |
| Group name LDAP attribute | `cn` |
| Group object classes | `groupOfNames` |
| Membership LDAP attribute | `member` |
| Mode | `READ_ONLY` |
| User roles retrieve strategy | `Load groups by member attribute` |

After saving: **Synchronize all users**.

### LDAP group mapper (required)

Add a federation **Mapper** of type **group-ldap-mapper** so LDAP groups sync into Keycloak as realm groups.

| Setting | Value |
|---------|-------|
| Name | `group-mapper` |
| Groups DN | `ou=groups,dc=example,dc=com` |
| Group name LDAP attribute | `cn` |
| Group object classes | `groupOfNames` |
| Membership LDAP attribute | `member` |
| Membership attribute type | `DN` |
| Mode | `READ_ONLY` |

Without this mapper, users may appear in Keycloak but **`groups` will not reach the OIDC token**.

Automated by [`kind/keycloak-config.sh`](../kind/keycloak-config.sh) (`ensure_ldap_group_mapper`).

### OIDC client for ArgoCD

ArgoCD authenticates users through a confidential OIDC client in realm **`tools`**. The client must expose a **`groups`** claim in the ID token so ArgoCD RBAC can map LDAP groups to roles.

**Quick automated setup** (creates client, scopes, and mappers):

```bash
bash kind/keycloak-config.sh
```

The sections below describe the same configuration manually in the Keycloak admin UI or via `kcadm`.

---

#### Step 1 — Create the client (Admin Console)

1. Open http://keycloak.local:8180/admin and sign in as `admin`.
2. Switch to realm **`tools`** (top-left realm dropdown — not `master`).
3. Go to **Clients** → **Create client**.

**General settings:**

| Field | Value |
|-------|-------|
| Client type | OpenID Connect |
| Client ID | `argocd` |
| Name | `ArgoCD` (optional) |

Click **Next**.

**Capability config:**

| Field | Value |
|-------|-------|
| Client authentication | **ON** (confidential client) |
| Authorization | OFF |
| Authentication flow | **Standard flow** ON |
| Direct access grants | **OFF** |
| Implicit flow | OFF |
| Service accounts roles | OFF |

Click **Next**, then **Save**.

---

#### Step 2 — Login and access settings

Open client **`argocd`** → **Settings** tab:

| Field | Value |
|-------|-------|
| Root URL | *(leave empty)* |
| Home URL | *(leave empty)* |
| Valid redirect URIs | `https://argocd.local:8443/auth/callback` |
| Valid post logout redirect URIs | `+` (allow all configured redirect URIs) |
| Web origins | `https://argocd.local:8443` |
| Admin URL | *(leave empty)* |

Click **Save**.

| Setting | Why |
|---------|-----|
| Redirect URI | Must exactly match ArgoCD's OIDC callback path (`/auth/callback`) |
| Web origins | Allows browser CORS during login redirect |
| `+` post-logout | Accepts logout redirects back to ArgoCD |

---

#### Step 3 — Set the client secret

1. Open client **`argocd`** → **Credentials** tab.
2. Set **Client authenticator** to `Client Id and Secret`.
3. Copy or set the **Client secret** to the value of `ARGOCD_CLIENT_SECRET` in `.env` (default: `argocd-client-secret-change-me`).
4. Click **Regenerate** only if you intend to update `.env` and `argocd-secret` to match.

The same secret must later be stored in Kubernetes `argocd-secret` as `oidc.keycloak.clientSecret`.

---

#### Step 4 — Create realm client scope `groups`

ArgoCD requests the `groups` scope. Keycloak must advertise it and map realm group membership into the token.

1. Go to **Client scopes** → **Create client scope**.
2. Set **Name** to `groups`, **Type** to `Default`, **Protocol** to `openid-connect`.
3. Click **Save**.
4. Open scope **`groups`** → **Mappers** tab → **Configure a new mapper** → **Group Membership**.
5. Set:

| Field | Value |
|-------|-------|
| Name | `groups` |
| Token Claim Name | `groups` |
| Full group path | OFF |
| Add to ID token | **ON** |
| Add to access token | ON |
| Add to userinfo | ON |

6. Click **Save**.

---

#### Step 5 — Assign `groups` as a default scope on client `argocd`

**Check first — it may already be assigned.** Keycloak only lists **unassigned** scopes in the **Add client scope** picker. If `groups` does not appear there, it is usually because it is already attached to the client.

1. Go to **Clients** → **`argocd`** → **Client scopes** tab.
2. Look at the **Assigned client scopes** section (Keycloak 26 may label this **Default** / **Optional** sub-tabs).
3. If **`groups`** is already listed under **Default client scopes**, **skip this step** — nothing more to add.

To add it only when missing:

1. Confirm realm scope exists: **Client scopes** (left menu) → **`groups`** must be present. If not, complete **Step 4** first.
2. Return to **Clients** → **`argocd`** → **Client scopes** → **Add client scope**.
3. Select **`groups`** → **Add** → choose **Default** (not Optional).

Verify from the CLI:

```bash
python3 kind/debug-oidc-connectivity.py
```

Look for `groups on argocd default: True` in the output.

Without `groups` as a default scope, ArgoCD receives `invalid_scope: groups` during login.

---

#### Step 6 — Add Group Membership mapper to `argocd-dedicated` (critical)

Keycloak auto-creates a client-dedicated scope named **`argocd-dedicated`** when the client is saved. The authorization-code flow used by ArgoCD requires the groups mapper on **this** scope — mappers on the realm `groups` scope alone are not always sufficient.

1. Go to **Clients** → **`argocd`** → **Client scopes** tab.
2. Click **`argocd-dedicated`** (under **Dedicated** scopes, or via the scope name link).
3. Open the **Mappers** tab → **Configure a new mapper** → **Group Membership**.
4. Set the same values as Step 4 (`groups` claim, add to ID token **ON**).
5. Click **Save**.

---

#### Step 7 — Add client-level mapper (optional backup)

1. Go to **Clients** → **`argocd`** → **Client scopes** tab → **Dedicated scope** → **Mappers**,  
   **or** **Clients** → **`argocd`** → **Client scopes** → **Evaluate** → check mappers on dedicated scope.
2. Alternatively: **Clients** → **`argocd`** → direct **Mappers** tab (if visible in your Keycloak version).
3. Add **Group Membership** mapper named `groups` with the same settings as Step 4.

This duplicates Step 6 in some Keycloak versions; Step 6 is the one that must not be skipped.

---

#### Step 8 — Verify client configuration

| Check | Expected |
|-------|----------|
| Client ID | `argocd` |
| Client authentication | ON |
| Standard flow | ON |
| Redirect URI | `https://argocd.local:8443/auth/callback` |
| Client secret | Matches `ARGOCD_CLIENT_SECRET` in `.env` |
| Default scopes include `groups` | Yes |
| `argocd-dedicated` has `groups` mapper | Yes, ID token ON |
| Issuer | `http://keycloak.local:8180/realms/tools` |

Confirm `groups` is advertised:

```bash
curl -s http://127.0.0.1:8180/realms/tools/.well-known/openid-configuration \
  | python3 -c "import sys,json; print('groups' in json.load(sys.stdin).get('scopes_supported',[]))"
```

Expected output: `True`

---

#### CLI alternative — create client with `kcadm`

Log in to the admin CLI inside the Keycloak container:

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh config credentials \
  --server http://localhost:8080 \
  --realm master \
  --user admin \
  --password adminpassword
```

Create the client (matches [`kind/keycloak-config.sh`](../kind/keycloak-config.sh)):

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh create clients -r tools \
  -s clientId=argocd \
  -s enabled=true \
  -s clientAuthenticatorType=client-secret \
  -s secret=argocd-client-secret-change-me \
  -s 'redirectUris=["https://argocd.local:8443/auth/callback"]' \
  -s 'webOrigins=["https://argocd.local:8443","+"]' \
  -s standardFlowEnabled=true \
  -s directAccessGrantsEnabled=false \
  -s publicClient=false \
  -s protocol=openid-connect \
  -s 'attributes.post.logout.redirect.uris=["+"]'
```

Get the internal client UUID:

```bash
CLIENT_ID=$(docker exec keycloak /opt/keycloak/bin/kcadm.sh get clients -r tools \
  -q clientId=argocd --fields id --format csv --noquotes | head -1)
echo "Client UUID: ${CLIENT_ID}"
```

Add a client-level Group Membership mapper:

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh create \
  "clients/${CLIENT_ID}/protocol-mappers/models" -r tools \
  -s name=groups \
  -s protocol=openid-connect \
  -s protocolMapper=oidc-group-membership-mapper \
  -s 'config.claim.name=groups' \
  -s 'config.full.path=false' \
  -s 'config.id.token.claim=true' \
  -s 'config.access.token.claim=true' \
  -s 'config.userinfo.token.claim=true'
```

Create realm client scope `groups` and attach it as a default scope:

```bash
GROUPS_SCOPE_ID=$(docker exec keycloak /opt/keycloak/bin/kcadm.sh create client-scopes -r tools \
  -s name=groups -s protocol=openid-connect -i)

docker exec keycloak /opt/keycloak/bin/kcadm.sh create \
  "client-scopes/${GROUPS_SCOPE_ID}/protocol-mappers/models" -r tools \
  -s name=groups \
  -s protocol=openid-connect \
  -s protocolMapper=oidc-group-membership-mapper \
  -s 'config."claim.name"=groups' \
  -s 'config."full.path"=false' \
  -s 'config."id.token.claim"=true' \
  -s 'config."access.token.claim"=true' \
  -s 'config."userinfo.token.claim"=true'

docker exec keycloak /opt/keycloak/bin/kcadm.sh update \
  "clients/${CLIENT_ID}/default-client-scopes/${GROUPS_SCOPE_ID}" -r tools
```

Add Group Membership mapper to the `argocd-dedicated` scope:

```bash
DEDICATED_SCOPE_ID=$(docker exec keycloak /opt/keycloak/bin/kcadm.sh get client-scopes -r tools \
  -q name=argocd-dedicated --fields id --format csv --noquotes | head -1)

docker exec keycloak /opt/keycloak/bin/kcadm.sh create \
  "client-scopes/${DEDICATED_SCOPE_ID}/protocol-mappers/models" -r tools \
  -s name=groups \
  -s protocol=openid-connect \
  -s protocolMapper=oidc-group-membership-mapper \
  -s 'config."claim.name"=groups' \
  -s 'config."full.path"=false' \
  -s 'config."id.token.claim"=true' \
  -s 'config."access.token.claim"=true' \
  -s 'config."userinfo.token.claim"=true'
```

Replace `argocd-client-secret-change-me` with your actual `ARGOCD_CLIENT_SECRET` from `.env`.

---

#### Configuration summary (reference)

| Setting | Value |
|---------|-------|
| Client type | OpenID Connect |
| Client ID | `argocd` |
| Client authentication | ON (confidential) |
| Standard flow | ON |
| Direct access grants | OFF |
| Valid redirect URIs | `https://argocd.local:8443/auth/callback` |
| Web origins | `https://argocd.local:8443` |
| Client secret | Same as `ARGOCD_CLIENT_SECRET` in `.env` |
| Default client scope | `groups` (with Group Membership mapper) |
| Dedicated client scope | `argocd-dedicated` (with Group Membership mapper) |

### OIDC scopes and group mappers (reference)

The three mappers below correspond to **Steps 4–7** above. All three are required for a working ArgoCD login with group-based RBAC.

#### 1. Realm client scope `groups`

Created in Step 4; assigned as default scope in Step 5.

| Field | Value |
|-------|-------|
| Name | `groups` |
| Token Claim Name | `groups` |
| Full group path | OFF |
| Add to ID token | ON |

#### 2. Client scope `argocd-dedicated`

Auto-created with the client; mapper added in Step 6. **Critical** for the authorization-code flow.

| Field | Value |
|-------|-------|
| Scope name | `argocd-dedicated` |
| Mapper type | Group Membership |
| Token Claim Name | `groups` |
| Add to ID token | ON |

#### 3. Client-level mapper

Optional backup added in Step 7.

### Verify Keycloak groups

| Check | Where |
|-------|-------|
| LDAP group exists | **Groups** → `developers` |
| User is member | **Groups** → `developers` → Members → `john` |
| `groups` scope exists | **Client scopes** → `groups` |
| Mapper on `argocd-dedicated` | Client `argocd` → Client scopes → `argocd-dedicated` → Mappers |

### Test token (use `argocd` client, not `admin-cli`)

The `admin-cli` token is **not** what ArgoCD uses and will not include `groups` for RBAC testing.

After login via ArgoCD, decode the **ID token** (`aud: argocd`):

```json
{
  "iss": "http://keycloak.local:8180/realms/tools",
  "aud": "argocd",
  "preferred_username": "john",
  "groups": ["developers"]
}
```

### Keycloak checklist

- [ ] Realm `tools` exists
- [ ] LDAP federation configured (Vendor: Other)
- [ ] LDAP **group-ldap-mapper** exists
- [ ] Users synced (`john`, `jane` visible)
- [ ] Group `developers` exists with members
- [ ] OIDC client `argocd` with correct redirect URI
- [ ] Client secret matches `.env` / `argocd-secret`
- [ ] Client scope **`groups`** with Group Membership mapper
- [ ] **`argocd-dedicated`** scope has Group Membership mapper
- [ ] ID token contains `"groups": ["developers"]`

---

## ArgoCD Install & configuration

ArgoCD runs on **Kind** and uses three Kubernetes objects plus networking fixes.

**Quick automated setup** (Kind cluster + ArgoCD install + OIDC):

```bash
bash kind/setup.sh
```

The sections below describe the same installation manually.

### Install ArgoCD on Kind

#### Create the Kind cluster

The file [`kind/kind-config.yaml`](../kind/kind-config.yaml) maps:

- host `8443` → ArgoCD HTTPS NodePort `30443`
- host `8080` → ArgoCD HTTP NodePort `30080`

```bash
kind create cluster --config kind/kind-config.yaml
kubectl config use-context kind-tools
```

#### Install ArgoCD

```bash
kubectl create namespace argocd
kubectl create -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl rollout status deployment/argocd-server -n argocd
```

#### Expose ArgoCD via NodePort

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

| Host port | NodePort | Service |
|-----------|----------|---------|
| `8443` | `30443` | ArgoCD HTTPS |
| `8080` | `30080` | ArgoCD HTTP |

---

### OIDC and RBAC configuration

#### Public URL and OIDC — `argocd-cm`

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
      - groups
    requestedIDTokenClaims:
      groups:
        essential: true
```

| Field | Why |
|-------|-----|
| `url` | Must match browser URL exactly |
| `issuer` | Must match token `iss` claim |
| `clientSecret: $oidc.keycloak.clientSecret` | Reference to key in `argocd-secret` |
| `groups` scope + claim | Required for group-based RBAC |

### Client secret — `argocd-secret`

Store the Keycloak client secret (must match Keycloak and `.env`):

```bash
source .env
kubectl patch secret argocd-secret -n argocd --type merge -p "$(python3 - <<PY
import base64, json, os
s = os.environ["ARGOCD_CLIENT_SECRET"]
print(json.dumps({"data": {"oidc.keycloak.clientSecret": base64.b64encode(s.encode()).decode()}}))
PY
)"
```

Sync helper: [`kind/sync-argocd-client-secret.sh`](../kind/sync-argocd-client-secret.sh)

### RBAC — `argocd-rbac-cm`

```yaml
data:
  policy.default: role:readonly
  scopes: '[groups]'
  policy.csv: |
    g, developers, role:admin
```

| Setting | Meaning |
|---------|---------|
| `scopes: '[groups]'` | Read **`groups`** claim from ID token (must be `[groups]`, not `[argocd]`) |
| `g, developers, role:admin` | LDAP/Keycloak group `developers` → ArgoCD admin |
| `policy.default: role:readonly` | Users without a mapped group get read-only |

Group name in the token must **exactly match** the name in `policy.csv` (case-sensitive).

### Networking — `hostAliases` on `argocd-server`

ArgoCD pods run inside Kind. `keycloak.local` resolves to `127.0.0.1` inside the cluster, which fails. Patch the deployment:

```bash
GATEWAY=$(docker network inspect tools_tools --format '{{range .IPAM.Config}}{{.Gateway}}{{end}}')

kubectl patch deployment argocd-server -n argocd --type=json -p="[
  {\"op\":\"add\",\"path\":\"/spec/template/spec/hostAliases\",\"value\":[
    {\"ip\":\"${GATEWAY}\",\"hostnames\":[\"keycloak.local\"]}
  ]}
]"
```

Also connect the Kind node to the compose network (see [`kind/setup.sh`](../kind/setup.sh) `connect_kind_to_compose_network`).

### ArgoCD UI expectations

| Item | Location |
|------|----------|
| **Applications** | Main sidebar (all authenticated users) |
| **Settings** (Projects, Clusters, Repositories) | Main sidebar → **Settings** (requires `role:admin`) |
| **Namespace filters** | Applications page → filter panel (not a separate admin page) |

Admin access requires `"groups": ["developers"]` in the **ID token** from client **`argocd`**.

### ArgoCD checklist

- [ ] Kind cluster created (`kind-tools` context)
- [ ] ArgoCD installed in namespace `argocd`
- [ ] `argocd-server` service exposed via NodePort (`30443` / `30080`)
- [ ] UI reachable at https://argocd.local:8443
- [ ] `argocd-cm`: `url` + `oidc.config` with `groups` scope
- [ ] `argocd-secret`: `oidc.keycloak.clientSecret` matches Keycloak
- [ ] `argocd-rbac-cm`: `scopes: '[groups]'` + `g, developers, role:admin`
- [ ] `argocd-server` has `hostAliases` for `keycloak.local` → Docker gateway
- [ ] Kind node connected to `tools_tools` compose network
- [ ] Login via **LOG IN VIA KEYCLOAK** (not local admin form)
- [ ] ID token has `"groups": ["developers"]`
- [ ] **Settings** visible in sidebar after login

---

## End-to-end configuration matrix

| Requirement | OpenLDAP | Keycloak | ArgoCD |
|-------------|----------|----------|--------|
| User `john` with password | `uid=john`, `userPassword` | Federated via LDAP | — |
| Group `developers` | `cn=developers` + `member` | Synced via group-ldap-mapper | `g, developers, role:admin` |
| Login username | `uid` attribute | Username attr = `uid` | — |
| OIDC issuer | — | `http://keycloak.local:8180/realms/tools` | `issuer` in `oidc-cm` |
| OIDC client | — | Client `argocd` + secret | `clientID` + `argocd-secret` |
| Groups in token | Group in LDAP | Mappers on `argocd-dedicated` + `groups` scope | `requestedScopes: groups` |
| RBAC enforcement | — | — | `scopes: '[groups]'` in `argocd-rbac-cm` |
| Pod → Keycloak network | — | Port 8180 on host | `hostAliases` → Docker gateway |

---

## Common misconfigurations

| Symptom | Cause | Fix |
|---------|-------|-----|
| Invalid username/password at Keycloak | LDAP user missing or `ldapadd` failed | Add `homeDirectory` + `loginShell`; reload bootstrap |
| Connection refused to Keycloak from ArgoCD | No `hostAliases` | Patch `argocd-server` deployment |
| `invalid_scope: ArgoCDClaim` | Scope exists in realm but not assigned to client `argocd` | **Clients** → `argocd` → **Client scopes** → add `ArgoCDClaim` as **Default** |
| `invalid_scope: groups` | ArgoCD still requests `groups` but Keycloak uses `ArgoCDClaim` | Patch `argocd-cm` to request `ArgoCDClaim` scope |
| `unauthorized_client` | `argocd-secret` ≠ Keycloak secret | Run `kind/sync-argocd-client-secret.sh` |
| Login OK, no admin / no Settings | No `groups` in ID token | Add mapper to **`argocd-dedicated`**; sync LDAP groups |
| `admin-cli` token has no groups | Wrong client for ArgoCD testing | Check **`argocd` ID token** after browser login |
| RBAC ignores groups | `scopes: '[argocd]'` or missing | Set `scopes: '[groups]'` in `argocd-rbac-cm` |
| Group in Keycloak UI but not in token | Missing group-ldap-mapper or dedicated mapper | Run `kind/keycloak-config.sh` |

---

## Helper scripts

| Script | Purpose |
|--------|---------|
| [`kind/setup.sh`](../kind/setup.sh) | Full stack: compose + Keycloak + Kind + ArgoCD OIDC |
| [`kind/keycloak-config.sh`](../kind/keycloak-config.sh) | Keycloak realm, LDAP, OIDC client, group mappers |
| [`kind/sync-argocd-client-secret.sh`](../kind/sync-argocd-client-secret.sh) | Align Keycloak secret with `argocd-secret` |
| [`kind/cleanup-identity-stack.sh`](../kind/cleanup-identity-stack.sh) | Reset LDAP users/groups and remove argocd client |
| [`kind/debug-oidc-connectivity.py`](../kind/debug-oidc-connectivity.py) | Diagnostics for connectivity, LDAP, secrets, RBAC |

---

## Verification commands

```bash
# LDAP: john can bind
docker exec openldap ldapwhoami -H ldap://localhost -x \
  -D "uid=john,ou=people,dc=example,dc=com" -w password

# Keycloak issuer reachable
curl -s http://127.0.0.1:8180/realms/tools/.well-known/openid-configuration | head -c 200

# groups scope advertised
curl -s http://127.0.0.1:8180/realms/tools/.well-known/openid-configuration \
  | python3 -c "import sys,json; print('groups' in json.load(sys.stdin).get('scopes_supported',[]))"

# ArgoCD RBAC scopes
kubectl get configmap argocd-rbac-cm -n argocd -o jsonpath='{.data.scopes}'; echo

# hostAliases present
kubectl get deployment argocd-server -n argocd -o jsonpath='{.spec.template.spec.hostAliases}'; echo

# Full diagnostics
python3 kind/debug-oidc-connectivity.py
```

After browser login, decode the ID token at https://jwt.io and confirm:

```json
"aud": "argocd",
"groups": ["developers"]
```

---

## Alternative setup: `ArgoCDClaim` with `argocdaz-am-*` groups

Use this configuration when ArgoCD RBAC should read a custom **`ArgoCDClaim`** ID token claim (instead of the standard **`groups`** claim), with LDAP group names following the **`argocdaz-am-*`** prefix convention.

| Item | `groups` setup (above) | `ArgoCDClaim` setup (this section) |
|------|------------------------|-------------------------------------|
| ID token claim | `groups` | `ArgoCDClaim` |
| Keycloak client scope | `groups` | `ArgoCDClaim` |
| ArgoCD RBAC `scopes` | `[groups]` | `[ArgoCDClaim]` |
| LDAP group naming | any (`developers`) | **`argocdaz-am-*`** prefix required |
| Example admin group | `developers` | `argocdaz-am-admin` |
| Example admin user | `john`, `jane` | `john` |

```mermaid
flowchart LR
    LDAP["OpenLDAP\ncn=argocdaz-am-admin"]
    KC["Keycloak\nmapper → ArgoCDClaim"]
    ArgoCD["ArgoCD RBAC\ng, argocdaz-am-admin"]

    LDAP --> KC --> ArgoCD
```

### OpenLDAP — `argocdaz-am-*` groups

All ArgoCD RBAC groups live under `ou=groups,dc=example,dc=com` and **must** use the prefix **`argocdaz-am-`**.

| Group CN | ArgoCD role | Members (bootstrap) |
|----------|-------------|---------------------|
| `argocdaz-am-admin` | `role:admin` | `john` |
| `argocdaz-am-readonly` | `role:readonly` | `jane` |

Example LDIF ([`ldap/bootstrap/50-users.ldif`](../../ldap/bootstrap/50-users.ldif)):

```ldif
dn: cn=argocdaz-am-admin,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: argocdaz-am-admin
member: uid=john,ou=people,dc=example,dc=com

dn: cn=argocdaz-am-readonly,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: argocdaz-am-readonly
member: uid=jane,ou=people,dc=example,dc=com
```

Load on a running server:

```bash
docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword <<'LDIF'
dn: cn=argocdaz-am-admin,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: argocdaz-am-admin
member: uid=john,ou=people,dc=example,dc=com
LDIF

docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword <<'LDIF'
dn: cn=argocdaz-am-readonly,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: argocdaz-am-readonly
member: uid=jane,ou=people,dc=example,dc=com
LDIF
```

Verify:

```bash
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=readonly,dc=example,dc=com" -w readonlypassword \
  -b "ou=groups,dc=example,dc=com" "(cn=argocdaz-am-*)" cn member
```

After LDAP changes, sync Keycloak: **User federation** → **ldap** → **Synchronize all users**, or run `bash kind/keycloak-config.sh`.

---

### Keycloak — `ArgoCDClaim` client scope and mappers

Replace the `groups` scope/mappers with a custom scope named **`ArgoCDClaim`**.

#### Step 1 — Create realm client scope `ArgoCDClaim`

1. Realm **`tools`** → **Client scopes** → **Create client scope**.
2. **Name**: `ArgoCDClaim`, **Type**: Default, **Protocol**: `openid-connect`.
3. **Mappers** → **Configure a new mapper** → **Group Membership**:

| Field | Value |
|-------|-------|
| Name | `ArgoCDClaim` |
| Token Claim Name | **`ArgoCDClaim`** |
| Full group path | OFF |
| Add to ID token | **ON** |
| Add to access token | ON |
| Add to userinfo | ON |

#### Step 2 — Assign `ArgoCDClaim` as default scope on client `argocd`

1. **Clients** → **`argocd`** → **Client scopes**.
2. If **`groups`** is assigned as default, remove it (optional — avoids requesting both scopes).
3. Add **`ArgoCDClaim`** as a **Default** client scope (skip if already listed under assigned defaults).

#### Step 3 — Mapper on `argocd-dedicated` (critical)

1. **Clients** → **`argocd`** → **Client scopes** → **`argocd-dedicated`** → **Mappers**.
2. Add **Group Membership** mapper:

| Field | Value |
|-------|-------|
| Name | `ArgoCDClaim` |
| Token Claim Name | **`ArgoCDClaim`** |
| Add to ID token | **ON** |

#### Step 4 — Verify Keycloak groups synced from LDAP

| Check | Expected |
|-------|----------|
| **Groups** | `argocdaz-am-admin` exists |
| **Members** | `john` is member of `argocdaz-am-admin` |
| **Client scopes** | `ArgoCDClaim` scope with Group Membership mapper |
| **`argocd-dedicated`** | `ArgoCDClaim` mapper, ID token ON |

Confirm scope is advertised:

```bash
curl -s http://127.0.0.1:8180/realms/tools/.well-known/openid-configuration \
  | python3 -c "import sys,json; print('ArgoCDClaim' in json.load(sys.stdin).get('scopes_supported',[]))"
```

Expected ID token after login (`aud: argocd`):

```json
{
  "iss": "http://keycloak.local:8180/realms/tools",
  "aud": "argocd",
  "preferred_username": "john",
  "ArgoCDClaim": ["argocdaz-am-admin"]
}
```

#### CLI — create `ArgoCDClaim` scope and mappers

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh config credentials \
  --server http://localhost:8080 --realm master \
  --user admin --password adminpassword

CLIENT_ID=$(docker exec keycloak /opt/keycloak/bin/kcadm.sh get clients -r tools \
  -q clientId=argocd --fields id --format csv --noquotes | head -1)

SCOPE_ID=$(docker exec keycloak /opt/keycloak/bin/kcadm.sh create client-scopes -r tools \
  -s name=ArgoCDClaim -s protocol=openid-connect -i 2>/dev/null \
  || docker exec keycloak /opt/keycloak/bin/kcadm.sh get client-scopes -r tools \
  -q name=ArgoCDClaim --fields id --format csv --noquotes | head -1)

docker exec keycloak /opt/keycloak/bin/kcadm.sh create \
  "client-scopes/${SCOPE_ID}/protocol-mappers/models" -r tools \
  -s name=ArgoCDClaim \
  -s protocol=openid-connect \
  -s protocolMapper=oidc-group-membership-mapper \
  -s 'config."claim.name"=ArgoCDClaim' \
  -s 'config."full.path"=false' \
  -s 'config."id.token.claim"=true' \
  -s 'config."access.token.claim"=true' \
  -s 'config."userinfo.token.claim"=true' 2>/dev/null || true

docker exec keycloak /opt/keycloak/bin/kcadm.sh update \
  "clients/${CLIENT_ID}/default-client-scopes/${SCOPE_ID}" -r tools 2>/dev/null || true

DEDICATED_ID=$(docker exec keycloak /opt/keycloak/bin/kcadm.sh get client-scopes -r tools \
  -q name=argocd-dedicated --fields id --format csv --noquotes | head -1)

docker exec keycloak /opt/keycloak/bin/kcadm.sh create \
  "client-scopes/${DEDICATED_ID}/protocol-mappers/models" -r tools \
  -s name=ArgoCDClaim \
  -s protocol=openid-connect \
  -s protocolMapper=oidc-group-membership-mapper \
  -s 'config."claim.name"=ArgoCDClaim' \
  -s 'config."full.path"=false' \
  -s 'config."id.token.claim"=true' \
  -s 'config."access.token.claim"=true' \
  -s 'config."userinfo.token.claim"=true' 2>/dev/null || true
```

---

### ArgoCD — OIDC and RBAC for `ArgoCDClaim`

#### `argocd-cm` — request `ArgoCDClaim` scope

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

Apply with kubectl:

```bash
kubectl patch configmap argocd-cm -n argocd --type merge -p "$(cat <<'EOF'
{
  "data": {
    "url": "https://argocd.local:8443",
    "oidc.config": "name: Keycloak\nissuer: http://keycloak.local:8180/realms/tools\nclientID: argocd\nclientSecret: $oidc.keycloak.clientSecret\nrequestedScopes: [\"openid\", \"profile\", \"email\", \"ArgoCDClaim\"]\nrequestedIDTokenClaims:\n  ArgoCDClaim:\n    essential: true\n"
  }
}
EOF
)"
```

**Complete `argocd-rbac-cm` for ephemeral access** (identity-only stacks without ephemeral use `scopes: '[ArgoCDClaim]'` only — see below):

```yaml
data:
  policy.default: role:readonly
  scopes: '[email, ArgoCDClaim]'
  policy.csv: |
    g, argocdaz-am-admin, role:admin
    g, argocdaz-am-readonly, role:readonly
    p, role:readonly, extensions, invoke, ephemeral, allow
```

> **Ephemeral access:** If you install [Argo CD Ephemeral Access](./argocd-ephemeral-access.md), use `scopes: '[email, ArgoCDClaim]'` (not `[ArgoCDClaim]` alone) and include the `extensions, invoke, ephemeral` policy line. See the ephemeral access guide Step 4 for the full patch.

#### `argocd-rbac-cm` — map `argocdaz-am-*` groups (identity stack only)

For OIDC + RBAC **without** ephemeral access:

```yaml
data:
  policy.default: role:readonly
  scopes: '[ArgoCDClaim]'
  policy.csv: |
    g, argocdaz-am-admin, role:admin
    g, argocdaz-am-readonly, role:readonly
```

Apply:

```bash
kubectl patch configmap argocd-rbac-cm -n argocd --type merge -p "$(cat <<'EOF'
{
  "data": {
    "policy.default": "role:readonly",
    "scopes": "[ArgoCDClaim]",
    "policy.csv": "g, argocdaz-am-admin, role:admin\ng, argocdaz-am-readonly, role:readonly\n"
  }
}
EOF
)"
```

| Setting | Meaning |
|---------|---------|
| `scopes: '[ArgoCDClaim]'` | Read **`ArgoCDClaim`** from the ID token (not `groups`) |
| `g, argocdaz-am-admin, role:admin` | LDAP group `argocdaz-am-admin` → ArgoCD admin |
| `g, argocdaz-am-readonly, role:readonly` | Optional read-only group using same prefix |

Group names in the token must **exactly match** `policy.csv` (including the `argocdaz-am-` prefix).

Restart ArgoCD server after changes:

```bash
kubectl rollout restart deployment/argocd-server -n argocd
kubectl rollout status deployment/argocd-server -n argocd --timeout=180s
```

---

### `ArgoCDClaim` end-to-end matrix

| Requirement | OpenLDAP | Keycloak | ArgoCD |
|-------------|----------|----------|--------|
| Admin group | `cn=argocdaz-am-admin` | Synced via group-ldap-mapper | `g, argocdaz-am-admin, role:admin` |
| User `john` | member of `argocdaz-am-admin` | Group membership synced | — |
| Custom claim | — | Mapper `claim.name=ArgoCDClaim` | `requestedScopes: ArgoCDClaim` |
| RBAC scope | — | — | `scopes: '[ArgoCDClaim]'` (add **`email`** if using [ephemeral access](./argocd-ephemeral-access.md)) |
| ID token | — | `ArgoCDClaim: ["argocdaz-am-admin"]` | RBAC evaluates claim |

### `ArgoCDClaim` checklist

- [ ] LDAP group `argocdaz-am-admin` exists with `john` as member
- [ ] All ArgoCD RBAC groups use `argocdaz-am-*` prefix
- [ ] Keycloak group `argocdaz-am-admin` synced with `john` as member
- [ ] Client scope **`ArgoCDClaim`** with Group Membership mapper (`claim.name=ArgoCDClaim`)
- [ ] **`ArgoCDClaim`** assigned as default scope on client `argocd`
- [ ] **`argocd-dedicated`** has `ArgoCDClaim` mapper (ID token ON)
- [ ] `argocd-cm`: `requestedScopes` includes `ArgoCDClaim`
- [ ] `argocd-rbac-cm`: `scopes: '[ArgoCDClaim]'` (or `'[email, ArgoCDClaim]'` with ephemeral access)
- [ ] `policy.csv` uses full group names (`argocdaz-am-admin`, not `admin`)
- [ ] ID token contains `"ArgoCDClaim": ["argocdaz-am-admin"]`
- [ ] **Settings** visible in sidebar after `john` logs in

### `ArgoCDClaim` troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `invalid_scope: ArgoCDClaim` | Scope not created or not default on client | Create scope; assign as default on `argocd` |
| Login OK, no admin | Wrong RBAC scope | Set `scopes: '[ArgoCDClaim]'` (not `[groups]`) |
| Claim empty in token | Missing mapper on `argocd-dedicated` | Add Group Membership mapper with `ArgoCDClaim` claim |
| RBAC ignores group | Name mismatch | Token must show `argocdaz-am-admin`; policy.csv must match exactly |
| `john` not in group | LDAP not synced | Reload LDIF; **Synchronize all users** in Keycloak |

---

## Ephemeral access (optional)

To let **`argocdaz-am-readonly`** users (`jane`) request temporary write access on Applications, see the dedicated guide: [Argo CD Ephemeral Access](./argocd-ephemeral-access.md).

---

## Related documentation

- [ArgoCD + Keycloak OIDC with OpenLDAP](./argocd-keycloak-oidc.md) — hands-on setup walkthrough
- [OpenLDAP user and group management](./openldap-users-groups.md) — CLI operations
- [ArgoCD identity requirements (AD/Okta → OSS)](./argocd-identity-requirements.md) — conceptual mapping from enterprise IdP
