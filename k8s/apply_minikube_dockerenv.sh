#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ROOT="${APP_ROOT:-$SCRIPT_DIR}"
K8S_DIR="${K8S_DIR:-$APP_ROOT/k8s}"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

fail() {
  log "ERROR: $*"
  exit 1
}

configure_docker_env() {
  if command -v minikube >/dev/null 2>&1 && minikube status >/dev/null 2>&1; then
    log "Targeting Minikube Docker daemon..."
    eval "$(minikube -p "$(minikube profile)" docker-env)"
  else
    log "Minikube not active or not used; using current DOCKER_HOST/daemon context."
  fi
}

find_context() {
  local name="$1"
  for candidate in \
    "$APP_ROOT/$name" \
    "$APP_ROOT/services/$name" \
    "$APP_ROOT/../$name"
  do
    if [[ -d "$candidate" && -f "$candidate/Dockerfile" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

build_and_verify_images() {
  log "Building application images into target Docker daemon..."

  local backend_ctx transactions_ctx portfolio_ctx
  backend_ctx="$(find_context "backend" || true)"
  transactions_ctx="$(find_context "transactions" || true)"
  portfolio_ctx="$(find_context "studentportfolio" || true)"

  [[ -n "$backend_ctx" ]] || fail "Could not find Dockerfile context for 'backend'."
  [[ -n "$transactions_ctx" ]] || fail "Could not find Dockerfile context for 'transactions'."
  [[ -n "$portfolio_ctx" ]] || fail "Could not find Dockerfile context for 'studentportfolio'."

  docker build -t backend:latest "$backend_ctx"
  docker build -t transactions:latest "$transactions_ctx"
  docker build -t studentportfolio:latest "$portfolio_ctx"

  log "Pulling nginx:alpine if needed..."
  docker pull nginx:alpine >/dev/null

  log "Verifying images inside node Docker daemon..."
  docker image inspect backend:latest transactions:latest studentportfolio:latest nginx:alpine >/dev/null
  docker images | grep -E "REPOSITORY|backend|transactions|studentportfolio|nginx"
}

apply_manifests() {
  [[ -d "$K8S_DIR" ]] || fail "Kubernetes manifest directory '$K8S_DIR' not found."
  log "Applying Kubernetes manifests from '$K8S_DIR'..."
  kubectl apply -f "$K8S_DIR/"
}

restart_and_wait() {
  log "Restarting Deployments to pick up latest local images..."
  kubectl rollout restart deployment/backend deployment/transactions deployment/studentportfolio deployment/nginx

  log "Waiting for StatefulSet and Deployments to roll out..."
  kubectl rollout status statefulset/mongo --timeout=180s
  kubectl rollout status deployment/backend --timeout=180s
  kubectl rollout status deployment/transactions --timeout=180s
  kubectl rollout status deployment/studentportfolio --timeout=180s
  kubectl rollout status deployment/nginx --timeout=180s

  log "Current pods:"
  kubectl get pods -o wide
}

main() {
  configure_docker_env
  build_and_verify_images
  apply_manifests
  restart_and_wait
  log "Deployment completed. Run 'minikube service nginx' to expose/open the service."
}

main "$@"