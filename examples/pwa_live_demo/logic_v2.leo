# examples/pwa_live_demo/logic_v2.leo — the hot-deploy target. SAME
# module (examples.pwa_live_demo.logic) as logic.leo, a different body.
# Never bundled into the main app package (examples/pwa_live_demo/logic.
# leo already is) — runtime/demo_pwa_live_hotdeploy.sh builds THIS file
# alone into its own standalone package and hot-deploys it into the
# already-running node.
module examples.pwa_live_demo.logic

public fn greeting_message() -> String
    return "Hello from Leonardo v2 -- hot-deployed live, zero downtime, same process."
