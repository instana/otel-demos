#!/bin/bash
set -eo pipefail

set -x

SCRIPT_NAME="crc.sh"
USAGE="
DESCRIPTION
  Wraps OpenShift Local (crc). Can start, stop, and delete crc (--start, --stop, --delete).
  Sets up (--up) the Istio Gateway OTel tracing demo in OpenShift Local by running the
  client app, middle app, server app, Instana agent, and the Istio Gateway pod.
  Istio is installed with the latest Red Hat OpenShift Service Mesh 3 operator.
  Can pull this down again (--down) by removing all those services again.
  The --up command implies --start and starts OpenShift Local if needed.

USAGE
  ${SCRIPT_NAME} --up
  ${SCRIPT_NAME} --down
  ${SCRIPT_NAME} --demo-down
  ${SCRIPT_NAME} --start
  ${SCRIPT_NAME} --stop
  ${SCRIPT_NAME} --delete
  ${SCRIPT_NAME} --help

OPTIONS
  -u, --up          Starts all demo pods: client, middle, Instana agent, Istio Gateway, server.
  -d, --down        Stops all running demo pods and uninstalls Instana agent and the
                    OpenShift Service Mesh operator.
  --demo-down       Keeps the Instana agent and the OpenShift Service Mesh operator
                    running because they take long to restart.
  -s, --start       Starts OpenShift Local (crc) with all CPUs, 22 GiB mem, and 40 GiB disk.
  -S, --stop        Calls 'crc stop'.
  --delete          Calls 'crc delete -f'.
  -h, --help        Show this help message.
"

# Where to deploy whole demo
NAMESPACE="istio-demo"

# Run from anywhere with relative paths
SRC_DIR=$(realpath "$(dirname "${BASH_SOURCE[0]}")")
cd "${SRC_DIR}"

# Ensure oc from crc is in PATH
eval "$(crc oc-env)"

# grep -q return for "pattern has been found"
FOUND=0

force_success() {
  echo -n ""
}

del_resources() {
  set -x
  local ns="$1"
  oc delete pods --all -n "$ns" --ignore-not-found=true
  oc delete daemonsets --all -n "$ns" --ignore-not-found=true
  oc delete deployments --all -n "$ns" --ignore-not-found=true
  oc delete services --all -n "$ns" --ignore-not-found=true
  oc delete buildconfigs --all -n "$ns" --ignore-not-found=true
  oc delete imagestreams --all -n "$ns" --ignore-not-found=true
  local i
  for ((i=0; i<10; i++)); do
    if [ "$(oc get pods -n "$ns" --no-headers 2>/dev/null | wc -l | tr -d '\n')" != "0" ]; then
      oc get all -n "$ns"
      sleep 1
    else
      break
    fi
  done
  set +x
}

# Delete an OpenShift project/namespace
del_namespace() {
  local ns="$1"
  del_resources "$ns"

  if [ "$ns" = "instana-agent" ]; then
    return   # Skip Instana agent namespace (hangs)
  fi

  if [ "$(oc get pods -n "$ns" --no-headers 2>/dev/null | wc -l | tr -d '\n')" == "0" ]; then
    oc delete project "$ns" --ignore-not-found=true
  fi
}

# Uninstall the Instana agent with Helm 3
uninstall_instana_agent() {
  del_resources instana-agent
  helm uninstall --namespace instana-agent instana-agent || force_success
  del_namespace instana-agent
}

# Check if pods are already running inside a given namespace.
# Detect a not yet ready or broken instana-agent-controller-manager because
# it needs to create further pods such as the actual agent pod first.
# Returns
# RC=0 : Nothing running
# RC=1 : Pods are running
# RC=2 : Pods are in bad shape - need to uninstall before install
namespace_running() {
  local ns="$1"

  local pods_output
  pods_output=$(oc get pods -n "$ns" 2>&1 || true)
  local num_pods=$(($(wc -l <<< "${pods_output}" | tr -d '\n') - 1))
  set +e
  grep -q "Running" <<< "${pods_output}"
  local found_running=$?
  local is_running=0
  if [ ${found_running} -eq ${FOUND} ]; then
    is_running=1
  fi
  grep -q "controller-manager" <<< "${pods_output}"
  local found_controller_manager=$?
  if [[ ${found_controller_manager} -eq ${FOUND} && \
       -n "${num_pods}" && ${num_pods} -eq 1 ]]; then
    RC=2
    return
  fi
  set -e
  if [[ -n "${num_pods}" && ${num_pods} -gt 0 ]]; then
    if [ ${is_running} -ne 0 ]; then
      echo "Namespace $ns is already running."
      RC=1
      return
    else
      RC=2
      return
    fi
  fi
  RC=0
}

