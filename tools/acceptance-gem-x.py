"""What a client sees of GEM-X on a running Gaea: acceptance-gem-x.py <engine url> <part> <out dir> (acceptance-gem-x.sh starts it)"""
import ctypes, json, math, os, struct, subprocess, sys, threading, time, urllib.error, urllib.request
from pathlib import Path

URL, PART, OUT = sys.argv[1], sys.argv[2], Path(sys.argv[3])
T, CLI, INPROC, MODELS = Path(os.environ["TRIAL"]), os.environ["CLI"], os.environ["INPROC"], Path(os.environ["MODELS"])
HEAD, SPDX = {"MES-Version": "0.1", "Content-Type": "application/json"}, "LicenseRef-NVIDIA-Open-Model"
FOV = 2 * math.degrees(math.atan(16 / 9 * math.tan(math.radians(17.5))))   # the films' camera: 35 degrees up and down, 16:9
CLIPS, MADE, LONG = T / "real/clips", T / "step6/made", T / "step4/long"
STAGES = ["track", "points", "features", "motion", "export"]

def http(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    try:
        with urllib.request.urlopen(urllib.request.Request(URL + path, data, HEAD, method=method), timeout=120) as r: return r.status, r.read()
    except urllib.error.HTTPError as e: return e.code, e.read()

def check(name, ok, note=""):
    print(("PASS  " if ok else "FAIL  ") + name + (f" ({note})" if note else ""), flush=True); return ok

def watch(id, seen):
    """The job's events as they arrive: (arrival time, type, data)."""
    with urllib.request.urlopen(urllib.request.Request(f"{URL}/mes/v0/jobs/{id}/events", headers={"MES-Version": "0.1", "Accept": "text/event-stream"}), timeout=900) as r:
        for line in r:
            if line.startswith(b"data:"):
                e = json.loads(line[5:]); seen.append((time.time(), e["type"], e.get("data", {})))
                if e["type"] in ("job.output_ready", "job.ended"): return

def submit(video, media="video/mp4", accepted=True, **params):
    raw = video if isinstance(video, bytes) else Path(video).read_bytes()
    with urllib.request.urlopen(urllib.request.Request(URL + "/mes/v0/uploads", raw, HEAD | {"Content-Type": media}, method="POST")) as up: upload = json.load(up)["upload_id"]
    body = {"operation": "motion.capture", "model": "gem-x", "inputs": {"video": {"upload": upload}}, "params": params} | ({"policy": {"accepted": [SPDX]}} if accepted else {})
    status, raw = http("POST", "/mes/v0/jobs", body); j = json.loads(raw)
    return (j.get("error", j) | {"status": status}) if status >= 400 else j

def job(video, events=None, **more):
    j = submit(video, **more)
    if "status" in j: return j
    if events is not None: w = threading.Thread(target=watch, args=(j["id"], events)); w.start()
    while j["state"] not in ("holding", "purged"): j = json.loads(http("GET", f"/mes/v0/jobs/{j['id']}?wait=10")[1])
    if events is not None: w.join(5); (OUT / f"events-{j['id']}.json").write_text(json.dumps(events))
    return j

def output(j, name): return next((o for o in j["result"]["outputs"] if o["name"] == name), None)
def codes(j): return [w["code"] for w in j.get("warnings", [])]
def error(j): e = j.get("error") or j; return tuple(e.get(k) for k in ("code", "reason", "param")), e.get("message", "")

def glb(raw):
    n = struct.unpack("<I", raw[12:16])[0]; return json.loads(raw[20:20 + n]), raw[28 + n:].rstrip(b"\0")
def clip(j, name):
    raw = http("GET", output(j, "motion")["href"])[1]; (OUT / f"{name}.vrma").write_bytes(raw); return glb(raw)
def same(a, b): return a[1] == b[1] and all(a[0].get(k) == b[0].get(k) for k in ("animations", "accessors", "bufferViews"))

def reference(videos, folder, **params):
    """The same videos through gem-x-inproc, without Gaea."""
    r = subprocess.run([INPROC, "--models-root", MODELS, "--out", OUT / folder, "--params", json.dumps(params), *map(str, videos)], capture_output=True, text=True)
    (OUT / f"{folder}.log").write_text(r.stdout + r.stderr)
    return {v.stem: glb((OUT / folder / v.stem / "motion.vrma").read_bytes()) for v in videos}

def worker():
    """The worker's process and the most memory it ever had, in GB (phys_footprint)."""
    pids = subprocess.run(["pgrep", "-f", "gem-x.gaeaplugin/Contents/MacOS/gaea-gem-x-worker"], capture_output=True, text=True).stdout.split()
    mine = [p for p in pids if os.environ["GAEA_HOME"] in subprocess.run(["ps", "-o", "command=", "-p", p], capture_output=True, text=True).stdout]
    if len(mine) != 1: return None, None
    b = (ctypes.c_uint64 * 60)(); ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(int(mine[0]), 4, b)
    return mine[0], b[2 + 28] / 1e9   # rusage_info_v4.ri_lifetime_max_phys_footprint, after the 16-byte uuid

def cancel(j):
    """Cancels a job. Seconds until the client is told, and until the worker itself has stopped, from the session Gaea writes down."""
    at = time.time(); http("DELETE", f"/mes/v0/jobs/{j['id']}"); told = time.time() - at
    while time.time() - at < 20:
        log = max(Path(os.environ["GAEA_HOME"], "Logs/sessions").glob("*.gpp"), key=lambda p: p.stat().st_mtime).read_text(errors="replace")
        if any(l.startswith("W ") and '"code":"cancelled"' in l and j["id"] in l for l in log.splitlines()[-400:]): return told, time.time() - at
        time.sleep(0.005)
    return told, math.inf

def bar(name, events, fair=True):
    """One bar from 0 to 1: never backwards, no silence over 3 s, no stage over twice its fair share of the bar."""
    p = [(t, d["phase"], d.get("fraction")) for t, k, d in events if k == "job.progress" and d.get("phase") in STAGES]
    f = [x[2] for x in p]; order = [s for i, (_, s, _) in enumerate(p) if i == 0 or s != p[i - 1][1]]
    end = max(t for t, k, _ in events if k in ("job.output_ready", "job.ended")); times = [t for t, _, _ in p] + [end]
    silence = max(b - a for a, b in zip(times, times[1:]))
    check(f"{name}: one bar from 0 to 1, never backwards", None not in f and all(a <= b for a, b in zip(f, f[1:])) and f[0] < 0.05 and f[-1] > 0.98, f"{len(f)} reports, {f[0]:.3f} to {f[-1]:.3f}")
    check(f"{name}: in Motion's stages, in order", order == [s for s in STAGES if s in order] and set(STAGES[:4]) <= set(order), ", ".join(order))
    check(f"{name}: never silent for more than 3 s", silence < 3, f"{silence:.2f} s at most")
    if fair:
        spans = {s: ([x[0] for x in p if x[1] == s], [x[2] for x in p if x[1] == s]) for s in STAGES[:4]}; starts = [spans[s][0][0] for s in STAGES[:4]] + [end]; at = [spans[s][1][0] for s in STAGES[:4]] + [1]
        share = {s: ((at[i + 1] - at[i]), (starts[i + 1] - starts[i]) / (end - starts[0])) for i, s in enumerate(STAGES[:4])}
        check(f"{name}: no stage has over twice its fair share of the bar", all(b <= max(2 * t, 0.02) for b, t in share.values()), "; ".join(f"{s} {b:.0%} of the bar, {t:.0%} of the time" for s, (b, t) in share.items()))

def first():
    offered = lambda: {m["id"]: m for o in json.loads(http("GET", "/mes/v0/operations")[1])["operations"] if o["operation"] == "motion.capture" for m in o["models"]}
    j = submit(T / "films/walk.mp4"); check("before the operator turns it on, a request naming it is refused", 400 <= j.get("status", 0) < 500, f"{j.get('status')} {error(j)[0][0]}: {error(j)[1]}")
    print("      " + subprocess.run([CLI, "models", "enable", "gem-x"], capture_output=True, text=True).stdout.strip().replace("\n", "\n      "))
    m = offered().get("gem-x"); (OUT / "offer.json").write_text(json.dumps(m, indent=1)); l = (m or {}).get("license", {})
    check("turned on, it is offered with its terms", l.get("spdx") == SPDX and l.get("user_accept_required") is True and "Built with DINOv3" in l.get("notice", "") and "SAM License" in l.get("notice", ""), json.dumps(l)[:200])
    j = submit(T / "films/walk.mp4", accepted=False); check("a request that hasn't accepted the terms is refused", error(j)[0][:2] == ("policy_unmet", "terms_not_accepted"), f"{j.get('status')} {error(j)[1]}")
    check("nothing has been downloaded yet", not list(MODELS.glob("models--nvidia--GEM-X/**/*.pth")) and not list(MODELS.glob("models--nvidia--GEM-X/**/*.safetensors")))
    ev = []; at = time.time(); j = job(T / "films/walk.mp4", ev, fov_x_deg=FOV); took = time.time() - at
    quiet = [t for t, _, _ in ev]; print(f"      the longest without a word: {max(b - a for a, b in zip(quiet, quiet[1:])):.1f} s")
    ok = check("the first request downloads, converts and runs", j.get("outcome") == "succeeded", f"{took:.0f} s" if j.get("outcome") == "succeeded" else json.dumps(j.get("error", j))[:400])
    said = []
    for t, k, d in ev:
        what = d.get("state") or d.get("phase") or d.get("stage") if k in ("job.state", "job.progress") else k
        if not said or said[-1][1] != what: said.append((t, what, d.get("message", "")))
    print("      " + "; ".join(f"{t - at:.0f} s {w}" + (f" ({m})" if m else "") for t, w, m in said))
    if ok: print("      " + json.dumps({"motion": output(j, "motion"), "effective": j["result"]["effective"], "warnings": codes(j), "provenance": j["result"].get("provenance")})[:1500])
    files = sorted((str(p.relative_to(MODELS)), p.stat().st_size) for p in MODELS.rglob("*") if p.is_file() and not p.is_symlink() and p.stat().st_size > 1e6)
    check("the models folder has NVIDIA's files and the conversion, and nothing else that is big", bool(files) and all(f.startswith("models--nvidia--GEM-X/") for f, _ in files), f"{sum(s for _, s in files) / 1e9:.1f} GB in {len(files)} files")
    if ok:
        g, _ = clip(j, "walk"); a = g["asset"]; print("      " + json.dumps(a)); mes = a["extras"]["mes"]
        check("the clip says it is AI-generated by GEM-X, and carries NVIDIA's and DINOv3's credit", mes["ai_generated"] is True and "GEM-X" in mes["model"] and "Licensed by NVIDIA Corporation" in a.get("copyright", "") and "Built with DINOv3" in a.get("copyright", ""))
        check("no fingers, eyes or jaw", not [b for b in g["extensions"]["VRMC_vrm_animation"]["humanoid"]["humanBones"] if any(x in b.lower() for x in ("thumb", "index", "middle", "ring", "little", "eye", "jaw"))])

def asks():
    refs = reference([CLIPS / "r16.mp4"], "ref-plain") | {"part": reference([CLIPS / "r16.mp4"], "ref-part", start_s=1, end_s=3)["r16"], "wide": reference([CLIPS / "r16.mp4"], "ref-fov", fov_x_deg=60)["r16"], "point": reference([CLIPS / "r28.mp4"], "ref-point", subject={"x": 0.79, "y": 0.58})["r28"], "r28": reference([CLIPS / "r28.mp4"], "ref-several")["r28"]}
    ev = []; j = job(CLIPS / "r16.mp4", ev); plain = clip(j, "plain"); eff = j["result"]["effective"]; o = output(j, "motion"); c = output(j, "contacts")
    check("a plain request: the same clip as without Gaea, no warnings", same(plain, refs["r16"]) and not codes(j), json.dumps(eff))
    check("its facts agree with the file", o["frames"] == plain[0]["accessors"][plain[0]["animations"][0]["samplers"][0]["input"]]["count"] == 150 and abs(o["duration_s"] - 5) < 0.05, f"{o['frames']} frames, {o['fps']} a second, {o['duration_s']} s, {o['bones'] if isinstance(o.get('bones'), int) else len(o.get('bones') or [])} bones")
    check("contacts come with the clip's frames", (c or {}).get("value", {}).get("frames") == 150)
    bar("5 s", ev)
    j = job(CLIPS / "r16.mp4", start_s=1, end_s=3); check("start_s and end_s: the part from 1 to 3 s", same(clip(j, "part"), refs["part"]) and abs(output(j, "motion")["duration_s"] - 2) < 0.05 and (j["result"]["effective"]["start_s"], j["result"]["effective"]["end_s"]) == (1, 3))
    j = job(CLIPS / "r16.mp4", fov_x_deg=60); wide = clip(j, "wide"); check("fov_x_deg: another lens, another clip", same(wide, refs["wide"]) and not same(wide, plain) and j["result"]["effective"]["fov_x_deg"] == 60)
    j = job(CLIPS / "r16.mp4", camera="still"); check("camera: still", same(clip(j, "still"), plain) and j["result"]["effective"]["camera"] == "still")
    j = job(CLIPS / "r28.mp4"); one = clip(j, "several"); check("several people and nobody pointed at: the warning, and the same person as without Gaea", "several_people" in codes(j) and same(one, refs["r28"]), str(codes(j)))
    j = job(CLIPS / "r28.mp4", subject={"x": 0.79, "y": 0.58}); other = clip(j, "point"); check("subject: the bystander by the wall, and no such warning", same(other, refs["point"]) and not same(other, one) and "several_people" not in codes(j), str(codes(j)))
    j = job(LONG / "inandout.mp4", end_s=8); lost = j["result"]["effective"].get("lost", []) if j.get("result") else []; check("somebody who walks in after 3 s: person_lost, and when", "person_lost" in codes(j) and bool(lost) and lost[0]["start_s"] < 0.1 and 2.5 < lost[0]["end_s"] < 3.5, json.dumps([codes(j), lost]))
    j = job(T / "step8/cuts/joined/j01.mp4"); check("two shots joined: cut_found", "cut_found" in codes(j), json.dumps([w for w in j.get("warnings", []) if w["code"] == "cut_found"]) or json.dumps(j.get("error")))
def refusals():
    plain = clip(job(CLIPS / "r16.mp4"), "plain"); pid = worker()[0]
    j = job(MADE / "long.mp4", start_s=0, end_s=1); print("      a part of a 62-second video of a pattern: " + str(error(j)[0]) + " " + error(j)[1])
    for name, want, got in [
        ("nobody in the video", ("input_invalid", "person_not_found", "video"), lambda: job(MADE / "nobody.mp4")),
        ("pointing at an empty corner", ("input_invalid", "person_not_found", "subject"), lambda: job(CLIPS / "r16.mp4", subject={"x": 0.02, "y": 0.02})),
        ("62 seconds, whole", ("out_of_limits", None, None), lambda: job(MADE / "long.mp4")),
        ("a part that ends past the video", ("out_of_limits", None, "end_s"), lambda: job(CLIPS / "r16.mp4", start_s=4, end_s=9)),
        ("a part that starts past the video", ("out_of_limits", None, "start_s"), lambda: job(CLIPS / "r16.mp4", start_s=7)),
        ("a camera that moves", ("unsupported_parameter", None, "camera"), lambda: job(CLIPS / "r16.mp4", camera="free")),
        ("a lens of 200 degrees", (None, None, "fov_x_deg"), lambda: job(CLIPS / "r16.mp4", fov_x_deg=200)),
        ("a lens of half a degree, which MES allows and GEM-X can't use", ("out_of_limits", None, "fov_x_deg"), lambda: job(CLIPS / "r16.mp4", fov_x_deg=0.5)),
        ("a part of one picture", ("invalid_request", None, None), lambda: job(CLIPS / "r16.mp4", start_s=1, end_s=1.03)),
        ("something that isn't a video", ("input_invalid", None, None), lambda: job(b"not a video at all" * 100)),
    ]:
        j = got(); e, say = error(j); check(f"refused: {name}", j.get("outcome") != "succeeded" and all(w is None or w == x for w, x in zip(want, e)) and e[0] != "engine_error" and "GEM-X: GEM-X" not in say, f"{e}: {say}")
    j = job(CLIPS / "r16.mp4"); check("after all that, the same worker gives the same clip", same(clip(j, "after"), plain) and worker()[0] == pid)
    for stage in STAGES[:3]:
        ev = []; j = submit(CLIPS / "r16.mp4"); w = threading.Thread(target=watch, args=(j["id"], ev)); w.start()
        while not any(k == "job.progress" and d.get("phase") == stage for _, k, d in ev): time.sleep(0.01)
        told, stopped = cancel(j); w.join(10); j = json.loads(http("GET", f"/mes/v0/jobs/{j['id']}")[1])
        check(f"cancelled during {stage}: the worker stops within 1 s", j.get("outcome") == "cancelled" and stopped < 1, f"the client is told after {told:.2f} s, the worker has stopped after {stopped:.2f}")
    j = job(CLIPS / "r16.mp4"); check("and the next one gives the same clip, from the same worker", same(clip(j, "after-cancel"), plain) and worker()[0] == pid)

def same_part():
    films, real = sorted((T / "films").glob("*.mp4")) + sorted((T / "films2").glob("*.mp4")), sorted(CLIPS.glob("*.mp4"))
    refs = reference(films, "ref-films", fov_x_deg=FOV) | reference(real, "ref-real"); bad, went = [], []
    for v in films + real:
        at = time.time(); j = job(v, **({"fov_x_deg": FOV} if v in films else {})); went.append(time.time() - at)
        if j.get("outcome") != "succeeded" or not same(clip(j, v.stem), refs[v.stem]): bad.append(v.stem)
    check(f"the {len(films)} films and {len(real)} real clips give the same numbers as without Gaea", not bad, f"{sum(went):.0f} s; different: {bad or 'none'}")

def minute():
    ev = []; at = time.time(); j = job(LONG / "minute.mp4", ev); took = time.time() - at
    ran = [t for t, k, d in ev if k == "job.state" and d.get("state") == "running"]; peak = worker()[1]
    check("a minute of 1080p video, whole", j.get("outcome") == "succeeded" and abs(output(j, "motion")["duration_s"] - 59.96) < 0.1, f"{took:.1f} s from asking to having it, {took / 59.96:.2f} s for each second; warnings {codes(j)}" if j.get("result") else json.dumps(j.get("error", j))[:300])
    check("in no more than 1.4 s for each second of video", took / 59.96 <= 1.4, f"{took / 59.96:.2f}")
    check("in no more than the 4.8 GB it declares", peak is not None and peak <= 4.8, f"{peak:.2f} GB at most" if peak else "no worker found")
    bar("a minute", ev)
    ev = []; j = submit(LONG / "minute.mp4"); w = threading.Thread(target=watch, args=(j["id"], ev)); w.start()
    while not any(k == "job.progress" and d.get("phase") == "points" and d.get("fraction", 0) > 0.2 for _, k, d in ev): time.sleep(0.01)
    told, stopped = cancel(j); w.join(10); j = json.loads(http("GET", f"/mes/v0/jobs/{j['id']}")[1])
    check("cancelled in the middle of it: the worker stops within 1 s", j.get("outcome") == "cancelled" and stopped < 1, f"the client is told after {told:.2f} s, the worker has stopped after {stopped:.2f}")

{"first": first, "asks": asks, "refusals": refusals, "same": same_part, "minute": minute}[PART]()
