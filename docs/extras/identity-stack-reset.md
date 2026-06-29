# Identity Stack Reset and Recreation Guide

Complete guide to tear down and rebuild the **OpenLDAP → Keycloak → ArgoCD** identity stack in this repository. This document is self-contained: it includes every configuration value, command, and verification step you need without referring to other files in `docs/`.

---

## Overview

### What this stack does

| Component | Role |
|-----------|------|
| **OpenLDAP** | Directory of users and groups (source of truth) |
| **Keycloak** | Connects to LDAP, issues OIDC tokens with a `groups` claim |
| **ArgoCD** | Trusts Keycloak for login; maps LDAP group names to ArgoCD roles |

### Default URLs and credentials

| Item | Value |
|------|-------|
| OpenLDAP | `ldap://localhost:389` |
| phpLDAPadmin | `http://localhost:8090` |
| Keycloak admin | `http://keycloak.local:8180/admin` |
| Keycloak admin login | `admin` / `adminpassword` |
| Keycloak realm | `tools` |
| OIDC issuer | `http://keycloak.local:8180/realms/tools` |
| ArgoCD UI | `https://argocd.local:8443` |
| LDAP domain | `example.com` |
| LDAP base DN | `dc=example,dc=com` |
| LDAP admin DN | `cn=admin,dc=example,dc=com` / `adminpassword` |
| LDAP readonly DN | `cn=readonly,dc=example,dc=com` / `readonlypassword` |
| Test users (after bootstrap) | `john`, `jane` / `password` |
| Test group | `developers` |

Add to `/etc/hosts` if not already present:

```text
127.0.0.1 keycloak.local
127.0.0.1 argocd.local
```

Environment variables live in `.env` (copy from `.env.example`).

---

## Part 1 — What cleanup removes and preserves

### OpenLDAP

| Action | Entry |
|--------|-------|
| **Delete** | `ou=groups,dc=example,dc=com` and everything beneath it (e.g. `cn=developers`) |
| **Delete** | `ou=people,dc=example,dc=com` and everything beneath it (e.g. `uid=john`, `uid=jane`) |
| **Keep** | `dc=example,dc=com` (base) |
| **Keep** | `cn=admin,dc=example,dc=com` (LDAP administrator) |
| **Keep** | `cn=readonly,dc=example,dc=com` (Keycloak LDAP bind account) |

The readonly account is created automatically by the OpenLDAP Docker image (`LDAP_READONLY_USER=true` in `docker-compose.yml`). Keycloak uses it to search users and groups without write access.

### Keycloak (realm `tools`)

| Action | Item |
|--------|------|
| **Delete** | OIDC client `argocd` (and its dedicated client scope `argocd-dedicated`) |
| **Delete** | All realm groups (e.g. `developers` synced from LDAP) |
| **Delete** | All realm users (LDAP-federated copies such as `john`, `jane`) |
| **Keep** | Realm `tools` |
| **Keep** | LDAP user federation provider named `ldap` |
| **Keep** | LDAP group mapper on the federation provider |
| **Keep** | Realm client scope `groups` (reused when the argocd client is recreated) |

### ArgoCD (not modified by cleanup)

The cleanup script does **not** change ArgoCD. After recreation you must sync the client secret again if ArgoCD is already installed.

---

## Part 2 — Automated cleanup

### Script location

```text
kind/cleanup-identity-stack.sh
```

Make it executable once:

```bash
chmod +x kind/cleanup-identity-stack.sh
```

### Prerequisites

1. Docker Compose stack is running:

   ```bash
   docker compose up -d openldap keycloak keycloak-db
   ```

2. `.env` exists at the repository root with correct passwords and domain.

### Run cleanup

Preview changes:

```bash
bash kind/cleanup-identity-stack.sh --dry-run
```

Execute cleanup (with confirmation prompt):

```bash
bash kind/cleanup-identity-stack.sh
```

Execute without prompt:

```bash
bash kind/cleanup-identity-stack.sh --yes
```

### Script options

| Option | Effect |
|--------|--------|
| `--dry-run` | Print planned actions only |
| `--yes` | Skip confirmation |
| `--skip-ldap` | Keycloak cleanup only |
| `--skip-keycloak` | OpenLDAP cleanup only |
| `--skip-keycloak-users` | Delete argocd client only; keep Keycloak users and groups |