# Install the Instana agent with Helm 3 on OpenShift.
# Grants the required OpenShift SCCs (privileged, anyuid) before installing.
install_instana_agent() {
  set -x

  local i
  for ((i=0; i<3; i++)); do
    namespace_running instana-agent
    case "$RC" in
    1)
      set +x; return; ;;
    2)
      echo "Instana agent controller manager is broken."
      uninstall_instana_agent
      set -x
      sleep 2; ;;
    *)
      ;;
    esac

    # Ensure project exists and grant required OpenShift SCCs
    oc get project instana-agent >/dev/null 2>&1 || oc new-project instana-agent
    oc adm policy add-scc-to-user privileged -z instana-agent -n instana-agent
    oc adm policy add-scc-to-user anyuid -z instana-agent-remote -n instana-agent

    # Include agent config
    . ../.env

    # Do the actual installation
    helm install instana-agent \
    --repo https://agents.instana.io/helm \
    --namespace instana-agent \
    --set agent.key="${agent_key}" \
    --set agent.downloadKey="${download_key:-${agent_key}}" \
    --set agent.endpointHost="${agent_endpoint}" \
    --set agent.endpointPort="${agent_endpoint_port:-443}" \
    --set cluster.name="${cluster_name:-crc}" \
    --set zone.name="${agent_zone:-istio-tracing-demo}" \
    --set agent.configuration_yaml="
com.instana.plugin.opentelemetry:
  enabled: true
  grpc:
    enabled: true
  http:
    enabled: true

com.instana.plugin.javatrace:
  instrumentation:
    spanBatchingEnabled: false
    " \
    instana-agent

    # First install may need a moment for the operator/controller-manager
    if [ $i -eq 0 ]; then
      sleep 5
      continue
    fi

    # Give the instana-agent-controller-manager 30s to start up further pods.
    local j
    for ((j=0; j<30; j++)); do
      sleep 1
      namespace_running instana-agent
      case "$RC" in
      1)
        set +x; return; ;;
      *)
        ;;
      esac
    done
  done
  set +x
}

CRC_IS_UP=0

# Get the OpenShift Local (crc) status.
crc_get_status() {
  set +e
  crc status | grep -q "OpenShift:.*Running"
  local crc_is_down=$?
  if [ ${crc_is_down} -eq 0 ]; then
    CRC_IS_UP=1
  fi
  set -e
}

CPUS=$(nproc)
MEMORY=22288
DISK_SIZE=40

# Log in to OpenShift Local as kubeadmin if not already authenticated as admin
oc_login() {
  local current_user
  current_user=$(oc whoami 2>/dev/null || true)
  if [[ "${current_user}" == "kubeadmin" || "${current_user}" == "system:admin" ]]; then
    return
  fi

  local creds_line kubeadmin_pass
  creds_line=$(crc console --credentials | grep "kubeadmin" | head -n 1)
  kubeadmin_pass=$(sed -n 's/.*-p \([^ ]*\).*/\1/p' <<< "${creds_line}")
  if [ -z "${kubeadmin_pass}" ]; then
    echo "Failed to extract kubeadmin password from 'crc console --credentials'."
    exit 1
  fi
  oc login -u kubeadmin -p "${kubeadmin_pass}" https://api.crc.testing:6443
}

# Check if OpenShift Local is already running; start it otherwise.
start_crc() {
  crc_get_status
  if [ ${CRC_IS_UP} -ne 0 ]; then
    echo "OpenShift Local (crc) is already running"
    oc_login
    return
  fi
  echo "Starting OpenShift Local (crc).."
  local pull_secret_arg=()
  if [ -n "${CRC_PULL_SECRET:-}" ]; then
    pull_secret_arg=(-p "${CRC_PULL_SECRET}")
  fi
  crc start --cpus="${CPUS}" --memory="${MEMORY}" --disk-size="${DISK_SIZE}" "${pull_secret_arg[@]}"
  eval "$(crc oc-env)"
  oc_login
}

APPS=("client-app" "middle-app" "server-app")

# Build and push images directly into OpenShift's internal image registry
# using binary Docker builds (no external registry required).
build_and_push_images() {
  create_namespace "${NAMESPACE}"
  local app
  for app in "${APPS[@]}"; do
    oc -n "${NAMESPACE}" get bc "${app}" >/dev/null 2>&1 || \
      oc -n "${NAMESPACE}" new-build --binary --strategy=docker --name="${app}"
    oc -n "${NAMESPACE}" start-build "${app}" --from-dir="../${app}" --follow
  done
}

