# Azure RHUI to Red Hat CDN Migration

Tools to migrate Azure RHEL virtual machines from **Azure RHUI** (Red Hat Update Infrastructure) repositories to **Red Hat CDN** repositories using **Red Hat Subscription Manager (RHSM)**.

This is intended for customers moving from Red Hat Azure PAYG subscriptions to **Red Hat BYOS (Bring Your Own Subscription)** on Azure.

Two execution options are included:

- **Shell script** (`migrate-rhui-to-rhcdn.sh`) for single-VM or ad hoc use
- **Ansible playbook** (`ansible/`) for fleet rollout across many Azure RHEL VMs

## Prerequisites

Before running the script on a VM:

1. **Convert the VM to BYOS in Azure** (stops RHEL software premium billing and avoids double-billing):

   ```bash
   az vm update \
     --resource-group <resource-group> \
     --name <vm-name> \
     --license-type RHEL_BYOS
   ```

2. **Enable Cloud Access** on the customer's Red Hat subscriptions for Microsoft Azure.

3. **Create an activation key** (recommended) or have RHSM username/password credentials available.

4. Run the script **as root** on each RHEL VM.

## What the script does

1. Disables Azure RHUI repo files (for example `/etc/yum.repos.d/rh-cloud.repo`)
2. Removes `rhui-azure-rhel*` packages
3. Clears RHUI `releasever` pins when present
4. Registers the system with RHSM (activation key, username/password, or `rhc connect`)
5. Attaches subscriptions
6. Enables the selected Red Hat CDN repository profile
7. Optionally registers with Red Hat Insights
8. Verifies RHSM and package manager state

## Quick start

```bash
git clone <this-repo>
cd rhel-rhui-to-rhcdn

cp .env.example .env
# Edit .env with customer-specific values

# Optional: dry run first
DRY_RUN=true ./migrate-rhui-to-rhcdn.sh

# Execute migration
sudo ./migrate-rhui-to-rhcdn.sh
```

You can also export variables instead of using `.env`:

```bash
export RHSM_ORG_ID=12345678
export RHSM_ACTIVATION_KEY='customer-key'
export REPO_PROFILE=base
sudo -E ./migrate-rhui-to-rhcdn.sh
```

For passwords, prefer exporting in the shell session rather than storing in `.env`:

```bash
read -s RHSM_PASSWORD
export RHSM_PASSWORD
export REGISTRATION_METHOD=username_password
export RHSM_USERNAME='service-account'
sudo -E ./migrate-rhui-to-rhcdn.sh
```

### Using rhc connect

On **RHEL 8+**, set `REGISTRATION_METHOD=rhc` to register with `rhc connect` instead of `subscription-manager register`. This handles registration and entitlement attachment in one step; `SUBSCRIPTION_POOL` is ignored for this method. Repository profile, release lock, and RHUI removal settings still apply.

**Shell script — activation key (`.env`):**

```bash
REGISTRATION_METHOD=rhc
RHSM_ORG_ID=12345678
RHSM_ACTIVATION_KEY=your-activation-key
REPO_PROFILE=base
FORCE=true
```

**Shell script — activation key (exports):**

```bash
export REGISTRATION_METHOD=rhc
export RHSM_ORG_ID=12345678
export RHSM_ACTIVATION_KEY='your-activation-key'
export REPO_PROFILE=base
export FORCE=true
sudo -E ./migrate-rhui-to-rhcdn.sh
```

**Shell script — username/password:**

```bash
export REGISTRATION_METHOD=rhc
export RHSM_USERNAME='service-account'
read -s RHSM_PASSWORD && export RHSM_PASSWORD
export FORCE=true
sudo -E ./migrate-rhui-to-rhcdn.sh
```

**Ansible playbook:**

```bash
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass \
  -e registration_method=rhc \
  -e org_id=12345678 \
  -e confirm=false
```

Put `activation_key` in `ansible/group_vars/all/vault.yml`, or pass it with `-e activation_key='your-key'`.

