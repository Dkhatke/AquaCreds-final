#!/usr/bin/env bash
# One-command local demo: data services, a local Anvil chain with the contracts deployed, the synthetic
# demo project seeded (credits issued on-chain), then the API, worker and web app on the host.
#
#   infra/scripts/demo.sh up | down | status | reset --yes        (or: make demo / demo-down / ...)
#
# Everything is synthetic and local. State lives in `.demo/` (git-ignored): pid files, logs, the Anvil chain
# state and the deployed contract addresses. Your `.env` is never modified: chain and demo settings are
# passed to the processes as environment variables, which take precedence over `.env`.
set -euo pipefail

cd "$(dirname "$0")/../.."
ROOT=$PWD
STATE=$ROOT/.demo
LOGS=$STATE/logs
PNPM="npx -y pnpm@12.14.0"
ANVIL=aquacreds-anvil
FOUNDRY=ghcr.io/foundry-rs/foundry:v1.7.0
RPC=http://localhost:8545
API=http://localhost:8000
WEB=http://localhost:3000
# Anvil's public development mnemonic. Never use it anywhere else; the chain here is local and disposable.
MNEMONIC="test test test test test test test test test test test junk"
DEMO_PASSWORD=${DEMO_PASSWORD:-demo-pass-2026}

say() { printf '\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

is_running() { [ -f "$STATE/$1.pid" ] && kill -0 "$(cat "$STATE/$1.pid")" 2>/dev/null; }

kill_tree() {
  local pid=$1 child
  for child in $(pgrep -P "$pid" 2>/dev/null || true); do kill_tree "$child"; done
  kill "$pid" 2>/dev/null || true
}

stop_bg() {
  if is_running "$1"; then
    kill_tree "$(cat "$STATE/$1.pid")"
    say "stopped $1"
  fi
  rm -f "$STATE/$1.pid"
}

start_bg() {
  local name=$1
  shift
  if is_running "$name"; then
    echo "    $name already running"
    return
  fi
  nohup "$@" >"$LOGS/$name.log" 2>&1 &
  echo $! >"$STATE/$name.pid"
}

wait_http() { # url, seconds, label
  local i
  for ((i = 0; i < $2; i += 2)); do
    if curl -fsS -o /dev/null "$1" 2>/dev/null; then return 0; fi
    sleep 2
  done
  die "$3 did not become ready at $1 (see $LOGS)"
}

port_busy() { lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1; }

ensure_docker() {
  docker info >/dev/null 2>&1 && return
  if command -v open >/dev/null 2>&1; then
    say "Docker is not running; starting Docker Desktop"
    open -a Docker || true
    local i
    for ((i = 0; i < 180; i += 3)); do
      docker info >/dev/null 2>&1 && return
      sleep 3
    done
  fi
  die "Docker is not running. Start Docker Desktop and run this again."
}

rpc() { # method, params-json
  curl -fsS -X POST -H 'content-type: application/json' \
    --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":$2}" "$RPC"
}

has_code() { rpc eth_getCode "[\"$1\",\"latest\"]" 2>/dev/null | grep -Eq '"result":"0x[0-9a-fA-F]+"'; }

demo_in_db() {
  [ "$(docker compose exec -T db psql -U aquacreds -d aquacreds -tAc \
    "select count(*) from organizations where name like '%(synthetic%'" 2>/dev/null | tr -d '[:space:]')" -gt 0 ] 2>/dev/null
}

start_anvil() {
  if docker ps -q -f "name=^${ANVIL}\$" | grep -q .; then
    echo "    $ANVIL already running"
  else
    docker rm -f "$ANVIL" >/dev/null 2>&1 || true
    mkdir -p "$STATE/anvil"
    # The image's entrypoint is `sh -c`, so the whole command is one string. --state keeps the chain
    # (contracts, issued credits) across restarts; `docker stop` lets Anvil write it on exit.
    docker run -d --name "$ANVIL" --user root -p 8545:8545 -v "$STATE/anvil":/state "$FOUNDRY" \
      "anvil --host 0.0.0.0 --chain-id 31337 --state /state/anvil.json --state-interval 10" >/dev/null
  fi
  local i
  for ((i = 0; i < 60; i += 2)); do
    rpc eth_chainId '[]' >/dev/null 2>&1 && return 0
    sleep 2
  done
  die "Anvil did not answer on $RPC"
}

deploy_contracts() {
  local registry=""
  [ -f "$STATE/chain.env" ] && registry=$(sed -n 's/^CHAIN_REGISTRY_ADDRESS=//p' "$STATE/chain.env")
  if [ -n "$registry" ] && has_code "$registry"; then
    echo "    contracts already deployed at $registry"
    return
  fi
  if [ -f "$STATE/seeded" ] || demo_in_db; then
    die "The database already holds a demo project, but this chain is new (its issued credits are not on it). Run 'make demo-reset ARGS=--yes' to start clean."
  fi
  say "deploying contracts to the local chain"
  local key rpc_url out
  key=$(docker run --rm --entrypoint cast "$FOUNDRY" wallet private-key --mnemonic "$MNEMONIC")
  rpc_url=$RPC
  command -v forge >/dev/null 2>&1 || rpc_url=http://host.docker.internal:8545 # forge.sh runs in Docker
  ./contracts/forge.sh soldeer install >/dev/null
  out=$(REGISTRAR_ADDRESS=0x70997970C51812dc3A010C7d01b50e0d17dc79C8 \
    VERIFIER_ADDRESS=0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC \
    ISSUER_ADDRESS=0x90F79bf6EB2c4f870365E785982E1f101E93b906 \
    ./contracts/forge.sh script script/Deploy.s.sol --rpc-url "$rpc_url" --broadcast --private-key "$key" 2>&1) ||
    { echo "$out" | tail -20; die "contract deployment failed"; }
  local reg cred market usdc fund
  reg=$(echo "$out" | awk '$1=="AquaRegistry"{print $2}')
  cred=$(echo "$out" | awk '$1=="AquaCredit"{print $2}')
  market=$(echo "$out" | awk '$1=="AquaMarketplace"{print $2}')
  usdc=$(echo "$out" | awk '$1=="MockUSDC"{print $2}')
  fund=$(echo "$out" | awk '$1=="AquaForwardFund"{print $2}')
  for v in "$reg" "$cred" "$market" "$usdc" "$fund"; do
    [ -n "$v" ] || { echo "$out" | tail -20; die "could not read the deployed addresses"; }
  done
  cat >"$STATE/chain.env" <<EOF
CHAIN_ID=31337
CHAIN_RPC_URL=$RPC
CHAIN_DEPLOY_BLOCK=0
CHAIN_REGISTRY_ADDRESS=$reg
CHAIN_CREDIT_ADDRESS=$cred
CHAIN_MARKETPLACE_ADDRESS=$market
CHAIN_USDC_ADDRESS=$usdc
CHAIN_FORWARD_FUND_ADDRESS=$fund
RELAYER_MNEMONIC="$MNEMONIC"
EOF
}

load_chain_env() {
  set -a
  # shellcheck disable=SC1091
  . "$STATE/chain.env"
  set +a
}

cmd_up() {
  [ -x .venv/bin/uvicorn ] || die "No Python environment yet. Run 'make sync' first."
  mkdir -p "$LOGS"
  [ -f .env ] || { cp .env.example .env; say "created .env from .env.example"; }
  ensure_docker

  say "data services (PostGIS, Valkey, SeaweedFS)"
  docker compose up -d --wait db valkey s3
  say "database migrations"
  uv run aqua-api migrate

  say "local chain (Anvil, chain id 31337)"
  start_anvil
  deploy_contracts
  load_chain_env

  if [ ! -f "$STATE/org.env" ]; then
    say "seeding the synthetic demo project (credits issued on-chain), this takes a minute"
    local seed_out org_id
    seed_out=$(DEMO_PASSWORD=$DEMO_PASSWORD uv run aqua-api seed-demo --with-chain 2>&1) ||
      { echo "$seed_out" | tail -25; die "seeding failed"; }
    echo "$seed_out" | tail -15
    org_id=$(echo "$seed_out" | sed -n 's/.*DEMO_ORG_ID=\([0-9a-fA-F-]\{36\}\).*/\1/p' | head -1)
    [ -n "$org_id" ] || die "could not read DEMO_ORG_ID from the seed output"
    echo "DEMO_ORG_ID=$org_id" >"$STATE/org.env"
    touch "$STATE/seeded"
  fi
  set -a
  # shellcheck disable=SC1091
  . "$STATE/org.env"
  set +a

  for p in 8000:api 3000:web; do
    if port_busy "${p%%:*}" && ! is_running "${p##*:}"; then
      die "port ${p%%:*} is already in use by something else (a 'make dev' api container?). Stop it first."
    fi
  done

  say "API, worker and web app"
  DEMO_MODE_ENABLED=true start_bg api .venv/bin/uvicorn aqua_api.main:app --port 8000
  start_bg worker .venv/bin/celery -A aqua_worker.celery_app worker --loglevel INFO \
    -Q default,ml,reports,chain,geo --concurrency 2
  [ -d node_modules ] || $PNPM install
  (
    cd apps/web
    start_bg web env AQUA_API_URL=$API NEXT_PUBLIC_API_URL=$API FEATURE_DEMO=1 FEATURE_TILES=1 \
      COOKIE_INSECURE=1 NEXT_TELEMETRY_DISABLED=1 $PNPM run dev
  )
  wait_http "$API/readyz" 90 "the API"
  wait_http "$WEB" 180 "the web app"
  cmd_status
  cat <<EOF

  Open $WEB and click "Explore the demo" (no login), or sign in at $WEB/console/login.
  Logins (password: $DEMO_PASSWORD): demo.admin.s42@example.org, demo.verifier.s42@example.org,
  demo.registry.s42@example.org, demo.field.s42@example.org, demo.buyer.s42@example.org
  All data is synthetic and the chain is local. Stop everything with: make demo-down
EOF
}

cmd_down() {
  stop_bg web
  stop_bg worker
  stop_bg api
  if docker info >/dev/null 2>&1; then
    if docker ps -q -f "name=^${ANVIL}\$" | grep -q .; then
      docker stop -t 20 "$ANVIL" >/dev/null && say "stopped Anvil (chain state kept in .demo/anvil)"
    fi
    docker rm "$ANVIL" >/dev/null 2>&1 || true
    docker compose down
  fi
}

cmd_status() {
  local name
  for name in api worker web; do
    if is_running "$name"; then printf '    %-8s up (pid %s)\n' "$name" "$(cat "$STATE/$name.pid")"; else printf '    %-8s down\n' "$name"; fi
  done
  if docker info >/dev/null 2>&1; then
    docker ps -q -f "name=^${ANVIL}\$" | grep -q . && echo "    anvil    up" || echo "    anvil    down"
    docker compose ps --format '    {{.Service}}  {{.Status}}' db valkey s3 2>/dev/null || true
  else
    echo "    docker   not running"
  fi
}

cmd_reset() {
  [ "${1:-}" = "--yes" ] || die "reset deletes the demo chain state and ALL local dev database and storage volumes. Re-run with: make demo-reset ARGS=--yes"
  cmd_down
  docker info >/dev/null 2>&1 && docker compose down -v
  rm -rf "$STATE"
  say "reset done; 'make demo' starts from scratch"
}

case "${1:-}" in
  up) cmd_up ;;
  down) cmd_down ;;
  status) cmd_status ;;
  reset) shift; cmd_reset "${1:-}" ;;
  *) echo "usage: $0 up | down | status | reset --yes" >&2; exit 2 ;;
esac
