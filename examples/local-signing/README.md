# Local Model Signing Guide (Option A)

This guide walks you through signing a model with your personal identity (Google/GitHub/Microsoft account) and verifying it with the model-validation-operator.

## Prerequisites

- `model_signing` CLI installed (already in devcontainer)
- A browser for OIDC authentication
- The operator deployed to your cluster (`make deploy`)
- A Kubernetes cluster (kind, minikube, etc.)

## Step 1: Create a Sample Model

```bash
cd /workspaces/model-validation-operator/examples/local-signing

# Create a simple model directory
mkdir -p my-model
echo "sample model weights" > my-model/model.weights
echo '{"version": "1.0"}' > my-model/config.json
```

## Step 2: Sign the Model

```bash
# This will open your browser for authentication
model_signing sign sigstore ./my-model --signature ./my-model/model.sig
```

You'll see output like:
```
Waiting for browser interaction...
Signing succeeded
```

**IMPORTANT:** When you sign in via the browser, Sigstore uses your email as your identity.
- If you sign in with **GitHub**: your GitHub account's primary email is used
- If you sign in with **Google**: your Google email is used
- If you sign in with **Microsoft**: your Microsoft email is used

## Step 3: Verify Locally (Optional Test)

```bash
# Replace with YOUR identity from the signing step
model_signing verify sigstore ./my-model \
  --signature ./my-model/model.sig \
  --identity "your.email@gmail.com" \
  --identity_provider "https://github.com/login/oauth"
```

**Common identity providers:**

| Login Method | `--identity` | `--identity_provider` |
|--------------|--------------|----------------------|
| Google | `you@gmail.com` | `https://accounts.google.com` |
| GitHub | `you@gmail.com` (your GitHub primary email) | `https://github.com/login/oauth` |
| Microsoft | `you@outlook.com` | `https://login.microsoftonline.com` |

## Step 4: Update verify.yaml with YOUR Identity

Edit `verify.yaml` and replace the placeholder values with your actual identity:

```yaml
sigstoreConfig:
  certificateIdentity: "your.email@gmail.com"      # ← Your email
  certificateOidcIssuer: "https://github.com/login/oauth"  # ← Your provider
```

## Step 5: Deploy to Kubernetes with the Operator

```bash
# 1. Create namespace and PVC
kubectl apply -f prepare.yaml

# 2. Wait for PVC to be bound
kubectl get pvc -n local-signing

# 3. Package the model (IMPORTANT: use COPYFILE_DISABLE on macOS!)
COPYFILE_DISABLE=1 tar -czvf my-model.tar.gz my-model/

# 4. Upload to ConfigMap
kubectl create configmap model-data -n local-signing --from-file=my-model.tar.gz

# 5. Run job to extract into PVC
kubectl apply -f copy-model-job.yaml

# 6. Wait for completion
kubectl wait --for=condition=complete job/copy-model -n local-signing --timeout=120s

# 7. Verify the copy worked
kubectl logs job/copy-model -n local-signing

# 8. Deploy ModelValidation CR and test pod
kubectl apply -f verify.yaml

# 9. Watch the pod - if it reaches Running, verification succeeded!
kubectl get pods -n local-signing -w
```

## Step 6: Verify the Operator Did Its Job

```bash
# Check pod status
kubectl get pods -n local-signing

# See the init container verification logs
kubectl logs whatever-workload -n local-signing -c model-validation

# Expected output on success:
# Verification succeeded
```

If the pod is `Running`, the operator successfully verified your model signature!

---

## Troubleshooting

### Error: "Extra files found in model"

```
Verification failed with error: Signature mismatch: ["Extra files found in model 'my-model': ._config.json, ._model.sig, ._model.weights"]
```

**Cause:** macOS creates hidden `._*` metadata files (AppleDouble files) when creating tarballs. These files weren't present when you signed the model, so verification fails.

**Solution:**

```bash
# 1. Delete everything and start fresh
kubectl delete pod whatever-workload -n local-signing
kubectl delete job copy-model -n local-signing
kubectl delete configmap model-data -n local-signing
kubectl delete pvc local-models -n local-signing

# 2. Recreate PVC
kubectl apply -f prepare.yaml

# 3. Create tarball WITHOUT macOS metadata (key fix!)
COPYFILE_DISABLE=1 tar -czvf my-model.tar.gz my-model/

# 4. Re-deploy
kubectl create configmap model-data -n local-signing --from-file=my-model.tar.gz
kubectl apply -f copy-model-job.yaml
kubectl wait --for=condition=complete job/copy-model -n local-signing --timeout=120s
kubectl apply -f verify.yaml
```

### Error: "Certificate's SANs do not match"

```
Verification failed with error: Certificate's SANs do not match your@email.com; actual SANs: {'actual@email.com'}
```

**Cause:** The identity in `verify.yaml` doesn't match the email embedded in the signature.

**Solution:** Update `verify.yaml` with the actual email shown in the error message:

```yaml
certificateIdentity: "actual@email.com"  # Use the email from the error
```

### Error: "configmap not found"

```
MountVolume.SetUp failed for volume "model-source": configmap "model-data" not found
```

**Cause:** The ConfigMap wasn't created or has a typo in the name.

**Solution:**

```bash
# Check if ConfigMap exists
kubectl get configmap -n local-signing

# Create it (make sure the name is model-data, not model-date!)
kubectl create configmap model-data -n local-signing --from-file=my-model.tar.gz
```

### Pod stuck in Init:Error

**Cause:** The init container (verification) is failing.

**Solution:** Check the init container logs:

```bash
kubectl logs whatever-workload -n local-signing -c model-validation
```

### Clean Start (Reset Everything)

If things are broken and you want to start fresh:

```bash
# Delete all resources in the namespace
kubectl delete namespace local-signing

# Re-run from Step 5
kubectl apply -f prepare.yaml
# ... continue with the rest
```

---

## What Happens Behind the Scenes

```
1. You apply verify.yaml (Pod + ModelValidation CR)
         │
         ▼
2. Kubernetes API server sees Pod has label:
   validation.ml.sigstore.dev/ml: "local-signed-model"
         │
         ▼
3. API server calls the Operator's webhook
         │
         ▼
4. Operator INJECTS init container into Pod:
   ┌────────────────────────────────────────────────┐
   │ initContainers:                                │
   │ - name: model-validation                       │
   │   image: ghcr.io/sigstore/model-transparency.. │
   │   command: model_signing verify sigstore ...   │
   │   args: --identity your@email.com              │
   └────────────────────────────────────────────────┘
         │
         ▼
5. Init container verifies:
   ✓ Model files match signature
   ✓ Signed by expected identity
   ✓ Identity provider matches
         │
         ▼
6. If verification passes → main container starts
   If verification fails  → Pod stays in Init:Error
```