**Verify after migration:**

```bash
rhc status
subscription-manager status
subscription-manager repos --list-enabled
```

## Configuration reference

| Variable | Default | Description |
|----------|---------|-------------|
| `DRY_RUN` | `false` | Print actions without making changes |
| `FORCE` | `false` | Skip confirmation prompt |
| `SKIP_RHUI_REMOVAL` | `false` | Skip RHUI package/repo removal |
| `CLEAN_RHSM` | `true` | Unregister/clean existing RHSM state |
| `REGISTRATION_METHOD` | `activation_key` | `activation_key`, `username_password`, or `rhc` |
| `RHSM_ORG_ID` | — | Organization ID (required for activation key / rhc) |
| `RHSM_ACTIVATION_KEY` | — | Activation key |
| `RHSM_USERNAME` | — | Portal username |
| `RHSM_PASSWORD` | — | Portal password |
| `SUBSCRIPTION_POOL` | — | Attach a specific pool instead of `--auto` (ignored when `REGISTRATION_METHOD=rhc`) |
| `RELEASE_LOCK` | — | Minor release lock (required for `eus` / `sap-solutions`) |
| `REPO_PROFILE` | `base` | Repository set to enable (see below) |
| `CUSTOM_REPOS` | — | Comma-separated repo IDs when `REPO_PROFILE=custom` |
| `DISABLE_OTHER_REPOS` | `true` | Disable all other RHSM repos before enabling profile |
| `ENABLE_INSIGHTS` | `false` | Register with Red Hat Insights |
| `RUN_DNF_CHECK` | `true` | Run `repolist` and `makecache` at the end |

### Repository profiles

| Profile | Use case |
|---------|----------|
| `base` | Standard RHEL BaseOS + AppStream |
| `eus` | Extended Update Support (set `RELEASE_LOCK`) |
| `sap-apps` | RHEL for SAP Applications |
| `sap-ha` | RHEL High Availability add-on |
| `sap-solutions` | RHEL for SAP Solutions E4S repos (set `RELEASE_LOCK`) |
| `custom` | Explicit repo list via `CUSTOM_REPOS` |
| `auto` | Leave repos as defined by the activation key/subscription |

## Important notes

