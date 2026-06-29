# OpenLDAP vs Active Directory: Terminology and Concepts

Side-by-side comparison of directory-service concepts for engineers coming from **Microsoft Active Directory (AD)** or working with **OpenLDAP** for the first time.

Both systems store identity data in a hierarchical tree and speak **LDAP**. The vocabulary overlaps, but defaults, object models, and operational tooling differ significantly.

This repository uses **OpenLDAP** (see [OpenLDAP user and group management](./openldap-users-groups.md) and [ArgoCD + Keycloak OIDC](./argocd-keycloak-oidc.md)). The AD column below shows the closest equivalent when you map concepts across platforms.

---

## At a glance

| | OpenLDAP | Active Directory |
|---|----------|------------------|
| **What it is** | Open-source LDAP directory server | Microsoft directory service (LDAP + Kerberos + DNS + policy) |
| **Typical role** | App identity store, Unix/Linux accounts, federation backend | Windows domain login, enterprise IAM, GPO, device management |
| **Protocol focus** | LDAP (primary) | LDAP, Kerberos, NTLM, DNS SRV records |
| **Schema** | Flexible; you choose object classes | Fixed Microsoft schema (`user`, `group`, `computer`, …) |
| **Admin tools** | CLI (`ldapsearch`, `ldapadd`), phpLDAPadmin | AD Users & Computers, PowerShell (`Get-ADUser`), RSAT |
| **Group membership model** | Usually **forward** (`member` on the group entry) | **Forward + reverse** (`member` on group, `memberOf` back-link on user) |
| **Default login attribute** | `uid` (this repo) or `cn` | `sAMAccountName` or `userPrincipalName` |

---

## Shared LDAP foundations

Both systems inherit ideas from **X.500** and **LDAP**:

```text
                    [Root DSE]
                         |
              dc=example,dc=com          ← "domain" / base DN
                    /         \
            ou=people          ou=groups   ← organizational units (containers)
               /                    \
         uid=john              cn=developers
```

| Term | Meaning in both |
|------|-----------------|
| **Entry** | One object in the directory (a user, group, OU, etc.) |
| **DN (Distinguished Name)** | Full path to an entry, e.g. `uid=john,ou=people,dc=example,dc=com` |
| **RDN (Relative DN)** | Leftmost component of a DN, e.g. `uid=john` |
| **Base DN** | Root of searches, e.g. `dc=example,dc=com` |
| **Attribute** | Named field on an entry (`mail`, `cn`, …) |
| **Object class** | Schema type defining required/allowed attributes |
| **Bind** | Authenticating to LDAP (logging in as a service account or user) |
| **Search base / scope** | Where and how deep a query runs (`base`, `one`, `subtree`) |

If you know AD's "distinguished name" and "organizational unit", you already understand OpenLDAP's DN and OU — the syntax is the same.

---

## Terminology mapping

### Directory structure

| Concept | OpenLDAP (this repo) | Active Directory |
|---------|----------------------|------------------|
| **Domain / namespace** | Base DN: `dc=example,dc=com` | Domain DNS name → `DC=corp,DC=example,DC=com` |
| **Organizational unit** | `ou=people`, `ou=groups` | `OU=Sales,DC=corp,DC=example,DC=com` |
| **Built-in containers** | None by default; you define OUs in bootstrap LDIF | `CN=Users`, `CN=Computers`, `CN=Builtin`, … |
| **Forest / tree** | Not built-in; multiple independent DITs if you run multiple servers | Forest → domains → trusts (first-class AD concepts) |
| **Server identity** | Hostname + certificate (if TLS) | Domain Controller (DC), SRV records in DNS |

**Example — same logical layout, different DNs:**

| OpenLDAP (this repo) | Active Directory (typical) |
|----------------------|----------------------------|
| `uid=john,ou=people,dc=example,dc=com` | `CN=John Doe,OU=People,DC=corp,DC=example,DC=com` |
| `cn=developers,ou=groups,dc=example,dc=com` | `CN=Developers,OU=Groups,DC=corp,DC=example,DC=com` |

OpenLDAP often uses **`uid=`** as the RDN for users; AD almost always uses **`CN=`** (common name) even when login is `sAMAccountName`.

