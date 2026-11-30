"""NexiCloud stress bench console (phase 14).

Three loops in one asyncio process:
  - load generator: sends GET /work to the workers (through Traefik) at a rate
    that follows a profile (constant, ramp, spike, waves);
  - autoscaler: reads the request rate measured by Prometheus (Traefik
    metrics), computes the number of replicas and starts or drains worker
    containers through the Docker API;
  - live state: Docker events, container stats and Prometheus series, pushed
    to the page every second (Server-Sent Events).

Guards: hard caps on replicas, rate and duration; the load stops by itself
when the Proxmox node's available RAM drops under 15 % (CLAUDE.md).
"""
import asyncio
import base64
import collections
import hmac
import json
import math
import os
import random
import string
import time
from pathlib import Path

import aiohttp
from aiohttp import web

ENV = os.environ.get
PROM_URL = ENV("PROM_URL", "http://10.10.10.141:9090")
TARGET_URL = ENV("TARGET_URL", "http://traefik/work")
WORKER_IMAGE = ENV("WORKER_IMAGE", "nexicloud/stress-worker:latest")
WORKER_NETWORK = ENV("WORKER_NETWORK", "stress_workers")
WORKER_CPUS = float(ENV("WORKER_CPUS", "0.25"))
WORKER_MEMORY_MB = int(ENV("WORKER_MEMORY_MB", "64"))
PROM_SERVICE = ENV("PROM_SERVICE", "workers@docker")
PROM_INSTANCE = ENV("PROM_INSTANCE", "stress-01")
HOST_INSTANCE = ENV("HOST_INSTANCE", "pve")
HOST_MEMORY_MIN = float(ENV("HOST_MEMORY_MIN", "0.15"))
# CPU time per request outside /work (Python HTTP server), measured: ~1.5 ms.
WORKER_OVERHEAD_MS = float(ENV("WORKER_OVERHEAD_MS", "1.5"))
AUTH_USER = ENV("CONSOLE_USER", "admin")
AUTH_PASSWORD = ENV("CONSOLE_PASSWORD", "")
CAP_REPLICAS = int(ENV("CAP_REPLICAS", "12"))
CAP_RPS = int(ENV("CAP_RPS", "1000"))
CAP_DURATION = int(ENV("CAP_DURATION", "900"))
MAX_INFLIGHT = int(ENV("MAX_INFLIGHT", "300"))
LABEL = "nexicloud.stress"
STATIC = Path(__file__).parent / "static"
HISTORY_POINTS = 300  # 2 s per point: 10 minutes


def now():
    return time.time()


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


# --------------------------------------------------------------------------
# Docker Engine API over the Unix socket (no SDK: aiohttp is enough).
# --------------------------------------------------------------------------
class Docker:
    def __init__(self):
        self.session = aiohttp.ClientSession(
            connector=aiohttp.UnixConnector(path="/var/run/docker.sock"),
            base_url="http://docker",
            timeout=aiohttp.ClientTimeout(total=30),
        )

    async def call(self, method, path, **kw):
        async with self.session.request(method, path, **kw) as r:
            body = await r.read()
            if r.status >= 400:
                raise RuntimeError(f"docker {method} {path}: {r.status} {body[:200]!r}")
            return json.loads(body) if body and r.content_type == "application/json" else None

    async def workers(self):
        flt = json.dumps({"label": [f"{LABEL}=worker"]})
        return await self.call("GET", "/containers/json", params={"all": "1", "filters": flt})

    async def create_worker(self):
        name = "stress-worker-" + "".join(random.choices(string.ascii_lowercase + string.digits, k=5))
        cfg = {
            "Image": WORKER_IMAGE,
            "Labels": {
                LABEL: "worker",
                "traefik.enable": "true",
                "traefik.http.routers.workers.rule": "PathPrefix(`/`)",
                "traefik.http.routers.workers.entrypoints": "web",
                "traefik.http.routers.workers.middlewares": "retry@docker",
                "traefik.http.middlewares.retry.retry.attempts": "2",
                "traefik.http.services.workers.loadbalancer.server.port": "8080",
            },
            "StopTimeout": 20,
            "HostConfig": {
                "NanoCpus": int(WORKER_CPUS * 1e9),
                "Memory": WORKER_MEMORY_MB * 1024 * 1024,
                "AutoRemove": True,
                "NetworkMode": WORKER_NETWORK,
                "ReadonlyRootfs": True,
                "CapDrop": ["ALL"],
                "SecurityOpt": ["no-new-privileges"],
                "PidsLimit": 64,
            },
        }
        c = await self.call("POST", "/containers/create", params={"name": name}, json=cfg)
        await self.call("POST", f"/containers/{c['Id']}/start")
        return c["Id"], name

    async def stop(self, cid):
        # The worker drains on SIGTERM; AutoRemove deletes it once stopped.
        await self.call("POST", f"/containers/{cid}/stop", params={"t": "20"},
                        timeout=aiohttp.ClientTimeout(total=30))

    async def stats(self, cid):
        return await self.call("GET", f"/containers/{cid}/stats", params={"stream": "false", "one-shot": "true"})

    async def events(self):
        flt = json.dumps({"type": ["container"], "label": [f"{LABEL}=worker"]})
        async with self.session.get("/events", params={"filters": flt},
                                    timeout=aiohttp.ClientTimeout(total=None, sock_read=None)) as r:
            async for line in r.content:
                if line.strip():
                    yield json.loads(line)


