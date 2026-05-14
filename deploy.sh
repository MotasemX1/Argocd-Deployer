#!/usr/bin/env bash
set -euo pipefail

# ─────────────────────────────────────────────
# ArgoCD Deployer — kubectl only
# ─────────────────────────────────────────────

# ── Configurable defaults ────────────────────
ARGOCD_NAMESPACE="${ARGOCD_NAMESPACE:-argocd}"
DELETE_TIMEOUT="${DELETE_TIMEOUT:-120}"        # seconds to wait for app+resources deletion
# ─────────────────────────────────────────────

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }
header()  { echo -e "\n${BOLD}${CYAN}══════════════════════════════════════════${NC}"; \
            echo -e "${BOLD}${CYAN}  $*${NC}"; \
            echo -e "${BOLD}${CYAN}══════════════════════════════════════════${NC}\n"; }

require_cmd() { command -v "$1" &>/dev/null || error "'$1' is required but not installed."; }

# ── Dependency check ─────────────────────────
require_cmd kubectl
require_cmd envsubst  # part of gettext package

# ─────────────────────────────────────────────
# Shared: version prompt → envsubst → apply → watch
# ─────────────────────────────────────────────
deploy_version() {
    local app_yaml="$1"
    local selected_app="$2"

    header "Version Promotion"

    echo -e "  ${BOLD}Format:${NC}  enter version without 'v' prefix — e.g. ${YELLOW}1.67.0${NC}"
    echo -e "  ${BOLD}Effect:${NC}  sets targetRevision=${CYAN}1.67.0${NC}  and image tags=${CYAN}v1.67.0${NC}"
    echo ""
    read -rp "$(echo -e "  ${YELLOW}New version${NC}: ")" INPUT_VERSION

    [[ -z "$INPUT_VERSION" ]] && { warn "No version entered — aborted."; exit 0; }

    export TARGETED_VERSION="${INPUT_VERSION#v}"
    info "TARGETED_VERSION=${BOLD}${TARGETED_VERSION}${NC}"

    local rendered
    rendered=$(mktemp)
    envsubst < "$app_yaml" > "$rendered"

    echo ""
    info "Rendered manifest (diff from template):"
    diff --color=always "$app_yaml" "$rendered" || true

    echo ""
    read -rp "$(echo -e "${YELLOW}Apply and deploy? [y/N]: ${NC}")" FINAL_CONFIRM
    [[ "${FINAL_CONFIRM,,}" == "y" ]] || { warn "Aborted."; rm -f "$rendered"; exit 0; }

    info "Applying ${app_yaml} …"
    kubectl apply -f "$rendered"
    rm -f "$rendered"
    success "Application deployed."

    header "Post-deploy Status"
    info "Waiting for ArgoCD to pick up the application …"
    sleep 3

    local elapsed=0 sync health
    while [[ $elapsed -lt 300 ]]; do
        sync=$(kubectl get application "$selected_app" -n "$ARGOCD_NAMESPACE" \
            -o jsonpath='{.status.sync.status}' 2>/dev/null || echo "Pending")
        health=$(kubectl get application "$selected_app" -n "$ARGOCD_NAMESPACE" \
            -o jsonpath='{.status.health.status}' 2>/dev/null || echo "Pending")

        printf "\r  Sync: %-15s  Health: %-15s  (%ss)" "$sync" "$health" "$elapsed"

        if [[ "$sync" == "Synced" && "$health" == "Healthy" ]]; then
            echo ""
            success "Application is Synced and Healthy!"
            break
        fi

        sleep 5
        elapsed=$((elapsed + 5))
    done

    if [[ $elapsed -ge 300 ]]; then
        echo ""
        warn "Timed out waiting for Synced+Healthy. Current state — Sync: ${sync}  Health: ${health}"
    fi

    echo ""
    kubectl get application "$selected_app" -n "$ARGOCD_NAMESPACE" \
        -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision'
}

# ─────────────────────────────────────────────
# MODE SELECTION
# ─────────────────────────────────────────────
header "ArgoCD Deployer"

