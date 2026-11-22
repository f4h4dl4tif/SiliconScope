# SiliconScope — Product & Technical Specification

> An Apple Silicon performance observatory. Free and open source (MIT).
> Status: v0.1 (MVP) — spec date 2026-11-20

---

## 1. Product summary

SiliconScope lives in the macOS menu bar and continuously measures what an Apple Silicon Mac is doing:
CPU (split by performance and efficiency cores), GPU, memory pressure, per-rail power (CPU / GPU / ANE / DRAM),
thermal state, and per-application resource consumption. Every sample is stored locally for 30 days so users can
look back at *what happened* — not just what is happening now.

**Customers:** Mac power users and developers (Apple-platform, backend/web, ML/local-LLM, game/Metal).

**Principles**

1. **Measure, don't guess.** Show real counters from the kernel and SoC, label units, never invent scores.
2. **Cheap to run.** An observer that costs a lot distorts what it observes. Budget: < 0.5 % average CPU, < 60 MB RAM.
3. **Private by default.** No telemetry, no network access, no accounts. History never leaves the Mac.
4. **No admin rights required** for anything in the MVP. Root-only diagnostics come later via an *opt-in* helper.
5. **Open.** Every metric's source API is documented (§6) so users can verify numbers.

---

## 2. Decisions (from product Q&A)

| Topic | Decision | Consequence |
|---|---|---|
| Distribution | Direct download, Developer ID–signed + notarized (Sparkle updates, later) | Unsandboxed main app; private frameworks (IOReport, IORegistry, SMC) allowed |
| Root helper | Optional, opt-in (v3) | MVP runs entirely as the user |
| Personas | All four | Roadmap (§9) has a track for each |
| Business model | Free & open source (MIT) | No paywall; "advanced" = roadmap, not a paid tier |
| History | 30 days, full detail, no downsampling on disk | See storage budget §5.3 |
| Sync | Local only | SQLite in Application Support; CSV export |
| Platform | Apple Silicon only, macOS 14 Sonoma+ | Swift Charts, `SMAppService`, `NSHostingController` scene bridging; no Intel paths |
| Extras in MVP | WidgetKit widgets | Widget extension + shared snapshot file |
| Deferred | CLI, Prometheus endpoint, Shortcuts/App Intents | Engine is a separate library so these can reuse it |

---

## 3. MVP scope (v0.1)

### 3.1 Menu-bar item
- Compact label with user-selectable metrics: **CPU %**, **GPU %**, **Memory %** (pressure marked "!" / "!!"), **Power W**.
- Refresh interval 1 / 2 / 3 / 5 / 10 s (default 3 s); values are averaged over the interval.
- Monospaced digits so the label doesn't jitter.

### 3.2 Menu-bar popover
- Four live tiles with 2-minute sparklines: CPU (total + P/E split), GPU, Memory (used / total, pressure, swap), Power (total + per-rail).
- Thermal state badge (Nominal / Fair / Serious / Critical).
- **Top processes** list (top 6) sortable by CPU, Memory, or Energy; shows app icon when the process belongs to an app.
- Buttons: *Open History…*, *Settings…*, *Quit*.

### 3.3 History window
- Time range picker: 1 h · 6 h · 24 h · 7 d · 30 d.
- Charts (Swift Charts), all sharing a hover cursor:
  1. CPU utilisation — total, P-cores, E-cores
  2. GPU utilisation
  3. Memory — used vs. total, compressed, swap; background bands for pressure level
  4. Power — stacked area: CPU, GPU, ANE, DRAM (watts)
- **Process table** for the selected range: avg CPU %, peak memory, total energy (Wh), avg GPU %, idle wakeups/s.
- Export visible range as CSV.

### 3.4 Settings
- Menu-bar metrics to show.
- Launch at login (`SMAppService.mainApp`).
- Data: database size, "Reveal in Finder", "Delete all history".

### 3.5 Widgets (WidgetKit, small + medium)
- Small: CPU / GPU / Memory / Power numbers.
- Medium: same + last-hour CPU and power sparklines.
- Refreshed by the app via `WidgetCenter.reloadAllTimelines()` at most every 5 minutes (WidgetKit budget); widgets are
  "recent", not live — live data is the menu bar's job.

### 3.6 Explicitly not in MVP
Battery health, power assertions, SMC temperatures/fans, CPU/GPU frequency, network I/O, alerts, recording sessions,
CLI, root helper. All are on the roadmap (§9).

---

## 4. Architecture

