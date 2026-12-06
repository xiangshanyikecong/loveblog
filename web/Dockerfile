# 与 Dockerfile.prod 的构建阶段一致：vue-i18n 11.4 / @intlify 要求 node >= 22。
FROM node:22-alpine

WORKDIR /app

COPY package.json /app/package.json
RUN npm install

COPY . /app
COPY public/NOTICE public/THIRD_PARTY_LICENSES.md /app/

EXPOSE 5173

CMD ["npm", "run", "dev", "--", "--host", "0.0.0.0", "--port", "5173"]
