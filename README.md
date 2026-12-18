# Bài 1: Sửa lỗi cấu hình chia sẻ Docker Socket (DooD) — QuickBite CI/CD

## 1. Phân tích lỗi (Root Cause Analysis)

Khi chạy lệnh `docker build` hoặc `docker info` trong GitHub Actions Self-hosted Runner chạy dưới dạng container, hệ thống báo lỗi:

```text
Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?
```

### Tại sao xảy ra lỗi này?
Docker vận hành theo kiến trúc **Client–Server**:
- **Docker CLI (`docker`)**: Công cụ dòng lệnh nằm **bên trong container Runner** (đóng vai trò Client).
- **Docker Daemon (`dockerd`)**: Tiến trình nền chịu trách nhiệm build image và quản lý container, đang chạy **trên máy chủ vật lý (Host Linux)** và lắng nghe yêu cầu qua tệp Unix domain socket tại `/var/run/docker.sock`.

Do cơ chế cô lập filesystem (mount namespace) của container, khi file `docker-compose.yml` **không ánh xạ (bind-mount)** `/var/run/docker.sock` từ máy host vào container Runner:
1. Bên trong container Runner **không tồn tại tệp `/var/run/docker.sock`** (và cũng không có `dockerd` nào đang chạy bên trong container).
2. Khi CI gọi `docker build`, Docker CLI tìm đến endpoint mặc định `unix:///var/run/docker.sock`, không thể kết nối nên trả về lỗi trên.

---

## 2. Bản chất mô hình Docker-outside-of-Docker (DooD)

Để container Runner có thể gọi lệnh Docker mà **không cần chạy lồng một Docker Daemon thứ hai** (`--privileged` / DinD), ta áp dụng mô hình **Docker-outside-of-Docker (DooD)**:

```mermaid
flowchart LR
    GH["GitHub Actions<br/>(CI Workflow)"] -->|Poll & nhận job| RC["Runner Container<br/>(Docker CLI)"]
    RC -->|"Bind mount<br/>/var/run/docker.sock"| SOCK[("Host Unix Socket<br/>/var/run/docker.sock")]
    SOCK --> DAEMON["Host Docker Daemon<br/>(dockerd)"]
    DAEMON -->|Build image & tạo sibling container| SIB["Sibling Container<br/>(quickbite-demo)"]
```

### So sánh nhanh DooD vs DinD
| Tiêu chí | DooD (Chia sẻ `docker.sock`) | DinD (`docker:dind` + `--privileged`) |
|---|---|---|
| **Cơ chế** | Container gọi trực tiếp `dockerd` của máy host qua Unix socket | Chạy thêm một `dockerd` riêng bên trong container |
| **Tốc độ build & Cache** | **Nhanh** — tái sử dụng chung layer cache của host | Chậm hơn — cache bị cô lập, dễ mất khi recreate |
| **Độ phức tạp** | Thấp — chỉ cần mount `/var/run/docker.sock` | Cao — cần cấu hình TLS, storage driver (`overlay2` lồng nhau) |
| **Container tạo ra** | **Sibling container** (chạy ngang hàng với Runner trên host) | Child container (nằm bên trong container DinD) |

---

## 3. Khắc phục trong `docker-compose.yml`

### Trước khi sửa (Gây lỗi)
```yaml
services:
  github-runner:
    image: myoung34/github-runner:ubuntu-noble
    environment:
      REPO_URL: ${REPO_URL}
      ACCESS_TOKEN: ${ACCESS_TOKEN}
    # THIẾU bind-mount /var/run/docker.sock -> không kết nối được dockerd trên host!
```

### Sau khi sửa (Xem chi tiết tại [`docker-compose.yml`](./docker-compose.yml))
```yaml
    volumes:
      # Chia sẻ Docker Unix Socket của máy host vào container Runner (DooD)
      - /var/run/docker.sock:/var/run/docker.sock
      # Đồng bộ 1:1 đường dẫn RUNNER_WORKDIR giữa host và container
      - ${RUNNER_WORKDIR:-/tmp/github-runner}:${RUNNER_WORKDIR:-/tmp/github-runner}
```

