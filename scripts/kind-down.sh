#!/usr/bin/env bash
# deletes only the platform's own kind cluster (aip-kind). refuses any other name.
source "$(dirname "$0")/lib.sh"
[ "$KIND_CLUSTER" = aip-kind ] || die "refusing to delete '$KIND_CLUSTER': this script only deletes aip-kind"
kind delete cluster --name aip-kind