CLIENT_YAML_IN="client-app-deployment.yaml.in"
CLIENT_YAML_OUT=${CLIENT_YAML_IN%".in"}
MIDDLE_YAML_IN="middle-app-deployment.yaml.in"
MIDDLE_YAML_OUT=${MIDDLE_YAML_IN%".in"}
MIDDLE_YAML_SERVICE="middle-app-service.yaml"
SERVER_YAML_IN="server-app-deployment.yaml.in"
SERVER_YAML_OUT=${SERVER_YAML_IN%".in"}
SERVER_YAML_SERVICE="server-app-service.yaml"
ISTIO_SUBSCRIPTION_YAML="istio-subscription.yaml"
ISTIO_CONTROL_PLANE_YAML="istio-control-plane.yaml"
ISTIO_INGRESSGATEWAY_YAML="istio-ingressgateway.yaml"
ISTIO_GATEWAY_YAML="istio-gateway.yaml"
ISTIO_TELEMETRY_YAML="istio-telemetry.yaml"
ISTIO_ENVOYFILTER_YAML="istio-envoyfilter.yaml"
ISTIO_SIDECAR_ENVOYFILTER_YAML="istio-sidecar-envoyfilter.yaml"

generate_yaml() {
  echo "Generating deployment YAMLs.."
  export REG_ADDR="image-registry.openshift-image-registry.svc:5000/${NAMESPACE}"
  envsubst '${REG_ADDR}' < "${CLIENT_YAML_IN}" > "${CLIENT_YAML_OUT}"
  envsubst '${REG_ADDR}' < "${MIDDLE_YAML_IN}" > "${MIDDLE_YAML_OUT}"
  envsubst '${REG_ADDR}' < "${SERVER_YAML_IN}" > "${SERVER_YAML_OUT}"
}

del_deployment() {
  oc -n "${NAMESPACE}" delete deployments.apps "$1" --ignore-not-found=true
}

del_service() {
  oc -n "${NAMESPACE}" delete services "$1" --ignore-not-found=true
}

stop_istio() {
  set +e
  oc delete -f "${ISTIO_INGRESSGATEWAY_YAML}" --ignore-not-found=true
  oc delete -f "${ISTIO_CONTROL_PLANE_YAML}" --ignore-not-found=true
  oc delete project istio-ingress istio-cni istio-system --ignore-not-found=true
  set -e
}

# Uninstall the OpenShift Service Mesh operator
uninstall_istio_operator() {
  set +e
  oc -n openshift-operators delete csv \
    -l operators.coreos.com/servicemeshoperator3.openshift-operators --ignore-not-found=true
  oc delete -f "${ISTIO_SUBSCRIPTION_YAML}" --ignore-not-found=true
  set -e
}

stop_demo_pods() {
  set -x
  del_service server-app
  del_deployment server-app
  del_service middle-app
  del_deployment middle-app
  del_deployment client-app
  stop_istio

  local i
  for ((i=0; i<30; i++)); do
    if [ "$(oc -n "${NAMESPACE}" get pods --no-headers 2>/dev/null | grep -c "app" || true)" != "0" ]; then
      oc -n "${NAMESPACE}" get pods
      sleep 1
    else
      break
    fi
  done
  set +x
}

apply_yaml() {
  local ns=${NAMESPACE}
  if [ -n "$2" ]; then
    ns="$2"
  fi

  oc -n "${ns}" apply -f "$1"
}

create_namespace() {
  oc get project "$1" >/dev/null 2>&1 || oc new-project "$1"
}

# Remove a previous Istio installation made with 'istioctl install' (labeled
# by istioctl with install.operator.istio.io/owning-resource). Its leftovers
# keep running and block the OpenShift Service Mesh operator from taking over
# resources such as the istiod ServiceAccount and the istio-cni ClusterRole.
# The Istio CRDs are kept because the operator manages them.
remove_istioctl_install() {
  local label="install.operator.istio.io/owning-resource"
  if [ -z "$(oc get deployments,daemonsets -A -l "${label}" -o name 2>/dev/null)" ]; then
    return
  fi

  echo "Removing the previous Istio installation made with istioctl.."
  set +e
  oc delete deployments,daemonsets,services,serviceaccounts,configmaps,roles,rolebindings,clusterroles,clusterrolebindings,mutatingwebhookconfigurations,validatingwebhookconfigurations,horizontalpodautoscalers,poddisruptionbudgets \
    -A -l "${label}" --ignore-not-found=true
  oc adm policy remove-scc-from-user privileged -z istio-cni -n kube-system
  set -e
}

