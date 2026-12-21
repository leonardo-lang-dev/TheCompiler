# tools.network.policy — Kubernetes NetworkPolicy manifest generation
# (tooling spec's network/policy.leo; deployment spec's "NetworkPolicy"
# section). Pure string templating — real, not a stub, same reasoning
# as tools.deploy.builder's generate_dockerfile.
module tools.network.policy

public fn generate_network_policy(app_label: String, mtls_port: Int, health_port: Int) -> String
    String: out = ""
    out = out + "apiVersion: networking.k8s.io/v1\n"
    out = out + "kind: NetworkPolicy\n"
    out = out + "metadata:\n"
    out = out + "  name: " + app_label + "-cluster-policy\n"
    out = out + "spec:\n"
    out = out + "  podSelector:\n"
    out = out + "    matchLabels:\n"
    out = out + "      app: " + app_label + "\n"
    out = out + "  ingress:\n"
    out = out + "    - from:\n"
    out = out + "        - podSelector:\n"
    out = out + "            matchLabels:\n"
    out = out + "              app: " + app_label + "\n"
    out = out + "      ports:\n"
    out = out + "        - protocol: TCP\n"
    out = out + "          port: " + (mtls_port as String) + "\n"
    out = out + "        - protocol: TCP\n"
    out = out + "          port: " + (health_port as String) + "\n"
    out = out + "  egress:\n"
    out = out + "    - to:\n"
    out = out + "        - podSelector:\n"
    out = out + "            matchLabels:\n"
    out = out + "              app: " + app_label + "\n"
    return out
