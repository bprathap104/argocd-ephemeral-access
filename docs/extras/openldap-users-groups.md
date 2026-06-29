# OpenLDAP User and Group Management

Guide for creating and managing users and groups in the OpenLDAP instance from this repository, using the **OpenLDAP CLI tools** (`ldapsearch`, `ldapadd`, `ldapmodify`, `ldapdelete`, `ldappasswd`).

This matches the stack in this repository:

| Component | URL / connection |
|-----------|------------------|
| OpenLDAP | `ldap://localhost:389` |
| phpLDAPadmin | http://localhost:8090 |
| Base DN | `dc=example,dc=com` |
| Users OU | `ou=people,dc=example,dc=com` |
| Groups OU | `ou=groups,dc=example,dc=com` |
| Admin bind DN | `cn=admin,dc=example,dc=com` |
| Admin password | `adminpassword` (from `.env`) |
| Bootstrap users | `john`, `jane` (password: `password`) |
| Bootstrap group | `developers` |

---

## Directory layout

```text
dc=example,dc=com
├── ou=people
│   ├── uid=john
│   └── uid=jane
└── ou=groups
    └── cn=developers
        ├── member: uid=john,ou=people,dc=example,dc=com
        └── member: uid=jane,ou=people,dc=example,dc=com
```

Bootstrap entries are defined in [`ldap/bootstrap/50-users.ldif`](../ldap/bootstrap/50-users.ldif) and loaded automatically when OpenLDAP starts with an empty data volume.

---

## CLI tools available

OpenLDAP ships a standard client toolkit. You can use it in two ways:

### Option A: Run inside the OpenLDAP container (recommended)

The `osixia/openldap` image already includes the CLI tools:

```bash
docker exec -it openldap ldapsearch --version
```

### Option B: Install on the host

On Debian/Ubuntu:

```bash
sudo apt install ldap-utils
```

Then point commands at `ldap://localhost:389`.

| Command | Purpose |
|---------|---------|
| `ldapsearch` | Search and list entries |
| `ldapadd` | Add new entries from LDIF |
| `ldapmodify` | Change existing entries (add/remove/replace attributes) |
| `ldapdelete` | Delete entries by DN |
| `ldappasswd` | Set or change a user password |
| `ldapwhoami` | Verify bind credentials |

Common flags:

| Flag | Meaning |
|------|---------|
| `-H ldap://localhost:389` | LDAP server URI |
| `-x` | Simple bind (username + password) |
| `-D "cn=admin,dc=example,dc=com"` | Bind DN (who you authenticate as) |
| `-w adminpassword` | Bind password |
| `-b "ou=people,dc=example,dc=com"` | Search base DN |
| `-W` | Prompt for password instead of `-w` |

---

## Prerequisites

Start OpenLDAP from the project root:

```bash
cd /home/prathap/Projects/tools
docker compose up -d openldap
```

Verify the server is reachable:

```bash
docker exec openldap ldapwhoami -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword
```

Expected output:

```text
dn:cn=admin,dc=example,dc=com
```

---

## List users and groups

### List all users

```bash
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -b "ou=people,dc=example,dc=com" \
  "(objectClass=inetOrgPerson)" uid cn mail
```

### List all groups

```bash
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -b "ou=groups,dc=example,dc=com" \
  "(objectClass=groupOfNames)" cn member
```

### Look up one user

```bash
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -b "ou=people,dc=example,dc=com" \
  "(uid=john)" uid cn mail
```

---

## Create a user

Users in this stack use `inetOrgPerson`, `posixAccount`, and `shadowAccount` — the same object classes as the bootstrap users.

### 1. Write an LDIF file

Create `new-user.ldif`:

```ldif
dn: uid=alice,ou=people,dc=example,dc=com
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
uid: alice
sn: Wonderland
givenName: Alice
cn: Alice Wonderland
displayName: Alice Wonderland
uidNumber: 10002
gidNumber: 10002
homeDirectory: /home/alice
loginShell: /bin/bash
userPassword: password
mail: alice@example.com
```

