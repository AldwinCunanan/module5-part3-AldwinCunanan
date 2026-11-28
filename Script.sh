#!/usr/bin/env bash
set -Eeuo pipefail

# ---------------------------------------------------------------------------
# Configuration & Defaults
# ---------------------------------------------------------------------------
DEPLOY_DIR="${1:-$PWD}"
NGINX_SERVICE="nginx"
NGINX_IMAGE="nginx:alpine"
INSPECT_LOG_FILE="nginx-logs"

CHECK_PORTS=(80 4000)
HEALTH_URLS=(
  "http://localhost"
)

COMPOSE_FILE=""
NGINX_CONTAINER_ID=""

# ---------------------------------------------------------------------------
# Logging & Error Handling
# ---------------------------------------------------------------------------
log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

fail() {
  log "ERROR: $*"
  exit 1
}

trap 'log "ERROR: Unexpected failure on line $LINENO."; exit 1' ERR

# ---------------------------------------------------------------------------
# 1. Prerequisite Validation & Auto-Install of jq
# ---------------------------------------------------------------------------
validate_prerequisites() {
  log "Validating prerequisites..."

  local cmd
  for cmd in docker curl ss; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      fail "Required command '$cmd' is not installed or in PATH."
    fi
  done

  if ! docker info >/dev/null 2>&1; then
    fail "Docker daemon is not running or not accessible."
  fi

  if ! docker compose version >/dev/null 2>&1; then
    fail "Docker Compose v2 is not available."
  fi

  if ! command -v jq >/dev/null 2>&1; then
    log "'jq' is not installed. Installing jq..."
    if command -v apt-get >/dev/null 2>&1; then
      sudo apt-get update -y && sudo apt-get install -y jq
    else
      fail "'jq' is required and 'apt-get' is unavailable for automatic installation."
    fi
  else
    log "'jq' is already installed."
  fi

  log "All prerequisites validated successfully."
}

# ---------------------------------------------------------------------------
# 2. Workspace & Compose Validation
# ---------------------------------------------------------------------------
prepare_workspace() {
  log "Preparing deployment directory: $DEPLOY_DIR"

  [[ -d "$DEPLOY_DIR" ]] || fail "Directory '$DEPLOY_DIR' does not exist."
  cd "$DEPLOY_DIR"

  if [[ -f "docker-compose.yaml" ]]; then
    COMPOSE_FILE="docker-compose.yaml"
  elif [[ -f "docker-compose.yml" ]]; then
    COMPOSE_FILE="docker-compose.yml"
  else
    fail "No docker-compose.yaml or docker-compose.yml found in '$DEPLOY_DIR'."
  fi

  log "Found Compose file: $COMPOSE_FILE"
  log "Validating Docker Compose configuration..."
  docker compose -f "$COMPOSE_FILE" config -q
  log "Compose configuration is valid."
}

# ---------------------------------------------------------------------------
# 3. Port Availability Check (Idempotent for Already-Running Project Stack)
# ---------------------------------------------------------------------------
check_ports() {
  log "Checking required ports..."
  local compose_file="${COMPOSE_FILE:-docker-compose.yml}"
  local listening_sockets
  listening_sockets="$(ss -H -ltn)"

  local running_services
  running_services="$(docker compose -f "$compose_file" ps --status running --services 2>/dev/null || true)"

  local port
  for port in "${CHECK_PORTS[@]}"; do
    if printf '%s\n' "$listening_sockets" | awk -v port="$port" '
      {
        address = $4
        if (address ~ (":" port "$")) found=1
      }
      END { exit !found }
    '; then
      if [[ "$port" == "80" ]] && printf '%s\n' "$running_services" | grep -qx "nginx"; then
        log "Port $port is already used by this Compose project (nginx running)."
      elif [[ "$port" == "4000" ]] && printf '%s\n' "$running_services" | grep -qx "transactions"; then
        log "Port $port is already used by this Compose project (transactions running)."
      else
        fail "Port $port is already in use by another process."
      fi
    fi
  done
}

