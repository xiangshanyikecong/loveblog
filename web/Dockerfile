# 与 Dockerfile.prod 的构建阶段一致：vue-i18n 11.4 / @intlify 要求 node >= 22，
# Node 20 已退出维护。标签取当前仍在发布的已修复版本（与 Dockerfile.prod 同一支）。
FROM node:22.23.5-alpine3.24

WORKDIR /app

COPY package.json package-lock.json /app/
RUN npm ci

COPY . /app
COPY public/NOTICE public/THIRD_PARTY_LICENSES.md /app/

EXPOSE 5173

CMD ["npm", "run", "dev", "--", "--host", "0.0.0.0", "--port", "5173"]