```
┌──────────────────────────────── SiliconScope.app (unsandboxed, LSUIElement) ───────────────────────────────┐
│                                                                                                             │
│  AppKit shell             NSStatusItem title · NSPopover · NSWindows hosting SwiftUI views                   │
│        ▲ @Observable                                                                                        │
│  LiveModel (MainActor)    ring buffers for sparklines, latest snapshot, top processes                        │
│        ▲                                                                                                    │
│  Sampler (background queue, 1 Hz tick)                                                                      │
│     ├─ CPUSampler        host_processor_info  + IODeviceTree cluster-type (P/E map)                         │
│     ├─ MemorySampler     host_statistics64(HOST_VM_INFO64) · sysctl vm.swapusage · memorystatus pressure     │
│     ├─ GPUSampler        IORegistry IOAccelerator "PerformanceStatistics"                                    │
│     ├─ PowerSampler      IOReport "Energy Model" group (dlopen /usr/lib/libIOReport.dylib)                  │
│     ├─ ThermalSampler    ProcessInfo.thermalState                                                           │
│     └─ ProcessSampler    proc_listallpids · proc_pid_rusage(RUSAGE_INFO_V6) · IOAccelerator client GPU time  │
│        │                                                                                                    │
│        ├──► HistoryStore (GRDB, WAL)   ~/Library/Application Support/SiliconScope/history.sqlite             │
│        └──► SnapshotWriter            ~/Library/Application Support/SiliconScope/widget-snapshot.json        │
└─────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
                                         │ read-only (sandbox temporary-exception)
                         ┌───────────────▼────────────────┐
                         │ SiliconScopeWidget.appex       │  sandboxed WidgetKit extension
                         └────────────────────────────────┘
```

### 4.1 Swift packages / targets

| Target | Kind | Contents |
|---|---|---|
| `SiliconScopeShared` | library | `WidgetSnapshot` model + path helpers. No dependencies; app-extension safe. |
| `SiliconScopeCore` | library | Samplers, sample models, `HistoryStore` (GRDB). Reusable by a future CLI / Prometheus exporter. |
| `SiliconScope` | executable | SwiftUI app (menu bar, history, settings). |
| `SiliconScopeWidget` | executable (`-application-extension`) | WidgetKit bundle, packaged as `.appex` by `build.sh`. |

Build: `swift build` + `build.sh` assembles the `.app` bundle (same pattern as other local projects). An Xcode project
can be added later for contributors; it is not required.

### 4.2 Threading
- One serial `DispatchQueue` ("sampler") runs the 1 Hz tick; all samplers are owned by and only touched on it.
- Results are published to `LiveModel` on the main actor.
- `HistoryStore` uses a `DatabasePool` (WAL): writes on the sampler queue (batched), reads from the UI concurrently.

---

## 5. Data model & storage

### 5.1 Sampling cadence

| Stream | Sampled | Persisted |
|---|---|---|
| System metrics (CPU, GPU, memory, power, thermal) | every 1 s (drives the live UI) | every 2 s (average of the 2 samples) |
| Per-process metrics | every 5 s | every 10 s — top 20 by CPU ∪ top 10 by memory ∪ top 10 by energy (deduplicated) |
| Widget snapshot | — | every 5 s (JSON, < 4 KB) |

### 5.2 Schema (SQLite via GRDB)

```sql
CREATE TABLE system_sample (
  ts            INTEGER PRIMARY KEY,   -- unix seconds
  cpu           REAL,                  -- 0…1 total utilisation
  cpu_p         REAL,                  -- 0…1 P-cluster
  cpu_e         REAL,                  -- 0…1 E-cluster
  gpu           REAL,                  -- 0…1, NULL if unavailable
  mem_used      INTEGER,               -- bytes (app + wired + compressed)
  mem_total     INTEGER,
  mem_compressed INTEGER,
  swap_used     INTEGER,
  pressure      INTEGER,               -- 1 normal · 2 warning · 4 critical
  cpu_w REAL, gpu_w REAL, ane_w REAL, dram_w REAL,   -- watts, NULL if IOReport unavailable
  thermal       INTEGER                -- ProcessInfo.ThermalState rawValue
) WITHOUT ROWID;

CREATE TABLE process (                 -- dictionary to avoid repeating names
  id        INTEGER PRIMARY KEY,
  name      TEXT NOT NULL,
  bundle_id TEXT,
  UNIQUE(name, bundle_id)
);

CREATE TABLE process_sample (
  ts        INTEGER NOT NULL,
  process_id INTEGER NOT NULL REFERENCES process(id),
  pid       INTEGER NOT NULL,
  cpu       REAL,      -- % of one core (Activity Monitor convention, may exceed 100)
  mem       INTEGER,   -- phys_footprint bytes
  power_w   REAL,      -- from ri_energy_nj delta
  gpu       REAL,      -- 0…1 of GPU time, NULL if unknown
  wakeups   REAL,      -- idle + interrupt wakeups per second
  PRIMARY KEY (ts, process_id, pid)
) WITHOUT ROWID;
CREATE INDEX process_sample_proc ON process_sample(process_id, ts);
```

