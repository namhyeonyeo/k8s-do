# Third-party integration notice

No Popeye or Replicated Troubleshoot source code or binaries are bundled.
`k8s-do` invokes separately installed executables through optional adapters.

- Popeye: Apache License 2.0, https://github.com/derailed/popeye
- Replicated Troubleshoot: Apache License 2.0,
  https://github.com/replicatedhq/troubleshoot

The local Preflight YAML profiles in this package are k8s-do configuration and
may be adapted for any conformant Kubernetes cluster, independent of CSP.