# ---------------------------------------------------------------------------
# 4. Build & Deploy
# ---------------------------------------------------------------------------
deploy_stack() {
  log "Building and starting Docker services..."

  docker compose -f "$COMPOSE_FILE" up \
    -d \
    --build \
    --remove-orphans

  log "Docker Compose deployment completed."
}

# ---------------------------------------------------------------------------
# 5. HTTP Health Checks & Page Render Validation
# ---------------------------------------------------------------------------
verify_health() {
  log "Running HTTP health checks..."

  local url
  local attempt
  local code
  local healthy

  for url in "${HEALTH_URLS[@]}"; do
    healthy=false

    for ((attempt=1; attempt<=20; attempt++)); do
      code="$(
        curl \
          --connect-timeout 3 \
          --max-time 5 \
          -s \
          -o /dev/null \
          -w '%{http_code}' \
          "$url" || true
      )"

      if [[ "$code" =~ ^(200|301|302)$ ]]; then
        log "Health check passed: $url (HTTP $code)"
        healthy=true
        break
      fi

      log "Waiting for $url (attempt $attempt/20)..."
      sleep 2
    done

    if [[ "$healthy" != "true" ]]; then
      fail "Health check failed for $url."
    fi
  done

  log "Validating rendered page branding at http://localhost/api/login..."
  if curl -fsS "http://localhost/api/login" | grep -q "Pixel River Financial Bank Application"; then
    log "Page render verified: 'Pixel River Financial Bank Application' found."
  else
    fail "Expected branding title not found in rendered login page."
  fi
}

# ---------------------------------------------------------------------------
# 6. Container Listing & Nginx Container Identification
# ---------------------------------------------------------------------------
verify_deployment() {
  log "Listing Docker images..."
  docker images

  log "Listing running containers..."
  docker ps

  log "Identifying Nginx container..."
  NGINX_CONTAINER_ID="$(
    docker compose -f "$COMPOSE_FILE" ps -q "$NGINX_SERVICE"
  )"

  [[ -n "$NGINX_CONTAINER_ID" ]] ||
    fail "Could not find Nginx container. Check service name '$NGINX_SERVICE'."

  local container_status
  container_status="$(
    docker inspect -f '{{.State.Status}}' "$NGINX_CONTAINER_ID"
  )"

  [[ "$container_status" == "running" ]] ||
    fail "Nginx container is not running. Status: $container_status"

  export NGINX_CONTAINER_ID

  log "Nginx Container ID: $NGINX_CONTAINER_ID"
  log "Nginx container status: $container_status"
}

# ---------------------------------------------------------------------------
# 7. Inspect nginx:alpine Image & Extract Required Fields with jq
# ---------------------------------------------------------------------------
inspect_nginx_image() {
  log "Inspecting image '$NGINX_IMAGE' and saving output to '$INSPECT_LOG_FILE'..."

  docker inspect "$NGINX_IMAGE" > "$INSPECT_LOG_FILE"

  log "Extracting required keys from '$INSPECT_LOG_FILE' using jq..."

  echo ""
  echo "========== NGINX IMAGE INFORMATION =========="

  echo "=== RepoTags ==="
  jq '.[0].RepoTags' "$INSPECT_LOG_FILE"

  echo "=== Created ==="
  jq '.[0].Created' "$INSPECT_LOG_FILE"

  echo "=== Os ==="
  jq '.[0].Os' "$INSPECT_LOG_FILE"

  echo "=== Config ==="
  jq '.[0].Config' "$INSPECT_LOG_FILE"

  echo "=== ExposedPorts ==="
  jq '.[0].Config.ExposedPorts' "$INSPECT_LOG_FILE"

  echo "=============================================="
}

# ---------------------------------------------------------------------------
# Main Execution Flow
# ---------------------------------------------------------------------------
main() {
  log "Starting deployment..."

  validate_prerequisites
  prepare_workspace
  check_ports
  deploy_stack
  verify_health
  verify_deployment
  inspect_nginx_image

  log "Deployment and verification completed successfully!"
}

main "$@"