# Install the latest OpenShift Service Mesh 3 operator through OLM and wait
# until it is ready, i.e. until it provides the Istio and IstioCNI CRDs.
install_istio_operator() {
  echo "Installing the OpenShift Service Mesh operator.."
  set -x
  oc apply -f "${ISTIO_SUBSCRIPTION_YAML}"

  local csv_label="operators.coreos.com/servicemeshoperator3.openshift-operators"
  local i
  for ((i=0; i<120; i++)); do
    if [ -n "$(oc -n openshift-operators get csv -l "${csv_label}" -o name 2>/dev/null)" ]; then
      break
    fi
    sleep 5
  done
  oc -n openshift-operators wait csv -l "${csv_label}" \
    --for=jsonpath='{.status.phase}'=Succeeded --timeout=600s
  oc wait --for=condition=Established --timeout=120s \
    crd/istios.sailoperator.io crd/istiocnis.sailoperator.io
  set +x
}

run_istio() {
  echo "Installing Istio with the OpenShift Service Mesh operator.."
  set -x
  remove_istioctl_install
  install_istio_operator

  # The Istio control plane, the Istio CNI plugin, and the ingress gateway
  # each need their own namespace
  create_namespace istio-system
  create_namespace istio-cni
  create_namespace istio-ingress

  # Deploy the Istio control plane and the Istio CNI plugin
  oc apply -f "${ISTIO_CONTROL_PLANE_YAML}"
  oc wait --for=condition=Ready --timeout=300s istio/default istiocni/default

  # Label the demo namespace so Istio injects sidecars into app pods
  oc label namespace "${NAMESPACE}" istio-injection=enabled --overwrite

  # Install the ingress gateway with gateway injection
  apply_yaml "${ISTIO_INGRESSGATEWAY_YAML}" istio-ingress

  # Apply the Gateway + VirtualService (namespace-scoped to NAMESPACE)
  apply_yaml "${ISTIO_GATEWAY_YAML}"

  # Apply the Telemetry resource (cluster-wide in istio-system)
  apply_yaml "${ISTIO_TELEMETRY_YAML}" istio-system

  # Apply the EnvoyFilter that strips Instana proprietary trace headers from
  # requests entering the ingressgateway so that only the Envoy-generated
  # W3C traceparent reaches the middle-app (making the gateway span visible).
  apply_yaml "${ISTIO_ENVOYFILTER_YAML}" istio-ingress

  # Apply the sidecar EnvoyFilter to strip Instana headers for middle-app and server-app
  apply_yaml "${ISTIO_SIDECAR_ENVOYFILTER_YAML}"

  # Wait for the ingressgateway pod to become Ready
  echo "Waiting for istio-ingressgateway to become Ready.."
  oc -n istio-ingress rollout status deployment/istio-ingressgateway --timeout=180s
  set +x
}

run_demo_pods() {
  create_namespace "${NAMESPACE}"
  run_istio
  apply_yaml "${SERVER_YAML_OUT}"
  apply_yaml "${SERVER_YAML_SERVICE}"
  apply_yaml "${MIDDLE_YAML_OUT}"
  apply_yaml "${MIDDLE_YAML_SERVICE}"
  apply_yaml "${CLIENT_YAML_OUT}"
}

bring_down() {
  set +e
  oc_login
  uninstall_instana_agent
  stop_demo_pods
  uninstall_istio_operator
  del_namespace "${NAMESPACE}"
  set -e
}

# Keep Instana agent running and keep the demo namespace
demo_down() {
  set +e
  oc_login
  stop_demo_pods
  set -e
}

bring_up() {
  start_crc
  install_instana_agent
  generate_yaml
  build_and_push_images
  run_demo_pods
  set +x
  echo "Run 'oc get pods -n ${NAMESPACE}', 'oc get pods -n istio-system', and 'oc get pods -n istio-ingress' to check the OpenShift resources."
  set -x
}

usage() {
  echo "${USAGE}"
  exit 1
}

main() {
  if [ -z "$1" ]; then
    usage
  fi

  local options
  options=$(getopt -o "s,S,u,d,h" -l "start,stop,delete,up,down,demo-down,help" -- "$@")
  eval set -- "${options}"
  while true; do
    case $1 in
    -s | --start)
      start_crc; shift;;
    -S | --stop)
      crc stop; shift;;
    --delete)
      crc delete -f; shift;;
    -u | --up)
      bring_up; shift;;
    -d | --down)
      bring_down; shift;;
    --demo-down)
      demo_down; shift;;
    -h | --help)
      usage;;
    --)
      shift; break;;
    esac
  done
}

############
### MAIN ###
############

main "$@"
