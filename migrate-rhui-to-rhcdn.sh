#!/usr/bin/env bash
#
# migrate-rhui-to-rhcdn.sh
#
# Migrate an Azure RHEL VM from Azure RHUI repositories to Red Hat CDN
# repositories via Red Hat Subscription Manager (RHSM).
#
# Intended for BYOS (Bring Your Own Subscription) workloads after the VM
# license type has been set to RHEL_BYOS in Azure.
#
# References:
#   - https://learn.microsoft.com/azure/virtual-machines/linux/azure-hybrid-benefit-linux
#   - https://learn.microsoft.com/azure/virtual-machines/workloads/redhat/redhat-rhui
#   - https://access.redhat.com/solutions/7113496

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ENV_FILE:-${SCRIPT_DIR}/.env}"
LOG_FILE="${LOG_FILE:-/var/log/rhui-to-rhcdn-migration.log}"

DRY_RUN="${DRY_RUN:-false}"
FORCE="${FORCE:-false}"
SKIP_RHUI_REMOVAL="${SKIP_RHUI_REMOVAL:-false}"
CLEAN_RHSM="${CLEAN_RHSM:-true}"
CLEAN_PACKAGE_CACHE="${CLEAN_PACKAGE_CACHE:-true}"
REGISTRATION_METHOD="${REGISTRATION_METHOD:-activation_key}"
REPO_PROFILE="${REPO_PROFILE:-base}"
DISABLE_OTHER_REPOS="${DISABLE_OTHER_REPOS:-true}"
ENABLE_INSIGHTS="${ENABLE_INSIGHTS:-false}"
RUN_DNF_CHECK="${RUN_DNF_CHECK:-true}"

RHSM_ORG_ID="${RHSM_ORG_ID:-}"
RHSM_ACTIVATION_KEY="${RHSM_ACTIVATION_KEY:-}"
RHSM_USERNAME="${RHSM_USERNAME:-}"
RHSM_PASSWORD="${RHSM_PASSWORD:-}"
SUBSCRIPTION_POOL="${SUBSCRIPTION_POOL:-}"
RELEASE_LOCK="${RELEASE_LOCK:-}"
CUSTOM_REPOS="${CUSTOM_REPOS:-}"

RHEL_MAJOR=""
RHEL_ARCH=""
PKG_MGR=""

log() {
  local level="$1"
  shift
  local message="[$(date '+%Y-%m-%d %H:%M:%S')] [$level] $*"
  echo "$message"
  if [[ -w "$(dirname "$LOG_FILE")" ]]; then
    echo "$message" >>"$LOG_FILE"
  fi
}

info() { log "INFO" "$@"; }
warn() { log "WARN" "$@"; }
error() { log "ERROR" "$@"; }

die() {
  error "$@"
  exit 1
}

run() {
  info "+ $*"
  if [[ "$DRY_RUN" == "true" ]]; then
    return 0
  fi
  "$@"
}

run_shell() {
  info "+ $*"
  if [[ "$DRY_RUN" == "true" ]]; then
    return 0
  fi
  bash -c "$*"
}

load_env() {
  if [[ -f "$ENV_FILE" ]]; then
    info "Loading configuration from ${ENV_FILE}"
    # shellcheck disable=SC1090
    set -a
    source "$ENV_FILE"
    set +a
  else
    warn "No env file found at ${ENV_FILE}; using defaults and existing exports"
  fi
}

require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "This script must be run as root (use sudo)."
  fi
}

detect_platform() {
  if [[ ! -f /etc/redhat-release ]]; then
    die "This script only supports Red Hat Enterprise Linux."
  fi

  RHEL_MAJOR="$(rpm -E '%{rhel}' 2>/dev/null || true)"
  if [[ -z "$RHEL_MAJOR" || "$RHEL_MAJOR" == "%(rhel)" ]]; then
    if grep -qE 'release 7\.' /etc/redhat-release; then
      RHEL_MAJOR=7
    elif grep -qE 'release 8\.' /etc/redhat-release; then
      RHEL_MAJOR=8
    elif grep -qE 'release 9\.' /etc/redhat-release; then
      RHEL_MAJOR=9
    elif grep -qE 'release 10\.' /etc/redhat-release; then
      RHEL_MAJOR=10
    else
      die "Unable to determine RHEL major version from /etc/redhat-release"
    fi
  fi

  RHEL_ARCH="$(uname -m)"

  if command -v dnf >/dev/null 2>&1; then
    PKG_MGR=dnf
  elif command -v yum >/dev/null 2>&1; then
    PKG_MGR=yum
  else
    die "Neither dnf nor yum was found."
  fi

  info "Detected RHEL ${RHEL_MAJOR} (${RHEL_ARCH}), package manager: ${PKG_MGR}"
}