# --------------------------------------------------------------------------
# Prometheus (monitor-01): the measures the autoscaler decides on.
# --------------------------------------------------------------------------
QUERIES = {
    # Demand: every request received by Traefik, whatever its outcome (the
    # served rate alone collapses when the workers are saturated).
    "rps": 'sum(rate(traefik_entrypoint_requests_total{entrypoint="web"}[20s]))',
    "ok_rps": f'sum(rate(traefik_service_requests_total{{service="{PROM_SERVICE}",code=~"2.."}}[20s])) or vector(0)',
    "err_rps": 'sum(rate(traefik_entrypoint_requests_total{entrypoint="web",code!~"2.."}[20s])) or vector(0)',
    "p95_ms": f'1000 * histogram_quantile(0.95, sum by (le) (rate(traefik_service_request_duration_seconds_bucket{{service="{PROM_SERVICE}"}}[20s])))',
    "servers_up": f'count(traefik_service_server_up{{service="{PROM_SERVICE}"}} == 1)',
    "ct_cpu": f'100 * (1 - avg(rate(node_cpu_seconds_total{{instance="{PROM_INSTANCE}",mode="idle"}}[1m])))',
    "ct_mem": f'100 * (1 - node_memory_MemAvailable_bytes{{instance="{PROM_INSTANCE}"}} / node_memory_MemTotal_bytes{{instance="{PROM_INSTANCE}"}})',
    "host_mem_avail": f'node_memory_MemAvailable_bytes{{instance="{HOST_INSTANCE}"}} / node_memory_MemTotal_bytes{{instance="{HOST_INSTANCE}"}}',
}


class Prometheus:
    def __init__(self):
        self.session = aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=5))
        self.values = {k: None for k in QUERIES}
        self.ok = False
        self.error = "pas encore interrogé"
        self.updated = 0.0

    async def poll(self):
        async def one(key, q):
            async with self.session.get(f"{PROM_URL}/api/v1/query", params={"query": q}) as r:
                data = await r.json()
            res = data.get("data", {}).get("result", [])
            if not res:
                return key, None
            v = float(res[0]["value"][1])
            return key, None if math.isnan(v) or math.isinf(v) else v

        try:
            for key, v in await asyncio.gather(*(one(k, q) for k, q in QUERIES.items())):
                self.values[key] = v
            self.ok, self.error, self.updated = True, "", now()
        except Exception as e:  # noqa: BLE001 - shown on the page
            self.ok, self.error = False, f"{type(e).__name__}: {e}"


# --------------------------------------------------------------------------
# Load generator.
# --------------------------------------------------------------------------
PROFILES = ("palier", "rampe", "pic", "vagues")


def profile_rate(profile, rps, duration, t):
    """Target rate (req/s) at t seconds of a test of `duration` seconds."""
    x = t / duration
    if profile == "palier":
        return rps
    if profile == "rampe":  # up for 70 %, then plateau
        return rps * min(1.0, x / 0.7)
    if profile == "pic":  # 20 % base, x5 spike in the middle fifth
        return rps if 0.4 <= x < 0.6 else rps * 0.2
    if profile == "vagues":  # 3 waves between 10 % and 100 %
        return rps * (0.55 - 0.45 * math.cos(2 * math.pi * 3 * x))
    return 0.0