### Expected output

After a successful run you should see:

- LDAP subtrees `ou=groups` and `ou=people` removed
- `Verified preserved: cn=readonly,dc=example,dc=com`
- `Deleted Keycloak client 'argocd' (<uuid>)`
- Orphaned client scope `argocd-dedicated` removed (if present)
- Realm groups and users removed

The script uses the Keycloak Admin REST API (not `kcadm` CSV parsing) so client lookup and deletion are reliable.

Verify manually:

```bash
# LDAP: readonly still exists; no users or groups
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=readonly,dc=example,dc=com" -w readonlypassword \
  -b "dc=example,dc=com" -s sub "(objectClass=*)" dn

# Keycloak: no argocd client (Admin REST API)
TOKEN=$(curl -sf -X POST "http://127.0.0.1:8180/realms/master/protocol/openid-connect/token" \
  -d "username=admin" -d "password=adminpassword" \
  -d "grant_type=password" -d "client_id=admin-cli" \
  | python3 -c "import json,sys; print(json.load(sys.stdin)['access_token'])")
curl -sf -H "Authorization: Bearer ${TOKEN}" \
  "http://127.0.0.1:8180/admin/realms/tools/clients?clientId=argocd"
# Should return []
```

---

## Part 3 — Manual cleanup (step by step)

Use this section if you prefer not to run the script, or need to troubleshoot one component at a time.

### Step 1 — Ensure services are running

```bash
docker compose up -d openldap keycloak keycloak-db phpldapadmin
```

### Step 2 — Remove LDAP groups and users

Delete groups first (they reference user DNs), then people:

```bash
docker exec openldap ldapdelete -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -r "ou=groups,dc=example,dc=com"

docker exec openldap ldapdelete -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -r "ou=people,dc=example,dc=com"
```

If an entry does not exist, `ldapdelete` reports "No such object" — that is fine.

### Step 3 — Confirm readonly is still present

```bash
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=readonly,dc=example,dc=com" -w readonlypassword \
  -b "cn=readonly,dc=example,dc=com" -s base "(objectClass=*)" dn
```

Expected:

```text
dn: cn=readonly,dc=example,dc=com
```

### Step 4 — Delete Keycloak argocd client

Use the Admin REST API (recommended — same method as the cleanup script):

```bash
TOKEN=$(curl -sf -X POST "http://127.0.0.1:8180/realms/master/protocol/openid-connect/token" \
  -d "username=admin" -d "password=adminpassword" \
  -d "grant_type=password" -d "client_id=admin-cli" \
  | python3 -c "import json,sys; print(json.load(sys.stdin)['access_token'])")

CLIENT_ID=$(curl -sf -H "Authorization: Bearer ${TOKEN}" \
  "http://127.0.0.1:8180/admin/realms/tools/clients?clientId=argocd" \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print(d[0]['id'] if d else '')")

if [[ -n "${CLIENT_ID}" ]]; then
  curl -sf -X DELETE -H "Authorization: Bearer ${TOKEN}" \
    "http://127.0.0.1:8180/admin/realms/tools/clients/${CLIENT_ID}"
  echo "Deleted argocd client ${CLIENT_ID}"
else
  echo "No argocd client found"
fi
```

Also remove any orphaned `argocd-dedicated` client scope:

```bash
SCOPE_ID=$(curl -sf -H "Authorization: Bearer ${TOKEN}" \
  "http://127.0.0.1:8180/admin/realms/tools/client-scopes" \
  | python3 -c "import json,sys; print(next((s['id'] for s in json.load(sys.stdin) if s.get('name')=='argocd-dedicated'), ''))")

if [[ -n "${SCOPE_ID}" ]]; then
  curl -sf -X DELETE -H "Authorization: Bearer ${TOKEN}" \
    "http://127.0.0.1:8180/admin/realms/tools/client-scopes/${SCOPE_ID}"
  echo "Deleted argocd-dedicated scope ${SCOPE_ID}"
fi
```

