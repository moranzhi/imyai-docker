#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

NAMESPACE=""
TAG="v1.0.0"
REGISTRY="ccr.ccs.tencentyun.com"
IMAGE_NAME="imyai-sandbox"
OVERSEAS=false
SKIP_VERIFY=false
SKIP_PUSH=false

usage() {
  cat <<'EOF'
Usage: build-and-push.sh [OPTIONS]

Options:
  -n, --namespace <ns>     TCR namespace (required unless --skip-push is set)
  -t, --tag <tag>          Image tag (default: v1.0.0)
  -r, --registry <reg>     Container registry (default: ccr.ccs.tencentyun.com)
  -i, --image <name>       Image repository name (default: imyai-sandbox)
      --overseas           Use official upstream APT/PyPI/NodeJS sources instead of Tencent Cloud mirrors
      --skip-verify        Skip offline smoke test and envd /health check
      --skip-push          Build (and verify) locally without pushing to registry
  -h, --help               Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace)
      NAMESPACE="${2:-}"
      shift 2
      ;;
    -t|--tag)
      TAG="${2:-}"
      shift 2
      ;;
    -r|--registry)
      REGISTRY="${2:-}"
      shift 2
      ;;
    -i|--image)
      IMAGE_NAME="${2:-}"
      shift 2
      ;;
    --overseas)
      OVERSEAS=true
      shift
      ;;
    --skip-verify)
      SKIP_VERIFY=true
      shift
      ;;
    --skip-push)
      SKIP_PUSH=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$SKIP_PUSH" == "false" && -z "$NAMESPACE" ]]; then
  echo "Error: --namespace is required unless --skip-push is specified." >&2
  usage >&2
  exit 1
fi

if [[ -n "$NAMESPACE" ]]; then
  FULL_IMAGE="${REGISTRY}/${NAMESPACE}/${IMAGE_NAME}:${TAG}"
else
  FULL_IMAGE="${IMAGE_NAME}:${TAG}"
fi

BUILD_ARGS=()
if [[ "$OVERSEAS" == "true" ]]; then
  BUILD_ARGS+=(
    --build-arg "APT_MIRROR="
    --build-arg "PIP_INDEX_URL="
    --build-arg "NODE_DIST_MIRROR=https://nodejs.org/dist"
  )
fi

echo "==> Building image (${FULL_IMAGE}) for linux/amd64..."
DOCKER_BUILDKIT=1 docker build \
  --platform linux/amd64 \
  "${BUILD_ARGS[@]}" \
  -t "${FULL_IMAGE}" \
  "${ROOT_DIR}"

if [[ "$SKIP_VERIFY" == "false" ]]; then
  echo "==> Running offline smoke test (--network=none)..."
  docker run --rm --network=none --entrypoint python3 "${FULL_IMAGE}" /usr/local/bin/verify-sandbox.py

  echo "==> Verifying envd /health on port 49983..."
  CONTAINER_ID=""
  cleanup() {
    if [[ -n "${CONTAINER_ID}" ]]; then
      docker rm -f "${CONTAINER_ID}" >/dev/null 2>&1 || true
    fi
  }
  trap cleanup EXIT

  CONTAINER_ID="$(docker run -d -p 127.0.0.1::49983 "${FULL_IMAGE}")"
  PORT_MAPPING="$(docker port "${CONTAINER_ID}" 49983/tcp | head -n 1)"
  HOST_PORT="${PORT_MAPPING##*:}"
  if [[ -z "${HOST_PORT}" ]]; then
    echo "Failed to resolve mapped host port for 49983/tcp." >&2
    docker logs "${CONTAINER_ID}" >&2 || true
    exit 1
  fi

  HEALTH_OK=false
  for _ in $(seq 1 15); do
    if curl -fsS "http://127.0.0.1:${HOST_PORT}/health" >/dev/null 2>&1; then
      HEALTH_OK=true
      break
    fi
    sleep 1
  done

  if [[ "${HEALTH_OK}" != "true" ]]; then
    echo "envd health check failed at http://127.0.0.1:${HOST_PORT}/health" >&2
    docker logs "${CONTAINER_ID}" >&2 || true
    exit 1
  fi
  echo "[PASS] envd /health responded OK on 127.0.0.1:${HOST_PORT}."

  docker rm -f "${CONTAINER_ID}" >/dev/null 2>&1 || true
  CONTAINER_ID=""
  trap - EXIT
fi

if [[ "$SKIP_PUSH" == "false" ]]; then
  echo "==> Pushing ${FULL_IMAGE}..."
  if ! docker push "${FULL_IMAGE}"; then
    echo "Push failed. Ensure you have logged in first: docker login ${REGISTRY} --username=<UIN or TCR user>" >&2
    exit 1
  fi
  echo "==> Done! Pushed ${FULL_IMAGE}"
else
  echo "==> Build complete (--skip-push): ${FULL_IMAGE}"
fi
