#!/usr/bin/env bash
# =============================================================
# bootstrap-minikube.sh  (odoo-gitops repo)
# One-command setup: minikube + ArgoCD + all 3 environments
# =============================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }
header()  { echo -e "\n${BOLD}${BLUE}══════════════════════════════════════════${NC}";
            echo -e "${BOLD}${BLUE}  $*${NC}";
            echo -e "${BOLD}${BLUE}══════════════════════════════════════════${NC}\n"; }

# ── Prerequisites ─────────────────────────────────────────────
header "Checking Prerequisites"
for cmd in minikube kubectl helm argocd curl openssl; do
  command -v "$cmd" &>/dev/null \
    && success "$cmd  $(command -v $cmd)" \
    || error "$cmd not found — please install it first"
done

# ── Config ────────────────────────────────────────────────────
GITOPS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MINIKUBE_PROFILE="${MINIKUBE_PROFILE:-odoo-demo}"
ARGOCD_NS="argocd"
ARGOCD_VERSION="v2.11.0"

# ── Step 1: Minikube ─────────────────────────────────────────
header "Step 1 — Minikube"
if minikube status -p "$MINIKUBE_PROFILE" 2>/dev/null | grep -q "Running"; then
  warn "Minikube '$MINIKUBE_PROFILE' already running — skipping"
else
  info "Starting minikube (4 CPU / 6 GB RAM)..."
  minikube start \
    --profile="$MINIKUBE_PROFILE" \
    --driver=docker \
    --cpus=4 \
    --memory=6g \
    --disk-size=20g \
    --kubernetes-version=stable
  success "Minikube started"
fi
kubectl config use-context "$MINIKUBE_PROFILE"

# ── Step 2: Ingress ───────────────────────────────────────────
header "Step 2 — NGINX Ingress"
minikube addons enable ingress -p "$MINIKUBE_PROFILE" 2>/dev/null || true
info "Waiting for ingress controller..."
kubectl wait --namespace ingress-nginx \
  --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller \
  --timeout=120s 2>/dev/null || warn "Ingress not ready yet — continuing"
success "Ingress ready"

# ── Step 3: ArgoCD ────────────────────────────────────────────
header "Step 3 — ArgoCD ${ARGOCD_VERSION}"
if kubectl get namespace "$ARGOCD_NS" &>/dev/null; then
  warn "ArgoCD namespace already exists — skipping install"
else
  kubectl create namespace "$ARGOCD_NS"
  kubectl apply -n "$ARGOCD_NS" \
    -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
fi
info "Waiting for ArgoCD server (up to 5 min)..."
kubectl wait --for=condition=available --timeout=300s deployment/argocd-server -n "$ARGOCD_NS"
success "ArgoCD ready"

# ── Step 4: Login ─────────────────────────────────────────────
header "Step 4 — ArgoCD Login"
ARGOCD_PASSWORD=$(kubectl -n "$ARGOCD_NS" get secret argocd-initial-admin-secret \
  -o jsonpath="{.data.password}" | base64 -d)

pkill -f "port-forward.*argocd-server" 2>/dev/null || true
kubectl port-forward svc/argocd-server -n "$ARGOCD_NS" 8080:443 &>/dev/null &
sleep 4

argocd login localhost:8080 --username admin --password "$ARGOCD_PASSWORD" --insecure
success "Logged in  (admin / ${ARGOCD_PASSWORD})"

# Save credentials
cat > "${GITOPS_ROOT}/.credentials" << CREDS
ARGOCD_SERVER=localhost:8080
ARGOCD_ADMIN_PASSWORD=${ARGOCD_PASSWORD}
CREDS

# ── Step 5: Namespaces ────────────────────────────────────────
header "Step 5 — Namespaces"
for ns in odoo-test odoo-staging odoo-production; do
  kubectl get namespace "$ns" &>/dev/null \
    && warn "Namespace $ns exists" \
    || { kubectl create namespace "$ns"; success "Created: $ns"; }
done

# ── Step 6: Secrets ───────────────────────────────────────────
header "Step 6 — Generating Secrets"
make_secret() {
  local ns=$1 env=$2
  local pg="$(openssl rand -base64 18 | tr -d '/+=')"
  local master="$(openssl rand -base64 18 | tr -d '/+=')"
  kubectl -n "$ns" delete secret odoo-hospital-secrets --ignore-not-found=true
  kubectl -n "$ns" create secret generic odoo-hospital-secrets \
    --from-literal=POSTGRES_USER=odoo \
    --from-literal=POSTGRES_DB=odoo \
    --from-literal=POSTGRES_PASSWORD="${pg}" \
    --from-literal=ODOO_MASTER_PASSWD="${master}"
  # Append to credentials file for reference
  cat >> "${GITOPS_ROOT}/.credentials" << CREDS

# ${env} (generated $(date +%Y-%m-%d))
${env^^}_POSTGRES_PASSWORD=${pg}
${env^^}_ODOO_MASTER_PASSWORD=${master}
CREDS
  success "Secret created → $ns"
}

