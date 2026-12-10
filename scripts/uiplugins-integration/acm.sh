#!/bin/bash

kubectl patch Scheduler cluster --type='json' -p '[{ "op": "replace", "path": "/spec/mastersSchedulable", "value": true }]'

# oc apply -f - <<EOF
# apiVersion: v1
# kind: Namespace
# metadata:
#   name: open-cluster-management
# ---
# apiVersion: operators.coreos.com/v1
# kind: OperatorGroup
# metadata:
#   namespace: open-cluster-management
#   name: og-global
#   labels:
#     og_label: open-cluster-management
# spec:
#   targetNamespaces:
#   - open-cluster-management
#   upgradeStrategy: Default
# EOF
# oc apply -f - <<EOF
# ---
# apiVersion: operators.coreos.com/v1alpha1
# kind: Subscription
# metadata:
#   labels:
#     operators.coreos.com/advanced-cluster-management.open-cluster-management: ""
#   name: advanced-cluster-management
#   namespace: open-cluster-management
# spec:
#   installPlanApproval: Automatic
#   name: advanced-cluster-management
#   source: redhat-operators
#   sourceNamespace: openshift-marketplace
# EOF

 oc create ns open-cluster-management-observability

echo "Apply SeaweedFS (S3-compatible object storage)"
oc apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  labels:
    app.kubernetes.io/name: seaweedfs
  name: seaweedfs
  namespace: open-cluster-management-observability
spec:
  storageClassName: gp3-csi
  accessModes:
  - ReadWriteOnce
  resources:
    requests:
      storage: "10Gi"
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: seaweedfs
  namespace: open-cluster-management-observability
  labels:
    app.kubernetes.io/name: seaweedfs
spec:
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: seaweedfs
  strategy:
    type: Recreate
  template:
    metadata:
      labels:
        app.kubernetes.io/name: seaweedfs
    spec:
      containers:
      - name: seaweedfs
        image: chrislusf/seaweedfs:4.47
        command:
        - /usr/bin/weed
        - server
        - -s3
        - -s3.port=8333
        - -dir=/data
        - -master.volumeSizeLimitMB=1024
        - -volume.max=0
        env:
        - name: AWS_ACCESS_KEY_ID
          value: thanos-user
        - name: AWS_SECRET_ACCESS_KEY
          value: thanos-secret-key
        ports:
        - name: s3
          containerPort: 8333
        - name: master
          containerPort: 9333
        - name: volume
          containerPort: 8080
        - name: filer
          containerPort: 8888
        volumeMounts:
        - mountPath: /data
          name: storage
      volumes:
      - name: storage
        persistentVolumeClaim:
          claimName: seaweedfs
---
apiVersion: v1
kind: Service
metadata:
  name: seaweedfs
  namespace: open-cluster-management-observability
spec:
  ports:
  - name: s3
    port: 8333
    protocol: TCP
    targetPort: 8333
  - name: admin
    port: 9333
    protocol: TCP
    targetPort: 9333
  selector:
    app.kubernetes.io/name: seaweedfs
  type: ClusterIP
EOF

echo "Wait for SeaweedFS rollout"
oc rollout status deployment/seaweedfs -n open-cluster-management-observability --timeout=600s

echo "Create thanos bucket in SeaweedFS"
oc run -n open-cluster-management-observability create-thanos-bucket --image=amazon/aws-cli:latest --restart=Never --rm -i \
  --env="AWS_ACCESS_KEY_ID=thanos-user" --env="AWS_SECRET_ACCESS_KEY=thanos-secret-key" \
  --command -- sh -c "aws --endpoint-url=http://seaweedfs:8333 s3 mb s3://thanos || true" \
  || echo "Warning: bucket creation may have failed (continuing)"

oc apply -f - <<'EOF'
apiVersion: v1
stringData:
  thanos.yaml: |
    type: s3
    config:
      bucket: "thanos"
      endpoint: "seaweedfs:8333"
      insecure: true
      access_key: "thanos-user"
      secret_key: "thanos-secret-key"
kind: Secret
metadata:
  name: thanos-object-storage
  namespace: open-cluster-management-observability
type: Opaque
EOF
