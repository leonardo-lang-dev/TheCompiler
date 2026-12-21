// examples/pwa_live_demo/fixture/app.js — polls this node's own
// /api/dashboard endpoint (server.leo) and renders it. Adapted from
// examples/cluster_dashboard_fixture/app.js (see that file's own header
// comment for the staleness-detection rationale — same approach here,
// keyed off the payload's own `timestamp_ms`).
//
// The one thing THIS app.js does that the dashboard's own didn't: it
// flashes the hero greeting text when it changes between polls — the
// visible proof, live in the browser, that
// examples.pwa_live_demo.logic.greeting_message() was hot-deployed
// underneath this same running page, with no reload.
(function () {
  "use strict";

  var POLL_MS = 2000;
  var STALE_AFTER_MS = 5000;
  var OFFLINE_AFTER_MS = 20000;

  var $ = function (id) { return document.getElementById(id); };
  var nodeLabelEl = $("node-label");
  var pillEl = $("status-pill");
  var statusTextEl = $("status-text");
  var greetingEl = $("greeting-text");
  var peersBody = $("peers-body");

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

  var lastGreeting = null;

  function render(stats) {
    nodeLabelEl.textContent = stats.node_label;
    $("stat-peers").textContent = stats.peer_count;
    $("stat-tokens").textContent = stats.token_count;
    $("stat-tasks").textContent = stats.task_count;
    $("stat-greeting-calls").textContent = stats.greeting_calls;
    $("stat-primes-calls").textContent = stats.primes_calls;
    $("stat-sort-calls").textContent = stats.sort_calls;

    if (lastGreeting !== null && lastGreeting !== stats.greeting) {
      greetingEl.classList.add("flash");
      setTimeout(function () { greetingEl.classList.remove("flash"); }, 1500);
    }
    lastGreeting = stats.greeting;
    greetingEl.textContent = stats.greeting;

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
  }

  var lastGood = null;

  function tick() {
    fetch("/api/dashboard", { cache: "no-store" })
      .then(function (res) {
        if (!res.ok) throw new Error("bad status " + res.status);
        return res.json();
      })
      .then(function (stats) {
        lastGood = stats;
        render(stats);
      })
      .catch(function () {
        if (!lastGood) {
          setPill("offline", "offline — no data yet");
        } else {
          render(lastGood);
        }
      });
  }

  tick();
  setInterval(tick, POLL_MS);

  // ── service worker registration ─────────────────────────────────────
  if ("serviceWorker" in navigator) {
    window.addEventListener("load", function () {
      navigator.serviceWorker.register("/sw.js").catch(function () {});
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