make_secret "odoo-test"       "test"
make_secret "odoo-staging"    "staging"
make_secret "odoo-production" "production"

# ── Step 7: Register repos in ArgoCD ──────────────────────────
header "Step 7 — Register Git Repositories"

register_repo() {
  local url=$1 token=$2
  if [[ -n "$token" ]]; then
    argocd repo add "$url" --username git --password "$token" \
      --insecure-skip-server-verification 2>/dev/null \
      && success "Registered (private): $url" \
      || warn "Repo may already be registered: $url"
  else
    argocd repo add "$url" --insecure-skip-server-verification 2>/dev/null \
      && success "Registered (public): $url" \
      || warn "Repo may already be registered: $url"
  fi
}

info "Enter your GITOPS repo URL  (e.g. https://github.com/your-org/odoo-gitops.git):"
read -r GITOPS_URL
info "Enter your APP repo URL     (e.g. https://github.com/your-org/odoo-cicd-demo.git):"
read -r APP_URL
info "GitHub PAT for private repos (press ENTER to skip):"
read -rs GH_TOKEN; echo

register_repo "$GITOPS_URL" "$GH_TOKEN"
register_repo "$APP_URL"    "$GH_TOKEN"

# ── Step 8: Patch placeholders in YAML files ──────────────────
header "Step 8 — Patch Repo Placeholders"
GITOPS_PATH="${GITOPS_URL#*github.com/}"   # e.g. your-org/odoo-gitops.git
APP_PATH="${APP_URL#*github.com/}"         # e.g. your-org/odoo-cicd-demo.git

find "${GITOPS_ROOT}" -name "*.yaml" | xargs sed -i \
  "s|m-greeballah/odoo18-gitops|${GITOPS_PATH%.git}|g" 2>/dev/null || true
find "${GITOPS_ROOT}" -name "*.yaml" | xargs sed -i \
  "s|m-greeballah/odoo-18-hospital-demo|${APP_PATH%.git}|g" 2>/dev/null || true
find "${GITOPS_ROOT}" -name "*.yaml" | xargs sed -i \
  "s|https://github.com/m-greeballah/odoo18-gitops.git|${GITOPS_URL}|g" 2>/dev/null || true
find "${GITOPS_ROOT}" -name "*.yaml" | xargs sed -i \
  "s|https://github.com/m-greeballah/odoo-18-hospital-demo.git|${APP_URL}|g" 2>/dev/null || true
success "Placeholders replaced"

# ── Step 9: ArgoCD Project ────────────────────────────────────
header "Step 9 — ArgoCD Project"
kubectl apply -f "${GITOPS_ROOT}/projects/odoo-project.yaml"
success "Project 'odoo-hospital' applied"

# ── Step 10: Bootstrap App of Apps ────────────────────────────
header "Step 10 — App of Apps"
kubectl apply -f "${GITOPS_ROOT}/apps/app-of-apps.yaml"
success "App of Apps bootstrapped"

# ── Step 11: /etc/hosts ───────────────────────────────────────
header "Step 11 — /etc/hosts"
MINIKUBE_IP=$(minikube ip -p "$MINIKUBE_PROFILE")
info "Minikube IP: ${BOLD}${MINIKUBE_IP}${NC}"
for host in odoo-test.local odoo-staging.local odoo.local; do
  grep -q "$host" /etc/hosts \
    && warn "$host already in /etc/hosts" \
    || { echo "${MINIKUBE_IP}  ${host}" | sudo tee -a /etc/hosts > /dev/null
         success "Added: ${MINIKUBE_IP}  ${host}"; }
done

# ── Step 12: Generate ArgoCD token for CI ────────────────────
header "Step 12 — ArgoCD API Token"
ARGOCD_TOKEN=$(argocd account generate-token --account admin 2>/dev/null || echo "")
if [[ -n "$ARGOCD_TOKEN" ]]; then
  echo "ARGOCD_AUTH_TOKEN=${ARGOCD_TOKEN}" >> "${GITOPS_ROOT}/.credentials"
  success "Token generated"
fi

# ── Done ──────────────────────────────────────────────────────
header "🎉 Bootstrap Complete!"
cat << SUMMARY

${BOLD}ArgoCD:${NC}      https://localhost:8080
             admin / ${ARGOCD_PASSWORD}

${BOLD}Environments:${NC}
  Test         http://odoo-test.local
  Staging      http://odoo-staging.local
  Production   http://odoo.local

${BOLD}Repos:${NC}
  App repo     ${APP_URL}
  GitOps repo  ${GITOPS_URL}

${BOLD}Add to GitHub Secrets (odoo-cicd-demo repo):${NC}
  GITOPS_TOKEN        → GitHub PAT with repo scope on odoo-gitops
  ARGOCD_AUTH_TOKEN   → $([ -n "${ARGOCD_TOKEN:-}" ] && echo "${ARGOCD_TOKEN}" || echo "run: argocd account generate-token --account admin")
  ARGOCD_SERVER_URL   → http://localhost:8080

${BOLD}Credentials saved to:${NC}  .credentials  (gitignored)

SUMMARY