### 5.3 Storage budget (30 days)

| Table | Rows / 30 d | ≈ Size |
|---|---|---|
| `system_sample` | 1.3 M | ~170 MB |
| `process_sample` | ~5–10 M (depends on how many distinct processes are "top") | ~200–350 MB |
| **Total** | | **~400–500 MB** |

Retention: rows older than 30 days are deleted hourly; `PRAGMA incremental_vacuum` reclaims space.

### 5.4 Chart queries
Queries bucket server-side to ≤ 720 points: `GROUP BY ts / :bucket` with `AVG()` (and `MAX()` for memory peak),
so a 30-day chart reads ~720 rows, not 1.3 M.

---

## 6. Metric definitions & sources

| Metric | Source | Definition / notes |
|---|---|---|
| CPU total / per core | `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` | Δ(user+system+nice) / Δ(all ticks) |
| P vs E cluster | `IODeviceTree:/cpus/cpuN` property `cluster-type` (`E`/`P`); fallback `hw.perflevel0/1.logicalcpu` | Cluster % = mean of its cores |
| Memory used | `host_statistics64(HOST_VM_INFO64)` | Activity Monitor formula: (internal − purgeable) + wired + compressor pages |
| Swap | `sysctl vm.swapusage` | |
| Memory pressure | `sysctl kern.memorystatus_vm_pressure_level` | 1 normal, 2 warning, 4 critical |
| GPU utilisation | IORegistry `IOAccelerator` → `PerformanceStatistics["Device Utilization %"]` | Instantaneous, averaged over the tick |
| System power | SMC key `PSTR` via AppleSMC user client (`SMCBridge` C target) | Whole-machine watts. Primary "Power" number |
| Per-rail power | IOReport group `Energy Model` (private, via `dlopen`) | Δenergy / Δt; channels *CPU Energy*, *GPU Energy*, *ANE*, *DRAM*. **macOS 27 finding:** only *GPU Energy* (nJ) still advances for unprivileged processes; the mJ rails are frozen. Rails are shown only after their counter is seen moving, otherwise "—". CPU/ANE/DRAM rails move to the v0.4 root helper (`powermetrics`) |
| Thermal state | `ProcessInfo.thermalState` | |
| Process CPU | `proc_pid_rusage` `ri_user_time + ri_system_time` | Values are **mach ticks** on Apple Silicon → convert with `mach_timebase_info` |
| Process memory | `ri_phys_footprint` | Same as Activity Monitor "Memory" |
| Process energy | `ri_energy_nj` (RUSAGE_INFO_V6) | Δnj / Δt → watts. Attributed estimate, not a measurement |
| Process GPU | IORegistry `AGXDeviceUserClient` children of `IOAccelerator`: `IOUserClientCreator` (pid) + `AppUsage[].accumulatedGPUTime` | Δns / Δt; best-effort, may be absent on some OS versions |
| Process wakeups | `ri_pkg_idle_wkups + ri_interrupt_wkups` | per second |

Processes owned by other users (root daemons) return `EPERM` from `proc_pid_rusage` and are skipped in the MVP;
the v3 root helper will cover them.

---

## 7. Non-functional requirements

| Requirement | Target |
|---|---|
| Average CPU of SiliconScope itself | < 0.5 % of one core with popover closed |
| Resident memory | < 60 MB |
| Launch to first metric | < 1 s |
| Graceful degradation | Any sampler that fails (e.g. IOReport missing on a future macOS) yields `nil` and its UI shows "—"; app never crashes |
| Accessibility | All tiles and charts have VoiceOver labels; colour is never the only signal (pressure also labelled) |
| Dark/light mode | Native colours throughout |

---

## 8. Distribution & security

- Developer ID signing, hardened runtime, notarization (`notarytool`), DMG. Sparkle 2 for updates (v0.2).
- Main app: **not** sandboxed (required for IOReport, proc_pid_rusage on other apps, IORegistry walking).
- Widget: sandboxed (WidgetKit requirement) with a read-only temporary-exception entitlement for
  `~/Library/Application Support/SiliconScope/`. (App Groups require a provisioning profile on macOS 15+; the file
  exception avoids that for local and Developer ID builds.)
- No network entitlement use; no analytics.

---

## 9. Roadmap — advanced diagnostics