---

### Users

| Concept | OpenLDAP (this repo) | Active Directory |
|---------|----------------------|------------------|
| **Object class** | `inetOrgPerson`, `posixAccount`, `shadowAccount` | `user` (+ `person`, `organizationalPerson`, …) |
| **Login / username** | `uid` → `john` | `sAMAccountName` → `jdoe` |
| **Email-style login** | Often `uid` or `mail` | `userPrincipalName` → `jdoe@corp.example.com` |
| **Display name** | `cn`, `displayName` | `displayName`, `cn` |
| **Email** | `mail` | `mail` |
| **Password attribute** | `userPassword` (hashed by server) | `unicodePwd` (UTF-16 encoded; special modify rules) |
| **Account disabled** | `nsAccountLock`, `pwdAccountLockedTime`, or custom | `userAccountControl` bit flags |
| **Stable unique ID** | `entryUUID` (OpenLDAP) | `objectGUID` |
| **Numeric Unix UID** | `uidNumber`, `gidNumber` (with `posixAccount`) | Not native; extensions or SFU/IDMU |
| **Default users location** | `ou=people,dc=example,dc=com` | `CN=Users,DC=…` |

**This repo's user entry (simplified):**

```ldif
dn: uid=john,ou=people,dc=example,dc=com
objectClass: inetOrgPerson
objectClass: posixAccount
uid: john
cn: John Doe
mail: john@example.com
userPassword: {SSHA}...
uidNumber: 10000
```

**Rough AD equivalent (conceptual):**

```ldif
dn: CN=John Doe,CN=Users,DC=corp,DC=example,DC=com
objectClass: user
sAMAccountName: john
userPrincipalName: john@corp.example.com
displayName: John Doe
mail: john@example.com
objectGUID: ...
```

---

### Groups

| Concept | OpenLDAP (this repo) | Active Directory |
|---------|----------------------|------------------|
| **Object class** | `groupOfNames` | `group` |
| **Group name** | `cn` → `developers` | `cn` or `sAMAccountName` → `Developers` |
| **Members listed on group** | `member` → full user DN | `member` → full user/group DN |
| **Membership on user object** | Not automatic; optional overlay or app-side lookup | `memberOf` back-link maintained by AD |
| **Group types** | Schema-defined (`groupOfNames`, `posixGroup`, …) | Security vs distribution; domain local / global / universal |
| **Empty group** | `groupOfNames` **requires** ≥1 member | AD groups can exist with zero members |
| **Nested groups** | Supported if members reference other group DNs | Native; expansion handled by AD/token logic |

**This repo — forward membership only:**

```ldif
dn: cn=developers,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: developers
member: uid=john,ou=people,dc=example,dc=com
member: uid=jane,ou=people,dc=example,dc=com
```

In AD, the same group would also cause **`memberOf=CN=Developers,...`** to appear on each user object automatically. OpenLDAP does not add that back-link unless you configure an overlay (e.g. `memberof`) or your application searches groups by `member`.

Keycloak settings in this repo reflect the OpenLDAP model:

| Keycloak setting | OpenLDAP value | Typical AD value |
|------------------|----------------|------------------|
| Vendor | `Other` | `Active Directory` |
| Username LDAP attribute | `uid` | `sAMAccountName` |
| UUID LDAP attribute | `entryUUID` | `objectGUID` |
| Group object classes | `groupOfNames` | `group` |
| Membership LDAP attribute | `member` | `member` |
| User roles retrieve strategy | Load groups by **member attribute** | Often load by **memberOf** on user |

---

### Service / admin accounts

| Role | OpenLDAP (this repo) | Active Directory |
|------|----------------------|------------------|
| **Directory superuser** | `cn=admin,dc=example,dc=com` | `CN=Administrator,CN=Users,DC=…` |
| **Read-only bind (apps)** | `cn=readonly,dc=example,dc=com` | Dedicated service account in an OU |
| **Machine / computer accounts** | `device` / custom schema (uncommon in simple setups) | `computer` objects joined to domain |
| **Kerberos** | Optional, separate integration | Core to domain logon |