class LoadGenerator:
    def __init__(self):
        self.session = None
        self.task = None
        self.running = False
        self.params = {"profile": "rampe", "rps": 500, "duration": 180, "work_ms": 2}
        self.started = 0.0
        self.target = 0.0
        self.inflight = 0
        self.totals = collections.Counter()
        self.window = collections.deque()  # (t, ok, latency_ms, worker)
        self.stop_reason = ""

    async def start(self, params):
        await self.stop("relancé")
        self.params = params
        self.totals.clear()
        self.window.clear()
        self.started = now()
        self.stop_reason = ""
        self.running = True
        self.task = asyncio.create_task(self._run())

    async def stop(self, reason="arrêté"):
        if self.task and not self.task.done():
            self.task.cancel()
            try:
                await self.task
            except asyncio.CancelledError:
                pass
        if self.running:
            self.stop_reason = reason
        self.running = False
        self.target = 0.0

    async def _one(self, sem):
        t0 = time.perf_counter()
        ok, worker = False, ""
        try:
            async with self.session.get(TARGET_URL, params={"ms": str(self.params["work_ms"])}) as r:
                await r.read()
                ok = r.status == 200
                worker = r.headers.get("X-Worker", "")
                self.totals["ok" if ok else f"http_{r.status}"] += 1
        except asyncio.CancelledError:
            raise
        except Exception:  # noqa: BLE001 - counted as error
            self.totals["erreur_reseau"] += 1
        finally:
            self.inflight -= 1
            sem.release()
            self.window.append((now(), ok, (time.perf_counter() - t0) * 1000, worker))

    async def _run(self):
        if self.session is None:
            self.session = aiohttp.ClientSession(
                connector=aiohttp.TCPConnector(limit=MAX_INFLIGHT),
                timeout=aiohttp.ClientTimeout(total=5))
        sem = asyncio.Semaphore(MAX_INFLIGHT)
        tasks = set()
        credit, last = 0.0, time.perf_counter()
        p = self.params
        try:
            while True:
                t = now() - self.started
                if t >= p["duration"]:
                    self.stop_reason = "terminé"
                    break
                self.target = profile_rate(p["profile"], p["rps"], p["duration"], t)
                tick = time.perf_counter()
                credit += self.target * (tick - last)
                last = tick
                while credit >= 1:
                    credit -= 1
                    if sem.locked():  # every slot busy: the bench itself is saturated
                        self.totals["abandon_client"] += 1
                        continue
                    await sem.acquire()
                    self.inflight += 1
                    self.totals["envoyees"] += 1
                    task = asyncio.create_task(self._one(sem))
                    tasks.add(task)
                    task.add_done_callback(tasks.discard)
                await asyncio.sleep(0.02)
        finally:
            for task in list(tasks):
                task.cancel()
            self.running = False
            self.target = 0.0

    def client_stats(self, horizon=5.0):
        cutoff = now() - horizon
        while self.window and self.window[0][0] < now() - 60:
            self.window.popleft()
        recent = [w for w in self.window if w[0] >= cutoff]
        lat = sorted(w[2] for w in recent if w[1])
        per_worker = collections.Counter(w[3] for w in recent if w[3])
        return {
            "rps": len(recent) / horizon,
            "ok_ratio": (sum(1 for w in recent if w[1]) / len(recent)) if recent else None,
            "p95_ms": lat[int(0.95 * (len(lat) - 1))] if lat else None,
            "per_worker": {k: v / horizon for k, v in per_worker.items()},
        }


