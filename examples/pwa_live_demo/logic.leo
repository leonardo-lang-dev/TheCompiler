# examples/pwa_live_demo/logic.leo — the ONE thing in this whole demo
# that gets hot-deployed. Deliberately tiny and self-contained (a single
# plain `public fn`, no imports): v1 hot-deploy (docs/hot-deployment-
# design.md) works by swapping an entire module's compiled build for
# another build of the SAME module name, so this file's only job is to
# be that one swappable unit. examples/pwa_live_demo/logic_v2.leo is the
# SAME module (examples.pwa_live_demo.logic), a different body —
# runtime/demo_pwa_live_hotdeploy.sh builds it into its own standalone
# package and hot-deploys it into the running node with `leonardo-c
# cluster hot-deploy`.
#
# Both the native REST endpoint (api.leo's `callable public fn
# greeting()`, reachable from any external client via driver.rest_
# gateway) and the PWA's own same-origin dashboard (server.leo's
# `/api/dashboard` route, what the browser actually polls) call this
# SAME function — hot-deploying it updates both surfaces at once, proven
# by demo_pwa_live_hotdeploy.sh.
module examples.pwa_live_demo.logic

public fn greeting_message() -> String
    return "Hello from Leonardo v1 -- compiled once, running on a live cluster."
