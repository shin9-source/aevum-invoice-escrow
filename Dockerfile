# Invoice Escrow — web app (Next.js). Build + run.
#   docker build -t invoice-escrow .
#   docker run -p 3000:3000 --env-file web/.env.local invoice-escrow
# NOTE: not build-tested on the build VM (Docker was not installed there).
#       Rebuild + smoke-test before submitting the image to DoraHacks.

FROM node:24-alpine AS deps
RUN corepack enable && corepack prepare pnpm@12.26.0 --activate
WORKDIR /app
COPY pnpm-workspace.yaml pnpm-lock.yaml package.json ./
COPY packages ./packages
COPY web ./web
RUN pnpm install --frozen-lockfile

FROM node:24-alpine AS build
RUN corepack enable && corepack prepare pnpm@12.26.0 --activate
WORKDIR /app
COPY --from=deps /app ./
# NEXT_PUBLIC_* vars are inlined at build time: pass them as build args.
ARG NEXT_PUBLIC_NETWORKS=aevum
ARG NEXT_PUBLIC_ESCROW_AEVUM
ARG NEXT_PUBLIC_DEPLOY_BLOCK_AEVUM
ARG NEXT_PUBLIC_REPO_URL
ENV NEXT_PUBLIC_NETWORKS=$NEXT_PUBLIC_NETWORKS \
    NEXT_PUBLIC_ESCROW_AEVUM=$NEXT_PUBLIC_ESCROW_AEVUM \
    NEXT_PUBLIC_DEPLOY_BLOCK_AEVUM=$NEXT_PUBLIC_DEPLOY_BLOCK_AEVUM \
    NEXT_PUBLIC_REPO_URL=$NEXT_PUBLIC_REPO_URL
RUN pnpm --filter web build

FROM node:24-alpine AS run
WORKDIR /app
ENV NODE_ENV=production
COPY --from=build /app ./
# Server-only vars (relayer key etc.) come from the runtime environment / --env-file.
EXPOSE 3000
CMD ["node", "web/node_modules/next/dist/bin/next", "start", "web", "-p", "3000"]