Notes:

- **`uidNumber` / `gidNumber`** must be unique. Bootstrap users use `10000` and `10001`; pick the next free number.
- **`posixAccount` requires `homeDirectory`** (and typically `loginShell`) on this OpenLDAP image — omit them and `ldapadd` fails silently or rejects the entry.
- **`userPassword`** can be plain text in LDIF. OpenLDAP hashes it on import.
- For a pre-hashed password, generate one inside the container:

  ```bash
  docker exec openldap slappasswd -s 'your-password'
  ```

  Then use the output (e.g. `{SSHA}...`) as the `userPassword` value.

### 2. Add the user

Copy the LDIF into the container and run `ldapadd`:

```bash
docker cp new-user.ldif openldap:/tmp/new-user.ldif

docker exec openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -f /tmp/new-user.ldif
```

Or pipe LDIF from stdin:

```bash
docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  < new-user.ldif
```

### 3. Verify

```bash
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -b "uid=alice,ou=people,dc=example,dc=com" uid cn mail
```

---

## Create a group

Groups use the `groupOfNames` object class. **At least one `member` is required** when the entry is created.

### 1. Write an LDIF file

Create `new-group.ldif`:

```ldif
dn: cn=ops,ou=groups,dc=example,dc=com
objectClass: groupOfNames
cn: ops
member: uid=john,ou=people,dc=example,dc=com
```

### 2. Add the group

```bash
docker cp new-group.ldif openldap:/tmp/new-group.ldif

docker exec openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -f /tmp/new-group.ldif
```

---

## Add or remove group members

Use `ldapmodify` with a change LDIF.

### Add a member

Create `add-member.ldif`:

```ldif
dn: cn=developers,ou=groups,dc=example,dc=com
changetype: modify
add: member
member: uid=alice,ou=people,dc=example,dc=com
-
```

Apply it:

```bash
docker cp add-member.ldif openldap:/tmp/add-member.ldif

docker exec openldap ldapmodify -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -f /tmp/add-member.ldif
```

### Remove a member

Create `remove-member.ldif`:

```ldif
dn: cn=developers,ou=groups,dc=example,dc=com
changetype: modify
delete: member
member: uid=alice,ou=people,dc=example,dc=com
-
```

```bash
docker cp remove-member.ldif openldap:/tmp/remove-member.ldif

docker exec openldap ldapmodify -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -f /tmp/remove-member.ldif
```

---

## Change a user password

```bash
docker exec openldap ldappasswd -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -s 'new-password' \
  "uid=john,ou=people,dc=example,dc=com"
```

Test the new password:

```bash
docker exec openldap ldapwhoami -H ldap://localhost -x \
  -D "uid=john,ou=people,dc=example,dc=com" -w 'new-password'
```

---

## Delete a user or group

```bash
# Delete a user
docker exec openldap ldapdelete -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  "uid=alice,ou=people,dc=example,dc=com"

# Delete a group
docker exec openldap ldapdelete -H ldap://localhost -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  "cn=ops,ou=groups,dc=example,dc=com"
```

Remove group memberships **before** deleting a user if that user is the last member of a `groupOfNames` entry (groups cannot be empty).

---

## Bootstrap new entries on first startup

To seed users and groups automatically, add LDIF files under [`ldap/bootstrap/`](../ldap/bootstrap/). Files are mounted into the container at startup:

```yaml
# docker-compose.yml
volumes:
  - ./ldap/bootstrap:/container/service/slapd/assets/config/bootstrap/ldif/custom
```

Example: add `ldap/bootstrap/60-more-users.ldif` with the same format as `50-users.ldif`.

**Important:** Bootstrap LDIF runs only when the OpenLDAP data volume is empty. If the container already ran once, new bootstrap files are **not** re-applied. Either:

