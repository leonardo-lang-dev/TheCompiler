# tools.deploy.scaler — HorizontalPodAutoscaler manifest generation
# (tooling spec's scaler.leo; deployment spec's "Autoscaling" section).
# Pure string templating, same category as tools.deploy.builder's
# generate_dockerfile and tools.network.policy's generate_network_policy
# — no external call needed, so this is real rather than a stub.
module tools.deploy.scaler

public fn generate_hpa_manifest(deployment_name: String, min_replicas: Int, max_replicas: Int, target_cpu_percent: Int) -> String
    String: out = ""
    out = out + "apiVersion: autoscaling/v2\n"
    out = out + "kind: HorizontalPodAutoscaler\n"
    out = out + "metadata:\n"
    out = out + "  name: " + deployment_name + "\n"
    out = out + "spec:\n"
    out = out + "  scaleTargetRef:\n"
    out = out + "    apiVersion: apps/v1\n"
    out = out + "    kind: Deployment\n"
    out = out + "    name: " + deployment_name + "\n"
    out = out + "  minReplicas: " + (min_replicas as String) + "\n"
    out = out + "  maxReplicas: " + (max_replicas as String) + "\n"
    out = out + "  metrics:\n"
    out = out + "    - type: Resource\n"
    out = out + "      resource:\n"
    out = out + "        name: cpu\n"
    out = out + "        target:\n"
    out = out + "          type: Utilization\n"
    out = out + "          averageUtilization: " + (target_cpu_percent as String) + "\n"
    return out