confirm_execution() {
  if [[ "$FORCE" == "true" || "$DRY_RUN" == "true" ]]; then
    return 0
  fi

  cat <<EOF

IMPORTANT: This script will:
  1. Remove Azure RHUI packages and disable RHUI repository configuration
  2. Register the system with Red Hat Subscription Manager
  3. Enable Red Hat CDN repositories (${REPO_PROFILE} profile)

Prerequisites:
  - The Azure VM license type should already be RHEL_BYOS
  - Your Red Hat subscriptions must be Cloud Access enabled for Azure
  - Running this on a PAYG VM without BYOS conversion can cause double billing

EOF

  read -r -p "Continue? [y/N] " reply
  case "$reply" in
    y|Y|yes|YES) ;;
    *) die "Aborted by user." ;;
  esac
}

check_prerequisites() {
  local missing=()

  for cmd in subscription-manager rpm uname; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$cmd")
    fi
  done

  if ((${#missing[@]} > 0)); then
    die "Missing required commands: ${missing[*]}"
  fi

  if ! rpm -q subscription-manager >/dev/null 2>&1; then
    info "Installing subscription-manager"
    run "$PKG_MGR" -y install subscription-manager
  fi

  case "$REGISTRATION_METHOD" in
    activation_key)
      [[ -n "$RHSM_ORG_ID" && -n "$RHSM_ACTIVATION_KEY" ]] \
        || die "REGISTRATION_METHOD=activation_key requires RHSM_ORG_ID and RHSM_ACTIVATION_KEY"
      ;;
    username_password)
      [[ -n "$RHSM_USERNAME" && -n "$RHSM_PASSWORD" ]] \
        || die "REGISTRATION_METHOD=username_password requires RHSM_USERNAME and RHSM_PASSWORD"
      ;;
    rhc)
      if (( RHEL_MAJOR < 8 )); then
        die "REGISTRATION_METHOD=rhc requires RHEL 8 or later"
      fi
      if ! command -v rhc >/dev/null 2>&1; then
        info "Installing rhc client"
        run "$PKG_MGR" -y install rhc
      fi
      if [[ -n "$RHSM_ORG_ID" && -n "$RHSM_ACTIVATION_KEY" ]]; then
        :
      elif [[ -n "$RHSM_USERNAME" && -n "$RHSM_PASSWORD" ]]; then
        :
      else
        die "REGISTRATION_METHOD=rhc requires activation key credentials or username/password"
      fi
      ;;
    *)
      die "Unsupported REGISTRATION_METHOD: ${REGISTRATION_METHOD}"
      ;;
  esac

  if [[ "$REPO_PROFILE" =~ ^(eus|sap-solutions)$ && -z "$RELEASE_LOCK" ]]; then
    die "REPO_PROFILE=${REPO_PROFILE} requires RELEASE_LOCK (example: 9.4 or 8.10)"
  fi
}

rhui_packages_present() {
  rpm -qa 'rhui-azure-rhel*' 'rhui-microsoft-azure-rhel*' 'rhui-client-config-azure*' 2>/dev/null | grep -q .
}

disable_rhui_repos() {
  local repo_file="/etc/yum.repos.d/rh-cloud.repo"
  local disabled_file="${repo_file}.disabled-by-rhcdn-migration"

  if [[ -f "$repo_file" ]]; then
    info "Disabling ${repo_file}"
    run mv "$repo_file" "$disabled_file"
  fi

  find /etc/yum.repos.d -maxdepth 1 -type f -name '*rhui*' ! -name '*.disabled-by-rhcdn-migration' -print0 2>/dev/null \
    | while IFS= read -r -d '' file; do
        info "Disabling RHUI repo file ${file}"
        run mv "$file" "${file}.disabled-by-rhcdn-migration"
      done
}