Alternative via Keycloak admin CLI inside the container:

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh config credentials \
  --server http://localhost:8080 \
  --realm master \
  --user admin \
  --password adminpassword

docker exec keycloak /opt/keycloak/bin/kcadm.sh get clients -r tools \
  -q clientId=argocd --fields id,clientId

docker exec keycloak /opt/keycloak/bin/kcadm.sh delete clients/<CLIENT_ID> -r tools
```

### Step 5 — Remove stale Keycloak groups (optional but recommended)

List groups:

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh get groups -r tools --fields id,name
```

Delete each group by ID:

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh delete groups/<GROUP_ID> -r tools
```

### Step 6 — Remove stale Keycloak users (optional but recommended)

List users:

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh get users -r tools --fields id,username
```

Delete each user by ID:

```bash
docker exec keycloak /opt/keycloak/bin/kcadm.sh delete users/<USER_ID> -r tools
```

Do **not** delete the LDAP user federation provider (`User federation → ldap`). It holds the connection to OpenLDAP and the group mapper.

---

## Part 4 — Recreate OpenLDAP data

Bootstrap LDIF in `ldap/bootstrap/50-users.ldif` is applied automatically only when the OpenLDAP data volume is **empty**. After cleanup on a running server, load it manually:

```bash
docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  < ldap/bootstrap/50-users.ldif
```

This creates:

```text
dc=example,dc=com
├── cn=admin              (unchanged)
├── cn=readonly           (unchanged)
├── ou=people
│   ├── uid=john
│   └── uid=jane
└── ou=groups
    └── cn=developers
        ├── member: uid=john,...
        └── member: uid=jane,...
```

### User entry requirements

Each user must include `homeDirectory` and `loginShell` when using `posixAccount`:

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

### Group entry requirements

Groups use `groupOfNames` and need at least one `member`:

```ldif
dn: cn=developers,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: developers
member: uid=john,ou=people,dc=example,dc=com
member: uid=jane,ou=people,dc=example,dc=com
```

### Verify LDAP

```bash
# Users
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=readonly,dc=example,dc=com" -w readonlypassword \
  -b "ou=people,dc=example,dc=com" "(objectClass=inetOrgPerson)" uid

# Groups
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=readonly,dc=example,dc=com" -w readonlypassword \
  -b "ou=groups,dc=example,dc=com" "(objectClass=groupOfNames)" cn member

# User bind
docker exec openldap ldapwhoami -H ldap://localhost -x \
  -D "uid=john,ou=people,dc=example,dc=com" -w password
```

---

## Part 5 — Recreate Keycloak configuration

Run the automated Keycloak setup script:

```bash
bash kind/keycloak-config.sh
```

This script (idempotent) ensures the following in realm `tools`:

### LDAP user federation

| Setting | Value |
|---------|-------|
| Provider name | `ldap` |
| Vendor | Other |
| Connection URL | `ldap://openldap:389` |
| Bind DN | `cn=readonly,dc=example,dc=com` |
| Bind credentials | value of `LDAP_READONLY_USER_PASSWORD` in `.env` |
| Users DN | `ou=people,dc=example,dc=com` |
| Username LDAP attribute | `uid` |
| RDN LDAP attribute | `uid` |
| UUID LDAP attribute | `entryUUID` |
| User object classes | `inetOrgPerson, organizationalPerson` |
| Edit mode | READ_ONLY |
| Groups DN | `ou=groups,dc=example,dc=com` |
| Group object classes | `groupOfNames` |
| Membership LDAP attribute | `member` |

### LDAP group mapper

| Setting | Value |
|---------|-------|
| Provider | `group-ldap-mapper` |
| Groups DN | `ou=groups,dc=example,dc=com` |
| Group name attribute | `cn` |
| Membership attribute | `member` |
| Membership type | DN |
| Mode | READ_ONLY |

After configuration the script triggers a **full LDAP sync** so `john`, `jane`, and group `developers` appear in Keycloak.

### OIDC client `argocd`

| Setting | Value |
|---------|-------|
| Client ID | `argocd` |
| Client authentication | ON (confidential) |
| Standard flow | ON |
| Valid redirect URIs | `https://argocd.local:8443/auth/callback` |
| Web origins | `https://argocd.local:8443` |
| Client secret | value of `ARGOCD_CLIENT_SECRET` in `.env` |

