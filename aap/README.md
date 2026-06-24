# Ansible Automation Platform (AAP) Job Templates

Configuration-as-code and manual setup guidance for running the RHUI to RHCDN migration from **Ansible Automation Platform 2.4+**.

## What is included

| Object | Name | Purpose |
|--------|------|---------|
| Organization | `RHEL Azure Migration` | Logical home for migration content |
| Project | `rhel-rhui-to-rhcdn` | Git project pointing at this repository |
| Execution environment | `ee-rhel-rhui-to-rhcdn` | EE with `community.general` installed |
| Inventory | `azure-rhel-byos` | Target Azure RHEL BYOS VMs |
| Job template | `RHUI to RHCDN - Full Migration` | End-to-end migration with survey |
| Job template | `RHUI to RHCDN - Remove RHUI Only` | Stage 1: RHUI removal |
| Job template | `RHUI to RHCDN - Register RHSM Only` | Stage 2: RHSM registration + repos |
| Job template | `RHUI to RHCDN - Verify` | Post-migration validation |
| Workflow job template | `RHUI to RHCDN - Staged Migration Workflow` | Chains the three staged jobs |
| Custom credential type | `RHUI Migration Extra Vars` | Injects activation key as extra vars |

Supporting files:

```text
aap/
├── config/controller_config.yml
├── survey/rhui-to-rhcdn-migration.json
├── extra_vars/job_template_defaults.yml
├── execution-environment/requirements.yml
├── playbooks/configure-controller.yml
└── inventory/controller.example
```

## Prerequisites

1. VMs converted to `RHEL_BYOS` in Azure before launch
2. Red Hat subscriptions Cloud Access enabled for Azure
3. AAP controller access with permission to create organizations, projects, and job templates
4. SSH access from AAP execution nodes to target RHEL VMs
5. RHSM activation key (recommended) stored in an AAP credential, not in plain survey answers

## Option A — Load objects with Configuration-as-Code

Install collections on the machine that manages AAP:

```bash
ansible-galaxy collection install -r aap/collections/requirements.yml
```

Build or register an execution environment that includes `community.general`:

```bash
# Use aap/execution-environment/requirements.yml with ansible-builder, or add the
# collection to your standard RHEL EE and update controller_config.yml accordingly.
```

Customize `aap/config/controller_config.yml`:

- `scm_url` — customer fork or internal Git URL for this repo
- `controller_credentials` — SSH key, activation key, vault password
- `aap_organization` — customer organization name
- `org_id` in `aap/extra_vars/job_template_defaults.yml`

Configure controller connection variables:

```bash
cp aap/inventory/controller.example aap/inventory/controller
# Edit controller_host, controller_username, controller_password
```

Apply the configuration:

```bash
ansible-playbook aap/playbooks/configure-controller.yml \
  -i aap/inventory/controller \
  --ask-vault-pass
```

Environment variable equivalents:

```bash
export CONTROLLER_HOST=https://aap.example.com
export CONTROLLER_USERNAME=admin
export CONTROLLER_PASSWORD='your-password'
export CONTROLLER_VALIDATE_CERTS=true
```

## Option B — Create the primary job template in the AAP UI

Use this when the customer prefers manual setup over CaC.

### 1. Execution environment

Create or reuse an EE whose `requirements.yml` includes:

```yaml
collections:
  - name: community.general
    version: ">=8.0.0"
```

Reference file: `aap/execution-environment/requirements.yml`

### 2. Project

| Field | Value |
|-------|-------|
| Name | `rhel-rhui-to-rhcdn` |
| SCM type | Git |
| SCM URL | Customer copy of this repository |
| SCM branch | `main` |
| Options | Clean, delete on update, update revision on launch |
| Default execution environment | `ee-rhel-rhui-to-rhcdn` |

### 3. Inventory

Create inventory `azure-rhel-byos` and add hosts or attach an Azure dynamic inventory source.

Host group name must include `rhel_azure_byos` or adjust `hosts:` in `ansible/playbooks/migrate-rhui-to-rhcdn.yml`.

### 4. Credentials

