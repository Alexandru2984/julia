# Julia Lab

![CI](https://github.com/Alexandru2984/julia/actions/workflows/ci.yml/badge.svg)

An atlas of interactive maths, computed live in Julia: <https://julia.micutu.com>

- **Julia sets** (`/`): drag a point across the Mandelbrot set and its Julia set follows. Zoom to 10^11, tour the edge, save or share the exact view.
- **Heat** (`/heat`): paint hot spots, cold spots and walls, then watch the heat equation spread them.
- **Patterns** (`/reaction-diffusion`): pick a point on the Gray-Scott parameter map and grow the pattern that lives there.
- **Pendulum** (`/double-pendulum`): release 24 almost identical double pendulums and see when they part.
- **Benchmarks** (`/benchmarks`): five questions about fast code, answered by repeated timings with a shareable page per result.

Four colour themes, keyboard control, reduced-motion support, and layouts from 320 px up.

## How it fits together

| Path | Contents |
| --- | --- |
| `src/fractals.jl` | Escape-time renderer with SIMD lanes, plus the readable reference version |
| `src/simulations.jl` | Heat equation, Gray-Scott model, double pendulum (RK4) |
| `src/png.jl`, `src/palettes.jl` | Indexed PNG writer and the palettes that double as page themes |
| `src/compute.jl` | Strict parameters, one-at-a-time compute queue, bounded cache, `/render` and `/sim` routes |
| `src/benchmarks.jl` | Benchmarks that compare variants by the median of repeated runs |
| `src/pages.jl` | HTML pages, metadata, versioned assets, sitemap, robots |
| `src/storage.jl` | Postgres (pooled) in production, SQLite for development |
| `web/` | Layout, page content, CSS, plain JavaScript modules, fonts |
| `maps/` | Precomputed parameter maps, rebuilt with `scripts/build_maps.jl` |

Simulations and pictures are pure functions of their URL. That makes every view shareable and cacheable, and needs no storage. Only benchmark runs are saved.

`web/` is read into memory at startup. **Changes to pages or assets go live when the service restarts**, never half-way through a pull. For development, `LAB_RELOAD=1` rereads it on every request.

## Run it

Julia 1.13.5 is installed under `runtime/`. Without `DATABASE_URL` the app uses SQLite in `data/`.

```bash
cd /home/micu/julia
export JULIA_DEPOT_PATH=$PWD/.julia_depot:
APP_PORT=8195 LAB_RELOAD=1 JULIA_BENCH_DATA_DIR=/tmp/lab-data \
  runtime/julia-1.13.5/bin/julia --project=. src/main.jl
```

Keep the colon at the end of `JULIA_DEPOT_PATH`: without it Julia ignores the compiled libraries it ships with and rebuilds them.

The first start after a source change compiles the package, which takes a minute or two. Later starts take seconds.

## Configuration

Read from the environment; in production systemd loads `.env` (mode `600`, ignored by Git).

| Variable | Default | Meaning |
| --- | --- | --- |
| `APP_HOST` | `127.0.0.1` | Only this value is accepted; Nginx is the public entry point |
| `APP_PORT` | `8095` | Local port |
| `PUBLIC_ORIGIN` | `https://julia.micutu.com` | Used in canonical links, social images and the sitemap |
| `DATABASE_URL` | unset | Postgres connection; SQLite when unset |
| `DB_POOL_SIZE` | `4` | Postgres connections, 1-16 |
| `JULIA_NUM_THREADS` | `1` | Compute threads. HTTP runs on a separate interactive thread |
| `OPENBLAS_NUM_THREADS` | host cores | Set to `1`; see below |
| `MAX_CONCURRENT_BENCHMARKS` | `2` | Capped at `JULIA_NUM_THREADS - 1` |
| `MAX_QUEUED_JOBS` | `50` | Benchmarks beyond this get `429` |
| `RUN_RETENTION` | `5000` | Stored runs and jobs |
| `LAB_RELOAD` | unset | `1` rereads `web/` per request (development only) |

**BLAS threads.** The service has a CPU quota below the host's core count. OpenBLAS sizes itself from the host, so its threads were throttled in the middle of a multiplication. Under `CPUQuota=150%`, a 240x240 product had a median of 47.8 ms with five BLAS threads and 1.9 ms with one. The app sets one thread itself; the variable also avoids allocating buffers for the rest.

## Tests

```bash
export JULIA_DEPOT_PATH=$PWD/.julia_depot:
runtime/julia-1.13.5/bin/julia --project=. test/runtests.jl            # everything
runtime/julia-1.13.5/bin/julia --project=. test/runtests.jl unit http  # chosen parts
```

Parts are `unit`, `storage`, `http`, `server`, `render`, `simulations` and `postgres`. They are independent, so they can run in parallel processes. The Postgres part needs an **empty, disposable** database and refuses any other:

```bash
docker run -d --rm --name lab-pg -e POSTGRES_PASSWORD=test -e POSTGRES_DB=lab -p 127.0.0.1:15499:5432 postgres:16-alpine
TEST_DATABASE_URL=postgresql://postgres:test@127.0.0.1:15499/lab \
  runtime/julia-1.13.5/bin/julia --project=. test/runtests.jl postgres
```

Browser tests run on desktop and phone profiles against a server you have started:

```bash
cd test/browser && npm ci && npx playwright install chromium
BASE_URL=http://127.0.0.1:8195 npx playwright test
```

They also load every page under the Content-Security-Policy from `nginx/julia.micutu.com`. CI runs all of the above.

## HTTP API

Pictures (PNG) and simulations. All parameters are optional and validated; unknown ones are rejected with `400`. `p` is `plum`, `moss`, `night` or `tide`.

| Route | Parameters |
| --- | --- |
| `GET /render/julia.png` | `cr`, `ci`, `x`, `y`, `z` (zoom), `w`, `h`, `p` |
| `GET /render/mandelbrot.png` | `p` |
| `GET /render/heat.png`, `/sim/heat` | `cells`, `hold`; `p` for the picture |
| `GET /render/reaction-diffusion.png`, `/sim/reaction-diffusion` | `f`, `k`, `seed`; `p` for the picture |
| `GET /render/double-pendulum.png`, `/sim/double-pendulum` | `a1`, `a2` (radians); `p` for the picture |

`/sim/*` returns a little-endian `UInt32` header length, a JSON header, then raw frames (`UInt8`) or angles (`Float32`). The `Server-Timing` header holds the compute time. When 32 requests are already waiting, the answer is `503` with `Retry-After`.

Benchmarks:

| Route | |
| --- | --- |
| `POST /api/benchmark/{matrix,monte-carlo-pi,heat-diffusion,random-walk,dataframe}` | Queues a job: `202` with `job_id`, `job_token`, `poll_url` |
| `GET /api/jobs/:id` | Full job, only with the `X-Job-Token` header |
| `GET /api/jobs`, `GET /api/runs` | Latest 20, summaries only |
| `GET /api/runs/:public_id` | One run with all samples; the data behind `/r/:public_id` |
| `GET /health` | Status, storage backend, queue and thread counts |

Limits: matrix `n` 10-600; pi `samples` 1,000-2,000,000; heat `grid` 10-160 and `steps` 1-500; walk `steps` 10-100,000; DataFrame `rows` 1,000-750,000. Request bodies stop at 4 KB in the app and 16 KB in Nginx.

## Production

- Service: `julia-benchmark-lab.service`; reference unit in `systemd/`.
- Proxy: `/etc/nginx/sites-available/julia.micutu.com`; reference copy in `nginx/`.
- Traffic must arrive through Cloudflare. Nginx sets the security headers and per-visitor rate limits.

Deploying a new version:

```bash
cd /home/micu/julia
# 1. Compile first, so the restart is short.
JULIA_DEPOT_PATH=$PWD/.julia_depot: runtime/julia-1.13.5/bin/julia --project=. \
  -e 'using Pkg; Pkg.instantiate(); using JuliaScientificBenchmarkLab'
# 2. Proxy, when nginx/ changed. Keep a copy of the live file for rollback.
sudo cp nginx/julia.micutu.com /etc/nginx/sites-available/ && sudo nginx -t && sudo systemctl reload nginx
# 3. Service, then checks.
sudo systemctl restart julia-benchmark-lab.service
scripts/deploy_check.sh
```

Database changes only add columns, so the previous version keeps working after a rollback.

### Updating Julia

Unpack the new release beside the old one in `runtime/`, then resolve from outside the project, so that the package manager uses its own bundled libraries:

```bash
JULIA_DEPOT_PATH=$PWD/.julia_depot: runtime/julia-NEW/bin/julia -e 'using Pkg; Pkg.activate("."); Pkg.resolve()'
```

Change the version in `systemd/`, `.github/workflows/ci.yml` and this file, run the tests, then deploy as above. The old runtime stays usable for a rollback until you delete it.

## Licences

Fonts are under the SIL Open Font License; see `web/assets/fonts/LICENSE.txt`.

## Production runtime identity

The production service runs as the non-login system user `svc-julia`. Install `deploy/97-julia-benchmark-lab-identity.conf` under `/etc/systemd/system/julia-benchmark-lab.service.d/97-runtime-identity.conf` when provisioning the service. The drop-in mounts only the runtime, project, dependency depot, assets and state into a private home namespace. Grant read/write ACLs to data and the compiled/log directories. Keep the existing application backup identity and ensure its required access to state files is preserved.