---

## Authentication and security

| Concept | OpenLDAP | Active Directory |
|---------|----------|------------------|
| **LDAP simple bind** | Common (`-x -D ... -w ...`) | Supported |
| **SASL / Kerberos bind** | Optional (GSSAPI, etc.) | Default for domain-joined Windows clients |
| **NTLM** | No | Yes (legacy) |
| **Password policy** | `ppolicy` overlay, manual rules | Fine-grained password GPO + lockout policy |
| **Account lockout** | Schema/overlay dependent | Built into domain policy |
| **TLS** | Configure `slapd` certs (`LDAPS` port 636) | LDAPS + AD certificate services |
| **Authorization (what you can do)** | Usually application-side (groups → roles) | Groups + ACLs + **Group Policy Objects (GPO)** |

OpenLDAP authenticates **who you are**; authorization (file shares, RBAC, desktop settings) is usually delegated to applications. AD bundles authentication and Windows-centric authorization (GPO, ACLs on objects) in one platform.

---

## Schema and extensibility

| Concept | OpenLDAP | Active Directory |
|---------|----------|------------------|
| **Schema model** | Add object classes and attributes via schema files | Mostly fixed; extend with **schema extensions** (AD prep) |
| **Standard user schemas** | `inetOrgPerson`, `posixAccount`, `shadowAccount` | `user`, `person`, `organizationalPerson` |
| **Unix/Linux integration** | Native via POSIX attributes | Requires extensions (e.g. SFU) or external mapping |
| **Multi-valued attributes** | Common (`member`, `mail`, …) | Common (`memberOf`, `proxyAddresses`, …) |
| **Custom attributes** | Straightforward in OpenLDAP schema | Possible but requires schema admin and replication to all DCs |

---

## Operations and tooling

