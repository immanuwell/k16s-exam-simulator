#!/usr/bin/env bash
set -eo pipefail
export KUBECONFIG=/etc/kubernetes/admin.conf

kubectl get serviceaccount node-inspector -n inspect-ns &>/dev/null || {
  echo "FAIL: ServiceAccount node-inspector not found in namespace inspect-ns"
  exit 1
}

CR=$(kubectl get clusterrole node-reader -o json 2>/dev/null) || {
  echo "FAIL: ClusterRole node-reader not found"
  exit 1
}

# Check that the role itself grants the required core API permissions.
RULES_OK=$(printf '%s' "$CR" | python3 -c "
import json, sys
role = json.load(sys.stdin)
for resource in ('nodes', 'nodes/status'):
    verbs = set()
    for rule in role.get('rules', []):
        if ('' in rule.get('apiGroups', []) and
                resource in rule.get('resources', []) and
                not rule.get('resourceNames')):
            verbs.update(rule.get('verbs', []))
    if not {'get', 'list', 'watch'}.issubset(verbs):
        print(resource)
        break
")

if [[ -n "$RULES_OK" ]]; then
  echo "FAIL: ClusterRole node-reader does not have get/list/watch on $RULES_OK"
  exit 1
fi

CRB=$(kubectl get clusterrolebinding node-inspector-binding -o json 2>/dev/null) || {
  echo "FAIL: ClusterRoleBinding node-inspector-binding not found"
  exit 1
}

BOUND_SA=$(echo "$CRB" | python3 -c "
import sys, json
d = json.load(sys.stdin)
role = d.get('roleRef', {})
if (role.get('apiGroup'), role.get('kind'), role.get('name')) != (
        'rbac.authorization.k8s.io', 'ClusterRole', 'node-reader'):
    sys.exit(0)
for s in d.get('subjects', []):
    if (s.get('kind'), s.get('name'), s.get('namespace')) == (
            'ServiceAccount', 'node-inspector', 'inspect-ns'):
        print('ok'); break
else:
    print('missing')
")

if [[ "$BOUND_SA" != "ok" ]]; then
  echo "FAIL: ClusterRoleBinding does not bind node-reader to ServiceAccount inspect-ns/node-inspector"
  exit 1
fi

CAN_LIST=$(kubectl auth can-i list nodes \
  --as=system:serviceaccount:inspect-ns:node-inspector 2>/dev/null || true)
if [[ "$CAN_LIST" != "yes" ]]; then
  echo "FAIL: node-inspector cannot list nodes (got: $CAN_LIST)"
  exit 1
fi

CAN_GET_STATUS=$(kubectl auth can-i get nodes --subresource=status \
  --as=system:serviceaccount:inspect-ns:node-inspector 2>/dev/null || true)
if [[ "$CAN_GET_STATUS" != "yes" ]]; then
  echo "FAIL: node-inspector cannot get nodes/status (got: $CAN_GET_STATUS)"
  exit 1
fi

CAN_DELETE=$(kubectl auth can-i delete nodes \
  --as=system:serviceaccount:inspect-ns:node-inspector 2>/dev/null || true)
if [[ "$CAN_DELETE" != "no" ]]; then
  echo "FAIL: node-inspector should NOT be able to delete nodes (got: $CAN_DELETE)"
  exit 1
fi

[[ -f /opt/cka2/node-inspector-check.txt ]] || {
  echo "FAIL: /opt/cka2/node-inspector-check.txt not saved"
  exit 1
}

echo "PASS: ClusterRole node-reader + ClusterRoleBinding + SA node-inspector correct; can list but not delete nodes"
