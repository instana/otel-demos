## Run Istio Gateway OTel tracing demo in OpenShift Local

This demo part is based on Red Hat OpenShift Local (`crc`), `oc`, Helm 3,
and `envsubst` (`gettext` package). Istio is installed as part of the latest
Red Hat OpenShift Service Mesh 3 (Sail operator, `stable` channel).

The Bash script to run this demo is `crc.sh`.

Common usage:
```bash
cd openshift-local
./crc.sh --up          # start OpenShift Local VM, build and run the full demo
./crc.sh --demo-down   # keep Instana agent running, stop the rest
# modify something
./crc.sh --up          # bring up the demo again
./crc.sh --down        # stop and remove the full demo including Instana agent
./crc.sh --stop        # stop the OpenShift Local VM
./crc.sh --delete      # delete the OpenShift Local VM completely
```

### Implementation details

Unlike the Minikube setup, OpenShift Local includes a built-in internal
container image registry (`image-registry.openshift-image-registry.svc:5000`),
so no external `registry:2` container, `/etc/hosts` entry, or firewall rule is
needed.

`./crc.sh --up` performs the following steps:
1. Starts OpenShift Local (`crc start`) if it is not already running and logs
   in as `kubeadmin`.
2. Creates the `instana-agent` project, grants the required OpenShift Security
   Context Constraints (`privileged` for `instana-agent`, `anyuid` for
   `instana-agent-remote`), and installs the Instana agent via Helm 3 with
   OpenTelemetry ingestion enabled.
3. Generates deployment YAMLs (`*-deployment.yaml`) from the `*.yaml.in`
   templates using `envsubst`.
4. Builds `client-app`, `middle-app`, and `server-app` directly inside
   OpenShift using binary Docker builds (`oc new-build --binary --strategy=docker`
   + `oc start-build --from-dir=...`) into the internal registry.
5. Removes a leftover Istio installation made with `istioctl install` if
   there is one, because it would block the operator. Then installs the Red
   Hat OpenShift Service Mesh 3 operator by creating an OLM
   `Subscription` for `servicemeshoperator3` on the `stable` channel with
   automatic approval (`istio-subscription.yaml`) and waits until the
   operator is ready.
6. Creates the `istio-system`, `istio-cni`, and `istio-ingress` projects and
   deploys the Istio control plane and the Istio CNI plugin through the `Istio`
   and `IstioCNI` resources (`istio-control-plane.yaml`). The Istio version is
   not pinned, so the operator installs the latest Istio release it supports.
7. Labels the `istio-demo` project with `istio-injection=enabled`, installs the
   ingress gateway in `istio-ingress` with gateway injection
   (`istio-ingressgateway.yaml`), and applies the Gateway, VirtualService,
   Telemetry, and EnvoyFilter resources along with the application deployments
   and services.

`./crc.sh --down` also removes the Service Mesh operator again, whereas
`./crc.sh --demo-down` keeps it installed.

### Prerequisites

1. **Red Hat OpenShift Local (`crc`)**:
   Follow the [OpenShift Local installation guide](https://crc.dev/docs/installing/)
   and run `crc setup` once before using `crc.sh`.
   If `crc` is not already configured with a pull secret, set:
   ```bash
   export CRC_PULL_SECRET=/path/to/pull-secret.txt
   ```
2. **Helm 3**:
   Follow the [Helm 3 installation guide](https://helm.sh/docs/v3/intro/install).
3. **Configuration (`.env`)**:
   Create `.env` in the repository root from `.env.template` as described in
   the root [README.md](../README.md).