# --------------------------------------------------------------------------
# Autoscaler and shared state.
# --------------------------------------------------------------------------
class Bench:
    def __init__(self):
        self.docker = Docker()
        self.prom = Prometheus()
        self.load = LoadGenerator()
        self.scaler = {"mode": "auto", "min": 1, "max": 12, "target_rps": 60, "cooldown": 30, "replicas": 2}
        self.desired = 1
        self.below_since = None
        self.containers = {}  # id -> info
        self.draining = set()
        self.cpu_prev = {}
        self.events = collections.deque(maxlen=80)
        self.history = collections.deque(maxlen=HISTORY_POINTS)
        self.last_action = ""
        self.subscribers = set()
        self.lock = asyncio.Lock()

    def event(self, kind, text):
        self.events.append({"t": now(), "kind": kind, "text": text})

    # --- containers ---
    async def refresh_containers(self):
        seen = {}
        for c in await self.docker.workers():
            cid = c["Id"]
            status = c.get("Status", "")
            if cid in self.draining:
                state = "drain"
            elif c["State"] != "running":
                state = c["State"]
            elif "(healthy)" in status:
                state = "pret"
            elif "unhealthy" in status:
                state = "malade"
            else:
                state = "demarrage"
            old = self.containers.get(cid, {})
            seen[cid] = {
                "id": cid[:12], "full_id": cid, "name": c["Names"][0].lstrip("/"),
                "state": state, "created": c["Created"],
                "cpu": old.get("cpu"), "mem_mb": old.get("mem_mb"),
            }
        self.draining &= set(seen)
        self.containers = seen

    async def refresh_stats(self):
        async def one(cid):
            try:
                s = await self.docker.stats(cid)
            except Exception:  # noqa: BLE001 - container just went away
                return
            if not s or cid not in self.containers:
                return
            usage = s.get("cpu_stats", {}).get("cpu_usage", {}).get("total_usage")
            mem = s.get("memory_stats", {})
            t = now()
            if usage is not None:
                prev = self.cpu_prev.get(cid)
                if prev:
                    self.containers[cid]["cpu"] = round(100 * (usage - prev[1]) / 1e9 / max(t - prev[0], 0.1), 1)
                self.cpu_prev[cid] = (t, usage)
            if "usage" in mem:
                inactive = mem.get("stats", {}).get("inactive_file", 0)
                self.containers[cid]["mem_mb"] = round((mem["usage"] - inactive) / 1048576, 1)

        await asyncio.gather(*(one(cid) for cid, c in self.containers.items() if c["state"] != "exited"))
        self.cpu_prev = {k: v for k, v in self.cpu_prev.items() if k in self.containers}

    def active(self):
        return [c for c in self.containers.values() if c["state"] in ("demarrage", "pret", "malade")]

    async def scale_to(self, n, why):
        n = clamp(n, 0, CAP_REPLICAS)
        active = sorted(self.active(), key=lambda c: c["created"])
        if n > len(active):
            results = await asyncio.gather(*(self.docker.create_worker() for _ in range(n - len(active))),
                                           return_exceptions=True)
            names = [r[1] for r in results if not isinstance(r, Exception)]
            errors = [str(r) for r in results if isinstance(r, Exception)]
            if names:
                self.event("scale_up", f"{len(active)} → {len(active) + len(names)} réplicas ({why}) : {', '.join(names)}")
            for e in errors:
                self.event("erreur", e[:200])
        elif n < len(active):
            victims = active[n:][::-1]  # newest first
            for c in victims:
                self.draining.add(c["full_id"])
                asyncio.create_task(self._stop(c))
            self.event("scale_down", f"{len(active)} → {n} réplicas ({why}) : drain de {', '.join(c['name'] for c in victims)}")
        else:
            return
        self.last_action = f"{len(active)} → {n} ({why})"
        await self.refresh_containers()

    async def _stop(self, c):
        try:
            await self.docker.stop(c["full_id"])
        except Exception as e:  # noqa: BLE001
            self.event("erreur", f"arrêt de {c['name']} : {e}"[:200])

    async def autoscale(self):
        s = self.scaler
        current = len(self.active())
        if s["mode"] == "manuel":
            self.desired = clamp(s["replicas"], 0, CAP_REPLICAS)
            self.below_since = None
            if self.desired != current:
                await self.scale_to(self.desired, "mode manuel")
            return
        # Prometheus reachable but no series (Traefik restarted, no request yet):
        # no demand. Prometheus unreachable: no measure, keep the replicas.
        rps = (self.prom.values["rps"] or 0.0) if self.prom.ok else None
        if rps is None:
            self.desired = max(current, s["min"])
            if current < s["min"]:
                await self.scale_to(s["min"], "minimum")
            return
        self.desired = clamp(math.ceil(rps / s["target_rps"]), s["min"], s["max"])
        if self.desired > current:
            self.below_since = None
            await self.scale_to(self.desired, f"{rps:.0f} req/s reçues (Prometheus)")
        elif self.desired < current:
            self.below_since = self.below_since or now()
            if now() - self.below_since >= s["cooldown"]:
                self.below_since = None
                await self.scale_to(self.desired, f"{rps:.0f} req/s depuis {s['cooldown']} s")
        else:
            self.below_since = None

    async def guard(self):
        avail = self.prom.values["host_mem_avail"]
        if self.load.running and avail is not None and avail < HOST_MEMORY_MIN:
            await self.load.stop(f"RAM libre du node {avail:.0%} < {HOST_MEMORY_MIN:.0%}")
            self.event("garde", f"charge stoppée : RAM disponible du node à {avail:.0%}")

    # --- loops ---
    async def loop_events(self):
        labels = {"start": ("start", "démarré"), "health_status: healthy": ("pret", "prêt (healthcheck OK), entre dans Traefik"),
                  "health_status: unhealthy": ("drain", "healthcheck en échec, sort de Traefik"),
                  "kill": ("stop", "SIGTERM reçu, drain"), "die": ("stop", "arrêté"), "destroy": ("destroy", "supprimé")}
        while True:
            try:
                async for ev in self.docker.events():
                    action = ev.get("Action", "")
                    if action in labels:
                        kind, text = labels[action]
                        name = ev.get("Actor", {}).get("Attributes", {}).get("name", "?")
                        self.event(kind, f"{name} : {text}")
                        await self.refresh_containers()
            except Exception as e:  # noqa: BLE001 - reconnect
                self.event("erreur", f"flux d'événements Docker : {e}"[:200])
                await asyncio.sleep(2)

    async def loop_control(self):
        tick = 0
        while True:
            try:
                await self.prom.poll()
                async with self.lock:
                    await self.refresh_containers()
                    await self.guard()
                    if tick % 2 == 0:  # decide every 4 s
                        await self.autoscale()
                await self.refresh_stats()
                self.snapshot_history()
            except Exception as e:  # noqa: BLE001
                self.event("erreur", f"boucle de contrôle : {e}"[:200])
            tick += 1
            await asyncio.sleep(2)

    def snapshot_history(self):
        v, cs = self.prom.values, self.load.client_stats()
        self.history.append({
            "t": round(now(), 1), "target": round(self.load.target, 1), "client_rps": round(cs["rps"], 1),
            "rps": v["rps"], "ok_rps": v["ok_rps"], "err_rps": v["err_rps"], "p95_ms": v["p95_ms"], "client_p95_ms": cs["p95_ms"],
            "ready": sum(1 for c in self.containers.values() if c["state"] == "pret"),
            "replicas": len(self.active()), "desired": self.desired,
            "ct_cpu": v["ct_cpu"], "ct_mem": v["ct_mem"],
        })

    def state(self, full=False):
        cs = self.load.client_stats()
        st = {
            "t": now(),
            "containers": sorted(self.containers.values(), key=lambda c: c["created"]),
            "per_worker_rps": cs["per_worker"],
            "prom": {"ok": self.prom.ok, "error": self.prom.error, "updated": self.prom.updated, **self.prom.values},
            "client": {k: v for k, v in cs.items() if k != "per_worker"},
            "load": {"running": self.load.running, "params": self.load.params, "target": round(self.load.target, 1),
                     "elapsed": round(now() - self.load.started, 1) if self.load.running else None,
                     "inflight": self.load.inflight, "totals": dict(self.load.totals), "stop_reason": self.load.stop_reason},
            "scaler": {**self.scaler, "desired": self.desired, "last_action": self.last_action,
                       "below_since": self.below_since},
            "caps": {"replicas": CAP_REPLICAS, "rps": CAP_RPS, "duration": CAP_DURATION, "host_mem_min": HOST_MEMORY_MIN,
                     "worker_cpus": WORKER_CPUS, "worker_memory_mb": WORKER_MEMORY_MB,
                     "worker_overhead_ms": WORKER_OVERHEAD_MS},
            "events": list(self.events)[-40:],
            "last": self.history[-1] if self.history else None,
        }
        if full:
            st["history"] = list(self.history)
        return st


