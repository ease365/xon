FROM node:22.22.3-bookworm-slim AS build
WORKDIR /app
COPY package.json package-lock.json ./
COPY server/package.json server/package.json
COPY relay/package.json relay/package.json
RUN npm ci --ignore-scripts --workspace @xon/relay --include-workspace-root=false --no-audit --no-fund
COPY relay relay
RUN npm run build --workspace @xon/relay

FROM node:22.22.3-bookworm-slim
WORKDIR /app
COPY --from=build /app/node_modules/ws node_modules/ws
COPY --from=build /app/relay/dist/src relay/dist/src
COPY relay/package.json relay/package.json
USER node
EXPOSE 8787
CMD ["node", "relay/dist/src/main.js"]
