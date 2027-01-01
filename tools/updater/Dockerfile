FROM alpine:3.22

# 特权 updater：唯一被允许操作 docker 守护进程的组件（见
# docs/design/UPDATE_CHECK_AND_APPLY_DESIGN.md §6）。工具集刻意保持最小：
# 只需要跑 deploy.sh 所需的东西——bash、docker CLI 与 compose 插件、git、
# curl、rsync，以及跑 updater.py 的 python3（纯标准库，无 pip 依赖）。
RUN apk add --no-cache \
        bash \
        docker-cli \
        docker-cli-compose \
        git \
        curl \
        rsync \
        tar \
        python3

WORKDIR /app
COPY updater.py /app/updater.py

ENV REPO_DIR=/repo \
    STATE_DIR=/state \
    UPDATER_PORT=8090

EXPOSE 8090

# 需要 root：docker.sock 属主是 root，且 deploy.sh 要 chown 挂载目录。
# 该容器的能力等价于宿主机 root，因此绝不发布任何宿主端口，只在内部网络可达，
# 并且必须在 .env.production 里配置足够长的 UPDATER_TOKEN（否则启动即退出）。
CMD ["python3", "/app/updater.py"]
