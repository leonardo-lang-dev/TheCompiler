// examples/cluster_dashboard_fixture/app.js — polls the node's own
// /api/stats endpoint and renders it. Deliberately does NOT try to detect
// "online/offline" via navigator.onLine or fetch() throwing alone: the
// service worker's own network-first-with-cache-fallback strategy for
// /api/ (sw.js) can transparently hand back a cached response while truly
// offline, so a successful fetch() here doesn't by itself mean the data is
// fresh. Instead the payload's own `timestamp_ms` (set server-side, at the
// moment the node answered) is compared against wall-clock "now" to decide
// live vs. stale vs. offline — the same signal a person would use looking
// at a "last updated" clock.
(function () {
  "use strict";

  var POLL_MS = 2000;
  var STALE_AFTER_MS = 5000;   // > ~2 missed polls worth of age
  var OFFLINE_AFTER_MS = 20000; // data old enough to call it offline, not just stale

  var $ = function (id) { return document.getElementById(id); };
  var nodeLabelEl = $("node-label");
  var pillEl = $("status-pill");
  var statusTextEl = $("status-text");
  var peersBody = $("peers-body");
  var tasksBody = $("tasks-body");

  function escapeHtml(s) {
    return String(s)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function relativeAge(ms) {
    var secs = Math.max(0, Math.round(ms / 1000));
    if (secs < 60) return secs + "s ago";
    var mins = Math.round(secs / 60);
    return mins + "m ago";
  }

  function setPill(state, text) {
    pillEl.className = "pill " + state;
    statusTextEl.textContent = text;
  }

  function renderPeers(peers) {
    if (!peers || peers.length === 0) {
      peersBody.innerHTML = '<tr><td colspan="4" class="empty">no other peers yet</td></tr>';
      return;
    }
    peersBody.innerHTML = peers.map(function (p) {
      return "<tr>" +
        '<td class="id mono">' + escapeHtml(p.node_id) + "</td>" +
        '<td class="mono">' + escapeHtml(p.host) + ":" + p.port + "</td>" +
        '<td class="mono">' + p.rtt_ms + "ms</td>" +
        '<td class="mono">' + p.capacity + "</td>" +
        "</tr>";
    }).join("");
  }

  function renderTasks(tasks) {
    if (!tasks || tasks.length === 0) {
      tasksBody.innerHTML = '<tr><td colspan="3" class="empty">no tasks scheduled</td></tr>';
      return;
    }
    tasksBody.innerHTML = tasks.map(function (t) {
      return "<tr>" +
        '<td class="id mono">' + escapeHtml(t.task_id) + "</td>" +
        '<td class="mono">' + escapeHtml(t.peer_id) + "</td>" +
        '<td class="mono">' + relativeAge(Date.now() - t.last_heartbeat_ms) + "</td>" +
        "</tr>";
    }).join("");
  }

  function render(stats) {
    nodeLabelEl.textContent = stats.node_label;
    $("stat-peers").textContent = stats.peer_count;
    $("stat-tokens").textContent = stats.token_count;
    $("stat-tasks").textContent = stats.task_count;

    var age = Date.now() - stats.timestamp_ms;
    $("stat-updated").textContent = age < 1500 ? "just now" : relativeAge(age);

    if (age < STALE_AFTER_MS) {
      setPill("live", "live");
    } else if (age < OFFLINE_AFTER_MS) {
      setPill("stale", "stale");
    } else {
      setPill("offline", "offline — last known state");
    }

    renderPeers(stats.peers);
    renderTasks(stats.tasks);
  }

  var lastGood = null;

  function tick() {
    fetch("/api/stats", { cache: "no-store" })
      .then(function (res) {
        if (!res.ok) throw new Error("bad status " + res.status);
        return res.json();
      })
      .then(function (stats) {
        lastGood = stats;
        render(stats);
      })
      .catch(function () {
        // Truly nothing reachable and nothing cached (e.g. first load
        // offline) — no data to fall back to at all.
        if (!lastGood) {
          setPill("offline", "offline — no data yet");
        } else {
          // Re-render the same payload so the "updated" tile's relative
          // age keeps advancing even while requests keep failing.
          render(lastGood);
        }
      });
  }

  tick();
  setInterval(tick, POLL_MS);

  // ── service worker registration ─────────────────────────────────────
  if ("serviceWorker" in navigator) {
    window.addEventListener("load", function () {
      navigator.serviceWorker.register("/sw.js").catch(function () {
        // Non-fatal — the dashboard still works, just without offline
        // caching or installability.
      });
    });
  }

  // ── install prompt ──────────────────────────────────────────────────
  var installBtn = $("install-btn");
  var deferredPrompt = null;

  window.addEventListener("beforeinstallprompt", function (e) {
    e.preventDefault();
    deferredPrompt = e;
    installBtn.classList.add("show");
  });

  installBtn.addEventListener("click", function () {
    if (!deferredPrompt) return;
    deferredPrompt.prompt();
    deferredPrompt.userChoice.finally(function () {
      deferredPrompt = null;
      installBtn.classList.remove("show");
    });
  });

  window.addEventListener("appinstalled", function () {
    installBtn.classList.remove("show");
  });
})();