| Task | OpenLDAP | Active Directory |
|------|----------|------------------|
| **Browse directory** | `ldapsearch`, phpLDAPadmin, Apache Directory Studio | AD Users & Computers, ADAC |
| **Create user** | LDIF + `ldapadd` (see [openldap-users-groups.md](./openldap-users-groups.md)) | GUI, `New-ADUser`, CSV import |
| **Modify entry** | `ldapmodify` + LDIF | GUI, `Set-ADUser`, PowerShell |
| **Reset password** | `ldappasswd` or modify `userPassword` | `Set-ADAccountPassword`, GUI |
| **Bulk import** | LDIF bootstrap (this repo's `ldap/bootstrap/`) | CSV, LDIF (with AD-specific attributes), migration tools |
| **Backup** | `slapcat`, filesystem snapshot of DB | System State backup, DC replication |
| **Replication** | syncrepl / multi-master | Multi-master between DCs in a domain |
| **Health / logs** | `slapd` logs, `ldapsearch` sanity checks | Event Viewer, `dcdiag`, `repadmin` |

---

## Concepts AD has that OpenLDAP does not (natively)

| AD concept | What it does | OpenLDAP equivalent |
|------------|--------------|---------------------|
| **Group Policy (GPO)** | Push OS and app settings to users/computers | None; use config management / MDM |
| **Domain join** | Windows PC trusts domain for logon | Not applicable |
| **Trusts** | Cross-domain / cross-forest authentication | Manual federation or separate IdP (e.g. Keycloak) |
| **Global Catalog** | Partial replica for forest-wide searches | Not built-in; application-specific indexing |
| **FSMO roles** | Single-master operations (RID, PDC emulator, …) | Multi-master by design in many deployments |
| **Sites and subnets** | Replication topology aware of network | Manual replication topology |
| **SPN / Kerberos delegation** | Service authentication in Windows | Separate Kerberos KDC if needed |

---

## Concepts OpenLDAP emphasizes that AD handles differently

| OpenLDAP concept | Notes |
|------------------|-------|
| **`posixAccount` / `uidNumber`** | Maps users to Unix UID/GID; common in Linux-centric stacks |
| **`groupOfNames` + `member`** | Explicit forward membership; apps query groups or use overlays |
| **`entryUUID`** | Server-generated UUID for sync tools (Keycloak uses this in this repo) |
| **Bootstrap LDIF** | Seed directory on first start (see `ldap/bootstrap/50-users.ldif`) |
| **Overlays** | Plug-in behavior (`memberof`, `ppolicy`, indexing) without forking core server |
| **Vendor = Other in IdP** | Keycloak/others need explicit attribute mapping (not AD defaults) |

---

## Mapping this repository to AD mental model

If you think in AD terms, the stack in this repo maps roughly as follows:

```mermaid
flowchart LR
    subgraph AD_terms ["If this were Active Directory"]
        AD_Domain["Domain: example.com"]
        AD_Users["CN=Users / custom OU"]
        AD_Groups["Security groups"]
        AD_DC["Domain Controller"]
    end

    subgraph Repo ["This repository (OpenLDAP)"]
        LDAP_Base["dc=example,dc=com"]
        LDAP_People["ou=people"]
        LDAP_Groups["ou=groups / groupOfNames"]
        LDAP_Server["openldap container :389"]
    end

    AD_Domain -.-> LDAP_Base
    AD_Users -.-> LDAP_People
    AD_Groups -.-> LDAP_Groups
    AD_DC -.-> LDAP_Server
```

| You might say in AD… | In this repo… |
|----------------------|---------------|
| "Domain `example.com`" | Base DN `dc=example,dc=com` |
| "User `john` in the Users OU" | `uid=john,ou=people,dc=example,dc=com` |
| "User is member of `Developers` group" | `cn=developers` has `member: uid=john,...` |
| "Domain Admin" | `cn=admin,dc=example,dc=com` |
| "Service account for LDAP reads" | `cn=readonly,dc=example,dc=com` |
| "Sync users into an app" | Keycloak User Federation → LDAP (Vendor: **Other**) |

---

## LDAP filter and query examples

Same LDAP filter syntax works on both; attribute names differ.

| Goal | OpenLDAP (this repo) | Active Directory |
|------|----------------------|------------------|
| All users | `(objectClass=inetOrgPerson)` | `(objectClass=user)` often plus `(!(userAccountControl:1.2.840.113556.1.4.803:=2))` to exclude disabled |
| User by login | `(uid=john)` | `(sAMAccountName=jdoe)` |
| Group by name | `(cn=developers)` | `(cn=Developers)` |
| Groups for a user | `(member=uid=john,ou=people,dc=example,dc=com)` | `(member=CN=John Doe,...)` or on user: `(memberOf=CN=Developers,...)` |

---

## When to use which

| Choose **OpenLDAP** when… | Choose **Active Directory** when… |
|---------------------------|-----------------------------------|
| You need a lightweight LDAP store for apps, Linux, or IdP federation | Windows desktops/servers must join a domain |
| You want full control over schema and LDIF-driven bootstrap | You need GPO, BitLocker, Exchange/Entra hybrid, etc. |
| You run containers / cloud-native stacks (like this repo) | You standardize on Microsoft identity and tooling |
| Cost and vendor neutrality matter | Deep Office 365 / Entra ID integration is required |

Many enterprises run **both**: AD for Windows and corporate IAM, OpenLDAP (or cloud LDAP) for specific applications or Linux environments, bridged by an IdP such as Keycloak.

---

## Related documentation

- [OpenLDAP user and group management (CLI)](./openldap-users-groups.md) — create users and groups in this repo
- [ArgoCD identity requirements (AD/Okta → OSS)](./argocd-identity-requirements.md) — what ArgoCD needs for auth and RBAC
- [ArgoCD + Keycloak OIDC with OpenLDAP](./argocd-keycloak-oidc.md) — federation settings and attribute choices
- Bootstrap data: [`ldap/bootstrap/50-users.ldif`](../ldap/bootstrap/50-users.ldif)

---

## Further reading

- [OpenLDAP Administrator's Guide](https://www.openldap.org/doc/admin24/) — schema, overlays, operations
- [Microsoft Learn: Active Directory Domain Services overview](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/virtual-dc/active-directory-domain-services-overview) — AD architecture
- [RFC 4510](https://www.rfc-editor.org/info/rfc4510) — LDAP technical specification (shared foundation)