- Use `ldapadd` / `ldapmodify` on a running server (see above), or
- Reset the volume and recreate the container:

  ```bash
  docker compose down
  docker volume rm tools_openldap-data
  docker compose up -d openldap
  ```

  Replace `tools_openldap-data` with the actual volume name from `docker volume ls` if it differs.

---

## Using ldap-utils on the host

If you installed `ldap-utils` locally, the same commands work with `-H ldap://localhost:389`:

```bash
ldapsearch -H ldap://localhost:389 -x \
  -D "cn=admin,dc=example,dc=com" -w adminpassword \
  -b "ou=people,dc=example,dc=com" \
  "(objectClass=inetOrgPerson)" uid cn
```

---

## GUI alternative: phpLDAPadmin

If you prefer a web UI, phpLDAPadmin is included in the compose stack:

```bash
docker compose up -d phpldapadmin
```

Open http://localhost:8090:

- **Login DN:** `cn=admin,dc=example,dc=com`
- **Password:** `adminpassword`

Use **Create new entry** under `ou=people` or `ou=groups` to add users and groups through the browser.

---

## Keycloak sync after LDAP changes

If Keycloak federates LDAP users (see [ArgoCD + Keycloak OIDC with OpenLDAP](./argocd-keycloak-oidc.md)), new users and group memberships may need a sync:

1. Keycloak Admin → **User federation** → **ldap** → **Synchronize all users**, or
2. Run [`kind/keycloak-config.sh`](../kind/keycloak-config.sh), which triggers an LDAP sync when the provider already exists.

Group names in LDAP must match ArgoCD RBAC rules — see [ArgoCD identity requirements (AD/Okta → OSS)](./argocd-identity-requirements.md).

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `Can't contact LDAP server` | OpenLDAP not running | `docker compose up -d openldap` |
| `Invalid credentials` | Wrong bind DN or password | Check `.env` / defaults in this doc |
| `Already exists (68)` | DN already present | Use `ldapmodify` instead of `ldapadd`, or pick a new `uid` |
| `Object class violation (65)` | Missing required attributes | For `groupOfNames`, include at least one `member` |
| `Constraint violation (19)` | Duplicate `uidNumber` | Assign a unique `uidNumber` / `gidNumber` |
| Bootstrap LDIF ignored | Volume already initialized | Use CLI commands or reset `openldap-data` volume |

---

## Parameterized CLI (templates + variables)

You can keep **repeatable LDIF structure** in template files and pass **username**, **group name**, and other values as shell variables.

| File | Purpose |
|------|---------|
| [`ldap/templates/user.ldif.template`](../ldap/templates/user.ldif.template) | User object classes and attributes |
| [`ldap/templates/group.ldif.template`](../ldap/templates/group.ldif.template) | New `groupOfNames` entry |
| [`ldap/templates/add-member.ldif.template`](../ldap/templates/add-member.ldif.template) | Add user to group |
| [`ldap/templates/remove-member.ldif.template`](../ldap/templates/remove-member.ldif.template) | Remove user from group |

Placeholders use `${VAR}` syntax and are filled with `envsubst` at runtime (`apt install gettext-base`).

### Templates + `envsubst`

```bash
cd /home/prathap/Projects/tools

export LDAP_DC=example,dc=com

# Add user
export USER=alice SN=Wonderland GIVEN_NAME=Alice CN="Alice Wonderland"
export UID_NUMBER=10002 PASSWORD=password MAIL=alice@example.com

envsubst < ldap/templates/user.ldif.template | docker exec -i openldap ldapadd \
  -H ldap://localhost -x \
  -D "cn=admin,dc=${LDAP_DC}" -w adminpassword

# Add group
export GROUP=ops MEMBER_USER=john

envsubst < ldap/templates/group.ldif.template | docker exec -i openldap ldapadd \
  -H ldap://localhost -x \
  -D "cn=admin,dc=${LDAP_DC}" -w adminpassword

# Add member to existing group
export GROUP=developers MEMBER_USER=alice

envsubst < ldap/templates/add-member.ldif.template | docker exec -i openldap ldapmodify \
  -H ldap://localhost -x \
  -D "cn=admin,dc=${LDAP_DC}" -w adminpassword
```

