# ArgoCD Identity Requirements: AD + Okta vs Open Source

Conceptual guide to what **ArgoCD** needs for **authentication** and **RBAC authorization**, how that is usually delivered with **Active Directory + Okta** in an organization, and how to reproduce the same pattern at home with **OpenLDAP + Keycloak** (this repository's stack).

| Topic | Where to go next |
|-------|------------------|
| Step-by-step homelab setup | [ArgoCD + Keycloak OIDC with OpenLDAP](./argocd-keycloak-oidc.md) |
| Configuration checklist (all three components) | [Identity stack configuration reference](./identity-stack-configuration.md) |
| LDAP user/group CLI | [OpenLDAP user and group management](./openldap-users-groups.md) |
| AD vs OpenLDAP terminology | [OpenLDAP vs Active Directory](./openldap-vs-active-directory.md) |

---

## The two layers ArgoCD cares about

ArgoCD splits identity into two separate problems:

| Layer | Question | Who answers it |
|-------|----------|----------------|
| **Authentication** | Who is this person? | Identity provider (Okta at work, Keycloak at home) |
| **RBAC authorization** | What may they do in ArgoCD? | ArgoCD itself, using **groups** from the login token |

ArgoCD does **not** read Active Directory ACLs, Okta app policies, or LDAP permissions directly. It trusts an **OIDC ID token** and applies **`argocd-rbac-cm`** rules against the **`groups`** claim.

```mermaid
flowchart TB
    subgraph directory ["Directory (source of truth)"]
        Users["Users"]
        Groups["Security groups"]
    end

    subgraph idp ["Identity provider (SSO bridge)"]
        OIDC["OIDC issuer"]
        Token["ID token with groups claim"]
    end

    subgraph argocd ["ArgoCD"]
        AuthN["Validate token / establish session"]
        AuthZ["Map groups → roles via argocd-rbac-cm"]
    end

    Users --> OIDC
    Groups --> OIDC
    OIDC --> Token
    Token --> AuthN
    AuthN --> AuthZ
```

---

## Typical org architecture (AD + Okta)

In many enterprises:

1. **Active Directory** stores users and **security groups** (`ArgoCD-Admins`, team groups, etc.).
2. **Okta** federates with AD (LDAP agent, SCIM, or similar) and acts as the **OIDC/SAML IdP** for applications.
3. **ArgoCD** is registered as an **Okta application** and receives tokens with a **`groups`** claim.
4. **`argocd-rbac-cm`** maps those group names to ArgoCD roles (`role:admin`, custom roles, project roles).

```mermaid
flowchart LR
    AD["Active Directory"]
    Okta["Okta"]
    ArgoCD["ArgoCD"]

    AD -->|"sync / federation"| Okta
    Okta -->|"OIDC + groups claim"| ArgoCD
```

ArgoCD never binds to AD in this pattern. AD supplies data; Okta supplies **SSO + tokens**.

---

## Homelab equivalent (this repository)

| Org component | Role | Home replacement |
|---------------|------|------------------|
| Active Directory | User + group directory | **OpenLDAP** |
| Okta | OIDC IdP, group claims in tokens | **Keycloak** |
| ArgoCD | GitOps UI + RBAC | **ArgoCD on Kind** |

```mermaid
flowchart LR
    LDAP["OpenLDAP"]
    KC["Keycloak"]
    ArgoCD["ArgoCD"]

    LDAP -->|"User federation"| KC
    KC -->|"OIDC + groups claim"| ArgoCD
```

Automated setup: [`kind/setup.sh`](../kind/setup.sh) and [`kind/keycloak-config.sh`](../kind/keycloak-config.sh).

---

## Authentication: what ArgoCD requires

### Primary method: OIDC (authorization code flow)

Most production ArgoCD deployments (including Okta and this repo) use **OIDC**, not direct LDAP bind from ArgoCD.

| Requirement | Why | Org (Okta) example | Home (Keycloak) example |
|-------------|-----|--------------------|-------------------------|
| **Stable issuer URL** | ArgoCD fetches `.well-known/openid-configuration` and validates the `iss` claim | `https://company.okta.com/oauth2/default` | `http://keycloak.local:8180/realms/tools` |
| **OIDC client ID** | Identifies ArgoCD to the IdP | Okta app client ID | `argocd` |
| **Client secret** | Confidential client; stored in `argocd-secret` | Okta client secret | Keycloak **Credentials** tab |
| **Redirect URI** | Post-login callback; must match exactly | `https://argocd.company.com/auth/callback` | `https://argocd.local:8443/auth/callback` |
| **Public ArgoCD URL** | Cookies, redirects, links | `url` in `argocd-cm` | `https://argocd.local:8443` |
| **Scopes** | Identity claims | `openid`, `profile`, `email`, groups scope | Same, including `groups` |
| **ID token `groups` claim** | Required for group-based RBAC | Okta groups / AD-mapped groups | LDAP groups via Keycloak mapper |

Example `argocd-cm` (from this repo):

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

Client secret reference (not inline):

```bash
kubectl patch secret argocd-secret -n argocd \
  -p '{"data":{"oidc.keycloak.clientSecret":"<base64-secret>"}}'
```

### Alternative auth methods (less common for AD/Okta shops)

| Method | When used | Notes |
|--------|-----------|-------|
| **SAML 2.0** | Okta SAML app instead of OIDC | Supported by ArgoCD; same RBAC model if groups reach the token |
| **Direct LDAP** | No Okta; ArgoCD binds to LDAP | Possible but uncommon when an IdP already exists |
| **Local admin account** | Break-glass emergency access | `argocd-initial-admin-secret`; not for daily SSO |
| **GitHub / GitLab / etc.** | Cloud IdPs | Not relevant to AD replacement |

### Features handled by the IdP (not ArgoCD itself)

These are org expectations that live in **Okta/Keycloak**, not in ArgoCD configuration:

| Feature | Org (Okta + AD) | Home (Keycloak + OpenLDAP) |
|---------|-----------------|----------------------------|
| **SSO login button** | Okta app | "LOG IN VIA KEYCLOAK" |
| **Password validation** | AD bind via Okta | LDAP bind via Keycloak federation |
| **MFA** | Okta policy | Keycloak OTP / WebAuthn (optional; not in default repo) |
| **Session lifetime** | Okta session | Keycloak SSO session |
| **User lifecycle** | AD + HR / SCIM | OpenLDAP LDIF / [CLI guide](./openldap-users-groups.md) |
| **Nested groups** | AD + Okta flatten for apps | Flatten in LDAP or Keycloak; ArgoCD does not expand nested groups |

---

## Directory: what AD (or OpenLDAP) must provide

The directory is the **source of truth** for identities. The IdP federates it; ArgoCD does not query LDAP directly in the OIDC pattern.

### User accounts

| Need | Active Directory | OpenLDAP (this repo) |
|------|------------------|----------------------|
| Unique login name | `sAMAccountName`, `userPrincipalName` | `uid` (`john`, `jane`) |
| Password | AD account password | `userPassword` on LDAP entry |
| Display / email | `displayName`, `mail` | `cn`, `mail` |
| Stable ID for sync | `objectGUID` | `entryUUID` |
| Location in tree | `CN=Users,DC=…` or custom OU | `ou=people,dc=example,dc=com` |

### Security groups (critical for RBAC)

| Need | Active Directory | OpenLDAP (this repo) |
|------|------------------|----------------------|
| Group object | `group` (security) | `groupOfNames` |
| Group name | `cn` / `sAMAccountName` | `cn` (`developers`) |
| Membership | `member` on group + `memberOf` on user | `member` on group (forward only) |
| Group container | `OU=Groups,DC=…` | `ou=groups,dc=example,dc=com` |

Example LDAP group in this repo ([`ldap/bootstrap/50-users.ldif`](../ldap/bootstrap/50-users.ldif)):

```ldif
dn: cn=developers,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: developers
member: uid=john,ou=people,dc=example,dc=com
member: uid=jane,ou=people,dc=example,dc=com
```

### Service account for IdP LDAP reads

The IdP needs a bind account to **search users and groups** (not end-user passwords):

| | Org | Home |
|---|-----|------|
| Purpose | Okta AD agent / LDAP integration reads AD | Keycloak User Federation reads OpenLDAP |
| Typical account | Dedicated service account in AD | `cn=readonly,dc=example,dc=com` |
| Permissions | Read users + groups | Read-only (from `docker-compose.yml`) |

Keycloak LDAP settings for this repo are documented in [ArgoCD + Keycloak OIDC — Part 2.2](./argocd-keycloak-oidc.md#22-connect-openldap-user-federation).

---

## IdP: getting groups into the token

ArgoCD RBAC depends on **`groups` in the ID token**. Neither Okta nor Keycloak include LDAP/AD groups by default — you must configure a **group claim mapper**.

### Org (Okta)

Typical steps (conceptual):

1. AD security groups sync into Okta (or are assigned to the ArgoCD app).
2. Okta app **Group Claims** (or equivalent) puts group names into the ID token.
3. Group names in the token **must exactly match** entries in `argocd-rbac-cm`.

### Home (Keycloak)

From [Part 2.4 of the setup guide](./argocd-keycloak-oidc.md#24-add-groups-to-the-token):

| Mapper setting | Value |
|----------------|-------|
| Mapper type | Group Membership |
| Token Claim Name | `groups` |
| Full group path | OFF |
| Add to ID token | ON |

Verify by decoding the ID token after login — expect:

```json
"groups": ["developers"]
```

Also configured automatically in [`kind/keycloak-config.sh`](../kind/keycloak-config.sh).

---

## RBAC authorization: what ArgoCD requires

### ConfigMap: `argocd-rbac-cm`

Three settings work together:

```yaml
data:
  policy.default: role:readonly
  scopes: '[groups]'
  policy.csv: |
    g, developers, role:admin
```

| Setting | Purpose |
|---------|---------|
| `scopes: '[groups]'` | Tell ArgoCD to evaluate RBAC using **`groups`** from the token (not only `sub`) |
| `policy.csv` | Casbin-style rules: map groups and define custom roles |
| `policy.default` | Role for authenticated users who match **no** group rule |

### Built-in roles

| Role | Access |
|------|--------|
| `role:admin` | Full ArgoCD administrator |
| `role:readonly` | View-only across the instance |

This repo maps LDAP group `developers` → `role:admin` ([`kind/setup.sh`](../kind/setup.sh)).

### Common org group → role patterns

Mirror your workplace naming in OpenLDAP for practice:

```yaml
policy.csv: |
  g, argocd-admins, role:admin
  g, argocd-readonly, role:readonly
  g, platform-team, role:org-admin
policy.default: role:readonly
scopes: '[groups]'
```

Create matching groups in OpenLDAP ([guide](./openldap-users-groups.md)):

```text
cn=argocd-admins,ou=groups,dc=example,dc=com
cn=argocd-readonly,ou=groups,dc=example,dc=com
cn=platform-team,ou=groups,dc=example,dc=com
```

### Custom roles (fine-grained permissions)

Define a role with `p` (policy) lines, then assign it with `g` (group) lines:

```yaml
policy.csv: |
  p, role:org-admin, applications, *, */*, allow
  p, role:org-admin, clusters, get, *, allow
  p, role:org-admin, repositories, get, *, allow
  g, platform-team, role:org-admin
  g, argocd-admins, role:admin
policy.default: role:readonly
scopes: '[groups]'
```

### Project-level RBAC

Global instance roles are often not enough. Teams usually also need **project-scoped** access:

```yaml
policy.csv: |
  p, role:myapp-developer, applications, get, myapp/*, allow
  p, role:myapp-developer, applications, sync, myapp/*, allow
  p, role:myapp-developer, applications, action/*, myapp/*, allow
  g, myapp-team, role:myapp-developer
```

Requirements:

- An ArgoCD **Project** named `myapp` (or whatever object prefix you use).
- LDAP/Okta group **`myapp-team`** present in the token's `groups` claim.

### Map by user instead of group (exception cases)

```yaml
policy.csv: |
  g, alice@example.com, role:admin
```

Prefer **group-based** rules so AD/LDAP remains the source of truth.

---

## Side-by-side: org stack vs homelab

| Capability | Org (AD + Okta) | Homelab (OpenLDAP + Keycloak) | Required for ArgoCD SSO + RBAC? |
|------------|-----------------|--------------------------------|--------------------------------|
| User directory | Active Directory | OpenLDAP | **Yes** (via IdP federation) |
| Security groups | AD groups | LDAP `groupOfNames` | **Yes** |
| OIDC issuer | Okta | Keycloak | **Yes** |
| OIDC client for ArgoCD | Okta app | Keycloak client `argocd` | **Yes** |
| Groups in ID token | Okta group claims | Keycloak group mapper | **Yes** |
| `argocd-cm` OIDC config | Yes | Yes | **Yes** |
| `argocd-rbac-cm` | Yes | Yes | **Yes** |
| MFA | Okta | Keycloak (optional) | No (recommended in prod) |
| Conditional access | Okta policies | Keycloak auth flows | No |
| GPO / domain join | AD | N/A | **No** (not used by ArgoCD) |
| SCIM provisioning | Okta ↔ AD | Manual / LDIF | No (operational convenience) |

---

## AD/Okta attribute mapping reference

When configuring Keycloak against OpenLDAP instead of Okta against AD:

| Keycloak / IdP setting | Active Directory | OpenLDAP (this repo) |
|------------------------|------------------|----------------------|
| Vendor | Active Directory | Other |
| Username LDAP attribute | `sAMAccountName` | `uid` |
| UUID LDAP attribute | `objectGUID` | `entryUUID` |
| User object classes | `person, organizationalPerson, user` | `inetOrgPerson, organizationalPerson` |
| Groups DN | e.g. `OU=Groups,DC=corp,DC=example,DC=com` | `ou=groups,dc=example,dc=com` |
| Group object classes | `group` | `groupOfNames` |
| Membership attribute | `member` | `member` |
| User roles retrieve strategy | Often `memberOf` on user | Load groups by **member attribute** |

See [OpenLDAP vs Active Directory](./openldap-vs-active-directory.md) for deeper terminology.

---

## Non-SSO identities (CI and automation)

AD/Okta SSO covers **humans**. CI pipelines and bots typically **do not** use the ArgoCD login button.

| Mechanism | Use case |
|-----------|----------|
| **Project-scoped JWT / API tokens** | CI/CD deploy and sync via ArgoCD API |
| **Local ArgoCD accounts** | Legacy automation (avoid if possible) |
| **App registration in IdP** | Rare for ArgoCD itself |

This is separate from the AD → Okta → ArgoCD user flow.

---

## What you do not need to replicate for ArgoCD

Active Directory features that **do not** affect ArgoCD's auth/RBAC model:

- Group Policy Objects (GPO)
- Windows domain join / Kerberos desktop logon
- Forest trusts and sites
- Exchange / Entra-specific integrations
- Okta Universal Directory features unrelated to the **`groups`** token claim

For ArgoCD, the AD surface area reduces to: **users + security groups + stable group names synced into the IdP token**.

---

## Troubleshooting identity issues

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Login button missing or local-only form | OIDC not configured | Set `oidc.config` in `argocd-cm` |
| Redirect URI mismatch | IdP client ≠ ArgoCD callback | Match `/auth/callback` exactly |
| Invalid issuer | `issuer` ≠ token `iss` | Use one stable hostname everywhere |
| Login succeeds, no permissions | No `groups` in ID token | IdP group mapper (Okta claims / Keycloak mapper) |
| Wrong permissions | Group name mismatch | Token group must match `g, <name>, role:…` in RBAC |
| RBAC ignores groups | Missing `scopes` | Set `scopes: '[groups]'` in `argocd-rbac-cm` |
| IdP can't reach LDAP | Network / bind DN | Check federation bind account and DNs |
| Nested group member denied | Nested group not expanded | Flatten membership in IdP or LDAP |

Full homelab troubleshooting: [ArgoCD + Keycloak OIDC — Part 7](./argocd-keycloak-oidc.md#part-7-troubleshooting).

---

## Implementation checklist

### Directory (AD → OpenLDAP)

- [ ] Users exist with a consistent login attribute (`uid` or `sAMAccountName`)
- [ ] Security groups exist with stable **`cn`** names
- [ ] Users are **`member`** of the correct groups
- [ ] Service/bind account can read users and groups

### IdP (Okta → Keycloak)

- [ ] LDAP/AD user federation configured
- [ ] Users synced (Keycloak **Synchronize all users**)
- [ ] OIDC client for ArgoCD with correct redirect URI
- [ ] **`groups`** claim in ID token (verify at jwt.io)
- [ ] MFA configured (optional, recommended for realism)

### ArgoCD

- [ ] `argocd-cm`: `url` + `oidc.config` with `groups` scope/claim
- [ ] `argocd-secret`: client secret
- [ ] `argocd-rbac-cm`: `scopes: '[groups]'` + group → role mappings
- [ ] ArgoCD pod can reach IdP issuer URL (Kind: `hostAliases` — see setup guide)
- [ ] Break-glass local admin secret stored safely

### Validation

- [ ] Login via SSO (not local admin)
- [ ] ID token contains expected `groups`
- [ ] User receives correct role (admin vs readonly)
- [ ] User without mapped group gets `policy.default` role

---

## Related documentation

- [ArgoCD + Keycloak OIDC with OpenLDAP](./argocd-keycloak-oidc.md) — hands-on setup for this repo
- [OpenLDAP user and group management](./openldap-users-groups.md) — create groups to match RBAC rules
- [OpenLDAP vs Active Directory](./openldap-vs-active-directory.md) — terminology and attribute mapping
- [ArgoCD RBAC official docs](https://argo-cd.readthedocs.io/en/stable/operator-manual/rbac/)
- [ArgoCD OIDC official docs](https://argo-cd.readthedocs.io/en/stable/operator-manual/user-management/#existing-oidc-provider)