### Groups in the ID token (required for ArgoCD RBAC)

Three mappers work together:

1. **Realm client scope `groups`** — created if missing, with a Group Membership mapper (`claim.name=groups`, add to ID token).
2. **Default client scope** — `groups` assigned as a default scope on client `argocd`.
3. **`argocd-dedicated` client scope** — Group Membership mapper on this dedicated scope (critical for the authorization-code flow).

Verify in Keycloak admin UI (realm `tools`):

- **Groups** → `developers` with members `john`, `jane`
- **Clients** → `argocd` exists with correct redirect URI
- **Client scopes** → `argocd-dedicated` → Mappers → `groups` mapper present

---

## Part 6 — Recreate ArgoCD OIDC (if Kind cluster exists)

If ArgoCD is already installed on Kind, sync the client secret and restart the server:

```bash
bash kind/sync-argocd-client-secret.sh
```

For a full fresh install including Kind:

```bash
bash kind/setup.sh
```

### ArgoCD ConfigMap `argocd-cm`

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

### ArgoCD Secret `argocd-secret`

Key `oidc.keycloak.clientSecret` must match `ARGOCD_CLIENT_SECRET` in `.env` and the Keycloak client secret.

### ArgoCD RBAC ConfigMap `argocd-rbac-cm`

```yaml
data:
  policy.default: role:readonly
  scopes: '[groups]'
  policy.csv: |
    g, developers, role:admin
```

| Setting | Meaning |
|---------|---------|
| `scopes: '[groups]'` | Read the `groups` claim from the ID token |
| `g, developers, role:admin` | LDAP/Keycloak group `developers` maps to ArgoCD admin |
| `policy.default: role:readonly` | Users without a mapped group get read-only access |

### ArgoCD networking fix

ArgoCD pods run inside Kind. Without a host alias, `keycloak.local` resolves to `127.0.0.1` inside the pod and OIDC fails.

The setup script patches `argocd-server` with a host alias pointing `keycloak.local` to the Docker Compose network gateway (typically `172.x.x.1` on network `tools_tools`).

Check:

```bash
kubectl get deployment argocd-server -n argocd \
  -o jsonpath='{.spec.template.spec.hostAliases}'; echo
```

---

## Part 7 — Full reset workflow (quick reference)

Run these commands in order from the repository root:

```bash
# 1. Clean OpenLDAP + Keycloak argocd client
bash kind/cleanup-identity-stack.sh --yes

# 2. Reload LDAP users and groups
docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  < ldap/bootstrap/50-users.ldif

# 3. Recreate Keycloak OIDC client, sync LDAP, configure mappers
bash kind/keycloak-config.sh

# 4. Sync secret to ArgoCD (skip if ArgoCD not installed)
bash kind/sync-argocd-client-secret.sh

# 5. Log in and verify
#    Open https://argocd.local:8443 → LOG IN VIA KEYCLOAK → john / password
```

---

## Part 8 — Verification checklist

### OpenLDAP

- [ ] `cn=readonly,dc=example,dc=com` exists and can bind with `readonlypassword`
- [ ] `uid=john` and `uid=jane` exist under `ou=people`
- [ ] `cn=developers` exists with both users as members
- [ ] `uid=john` / `password` bind succeeds

### Keycloak

- [ ] Realm `tools` is active
- [ ] LDAP federation provider `ldap` is enabled
- [ ] Users `john`, `jane` visible under **Users**
- [ ] Group `developers` visible under **Groups** with correct members
- [ ] Client `argocd` exists with redirect URI `https://argocd.local:8443/auth/callback`
- [ ] Client scope `argocd-dedicated` has Group Membership mapper named `groups`
- [ ] Issuer reachable: `curl -s http://127.0.0.1:8180/realms/tools/.well-known/openid-configuration`

### ArgoCD

- [ ] `argocd-cm` has `oidc.config` with issuer and `groups` scope
- [ ] `argocd-rbac-cm` has `scopes: '[groups]'` and `g, developers, role:admin`
- [ ] `argocd-secret` client secret matches `.env`
- [ ] `argocd-server` has `hostAliases` for `keycloak.local`
- [ ] Login via Keycloak works for `john`
- [ ] **Settings** appears in the sidebar (admin role)
- [ ] ID token contains `"groups": ["developers"]` (decode at jwt.io after login)