### Shell variables in a heredoc (no template files)

Use an **unquoted** heredoc delimiter so the shell expands `${USER}` and `${GROUP}`:

```bash
USER=alice
GROUP=developers
LDAP_DC=example,dc=com

docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "cn=admin,dc=${LDAP_DC}" -w adminpassword <<EOF
dn: uid=${USER},ou=people,dc=${LDAP_DC}
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
uid: ${USER}
sn: User
givenName: Alice
cn: Alice User
displayName: Alice User
uidNumber: 10002
gidNumber: 10002
homeDirectory: /home/${USER}
loginShell: /bin/bash
userPassword: password
mail: ${USER}@example.com
EOF
```

Use `<<'EOF'` (quoted) for literal text; use `<<EOF` (unquoted) when substituting variables.

---

## Quick reference

Set variables once, then run the `ldap*` commands below. Change `USER`, `GROUP`, and `MEMBER_USER` for each operation.

```bash
LDAP_DC=example,dc=com
BIND_DN="cn=admin,dc=${LDAP_DC}"
BIND_PW=adminpassword

USER=alice          # login name (uid)
GROUP=developers    # group name (cn)
MEMBER_USER=john    # existing user to add as group member
UID_NUMBER=10002    # unique posix uid/gid
```

```bash
# List users
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" \
  -b "ou=people,dc=${LDAP_DC}" "(objectClass=inetOrgPerson)" uid cn mail

# List groups
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" \
  -b "ou=groups,dc=${LDAP_DC}" "(objectClass=groupOfNames)" cn member

# Look up one user
docker exec openldap ldapsearch -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" \
  -b "ou=people,dc=${LDAP_DC}" "(uid=${USER})" uid cn mail

# Add user
docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" <<EOF
dn: uid=${USER},ou=people,dc=${LDAP_DC}
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
uid: ${USER}
sn: User
givenName: ${USER}
cn: ${USER} User
displayName: ${USER} User
uidNumber: ${UID_NUMBER}
gidNumber: ${UID_NUMBER}
homeDirectory: /home/${USER}
loginShell: /bin/bash
userPassword: password
mail: ${USER}@example.com
EOF

# Add group (groupOfNames requires at least one member)
docker exec -i openldap ldapadd -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" <<EOF
dn: cn=${GROUP},ou=groups,dc=${LDAP_DC}
objectClass: groupOfNames
cn: ${GROUP}
member: uid=${MEMBER_USER},ou=people,dc=${LDAP_DC}
EOF

# Add member to group
docker exec -i openldap ldapmodify -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" <<EOF
dn: cn=${GROUP},ou=groups,dc=${LDAP_DC}
changetype: modify
add: member
member: uid=${USER},ou=people,dc=${LDAP_DC}
-
EOF

# Remove member from group
docker exec -i openldap ldapmodify -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" <<EOF
dn: cn=${GROUP},ou=groups,dc=${LDAP_DC}
changetype: modify
delete: member
member: uid=${USER},ou=people,dc=${LDAP_DC}
-
EOF

# Change password
docker exec openldap ldappasswd -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" \
  -s 'new-password' \
  "uid=${USER},ou=people,dc=${LDAP_DC}"

# Delete user (remove from all groups first if sole member)
docker exec openldap ldapdelete -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" \
  "uid=${USER},ou=people,dc=${LDAP_DC}"

# Delete group
docker exec openldap ldapdelete -H ldap://localhost -x \
  -D "${BIND_DN}" -w "${BIND_PW}" \
  "cn=${GROUP},ou=groups,dc=${LDAP_DC}"
```