# --------------------------------------------------------------------------
# HTTP API and page.
# --------------------------------------------------------------------------
def check_auth(request):
    if not AUTH_PASSWORD:
        return False
    header = request.headers.get("Authorization", "")
    if not header.startswith("Basic "):
        return False
    try:
        user, _, pwd = base64.b64decode(header[6:]).decode().partition(":")
    except Exception:  # noqa: BLE001
        return False
    return hmac.compare_digest(user, AUTH_USER) & hmac.compare_digest(pwd, AUTH_PASSWORD)


@web.middleware
async def security(request, handler):
    if request.path != "/healthz":
        if not check_auth(request):
            return web.Response(status=401, text="authentification requise",
                                headers={"WWW-Authenticate": 'Basic realm="NexiCloud stress", charset="UTF-8"'})
        # Cross-site forms cannot send JSON without a CORS preflight (refused).
        if request.method == "POST" and request.content_type != "application/json":
            return web.json_response({"error": "Content-Type application/json attendu"}, status=415)
    resp = await handler(request)
    resp.headers.setdefault("X-Content-Type-Options", "nosniff")
    resp.headers.setdefault("X-Frame-Options", "DENY")
    resp.headers.setdefault("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'")
    return resp


def num(body, key, lo, hi, cast=int):
    try:
        return clamp(cast(body[key]), lo, hi)
    except (KeyError, TypeError, ValueError) as exc:
        raise web.HTTPBadRequest(text=json.dumps({"error": f"{key} invalide"}), content_type="application/json") from exc