| Credential | Type | Notes |
|------------|------|-------|
| `azure-rhel-ssh` | Machine | SSH user/key for Azure RHEL VMs |
| `rhui-migration-rhsm-secrets` | Custom or extra vars | Activation key via custom credential type in CaC file |
| `rhui-migration-vault` | Vault | Only if using encrypted `group_vars/all/vault.yml` in the project |

Set `org_id` in job template extra vars. Keep the activation key out of surveys.

### 5. Job template — Full Migration

| Field | Value |
|-------|-------|
| Name | `RHUI to RHCDN - Full Migration` |
| Job type | Run |
| Inventory | `azure-rhel-byos` |
| Project | `rhel-rhui-to-rhcdn` |
| Playbook | `ansible/playbooks/migrate-rhui-to-rhcdn.yml` |
| Execution environment | `ee-rhel-rhui-to-rhcdn` |
| Credentials | SSH + RHSM secrets (+ Vault if needed) |
| Privilege escalation | Enabled |
| Prompt on launch | Limit, tags, variables |
| Survey | Enable and paste JSON from `aap/survey/rhui-to-rhcdn-migration.json` |

Extra variables (paste from `aap/extra_vars/job_template_defaults.yml`):

```yaml
confirm: false
registration_method: activation_key
org_id: "12345678"
repo_profile: base
disable_other_repos: true
clean_rhsm: true
clean_package_cache: true
run_dnf_check: true
```

The activation key itself should come from the attached credential injector, not from extra vars in Git.

### 6. Staged job templates (optional)

For change windows that separate RHUI removal from RHSM registration:

| Job template | Playbook | Job tags |
|--------------|----------|----------|
| Remove RHUI Only | same | `rhui,validate` |
| Register RHSM Only | same | `rhsm,rhsm_clean,rhsm_register,repos` |
| Verify | same | `validate,verify` |

Register RHSM Only should also set extra var `skip_rhui_removal: true`.

Chain the three templates in a workflow job template if desired. A CaC definition is included as `RHUI to RHCDN - Staged Migration Workflow`.

## Launching a migration job

1. Confirm target VMs are `RHEL_BYOS` in Azure
2. Sync the `rhel-rhui-to-rhcdn` project in AAP
3. Launch **RHUI to RHCDN - Full Migration**
4. Provide survey answers:
   - Repository profile (`base`, `sap-apps`, `eus`, etc.)
   - Release lock when using `eus` or `sap-solutions`
5. Set **Limit** to a canary host first, for example `app01`
6. Review the job output for RHSM status and enabled repositories
7. Expand the limit to additional hosts or run without a limit

Recommended rollout pattern:

```text
Canary (1 VM) -> Pilot (10%) -> Wave by resource group -> Full fleet
```

## Survey notes

Survey answers are passed as strings. The role treats boolean-like values with `| bool`, so `"true"` and `"false"` work as expected.

For `custom_repos`, the survey expects a YAML list string when `REPO_PROFILE=custom`, for example:

```yaml
["rhel-9-for-x86_64-baseos-rpms", "rhel-9-for-x86_64-appstream-rpms"]
```

Prefer defining custom repos in job template extra vars instead of the survey when possible.

## Security recommendations

- Store activation keys in AAP Credentials with a custom injector, not in Git or surveys
- Use Ansible Vault for any secrets committed in the project
- Restrict job template execute permission to the migration admin team
- Enable job isolation / instance groups for production Azure subscriptions
- Require survey + limit on launch for production inventories

## Troubleshooting

| Symptom | Likely cause | Action |
|---------|--------------|--------|
| Job cannot find role | Project SCM path | Confirm repo root is the project root and playbook path is `ansible/playbooks/migrate-rhui-to-rhcdn.yml` |
| `community.general` module missing | EE not rebuilt | Rebuild EE using `aap/execution-environment/requirements.yml` |
| Registration fails | Invalid activation key or org ID | Verify credential injector and Cloud Access |
| Double billing concern | VM still PAYG | Confirm Azure license type is `RHEL_BYOS` before launch |
| EUS repo enable fails | Missing release lock | Set survey answer or extra var `release_lock` |

## References

- [infra.aap_configuration collection](https://github.com/redhat-cop/infra.aap_configuration)
- [AAP Configuration Template](https://github.com/redhat-cop/aap_configuration_template)
- [Azure Hybrid Benefit for Linux VMs](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/azure-hybrid-benefit-linux)