remove_rhui_packages() {
  local packages=()
  mapfile -t packages < <(rpm -qa 'rhui-azure-rhel*' 'rhui-microsoft-azure-rhel*' 'rhui-client-config-azure*' 2>/dev/null | sort -u || true)

  if ((${#packages[@]} == 0)); then
    info "No Azure RHUI packages found"
    return 0
  fi

  info "Removing Azure RHUI packages: ${packages[*]}"
  run "$PKG_MGR" --disablerepo='*' -y remove "${packages[@]}"
}

remove_rhui_releasever() {
  if [[ -f /etc/yum/vars/releasever ]]; then
    info "Removing RHUI releasever pin at /etc/yum/vars/releasever"
    run rm -f /etc/yum/vars/releasever
  fi

  if [[ -f /etc/dnf/vars/releasever ]]; then
    info "Removing RHUI releasever pin at /etc/dnf/vars/releasever"
    run rm -f /etc/dnf/vars/releasever
  fi
}

remove_rhui_configuration() {
  if [[ "$SKIP_RHUI_REMOVAL" == "true" ]]; then
    warn "Skipping RHUI removal because SKIP_RHUI_REMOVAL=true"
    return 0
  fi

  if ! rhui_packages_present && [[ ! -f /etc/yum.repos.d/rh-cloud.repo ]]; then
    info "RHUI does not appear to be configured; continuing"
    return 0
  fi

  disable_rhui_repos
  remove_rhui_packages
  remove_rhui_releasever
}

clean_rhsm_state() {
  if [[ "$CLEAN_RHSM" != "true" ]]; then
    info "Skipping RHSM cleanup because CLEAN_RHSM=false"
    return 0
  fi

  if subscription-manager identity >/dev/null 2>&1; then
    info "Unregistering existing RHSM identity"
    run subscription-manager unregister || true
  fi

  info "Cleaning subscription-manager local state"
  run subscription-manager clean || true
}

register_system() {
  if subscription-manager status >/dev/null 2>&1; then
    info "System is already registered with RHSM"
    return 0
  fi

  case "$REGISTRATION_METHOD" in
    activation_key)
      info "Registering with activation key (org ${RHSM_ORG_ID})"
      run subscription-manager register \
        --org "$RHSM_ORG_ID" \
        --activationkey "$RHSM_ACTIVATION_KEY" \
        --force
      ;;
    username_password)
      info "Registering with username ${RHSM_USERNAME}"
      run subscription-manager register \
        --username "$RHSM_USERNAME" \
        --password "$RHSM_PASSWORD" \
        --auto-attach \
        --force
      ;;
    rhc)
      info "Registering with rhc connect"
      if [[ -n "$RHSM_ORG_ID" && -n "$RHSM_ACTIVATION_KEY" ]]; then
        run rhc connect \
          --organization-id "$RHSM_ORG_ID" \
          --activation-key "$RHSM_ACTIVATION_KEY"
      else
        run rhc connect \
          --username "$RHSM_USERNAME" \
          --password "$RHSM_PASSWORD"
      fi
      return 0
      ;;
  esac
}

attach_subscription() {
  if [[ "$REGISTRATION_METHOD" == "rhc" ]]; then
    info "Skipping attach step; rhc connect handles entitlement attachment"
    return 0
  fi

  if [[ -n "$SUBSCRIPTION_POOL" ]]; then
    info "Attaching subscription pool ${SUBSCRIPTION_POOL}"
    run subscription-manager attach --pool="$SUBSCRIPTION_POOL"
  else
    info "Attaching subscriptions automatically"
    run subscription-manager attach --auto
  fi
}

set_release_lock() {
  if [[ -z "$RELEASE_LOCK" ]]; then
    return 0
  fi

  info "Setting subscription-manager release lock to ${RELEASE_LOCK}"
  run subscription-manager release --set="$RELEASE_LOCK"
}