### Hai chi tiết kỹ thuật quan trọng cần lưu ý
1. **Đồng bộ `RUNNER_WORKDIR` 1:1 giữa Host và Container**: Trong mô hình DooD, khi job CI chạy lệnh `docker run -v $GITHUB_WORKSPACE:/app ...`, `dockerd` chạy trên **máy host** nên sẽ giải mã đường dẫn theo filesystem của host. Nếu đường dẫn `RUNNER_WORKDIR` trên host và trong container giống hệt nhau (ví dụ `/tmp/github-runner:/tmp/github-runner`), mọi bind-mount từ sibling container sẽ khớp chính xác.
2. **Quyền truy cập socket (`permission denied`)**:
   - Trên Linux host, `/var/run/docker.sock` thuộc nhóm `docker` (mode `0660`).
   - Image `myoung34/github-runner` khi cấu hình `RUN_AS_ROOT=false` sẽ tự động đọc GID của `/var/run/docker.sock` lúc khởi động để cấp quyền cho user non-root `runner`.
   - Nếu chạy trên RHEL/CentOS/Fedora bật SELinux và bị chặn, cần thêm `security_opt: ["label:disable"]`.
   - Nếu chạy lab trên **Docker Desktop (Windows/macOS)** mà gặp lỗi permission do socket thuộc GID `0`, đặt `RUN_AS_ROOT=true` trong `.env`.

### Lưu ý bảo mật (Production SRE Note)
> **Cảnh báo:** Chia sẻ `/var/run/docker.sock` đồng nghĩa tiến trình bên trong Runner có quyền tương đương **`root` trên máy host** (có thể tạo container mount `/` của host).
> - **Tuyệt đối không** gắn Self-hosted Runner dùng DooD vào **Public Repository** (rủi ro mã độc qua Pull Request từ fork).
> - Trên môi trường production: chỉ dùng cho **Private Repository nội bộ**, ưu tiên bật `EPHEMERAL=true`, chạy Runner trên VM cô lập riêng, hoặc cân nhắc các giải pháp rootless build như **Kaniko / BuildKit / Rootless Docker**.

---

## 4. Cấu trúc dự án

```text
.
├── .github/workflows/ci-docker-dood.yml  # Workflow CI kiểm chứng docker info & docker build
├── app/index.html                        # Ứng dụng mẫu QuickBite
├── scripts/setup-runner.sh               # Script tự kiểm tra socket & khởi chạy Runner trên Linux
├── Dockerfile                            # Multi-stage, non-root Dockerfile cho ứng dụng mẫu
├── docker-compose.yml                    # Cấu hình Self-hosted Runner đã sửa lỗi DooD
├── .env.example                          # Mẫu biến môi trường (không commit .env lên Git)
└── README.md                             # Tài liệu phân tích & hướng dẫn kiểm chứng
```

---

## 5. Hướng dẫn khởi chạy & Kiểm chứng nộp bài

### Bước 1: Tạo file `.env` từ mẫu
```bash
cp .env.example .env
```
Mở file `.env` và điền thông tin:
- `REPO_URL=https://github.com/LeDacHuy203/MD_05_Buoi8_Bai1`
- Điền **1 trong 2**:
  - `ACCESS_TOKEN`: GitHub Personal Access Token (Classic PAT có scope `repo`, hoặc Fine-grained PAT có quyền `Administration: Read and write`).
  - Hoặc `RUNNER_TOKEN`: Token đăng ký ngắn hạn lấy tại **Repository → Settings → Actions → Runners → New self-hosted runner**.

### Bước 2: Khởi chạy lại Runner
Trên Linux host:
```bash
chmod +x scripts/setup-runner.sh
./scripts/setup-runner.sh
```
Hoặc chạy trực tiếp bằng Docker Compose (Linux / Docker Desktop):
```bash
docker compose up -d
docker compose logs -f github-runner
```
Kiểm tra trong log thấy dòng `Listening for Jobs` và trên GitHub (**Settings → Actions → Runners**) hiển thị trạng thái **Idle (xanh lá)**.

### Bước 3: Kiểm chứng nhanh từ bên trong Container Runner
```bash
docker exec quickbite-github-runner docker info
```
Nếu trả về thông tin `Server Version`, `Operating System`, `Containers`, `Images` của máy host nghĩa là cấu hình DooD đã hoạt động.

### Bước 4: Chạy luồng CI & Chụp màn hình nộp Portal
1. Đẩy commit lên nhánh `main` hoặc vào tab **Actions → QuickBite CI — Verify Docker Socket (DooD) → Run workflow**.
2. Mở job **Kiểm chứng Docker Daemon & Build Image (DooD)** để kiểm tra các bước:
   - `docker version` & `docker info` chạy thành công (không còn lỗi `Cannot connect to the Docker daemon`).
   - `docker build` tạo thành công image `quickbite-demo`.
   - Smoke test chạy sibling container qua DooD thành công.
3. Chụp màn hình log GitHub Actions màu xanh (PASS) kèm file [`docker-compose.yml`](./docker-compose.yml) để nộp lên Portal.
