FROM alpine:3.22

# 特权 updater：唯一被允许操作 docker 守护进程的组件（见
# docs/design/UPDATE_CHECK_AND_APPLY_DESIGN.md §6）。工具集刻意保持最小：
# 只需要跑 deploy.sh 所需的东西——bash、docker CLI 与 compose 插件、git、
# curl、rsync，以及跑 updater.py 的 python3（纯标准库，无 pip 依赖）。
# openssl 必须显式装：deploy.sh 用 `command -v openssl` 判断能否核对证书有效期，
# 缺它会对「还剩 30 天以上」的手动证书直接跳过检查、进入 certbot 续期，
# 续期失败则升级在主栈重建前中止（此时源码已切换），成功也会把管理员自己
# 放的证书换成 Let's Encrypt 的。基础镜像带不带它属于上游实现细节，不能赌。
RUN apk add --no-cache \
        bash \
        docker-cli \
        docker-cli-compose \
        git \
        curl \
        rsync \
        tar \
        openssl \
        python3

# 构建期就把这条隐式依赖钉死：缺任何一样都在镜像产出时失败，而不是等某次
# 夜间升级跑到证书检查那一步才发现（alpine 的 openssl 由 community 仓库提供，
# 上面 apk add 写错包名同样会在这里暴露）。
RUN for tool in bash git curl rsync tar openssl python3 docker; do \
        command -v "$tool" >/dev/null 2>&1 || { echo "missing tool in image: $tool"; exit 1; }; \
    done && docker compose version >/dev/null 2>&1

WORKDIR /app
COPY updater.py entrypoint.sh /app/
# 镜像内再确认一次可执行位：仓库里的权限位一旦丢了（Windows 上开发时很容易），
# ENTRYPOINT 会直接 Permission denied，而这里失败得越早越好。
RUN chmod 755 /app/entrypoint.sh /app/updater.py

# REPO_DIR 由 compose 注入为「仓库在宿主机上的绝对路径」，且同一份仓库挂在容器的
# 同一路径上——主栈 compose 里的 ./server/uploads 这类相对 bind mount 是由 dockerd
# 在宿主机解析的，只有路径一致才会指向正确目录。这里留个默认值只为方便本机试跑。
ENV HOME=/root \
    REPO_DIR=/repo \
    STATE_DIR=/state \
    UPDATER_PORT=8090

EXPOSE 8090

# 需要 root：docker.sock 属主是 root，且 deploy.sh 要 chown 挂载目录。
# 该容器的能力等价于宿主机 root，因此绝不发布任何宿主端口，只在内部网络可达，
# 并且必须在 .env.production 里配置足够长的 UPDATER_TOKEN（否则启动即退出）。
ENTRYPOINT ["/app/entrypoint.sh"]
CMD ["python3", "/app/updater.py"]
