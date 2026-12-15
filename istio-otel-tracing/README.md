# Istio Gateway: Instana OTel Tracing Demo

This repository demonstrates Instana's [Istio Gateway](https://istio.io/) tracing functionality
based on [OpenTelemetry](https://opentelemetry.io/docs/languages/cpp/).

The OTel traces are sent to the Instana agent OpenTelemetry plugin via OTLP HTTP to port 4318.
It has to
[be enabled](https://www.ibm.com/docs/en/instana-observability/current?topic=opentelemetry-sending-data-instana-agent)
for this. This is the only supported scenario for now.

## Supported Versions

Istio 1.31.4 is used here. This is the Istio version shipped with
Red Hat OpenShift Service Mesh (OSSM) 3.5.

| Environment                                    | Istio version | How Istio is installed                                   |
|------------------------------------------------|---------------|----------------------------------------------------------|
| [OpenShift Local](./openshift-local/README.md) | 1.31.4        | OSSM 3.5 (Sail operator, `servicemeshoperator3`)         |
| [minikube](./minikube/README.md)               | 1.31.4        | `istioctl` 1.31.4 downloaded from the upstream Istio site |

## Prerequisites

A `docker-compose` installation running on your machine and either a [minikube setup](./minikube/README.md) or an [OpenShift Local setup](./openshift-local/README.md).

The `curl` command is required to download Istio.

### Minikube: `istioctl`

The minikube setup installs Istio with `istioctl`. Download Istio 1.31.4 and copy
the `istioctl` executable to a location accessible by the `PATH` environment variable:

```bash
curl -L https://istio.io/downloadIstio | ISTIO_VERSION=1.31.4 TARGET_ARCH=x86_64 sh -
sudo cp istio-1.31.4/bin/istioctl /usr/local/bin/
istioctl version --remote=false
```

### OpenShift Local: OSSM 3.5

The OpenShift Local setup does not need `istioctl`. The Istio control plane
is installed and managed by the OSSM 3.5 operator, which is installed
automatically by `./crc.sh --up`. See
[openshift-local/README.md](./openshift-local/README.md) for details.

## Configure

Create a `.env` file in the root of the checked-out version of this repository and enter the following content.
The values need to be adjusted to your environment.

```text
agent_key=<agent secret key>
download_key=<download secret key (optional agent key with download privileges)>
agent_zone=<name of the zone for the agent; default: istio-tracing-demo>
agent_endpoint=<local ip or remote host; e.g. ingress-red-saas.instana.io>
agent_endpoint_port=<443 already set as default; or 4443 for local>
```

In most scenarios only the field `agent_key` and `agent_endpoint` are required.

A template [.env.template](.env.template) can be copied to `.env` for your convenience.

## Build & Launch

Istio requires Kubernetes or OpenShift.

See:
- [minikube/README.md](./minikube/README.md)
- [openshift-local/README.md](./openshift-local/README.md)

-------------------------

Simple test if docker-compose is working without Istio:

```bash
./run_demo.sh
```

This will build and launch the following components:
- `client-app` service, a simple Spring Boot application that issues a request every second to the ...
- `server-app` service, a simple Spring Boot application that returns `200` to any HTTP request.

## Run this in minikube or OpenShift Local

- Minikube: [minikube/README.md](./minikube/README.md)
- OpenShift Local (OSSM 3.5): [openshift-local/README.md](./openshift-local/README.md)

## View this in Instana

This is how this is looking in the Analyze View on Instana UI:

![Analyze View istio](images/istio-analyze.png)

Together with a `middle-app` service this looks like this:

![Analyze View with middle-app](images/istio-demo-with-middle-app.png)

The issue here is that the Istio sidecars do not have the required Envoy filter.
It has to filter the same headers `X-INSTANA-T/S` and `tracestate` as for the Ingress gateway.

This is how this looks with the Istio sidecar Envoy filter added:

![Analyze View with middle-app and Envoy filter](images/istio-demo-with-middle-app-with-filter.png)
