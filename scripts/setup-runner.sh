#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# QuickBite — Script kiểm tra điều kiện DooD & khởi chạy/khởi động lại Runner
# ==============================================================================

SOCKET_PATH="/var/run/docker.sock"

echo "[1/4] Kiểm tra Docker Daemon và Unix socket trên máy host..."
if [[ ! -S "${SOCKET_PATH}" ]]; then
  echo "ERROR: Không tìm thấy Docker socket tại ${SOCKET_PATH}." >&2
  echo "Hãy kiểm tra trạng thái dịch vụ Docker: sudo systemctl status docker" >&2
  exit 1
fi

docker info > /dev/null 2>&1 || {
  echo "ERROR: Không thể kết nối tới Docker Daemon trên host." >&2
  exit 1
}

DOCKER_SOCK_GID=$(stat -c '%g' "${SOCKET_PATH}" 2>/dev/null || stat -f '%g' "${SOCKET_PATH}")
echo "  -> Docker socket OK: ${SOCKET_PATH} (GID=${DOCKER_SOCK_GID})"

echo "[2/4] Kiểm tra tệp cấu hình .env..."
if [[ ! -f ".env" ]]; then
  echo "ERROR: Chưa có file .env. Hãy tạo từ mẫu:" >&2
  echo "  cp .env.example .env && nano .env" >&2
  exit 1
fi

# shellcheck disable=SC1091
source .env

if [[ -z "${ACCESS_TOKEN:-}" && -z "${RUNNER_TOKEN:-}" ]]; then
  echo "ERROR: Cần cung cấp ACCESS_TOKEN hoặc RUNNER_TOKEN trong file .env." >&2
  exit 1
fi

WORKDIR="${RUNNER_WORKDIR:-/tmp/github-runner}"
mkdir -p "${WORKDIR}"
echo "  -> Đã chuẩn bị RUNNER_WORKDIR đồng bộ host/container: ${WORKDIR}"

echo "[3/4] Khởi động lại Self-hosted Runner bằng Docker Compose (DooD)..."
docker compose down --remove-orphans || true
docker compose up -d

echo "[4/4] Kiểm chứng kết nối Docker Daemon từ BÊN TRONG container Runner..."
sleep 5
docker exec quickbite-github-runner docker version --format 'Client={{.Client.Version}} | Server={{.Server.Version}}'
docker exec quickbite-github-runner docker info --format 'HostOS={{.OperatingSystem}} | Containers={{.Containers}} | Images={{.Images}}'

echo ""
echo "THÀNH CÔNG! Runner đã khởi chạy và kết nối thông suốt với Docker Daemon của máy host."
echo "Theo dõi log đăng ký GitHub bằng lệnh: docker compose logs -f github-runner"
