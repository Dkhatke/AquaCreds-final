# AquaCreds v2

**A blue-carbon Monitoring, Reporting and Verification (MRV) system, with a public registry and a
marketplace, for mangroves and other coastal wetlands.**

AquaCreds measures how much carbon coastal ecosystems store, has an accredited person verify it, records the
proof on a blockchain, and issues carbon credits that can be bought and retired. It started as the team
VISSDOM entry to the Smart India Hackathon 2025 (problem **SIH25038**, "Blockchain-Based Blue Carbon Registry
and MRV System"). This repository is a from-scratch rebuild as a production-style MVP.

> **Status: working MVP, not yet hosted.** It runs end to end on a local machine with synthetic demo data and a
> local test chain. Nothing here issues real credits. Every carbon figure is an *estimate pending accredited
> verification*. The planned public deployment is blocked on storage and testnet keys (see
> [Known limitations](#known-limitations)).

Read this first: [CONTEXT.md](docs/CONTEXT.md) (decisions and status log) · [PROJECT_STORY.md](docs/PROJECT_STORY.md)
(the full story of how this was built).

---

## Contents

- [What it does](#what-it-does)
- [Architecture](#architecture)
- [Technology](#technology)
- [Repository layout](#repository-layout)
- [Run it locally](#run-it-locally)
- [API overview](#api-overview)
- [Satellite and machine learning](#satellite-and-machine-learning)
- [Blockchain](#blockchain)
- [Security](#security)
- [Testing and CI](#testing-and-ci)
- [Deployment](#deployment)
- [Documentation map](#documentation-map)
- [Known limitations](#known-limitations)
- [Future scope](#future-scope)
- [Contributing](#contributing)
- [Licence](#licence)

---

## What it does

1. **Register.** An NGO or panchayat registers a project and draws its boundary. The system checks the area, the
   coastal location, overlaps with other projects, and the tenure documents.
2. **Capture.** Field teams use an Expo mobile app to take geotagged photos and measure sample plots. It works
   offline, with a local queue and single-use capture nonces.
3. **Monitor.** A satellite pipeline (Sentinel-1 radar and Sentinel-2 optical, via public STAC catalogues) maps
   the ecosystem with a LightGBM classifier, tracks change, and raises loss alerts.
4. **Calculate.** A deterministic carbon engine computes net removals with the India CCTS methodology
   (BM FR05.001) and the AR-TOOL14 uncertainty discount. Its outputs are traceable to inputs, a methodology
   profile and model versions.
5. **Verify.** An accredited verifier reviews the report in the web console. A verifier cannot review a project
   from their own organisation. Approved reports are canonicalised (RFC 8785), hashed, and anchored on-chain.
6. **Issue and trade.** Credits are issued as ERC-1155 vintages. They can be listed, bought, retired (burned)
   with a certificate, and checked publicly by hash in the registry.

Extra features: a **stewardship score** (rewards continuity, survival and evidence over time), **forward
funding** (a reverse auction where buyers pre-fund future credits), and an **Explore Demo** that needs no login.

---

## Architecture

```
  Expo mobile app          Next.js web console             Public visitors
  (field capture,          (verifier, admin, registry,      (registry, certificates,
   offline queue)           buyer, Explore Demo)             verify by hash)
        │                           │                               │
        └───────────────┬───────────┴───────────────────────────────┘
                        ▼
               FastAPI  (services/api)  ───────────────►  PostgreSQL 17 + PostGIS
                 │  auth, RBAC, MFA, audit log             projects, evidence, reports,
                 │  rate limits, demo allow-list           credits index, audit chain
                 │
                 ├──► Valkey queue ──► Celery worker (services/worker)
                 │                       ├─ evidence checks (EXIF, geofence, duplicates)
                 │                       ├─ satellite pipeline (STAC → composites → indices)
                 │                       ├─ ML: ecosystem classifier, photo verifier (ONNX)
                 │                       ├─ report build (canonical JSON, PDF, CSV, GeoJSON)
                 │                       └─ chain relayer and indexer
                 │
                 ├──► Object storage: SeaweedFS (dev) / Cloudflare R2 (prod)
                 │      photos, PDFs, classification COGs, model files
                 │
                 └──► Blockchain: Polygon Amoy (testnet) / Anvil (local, chain 31337)
                        AquaRegistry · AquaCredit (ERC-1155) · AquaMarketplace
                        AquaForwardFund · MockUSDC
```

The API is the front desk: it decides who may do what. The worker does the slow jobs. PostgreSQL is the record
of truth. The chain is a public notice board, and only approved report hashes and credit movements go on it.

---

## Technology

| Area | Tools |
|---|---|
| Backend | Python 3.12 (uv workspace), FastAPI, SQLAlchemy 2 (async), Alembic, Pydantic, structlog |
| Background jobs | Celery 5 with Valkey (Redis-compatible) as the broker |
| Database and geo | PostgreSQL 17 + PostGIS (`imresamu/postgis:17-3.6`, ARM-compatible), GeoAlchemy2, rasterio, odc-stac, rio-tiler |
| Storage | SeaweedFS (S3-compatible, dev), Cloudflare R2 (prod) |
| Satellite data | STAC: Microsoft Planetary Computer, Earth Search, Copernicus fallback. Sentinel-1 RTC, Sentinel-2 L2A, Copernicus DEM |
| Machine learning | LightGBM (ecosystem classifier, exported to ONNX), BioCLIP ViT-B/16 linear probe (photo verifier, ONNX), ONNX Runtime, DVC, MLflow, Optuna |
| Blockchain | Solidity 0.8.30, OpenZeppelin 5, Foundry v1.7 (run in Docker via `contracts/forge.sh`), web3.py, custodial HD-wallet relayer |
| Web | Next.js 16, React 19, Tailwind 4, MapLibre, next-intl (English, Hindi, Odia), httpOnly-cookie backend-for-frontend |
| Mobile | Expo SDK 58 (React Native), SQLite offline outbox |
| JS tooling | pnpm 12, Turborepo, Biome, Vitest, Playwright, axe, `@aquacreds/api-client` (generated from OpenAPI) |
| Auth | Argon2id, JWT (15-minute access), rotating refresh tokens, TOTP MFA |
| Infrastructure | Docker and Compose (linux/arm64 and amd64), Caddy (HTTPS, CSP headers), GitHub Actions, GHCR |
| Quality and security | ruff, mypy, pytest, pre-commit, pip-audit, Trivy, gitleaks, Slither |

---

## Repository layout

```
packages/
  aqua_core/       settings (fail-closed in production), DB, storage, logging
  aqua_geo/        STAC access, masked composites, spectral indices, SAR statistics, classifier serving
  aqua_carbon/     BM FR05.001 carbon engine and AR-TOOL14 uncertainty (pure, deterministic)
  aqua_mrv/        report model, RFC 8785 canonical hashing, PDF/CSV/GeoJSON, wood-density table
  aqua_chain/      contract ABIs, HD signer, nonce-safe relayer, reorg-safe indexer
  api-client/      TypeScript client generated from the OpenAPI schema (drift fails CI)
services/
  api/             FastAPI app, Alembic migrations, `aqua-api` CLI (migrate, seed-demo, create-user, audit)
  worker/          Celery tasks: evidence checks, satellite runs, ML inference, reports, chain jobs
contracts/         Solidity contracts, Foundry tests and invariants, deploy scripts, forge.sh
ml/                classifier and photo-verifier pipelines, configs, model cards, DVC stages
apps/
  web/             Next.js console, public registry, marketplace, Explore Demo
  mobile/          Expo field-capture app
infra/
  compose/         production compose (api, worker, web, Caddy), secrets passthrough
  docker/          multi-stage, multi-arch Dockerfiles
  local/           launchd runner for long ML stages on the Mac
  scripts/         smoke tests, deploy and backup helpers
docs/              plan, decisions, datasets, deployment, demo, design direction, project story
```

---

## Run it locally

Prerequisites: Docker Desktop, [uv](https://docs.astral.sh/uv/) (installs Python 3.12), make, Node 24+ with
pnpm 12 (`npx -y pnpm@12.14.0 …`). The full list is in [requirements/](requirements/README.md).

### 1. Core stack (database, queue, storage, API, worker)

```bash
cp .env.example .env            # local development defaults
make sync                       # create .venv with all Python packages
make dev                        # start PostGIS, Valkey, SeaweedFS, run migrations, start API and worker
make smoke                      # readiness check and an API → queue → worker round trip
```

| Service | Address |
|---|---|
| API docs (Swagger) | http://localhost:8000/docs |
| Liveness / readiness | http://localhost:8000/healthz · http://localhost:8000/readyz |
| PostgreSQL + PostGIS | `localhost:5432` (user and database `aquacreds`, development password only) |
| Valkey | `localhost:6379` |
| S3 (SeaweedFS) | http://localhost:8333 (development credentials in `.env.example`) |

`make down` stops the stack and keeps the data. `make nuke` also deletes the data volumes.

### 2. Full demo: web console, local chain and seeded data

This is the way to see everything, and it uses synthetic data only. One command does all of it (it starts
Docker Desktop if needed, runs a local chain, deploys the contracts, seeds the demo and starts the API, worker
and web app):

```bash
make sync            # once: Python environment
make demo            # first run takes several minutes (image pulls, deployment, seeding)
make demo-status     # what is running
make demo-down       # stop everything; the chain and data are kept for next time
make demo-reset ARGS=--yes   # wipe the demo chain and the local dev volumes, start from scratch
```

The script is [infra/scripts/demo.sh](infra/scripts/demo.sh); state and logs live in the git-ignored `.demo/`.
The manual steps behind it, and what the demo contains, are in [docs/DEMO.md](docs/DEMO.md). To do it by hand:

```bash
# local test chain (single-string command, because the Foundry image runs `sh -c`)
docker run -d --name aquacreds-anvil -p 8545:8545 ghcr.io/foundry-rs/foundry:v1.7.0 "anvil --host 0.0.0.0 --chain-id 31337"

./contracts/forge.sh soldeer install
# deploy the contracts; copy the printed addresses into .env (see docs/DEMO.md for the exact command)

DEMO_PASSWORD="demo-pass-2026" uv run aqua-api seed-demo --with-chain

cd apps/web && npx -y pnpm@12.14.0 install && npx -y pnpm@12.14.0 run dev
```

| What | Address |
|---|---|
| Web app, landing page, "Explore the demo" (no login) | http://localhost:3000 |
| Console sign-in | http://localhost:3000/console/login |
| Public registry | http://localhost:3000/registry |
| Marketplace | http://localhost:3000/marketplace |

Demo logins (password `demo-pass-2026`): `demo.admin.s42@example.org`, `demo.verifier.s42@example.org`,
`demo.registry.s42@example.org`, `demo.field.s42@example.org`, `demo.buyer.s42@example.org`.

The demo project sits on real Bhitarkanika mangroves (about 416 ha). Its project, users, photos and satellite
observations are synthetic and labelled as such.

### 3. Mobile app

```bash
cd apps/mobile && npx -y pnpm@12.14.0 install && npx -y pnpm@12.14.0 start
```

Point the app at your API address in its settings. Use a development build or Expo Go on a device for the camera
and location features.

### Day-to-day commands

| Command | What it does |
|---|---|
| `make test` | Python test suite (pytest) |
| `make lint` | ruff lint and format check, mypy |
| `make fmt` | Auto-fix lint and format |
| `make migrate` | Apply database migrations inside the stack |
| `make revision m="add x"` | Create a new Alembic migration |
| `make demo` / `make demo-down` | Start or stop the full local demo (see above) |
| `make abis` | Rebuild the contracts and export ABIs into `packages/aqua_chain` (commit the result) |
| `pnpm check` | JS workspace: lint, typecheck, tests (run from the repo root) |
| `pnpm gen:api` | Regenerate the TypeScript client after an API change (commit the result) |

Workflow rule: never commit to `main`. Create a feature branch (`feat/…`, `fix/…`, `docs/…`, `chore/…`), open a
pull request, and merge once CI is green. `pre-commit install` enables formatting and secret-scanning hooks.

---

## API overview

The API has about 90 paths. The full, always-current contract is at `/docs` when the API is running, and in
`packages/api-client/openapi.json`. The main groups:

| Group | Examples |
|---|---|
| Auth | register, login, refresh (rotating), logout, `me`, MFA setup, recovery codes |
| Organisations | create, list, members |
| Projects | create and edit boundaries, tenure documents, submit, public project list |
| Evidence | reporting periods, photo submissions, plots and measurements, batch capture nonces, evidence points |
| Analysis | analysis runs, alerts, SAR observations, classifications and signed map tiles |
| Reports | build, review (verifier), anchor, verify by hash, PDF and CSV downloads |
| Chain | chain status, transaction records, forward-fund offers and capacity |
| Public | projects, time series, vintages, retirements with QR certificates, verify-by-hash, stats (no login) |
| Models | classifier and photo-verifier versions and their published metrics |
| Demo | demo status and session (read-only, allow-listed endpoints) |
| Audit | audit log and tamper check (registry admin) |

Idempotency keys are accepted on submissions and measurements. Write operations from demo sessions are refused
before routing.

---

## Satellite and machine learning

**Ecosystem classifier (v1.1, LightGBM).** Trained on 14,114 labelled points from public data (coastTrain and
Global Mangrove Watch) across three Indian sites. Each point has 12 dry-season Sentinel-2 scenes (Nov 2020 to
Mar 2021) and Copernicus DEM elevation. Validation uses five spatial folds and a held-out region, the Gulf of
Kutch.

| Measure | Value |
|---|---|
| Cross-validated macro-F1 (six classes) | 0.760 ± 0.025 |
| Held-out Gulf of Kutch macro-F1 (six classes) | 0.638 |
| Held-out mangrove F1 (precision / recall) | 0.945 (0.983 / 0.911) |

The three candidate models (Random Forest, LightGBM, XGBoost) were within 0.004 of each other on held-out
macro-F1. The choice of LightGBM followed a selection rule fixed before training. Its strength is mangrove
detection. Its weaknesses are the small classes. Full numbers are in
[ml/model_cards/ecosystem_classifier_v1_1.md](ml/model_cards/ecosystem_classifier_v1_1.md).

**Photo verifier (BioCLIP ViT-B/16, linear probe).** Trained on iNaturalist photos (CC0, CC-BY, CC-BY-NC).
Observer-held-out test F1 is 0.988 (95% CI 0.975 to 0.997). On the state-held-out split it is 0.962. It is
**off by default** (`PHOTO_VERIFIER_ENABLED=false`) until the model is in production storage. It uses a
third-party BioCLIP conversion. See [ml/model_cards/photo_verifier_v1_metrics.json](ml/model_cards/photo_verifier_v1_metrics.json).

**Principle.** Credits are never issued from satellite biomass alone. Field sample plots are mandatory for
crediting. The machine learning supports stratification, area estimates, survival checks, no-decrease checks
and fraud detection.

Model files are pinned by SHA-256 and served from object storage. Long jobs run under a launchd runner on the
Mac, with resume and a single-run lock, then push to the DVC remote.

---

## Blockchain

| Contract | Role |
|---|---|
| `AquaRegistry` | Projects and anchored report hashes (submit, then approve) |
| `AquaCredit` | ERC-1155 credits by vintage; issue, transfer, retire (burn) |
| `AquaMarketplace` | Listings and purchases, paid in MockUSDC on testnet |
| `AquaForwardFund` | Reverse auction for future credits; checks removal capacity and the stewardship gate |
| `MockUSDC` | Test payment token |

Transactions are sent by a nonce-safe relayer. Buyers and admins are meant to connect a wallet, but wallet-based
buying, listing and retiring show "coming soon" in the UI for now. The indexer is reorg-safe and stores block
timestamps.

**Honesty rule.** If the chain is unreachable, the system returns an error. It never invents a transaction hash or
ID.

---

## Security

- Passwords with Argon2id. Short-lived JWTs and refresh-token rotation (reuse revokes the whole family).
- Role-based access: platform roles (user, verifier, registry admin) and organisation roles (admin, field agent,
  member). Staff need TOTP MFA in production.
- Production fails closed: it refuses to start with a missing or development `JWT_SECRET`, `RELAYER_MNEMONIC` or
  `MFA_ENCRYPTION_KEY`.
- The browser never holds tokens. A server-side layer keeps them in httpOnly cookies and checks CSRF.
- Signed, expiring map-tile URLs, re-checked against permissions on each request.
- Explore Demo is read-only, runs on a separate token audience, and is limited to an allow-list of endpoints. A test
  walks every route so new routes cannot leak.
- Public output is allow-listed. Exact plot coordinates and CSV files are never public.
- A hash-chained audit log, with a verify endpoint that detects tampering.
- Scanning in CI: pip-audit (Python dependencies), Trivy (container images), gitleaks (secrets, full history).

To report a vulnerability, follow [SECURITY.md](SECURITY.md) (private reporting, not a public issue). Weekly
dependency updates come from Dependabot (`.github/dependabot.yml`).

---

## Testing and CI

| Workflow | Checks |
|---|---|
| CI | Python lint, types and tests; compose smoke test (readiness, API → worker round trip); image builds for amd64 and arm64 |
| Frontend | pnpm install from clean, API client drift check, typecheck, lint, unit tests, web build, Playwright end-to-end, accessibility checks |
| Contracts | Foundry build and tests, invariant tests, coverage, Slither |
| Security | pip-audit, Trivy on the API and worker images, gitleaks |
| Deploy | Tag-triggered deploy to the production host (needs production secrets) |

The repository is public so that GitHub Actions minutes are unlimited. Never merge on a red or unstarted job.

---

## Deployment

The target is a free Oracle Cloud Always Free ARM virtual machine running Docker Compose and Caddy (HTTPS), with
Cloudflare R2 for storage, nightly backups, and tag-triggered deploys. Two domains are needed: one for the web app
and one for the API. The full runbook is [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

**Not yet done:** the Oracle VM, the R2 bucket and keys (needed for the DVC remote, the classifier and the photo model),
an Amoy RPC key with faucet POL (for a real testnet run), and the DNS records.

---

## Documentation map

| Document | Purpose |
|---|---|
| [docs/PROJECT_STORY.md](docs/PROJECT_STORY.md) | The complete story: what was built, the tools, the process, problems and fixes, what is open |
| [docs/CONTEXT.md](docs/CONTEXT.md) | Living memory: decisions D1 to D37, environment facts, status log |
| [docs/IMPLEMENTATION_PLAN.md](docs/IMPLEMENTATION_PLAN.md) | The phased plan, architecture, science design, testing strategy |
| [docs/RESEARCH_NOTES.md](docs/RESEARCH_NOTES.md) | Tenure, satellite timing, monitoring cadence, carbon calculation, worked examples |
| [docs/TECH_STACK.md](docs/TECH_STACK.md) | Every technology choice, with the alternatives considered |
| [docs/DATASETS.md](docs/DATASETS.md) | Every dataset: use, source, licence, verification status |
| [docs/DEMO.md](docs/DEMO.md) | Local demo walkthrough, seeding and the local chain |
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | Production runbook |
| [docs/design/DESIGN_DIRECTION.md](docs/design/DESIGN_DIRECTION.md) | Visual and interaction direction for the web app |
| [requirements/](requirements/README.md) | Prerequisites and dependency sets |
| [contracts/README.md](contracts/README.md) | Smart contract notes |
| [ml/model_cards/](ml/model_cards/) | Model cards and metrics for each released model |
| [apps/mobile/README.md](apps/mobile/README.md) | Mobile app notes |

---

## Known limitations

- **Synthetic demo only.** The demo project, users, photos and satellite observations are generated. Carbon figures
  come from the real engine on invented inputs.
- **Local chain only.** Credits exist on a local Anvil test chain. The Amoy testnet run has not been done.
- **Classifier scope.** It is a six-class model. Mangrove detection is strong. The small classes are weak, and salt
  marsh has too few labels to train. The API serves the model; the map shows "not classified yet" until a
  classification is run.
- **Photo verifier off by default**, pending the production model upload.
- **Hindi and Odia** strings are AI-drafted and have not had native-speaker review. English is the reference.
- **Mobile.** Offline capture needs a capture nonce obtained before going offline. The app has not been tested on
  a physical device across Android and iOS. Some Android devices drop the timezone EXIF tag, so the server falls
  back to a ±1-day window.
- **Project boundary check** uses a rough India coastal bounding box, not a true coastline buffer.
- **Methodology.** The CCTS detailed procedure, the BM-T-AR-0004 text and several coefficients are still listed as
  open verification tasks in [docs/CONTEXT.md](docs/CONTEXT.md). Outputs are labelled estimates for that reason.
- **Demo in production** needs a demo organisation seeded outside the stack; `seed-demo` refuses production.
- **Not yet hosted.** There is no public URL.

---

## Future scope

**Near term (needs the owner's keys or card)**
- Cloudflare R2: publish the classifier and photo model, and use R2 as the DVC remote.
- Amoy testnet: an end-to-end run with a real RPC key and faucet funds.
- Oracle Always Free VM and DNS: hosted deployment. Card-free option: a Cloudflare Tunnel from the Mac.

**Product**
- Wire the web and mobile apps to the newest endpoints: stats, model metadata, evidence points, batch nonces and
  idempotency keys.
- Wallet-connected buying, listing and retiring (MetaMask via wagmi and viem).
- Verifier review queue, member invitation and removal, submitter field on submissions, photo thumbnails, a
  tenure-document checklist, and MFA setup in the web UI.
- Native review of Hindi and Odia; accessibility audit of the mobile app.

**Science and data**
- Validate the classifier on new sites and seasons; add labels for the small classes.
- Verify the open methodology items (CCTS procedure, root-to-shoot ratios, belowground coefficients).
- Evaluate the BioCLIP official weights against the current third-party conversion.
- Seagrass and salt-marsh layers (currently mapped or research only, not credited).

**Operations**
- Pilot sites and field evaluation (Phase 10 in the plan).
- Dependabot security updates, and a process for the recurring pip-audit advisories.

---

## Contributing

1. Create a branch from `main`: `feat/…`, `fix/…`, `docs/…` or `chore/…`.
2. Make the change with tests. Keep the carbon engine and any figures traceable to inputs and model versions.
3. Run `make lint test` and, for the web or mobile apps, `pnpm check`.
4. Open a pull request. Merge only when every required check is green.
5. Record any decision in [docs/CONTEXT.md](docs/CONTEXT.md) and update its status log at the end of a session.

Never fabricate a metric, a transaction hash or an ID. Surface failures as errors.

---

## Licence

To be decided. The code is proposed under MIT. Datasets keep their own licences, listed in
[docs/DATASETS.md](docs/DATASETS.md).