### Diagnostic script

```bash
python3 kind/debug-oidc-connectivity.py
```

---

## Part 9 — Alternative: full OpenLDAP volume reset

If you want to wipe the entire LDAP database and start from scratch (admin and readonly are recreated by the container image):

```bash
docker compose stop openldap
docker volume rm tools_openldap-data
docker compose up -d openldap
```

Replace `tools_openldap-data` with the actual volume name from `docker volume ls | grep openldap`.

On first start with an empty volume:

- `cn=admin` and `cn=readonly` are created by the image
- Bootstrap LDIF from `ldap/bootstrap/` is applied automatically

You still need to run Keycloak cleanup and recreation separately because Keycloak stores its own database in PostgreSQL (`keycloak-db-data` volume).

---

## Part 10 — Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `argocd` client still in Keycloak after cleanup | Older script used `kcadm` CSV lookup that silently returned empty | Re-run with updated `kind/cleanup-identity-stack.sh` or delete via Admin REST API (Part 3 Step 4) |
| `ldapadd: Already exists (68)` | Bootstrap already loaded | Skip ldapadd or run cleanup first |
| `ldapadd: Invalid syntax` on user | Missing `homeDirectory` or `loginShell` | Fix LDIF before adding |
| Keycloak "Invalid username or password" | Users not in LDAP or not synced | Reload bootstrap; run `keycloak-config.sh` |
| Keycloak shows users but no groups | Missing group-ldap-mapper | Run `keycloak-config.sh` |
| `invalid_scope: groups` | `groups` client scope missing | Run `keycloak-config.sh` |
| `unauthorized_client` | ArgoCD secret ≠ Keycloak secret | Run `sync-argocd-client-secret.sh` |
| Login OK, no admin UI | No `groups` in ID token | Add mapper to `argocd-dedicated` scope |
| Connection refused to Keycloak from ArgoCD | Missing hostAliases | Re-run `kind/setup.sh` or patch deployment |
| `cn=readonly` missing after cleanup | Volume was wiped without restart | `docker compose up -d openldap` recreates it |

---

## Part 11 — File reference

| Path | Purpose |
|------|---------|
| `.env` | Passwords, domain, realm, ArgoCD URL and client secret |
| `docker-compose.yml` | OpenLDAP, Keycloak, phpLDAPadmin services |
| `ldap/bootstrap/50-users.ldif` | Default users, groups, and OUs |
| `ldap/templates/*.ldif.template` | Parameterized LDIF for adding users/groups later |
| `kind/cleanup-identity-stack.sh` | Automated cleanup script |
| `kind/keycloak-config.sh` | Keycloak realm, LDAP federation, argocd client |
| `kind/sync-argocd-client-secret.sh` | Align Keycloak secret with Kubernetes |
| `kind/setup.sh` | Full Kind + ArgoCD + OIDC install |
| `kind/debug-oidc-connectivity.py` | End-to-end connectivity diagnostics |

---

## Part 12 — Configuration matrix

| Requirement | OpenLDAP | Keycloak | ArgoCD |
|-------------|----------|----------|--------|
| Service account for reads | `cn=readonly` | Bind DN in LDAP federation | — |
| User `john` | `uid=john` in `ou=people` | Synced via federation | — |
| Group `developers` | `cn=developers` in `ou=groups` | Synced via group-ldap-mapper | `g, developers, role:admin` |
| OIDC issuer | — | `http://keycloak.local:8180/realms/tools` | `issuer` in `argocd-cm` |
| OIDC client | — | Client `argocd` + secret | `clientID` + `argocd-secret` |
| Groups in token | Group in LDAP | Mappers on `groups` + `argocd-dedicated` | `requestedScopes: groups` |
| RBAC | — | — | `scopes: '[groups]'` in `argocd-rbac-cm` |
| Pod → Keycloak network | — | Port 8180 on host | `hostAliases` on `argocd-server` |

This completes the reset and recreation guide for the identity stack.
