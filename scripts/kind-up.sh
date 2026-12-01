#!/usr/bin/env bash
# a local cluster for the whole platform: one node, kubernetes 1.37, network policies enforced.
# the cluster is called aip-kind and touches no other kind cluster on this laptop.
source "$(dirname "$0")/lib.sh"
free_gb="$(df --output=avail -BG / | tail -1 | tr -dc 0-9)"
[ "$free_gb" -ge 6 ] || die "only ${free_gb} GB free on /. the cluster plus images needs about 5 GB"
if ! kind get clusters | grep -qx "$KIND_CLUSTER"; then
  kind create cluster --name "$KIND_CLUSTER" --config "$ROOT/environments/kind/kind-config.yaml" --wait 120s
fi
# images are pulled by the node itself. (kind load would save a 2.3 GB tar first, and snap docker
# cannot write to /tmp, so it fails here; a pull costs the same disk inside the node.)
echo "context: kind-$KIND_CLUSTER   next: scripts/deploy.sh kind --context kind-$KIND_CLUSTER"