- **Do not run on PAYG VMs** without first converting to `RHEL_BYOS`. Registering with RHSM while still on PAYG can cause indirect double-billing (Azure RHEL premium + existing Red Hat subscriptions).
- **Test on a non-production VM first**, ideally with `DRY_RUN=true`.
- Repo IDs vary by RHEL major version and architecture; the script builds standard IDs from the detected system. Use `REPO_PROFILE=custom` for non-standard workloads.
- For RHEL 8+, `REGISTRATION_METHOD=rhc` uses `rhc connect` to register and attach in one step; see [Using rhc connect](#using-rhc-connect) above.
- Logs are written to `/var/log/rhui-to-rhcdn-migration.log`.

## References

- [Azure Hybrid Benefit for Linux VMs](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/azure-hybrid-benefit-linux)
- [Red Hat Update Infrastructure on Azure](https://learn.microsoft.com/en-us/azure/virtual-machines/workloads/redhat/redhat-rhui)
- [Red Hat KCS: Disable RHUI and use Red Hat CDN on Azure](https://access.redhat.com/solutions/7113496)
- [Red Hat: Using RHEL subscriptions with Azure Hybrid Benefit](https://access.redhat.com/articles/5419341)

## Rollback

There is no automatic rollback. To return to RHUI (PAYG model), you would need to:

1. Set Azure license type back to PAYG (`license-type NONE` or appropriate PAYG type)
2. Reinstall RHUI packages per [Microsoft's RHUI documentation](https://learn.microsoft.com/en-us/azure/virtual-machines/workloads/redhat/redhat-rhui)

Plan and snapshot/backup before migration in production environments.

---

## Ansible playbook (fleet migration)

Use the Ansible role when migrating many VMs from a bastion, AWX/AAP controller, or automation pipeline.

### Layout

```text
ansible/
├── ansible.cfg
├── collections/requirements.yml
├── group_vars/all/
│   ├── main.yml              # Non-secret defaults
│   └── vault.yml.example     # Copy to vault.yml and encrypt
├── inventory/hosts.example
├── playbooks/migrate-rhui-to-rhcdn.yml
└── roles/rhui_to_rhcdn/
```

### Setup

```bash
cd ansible

cp inventory/hosts.example inventory/hosts
# Add target VM hostnames or IPs under [rhel_azure_byos]

cp group_vars/all/vault.yml.example group_vars/all/vault.yml
# Set activation_key (and org ID in main.yml)
ansible-vault encrypt group_vars/all/vault.yml

ansible-galaxy collection install -r collections/requirements.yml -p collections
```

### Run

```bash
# Full migration across inventory
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass

# Skip interactive confirmation
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass \
  -e confirm=false

# Limit to a subset of hosts
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass \
  --limit app01,app02

# Run specific stages with tags
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass --tags rhui
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass --tags rhsm,repos
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass --tags verify
```

### Ansible variables

| Variable | Default | Description |
|----------|---------|-------------|
| `skip_rhui_removal` | `false` | Skip RHUI package/repo removal |
| `clean_rhsm` | `true` | Unregister/clean existing RHSM state |
| `registration_method` | `activation_key` | `activation_key`, `username_password`, or `rhc` |
| `org_id` | — | Organization ID |
| `activation_key` | — | Activation key (store in vault) |
| `username` | — | Portal username |
| `password` | — | Portal password (store in vault) |
| `subscription_pool` | — | Attach a specific pool instead of auto-attach (ignored when `registration_method=rhc`) |
| `release_lock` | — | Minor release lock for `eus` / `sap-solutions` |
| `repo_profile` | `base` | Same profiles as the shell script |
| `custom_repos` | `[]` | Repo list when profile is `custom` |
| `disable_other_repos` | `true` | Disable all other RHSM repos first |
| `enable_insights` | `false` | Register with Red Hat Insights |
| `run_dnf_check` | `true` | Run `repolist` and `makecache` |
| `confirm` | `true` | Pause for confirmation before changes |

Example override for SAP workloads:

```bash
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass \
  -e repo_profile=sap-apps
```

Example EUS with release lock:

```bash
ansible-playbook playbooks/migrate-rhui-to-rhcdn.yml --ask-vault-pass \
  -e repo_profile=eus \
  -e release_lock=9.4
```

### Ansible requirements

- Ansible 2.14+
- `community.general` collection (see `collections/requirements.yml`)
- SSH access with sudo to target RHEL VMs
- Target VMs already converted to `RHEL_BYOS` in Azure

### Azure dynamic inventory (optional)

For large Azure estates, pair this playbook with the `azure.azcollection` dynamic inventory plugin and target VMs by resource group or tag instead of a static `hosts` file.

---

## Ansible Automation Platform (AAP)

Job templates, workflow, survey, credentials, and Configuration-as-Code definitions for running this migration from AAP are in [`aap/`](aap/README.md).

Quick summary:

| Job template | Use case |
|--------------|----------|
| `RHUI to RHCDN - Full Migration` | Default end-to-end migration with survey prompts |
| `RHUI to RHCDN - Remove RHUI Only` | Stage 1 in a change window |
| `RHUI to RHCDN - Register RHSM Only` | Stage 2 after RHUI is removed |
| `RHUI to RHCDN - Verify` | Post-migration validation |
| `RHUI to RHCDN - Staged Migration Workflow` | Chains the three staged jobs |

Apply controller objects from Git:

```bash
ansible-galaxy collection install -r aap/collections/requirements.yml
ansible-playbook aap/playbooks/configure-controller.yml -i aap/inventory/controller
```

See [`aap/README.md`](aap/README.md) for UI setup steps, survey configuration, and security guidance.