echo -e "  ${BOLD}1)${NC} Promote   — redeploy an existing cluster application with a new version"
echo -e "  ${BOLD}2)${NC} Restore   — re-apply a local manifest (app is down or missing)"
echo ""
read -rp "$(echo -e "${YELLOW}Select mode [1/2]: ${NC}")" MODE

# ─────────────────────────────────────────────
# MODE 2 — Restore from local manifest
# ─────────────────────────────────────────────
if [[ "$MODE" == "2" ]]; then
    header "Restore Application"

    mapfile -t YAML_FILES < <(find . -maxdepth 1 -name "*.yaml" | sort)
    [[ ${#YAML_FILES[@]} -eq 0 ]] && error "No .yaml files found in current directory."

    echo -e "  ${BOLD}#   File${NC}"
    echo    "  ─────────────────────────────"
    for i in "${!YAML_FILES[@]}"; do
        printf "  ${CYAN}%-3s${NC} %s\n" "$((i+1))" "${YAML_FILES[$i]#./}"
    done

    echo ""
    read -rp "$(echo -e "${YELLOW}Select file number: ${NC}")" SEL
    [[ "$SEL" =~ ^[0-9]+$ ]] || error "Invalid selection."
    [[ "$SEL" -ge 1 && "$SEL" -le ${#YAML_FILES[@]} ]] || error "Selection out of range."

    APP_YAML="${YAML_FILES[$((SEL-1))]}"
    SELECTED_APP="$(basename "$APP_YAML" .yaml)"
    info "Manifest: ${BOLD}${APP_YAML}${NC}  →  app: ${BOLD}${SELECTED_APP}${NC}"

    deploy_version "$APP_YAML" "$SELECTED_APP"
    exit 0
fi

# ─────────────────────────────────────────────
# MODE 1 — Promote (default)
# ─────────────────────────────────────────────

# ─────────────────────────────────────────────
# STEP 1 — List ArgoCD applications via kubectl
#           and let the user pick one to promote
# ─────────────────────────────────────────────
header "ArgoCD Applications"

mapfile -t APP_NAMES < <(
    kubectl get applications -n "$ARGOCD_NAMESPACE" \
        -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null
)

[[ ${#APP_NAMES[@]} -eq 0 ]] && error "No ArgoCD applications found in namespace '${ARGOCD_NAMESPACE}'."

echo -e "  ${BOLD}#   Name                           Namespace       Sync            Health${NC}"
echo    "  ──────────────────────────────────────────────────────────────────────────────"

declare -A APP_NAMESPACES
for i in "${!APP_NAMES[@]}"; do
    NAME="${APP_NAMES[$i]}"
    DEST_NS=$(kubectl get application "$NAME" -n "$ARGOCD_NAMESPACE" \
        -o jsonpath='{.spec.destination.namespace}' 2>/dev/null || echo "-")
    SYNC_STATUS=$(kubectl get application "$NAME" -n "$ARGOCD_NAMESPACE" \
        -o jsonpath='{.status.sync.status}' 2>/dev/null || echo "Unknown")
    HEALTH_STATUS=$(kubectl get application "$NAME" -n "$ARGOCD_NAMESPACE" \
        -o jsonpath='{.status.health.status}' 2>/dev/null || echo "Unknown")
    APP_NAMESPACES["$NAME"]="$DEST_NS"

    # colour-code sync/health
    case "$SYNC_STATUS" in
        Synced)    S_COL="${GREEN}";;
        OutOfSync) S_COL="${YELLOW}";;
        *)         S_COL="${RED}";;
    esac
    case "$HEALTH_STATUS" in
        Healthy)   H_COL="${GREEN}";;
        Progressing) H_COL="${YELLOW}";;
        *)         H_COL="${RED}";;
    esac

    printf "  ${CYAN}%-3s${NC} %-30s %-15s ${S_COL}%-15s${NC} ${H_COL}%-10s${NC}\n" \
        "$((i+1))" "$NAME" "$DEST_NS" "$SYNC_STATUS" "$HEALTH_STATUS"
done

echo ""
read -rp "$(echo -e "${YELLOW}Select application number to promote: ${NC}")" SEL

# Validate selection
[[ "$SEL" =~ ^[0-9]+$ ]] || error "Invalid selection: not a number."
[[ "$SEL" -ge 1 && "$SEL" -le ${#APP_NAMES[@]} ]] || error "Selection out of range."

SELECTED_APP="${APP_NAMES[$((SEL-1))]}"
info "Selected: ${BOLD}${SELECTED_APP}${NC}"

# Derive manifest filename from app name (overridable via APP_YAML env var)
APP_YAML="${APP_YAML:-${SELECTED_APP}.yaml}"

# ─────────────────────────────────────────────
# STEP 2 — Show full app status via kubectl
# ─────────────────────────────────────────────
header "Application Status: ${SELECTED_APP}"

printf "  %-18s %s\n"  "Name:"      "$(kubectl get application "$SELECTED_APP" -n "$ARGOCD_NAMESPACE" -o jsonpath='{.metadata.name}')"
printf "  %-18s %s\n"  "Project:"   "$(kubectl get application "$SELECTED_APP" -n "$ARGOCD_NAMESPACE" -o jsonpath='{.spec.project}')"
printf "  %-18s %s\n"  "Namespace:" "$(kubectl get application "$SELECTED_APP" -n "$ARGOCD_NAMESPACE" -o jsonpath='{.spec.destination.namespace}')"
printf "  %-18s %s\n"  "Chart:"     "$(kubectl get application "$SELECTED_APP" -n "$ARGOCD_NAMESPACE" -o jsonpath='{.spec.source.chart}')"
printf "  %-18s %s\n"  "Revision:"  "$(kubectl get application "$SELECTED_APP" -n "$ARGOCD_NAMESPACE" -o jsonpath='{.spec.source.targetRevision}')"
printf "  %-18s %s\n"  "Sync:"      "$(kubectl get application "$SELECTED_APP" -n "$ARGOCD_NAMESPACE" -o jsonpath='{.status.sync.status}')"
printf "  %-18s %s\n"  "Health:"    "$(kubectl get application "$SELECTED_APP" -n "$ARGOCD_NAMESPACE" -o jsonpath='{.status.health.status}')"

# ─────────────────────────────────────────────
# STEP 3 — Confirm deletion intent
# ─────────────────────────────────────────────
echo ""
echo -e "${RED}┌─────────────────────────────────────────────────────────┐${NC}"
echo -e "${RED}│  WARNING: This will DELETE the ArgoCD application and   │${NC}"
echo -e "${RED}│  ALL its managed Kubernetes resources via the finalizer. │${NC}"
echo -e "${RED}└─────────────────────────────────────────────────────────┘${NC}"
echo ""
read -rp "$(echo -e "${RED}Type the app name to confirm deletion [${SELECTED_APP}]: ${NC}")" CONFIRM_NAME

[[ "$CONFIRM_NAME" == "$SELECTED_APP" ]] || { warn "Name mismatch — aborted."; exit 0; }

# ─────────────────────────────────────────────
# STEP 4 — Patch app with resources-finalizer
#           so kubectl delete also removes all
#           managed resources
# ─────────────────────────────────────────────
info "Patching '${SELECTED_APP}' with resources-finalizer …"

kubectl patch application "$SELECTED_APP" \
    -n "$ARGOCD_NAMESPACE" \
    --type merge \
    -p '{"metadata":{"finalizers":["resources-finalizer.argocd.argoproj.io"]}}'

success "Finalizer applied."

# ─────────────────────────────────────────────
# STEP 5 — Delete the ArgoCD Application
#           (finalizer ensures child resources
#            are also deleted)
# ─────────────────────────────────────────────
info "Deleting ArgoCD application '${SELECTED_APP}' with cascading resources …"

kubectl delete application "$SELECTED_APP" \
    -n "$ARGOCD_NAMESPACE" \
    --timeout="${DELETE_TIMEOUT}s"

success "Application and all managed resources deleted."

# ─────────────────────────────────────────────
# STEP 6-10 — Version prompt, render, apply, watch
# ─────────────────────────────────────────────
[[ -f "$APP_YAML" ]] || error "Application manifest not found: ${APP_YAML}"

deploy_version "$APP_YAML" "$SELECTED_APP"