async def index(_):
    return web.FileResponse(STATIC / "index.html")


async def healthz(request):
    b = request.app["bench"]
    return web.json_response({"status": "ok", "prometheus": b.prom.ok, "replicas": len(b.active())})


async def api_state(request):
    return web.json_response(request.app["bench"].state(full=True))


async def api_stream(request):
    b = request.app["bench"]
    resp = web.StreamResponse(headers={"Content-Type": "text/event-stream", "Cache-Control": "no-cache",
                                       "X-Accel-Buffering": "no"})
    await resp.prepare(request)
    try:
        while True:
            await resp.write(f"data: {json.dumps(b.state())}\n\n".encode())
            await asyncio.sleep(1)
    except (ConnectionResetError, asyncio.CancelledError):
        pass
    return resp


async def api_load(request):
    b, body = request.app["bench"], await request.json()
    profile = body.get("profile")
    if profile not in PROFILES:
        raise web.HTTPBadRequest(text=json.dumps({"error": "profil inconnu"}), content_type="application/json")
    avail = b.prom.values["host_mem_avail"]
    if avail is not None and avail < HOST_MEMORY_MIN:
        return web.json_response({"error": f"RAM disponible du node à {avail:.0%} : test refusé"}, status=409)
    params = {"profile": profile, "rps": num(body, "rps", 1, CAP_RPS), "duration": num(body, "duration", 10, CAP_DURATION),
              "work_ms": num(body, "work_ms", 0, 200)}
    await b.load.start(params)
    b.event("charge", f"test lancé : {profile}, {params['rps']} req/s max, {params['duration']} s, {params['work_ms']} ms CPU/requête")
    return web.json_response(b.state())


async def api_load_stop(request):
    b = request.app["bench"]
    was = b.load.running
    await b.load.stop("arrêté à la main")
    if was:
        b.event("charge", "test arrêté à la main")
    return web.json_response(b.state())


async def api_scaler(request):
    b, body = request.app["bench"], await request.json()
    s = dict(b.scaler)
    if "mode" in body:
        if body["mode"] not in ("auto", "manuel"):
            raise web.HTTPBadRequest(text=json.dumps({"error": "mode invalide"}), content_type="application/json")
        s["mode"] = body["mode"]
    for key, lo, hi in (("min", 0, CAP_REPLICAS), ("max", 1, CAP_REPLICAS), ("target_rps", 1, 500),
                        ("cooldown", 5, 600), ("replicas", 0, CAP_REPLICAS)):
        if key in body:
            s[key] = num(body, key, lo, hi)
    if s["min"] > s["max"]:
        s["min"] = s["max"]
    b.scaler = s
    b.event("reglage", "autoscaler : " + ", ".join(f"{k}={v}" for k, v in s.items()))
    async with b.lock:
        await b.autoscale()
    return web.json_response(b.state())


async def on_startup(app):
    b = Bench()
    app["bench"] = b
    b.event("demarrage", "console démarrée")
    app["tasks"] = [asyncio.create_task(b.loop_events()), asyncio.create_task(b.loop_control())]


async def on_cleanup(app):
    for t in app["tasks"]:
        t.cancel()
    b = app["bench"]
    await b.load.stop()
    for s in (b.docker.session, b.prom.session, b.load.session):
        if s:
            await s.close()


def main():
    app = web.Application(middlewares=[security])
    app.add_routes([
        web.get("/", index), web.get("/healthz", healthz), web.get("/api/state", api_state),
        web.get("/api/stream", api_stream), web.post("/api/load", api_load),
        web.post("/api/load/stop", api_load_stop), web.post("/api/scaler", api_scaler),
    ])
    app.on_startup.append(on_startup)
    app.on_cleanup.append(on_cleanup)
    web.run_app(app, host="0.0.0.0", port=8000, access_log=None)


if __name__ == "__main__":
    main()
