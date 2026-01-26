#!/bin/bash
# 
# Complete script to sign a model locally and deploy it
#
# Usage: ./sign-and-deploy.sh
#
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "=============================================="
echo "  Local Model Signing & Deployment Script"
echo "=============================================="
echo ""

# Step 1: Create sample model
echo "[1/6] Creating sample model..."
mkdir -p my-model
echo "sample model weights - $(date)" > my-model/model.weights
echo '{"name": "sample-model", "version": "1.0"}' > my-model/config.json
echo "      Created: my-model/"
ls -la my-model/
echo ""

# Step 2: Sign the model
echo "[2/6] Signing the model..."
echo "      This will open your browser for authentication."
echo "      Please log in with Google, GitHub, or Microsoft."
echo ""
read -p "      Press Enter to continue..."

model_signing sign sigstore ./my-model --signature ./my-model/model.sig

echo ""
echo "      Model signed! Checking signature..."
echo ""

# Step 3: Get identity from user (verify command requires identity to be specified)
echo "[3/6] Getting your signing identity..."
echo ""
echo "      When you signed in via the browser, Sigstore used your email as your identity."
echo "      - If you signed in with GitHub: use your GitHub account's primary email"
echo "      - If you signed in with Google: use your Google email"
echo "      - If you signed in with Microsoft: use your Microsoft email"
echo ""
read -p "      Enter your certificate identity (e.g., your.email@gmail.com): " CERT_IDENTITY
echo ""
echo "      Common OIDC issuers:"
echo "        - Google:    https://accounts.google.com"
echo "        - GitHub:    https://github.com/login/oauth"
echo "        - Microsoft: https://login.microsoftonline.com"
echo ""
read -p "      Enter your OIDC issuer: " OIDC_ISSUER

echo ""
echo "      Verifying signature with provided identity..."
model_signing verify sigstore ./my-model \
  --signature ./my-model/model.sig \
  --identity "${CERT_IDENTITY}" \
  --identity_provider "${OIDC_ISSUER}"

# Step 4: Create tarball and ConfigMap
echo ""
echo "[4/6] Packaging model and creating Kubernetes resources..."

# COPYFILE_DISABLE prevents macOS from adding ._* metadata files
COPYFILE_DISABLE=1 tar -czvf my-model.tar.gz my-model/

kubectl apply -f prepare.yaml
kubectl delete configmap model-data -n local-signing --ignore-not-found
kubectl create configmap model-data -n local-signing --from-file=my-model.tar.gz

echo ""

# Step 5: Copy model to PVC
echo "[5/6] Copying model to PVC..."
kubectl delete job copy-model -n local-signing --ignore-not-found
kubectl apply -f copy-model-job.yaml
kubectl wait --for=condition=complete job/copy-model -n local-signing --timeout=120s

echo ""

# Step 6: Update verify.yaml and deploy
echo "[6/6] Deploying verification resources..."

# Create a temporary verify.yaml with actual values
cat > verify-generated.yaml << EOF
---
apiVersion: ml.sigstore.dev/v1alpha1
kind: ModelValidation
metadata:
  name: local-signed-model
  namespace: local-signing
spec:
  config:
    sigstoreConfig:
      certificateIdentity: "${CERT_IDENTITY}"
      certificateOidcIssuer: "${OIDC_ISSUER}"
  model:
    path: /data/my-model
    signaturePath: /data/my-model/model.sig
---
apiVersion: v1
kind: Pod
metadata:
  name: whatever-workload
  namespace: local-signing
  labels:
    validation.ml.sigstore.dev/ml: "local-signed-model"
spec:
  containers:
  - name: whatever-workload
    image: nginx
    ports:
    - containerPort: 80
    volumeMounts:
    - name: model-storage
      mountPath: /data
  volumes:
  - name: model-storage
    persistentVolumeClaim:
      claimName: local-models
EOF

kubectl delete pod whatever-workload -n local-signing --ignore-not-found
kubectl delete modelvalidation local-signed-model -n local-signing --ignore-not-found
kubectl apply -f verify-generated.yaml

echo ""
echo "=============================================="
echo "  Deployment Complete!"
echo "=============================================="
echo ""
echo "Your model was signed with:"
echo "  Identity: ${CERT_IDENTITY}"
echo "  Issuer:   ${OIDC_ISSUER}"
echo ""
echo "Check the status with:"
echo "  kubectl get pods -n local-signing"
echo "  kubectl logs whatever-workload -n local-signing -c model-validation-init"
echo ""
echo "If the pod is Running, verification succeeded!"
echo ""