### v0.2 — Depth
- CPU & GPU frequency / P-state residency (IOReport `CPU Stats`, `GPU Stats`)
- Throttle detection events (high utilisation + falling frequency or thermal state ≥ Serious)
- SoC temperatures & fan RPM (SMC / HID sensors)
- Battery: health, cycle count, charge/discharge W, adapter W
- Power assertions — "who's keeping my Mac awake"
- Responsible-process attribution (helpers → parent app)
- Alerts engine (rules like "process > 8 GB for 10 min", "swap storm")
- Sparkle updates, notarized DMG

### v0.3 — Developer tools
- **CLI** (`scope`): live stats, `scope run -- <cmd>` benchmarking (wall/CPU time, peak RSS, joules, throttle events), A/B compare
- **Recording sessions**: 100 ms sampling for a window; export Perfetto / Chrome Trace JSON
- **Build profiler**: groups `swift-frontend`, `clang`, `ld`, `rustc`, `node`, `gradle` into build sessions; core saturation, throttling, DerivedData size
- **Container/VM awareness**: Docker / OrbStack per-container stats; Virtualization.framework VMs
- Prometheus `/metrics` endpoint (localhost); Shortcuts / App Intents

### v0.4 — Expert
- Opt-in **root helper** (`SMAppService.daemon`): root processes, `fs_usage`-level file I/O, full `powermetrics`
- Hang / runaway capture: auto `sample`/`spindump` when a process stays hot
- **Signpost SDK** (Swift package) — app markers on the SiliconScope timeline
- Per-process network I/O
- Before/after comparisons (macOS update, app update)
- Background item auditor (launch agents/daemons with measured cost)
- ML track: ANE residency, GPU memory per process, sustained-load thermal profiles
- Metal track: GPU P-states per frame window, per-process GPU timeline

---

## 10. MVP implementation notes (2026-11-20)

- Verified on M4 Pro, macOS 27.2: CPU (12 cores, P/E split from device tree), memory + pressure + swap, GPU utilisation,
  system power (SMC), GPU rail power, per-process CPU / footprint / energy / wakeups, partial per-process GPU.
- Build needs the full Xcode toolchain (SwiftUI macro plugins aren't in the Command Line Tools); `build.sh` sets
  `DEVELOPER_DIR` automatically.
- **Overhead (measured with `proc_pid_rusage`, normal launch):** ~0.55–0.7 % of one core, 21 MB footprint, ~3 wakeups/s.
  Down from 3.1 % in the first build. What changed:
  - Menu bar is an AppKit `NSStatusItem` whose title is set only when the text changes, not a SwiftUI `MenuBarExtra`
    label (which re-rendered into a bitmap per display on every update): biggest single win.
  - IOReport subscribes to 4 channels instead of ~240 and is read every 5 s (SMC system power stays 1 Hz).
  - Engine updates are batched to the main thread every 2 s while the popover is closed (1 s while open), and the
    popover's state is only republished while it is visible.
  - Menu-bar refresh interval is a setting (1 / 2 / 3 / 5 / 10 s, default **3 s**); the title shows the average over
    the interval, and main-thread delivery follows the same cadence while the popover is closed. History recording
    is unaffected (always 2 s).
  - Steady-state measurement (90 s after launch, 60 s window, system ~80 % idle; instructions retired are
    load-independent): title frozen 0.48 % / 6.7 M instr/s · 3 s refresh 0.88 % / 13.6 M · 5 s refresh 0.77 % / 10.9 M.
    Each title update costs ~20 M instructions inside AppKit's status-item rendering, even with a constant-width
    title (figure-space padding) and fixed item length. The < 0.5 % target is therefore only met with a frozen or
    very slow title on a loaded system; on a quiet system the numbers are roughly half.
  - Process scans run every 10 s while the popover is closed (5 s while open).
  - Measuring note: the first ~60 s after launch include one-time process identity resolution; measure after that.
- **Power rail rules:** a rail is shown once its counter has moved; a rail that ever exceeds 1.5× system power is a
  batched counter and is dropped for the session (on macOS 27 this removes CPU/ANE/DRAM and keeps GPU).
- Profiling switches: `--headless` (engine only), `SILICONSCOPE_SKIP=processes,gpuproc,power,gpu,store,smc,ioreport`,
  `SILICONSCOPE_FREEZE_LABEL=1`, `SILICONSCOPE_SELFTEST=<dir>` (opens popover/windows in-process, snapshots, quits).
- `SiliconScope --probe` prints raw samples; `SiliconScope --render <dir>` renders the popover and history to PNG.
- `SILICONSCOPE_DEBUG_POWER=1` logs every IOReport energy channel.

## 11. Open questions
- Final bundle identifier / domain (placeholder: `dev.siliconscope.SiliconScope`).
- App icon and branding.
- Whether to ship a downsampled tier beyond 30 days in a later version.