repo_ids_for_profile() {
  local profile="$1"
  local repos=()

  case "$profile" in
    auto)
      return 0
      ;;
    custom)
      if [[ -z "$CUSTOM_REPOS" ]]; then
        die "REPO_PROFILE=custom requires CUSTOM_REPOS"
      fi
      IFS=',' read -r -a repos <<<"$CUSTOM_REPOS"
      ;;
    base)
      if (( RHEL_MAJOR <= 7 )); then
        repos=(rhel-7-server-rpms rhel-7-server-extras-rpms rhel-7-server-optional-rpms)
      else
        repos=(
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-baseos-rpms"
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-appstream-rpms"
        )
      fi
      ;;
    eus)
      if (( RHEL_MAJOR <= 7 )); then
        repos=(rhel-7-server-rpms rhel-7-server-extras-rpms rhel-7-server-optional-rpms)
      elif (( RHEL_MAJOR == 8 )); then
        repos=(
          "rhel-8-for-${RHEL_ARCH}-baseos-eus-rpms"
          "rhel-8-for-${RHEL_ARCH}-appstream-eus-rpms"
        )
      else
        repos=(
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-baseos-e4s-rpms"
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-appstream-e4s-rpms"
        )
      fi
      ;;
    sap-apps)
      if (( RHEL_MAJOR <= 7 )); then
        repos=(rhel-7-for-${RHEL_ARCH}-sap-netweaver-rpms rhel-7-server-rpms rhel-7-server-extras-rpms)
      else
        repos=(
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-baseos-rpms"
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-appstream-rpms"
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-sap-netweaver-rpms"
        )
      fi
      ;;
    sap-ha)
      if (( RHEL_MAJOR <= 7 )); then
        repos=(rhel-7-server-rpms rhel-7-server-extras-rpms rhel-7-ha-for-${RHEL_ARCH}-rpms)
      else
        repos=(
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-baseos-rpms"
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-appstream-rpms"
          "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-highavailability-rpms"
        )
      fi
      ;;
    sap-solutions)
      repos=(
        "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-baseos-e4s-rpms"
        "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-appstream-e4s-rpms"
        "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-highavailability-e4s-rpms"
        "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-sap-solutions-e4s-rpms"
        "rhel-${RHEL_MAJOR}-for-${RHEL_ARCH}-sap-netweaver-e4s-rpms"
      )
      ;;
    *)
      die "Unsupported REPO_PROFILE: ${profile}"
      ;;
  esac

  printf '%s\n' "${repos[@]}"
}

enable_repositories() {
  if [[ "$REPO_PROFILE" == "auto" ]]; then
    info "Leaving repository enablement to subscription defaults (REPO_PROFILE=auto)"
    run subscription-manager refresh
    return 0
  fi

  mapfile -t repos < <(repo_ids_for_profile "$REPO_PROFILE")
  local cmd=(subscription-manager repos)

  if [[ "$DISABLE_OTHER_REPOS" == "true" ]]; then
    cmd+=(--disable='*')
  fi

  for repo in "${repos[@]}"; do
    repo="${repo// /}"
    [[ -n "$repo" ]] || continue
    cmd+=(--enable="$repo")
  done

  info "Enabling RHCDN repositories for profile '${REPO_PROFILE}': ${repos[*]}"
  run "${cmd[@]}"
  run subscription-manager refresh
}

enable_insights() {
  if [[ "$ENABLE_INSIGHTS" != "true" ]]; then
    return 0
  fi

  if ! command -v insights-client >/dev/null 2>&1; then
    info "Installing insights-client"
    run "$PKG_MGR" -y install insights-client
  fi

  info "Registering with Red Hat Insights"
  run insights-client --register
}

clean_package_cache() {
  if [[ "$CLEAN_PACKAGE_CACHE" != "true" ]]; then
    return 0
  fi

  info "Cleaning local package manager metadata"
  run "$PKG_MGR" clean all
}

verify_migration() {
  info "RHSM status:"
  if [[ "$DRY_RUN" == "true" ]]; then
    info "(dry-run) subscription-manager status"
  else
    subscription-manager status || true
  fi

  info "Enabled RHSM repositories:"
  if [[ "$DRY_RUN" == "true" ]]; then
    info "(dry-run) subscription-manager repos --list-enabled"
  else
    subscription-manager repos --list-enabled || true
  fi

  if [[ "$RUN_DNF_CHECK" == "true" ]]; then
    info "Checking repository metadata"
    run "$PKG_MGR" repolist enabled
    run "$PKG_MGR" makecache
  fi

  if rhui_packages_present; then
    warn "RHUI packages are still installed after migration"
  fi

  if [[ -f /etc/yum.repos.d/rh-cloud.repo ]]; then
    warn "RHUI repo file /etc/yum.repos.d/rh-cloud.repo is still present"
  fi
}

print_summary() {
  cat <<EOF

Migration complete.

Next steps:
  1. Confirm the Azure VM license type is RHEL_BYOS (outside this script):
       az vm show -g <resource-group> -n <vm-name> --query "storageProfile.osDisk"
       az vm get-instance-view -g <resource-group> -n <vm-name> --query "instanceView.extendedLicenseType"
  2. Apply updates:
       ${PKG_MGR} -y update
  3. Validate subscription compliance in Red Hat Subscription Management / Subscription Central

Log file: ${LOG_FILE}

EOF
}

main() {
  load_env
  require_root
  detect_platform
  confirm_execution
  check_prerequisites

  info "Starting RHUI to RHCDN migration"
  remove_rhui_configuration
  clean_rhsm_state
  register_system
  attach_subscription
  set_release_lock
  enable_repositories
  enable_insights
  clean_package_cache
  verify_migration
  print_summary
}

main "$@"
