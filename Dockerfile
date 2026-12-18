# Stage 1: Chuẩn bị & kiểm tra static assets
FROM alpine:3.21 AS builder
WORKDIR /build
COPY app/index.html ./index.html
RUN test -s ./index.html

# Stage 2: Runtime minimal, non-root (pin version rõ ràng, không dùng :latest)
FROM nginxinc/nginx-unprivileged:1.27-alpine

LABEL org.opencontainers.image.title="quickbite-demo" \
      org.opencontainers.image.description="Demo service kiểm chứng docker build qua Self-Hosted Runner (DooD)"

COPY --from=builder --chown=101:101 /build/index.html /usr/share/nginx/html/index.html

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/ > /dev/null || exit 1
