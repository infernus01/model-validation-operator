# Local Setup Guide & Troubleshooting

This guide documents how to run the Model Validation Operator locally on a Kind cluster, including common errors and their solutions.

## Prerequisites

- **Kind** (Kubernetes in Docker) cluster running
- **kubectl** configured to talk to your cluster
- **Docker** or **Podman** for building images
- **OpenSSL** for generating TLS certificates

---

## Complete Working Setup (Copy-Paste Ready)

This section contains the exact commands that work. Follow these step-by-step to avoid all the common errors.

### Step 1: Build and Load the Operator Image

```bash
# Build the operator image (IMPORTANT: use --load for buildx)
docker build --load -t model-validation-operator:testing -f Dockerfile .

# Load image into Kind cluster
kind load docker-image model-validation-operator:testing --name kind
```

### Step 2: Deploy the Operator

```bash
# Deploy using testing overlay
kubectl apply -k config/overlays/testing

# Wait for namespace to be created, then check the operator pod
kubectl get pods -n model-validation-operator-test
```

### Step 3: Generate and Install TLS Certificates

The testing overlay creates an empty TLS secret. You must populate it:

```bash
# Generate self-signed certificate
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout tls.key -out tls.crt \
  -subj "/CN=model-validation-webhook.model-validation-operator-test.svc" \
  -addext "subjectAltName=DNS:model-validation-webhook.model-validation-operator-test.svc,DNS:model-validation-webhook.model-validation-operator-test.svc.cluster.local"

# Delete the empty placeholder secret and create with real certs
kubectl delete secret example-webhook-tls -n model-validation-operator-test
kubectl create secret tls example-webhook-tls \
  --cert=tls.crt \
  --key=tls.key \
  -n model-validation-operator-test

# Restart the operator pod to pick up new certs
kubectl delete pod -n model-validation-operator-test -l control-plane=controller-manager

# Clean up local files
rm tls.crt tls.key
```

### Step 4: Patch Webhook with CA Bundle

Kubernetes needs to trust the self-signed certificate:

```bash
# Get the CA bundle from the secret
CA_BUNDLE=$(kubectl get secret example-webhook-tls -n model-validation-operator-test -o jsonpath='{.data.tls\.crt}')

# Patch the webhook configuration
kubectl patch mutatingwebhookconfiguration mutating-webhook-configuration \
  --type='json' \
  -p="[{\"op\": \"replace\", \"path\": \"/webhooks/0/clientConfig/caBundle\", \"value\":\"${CA_BUNDLE}\"}]"
```

### Step 5: Verify Operator is Running

```bash
kubectl get pods -n model-validation-operator-test
# Should show: STATUS = Running, READY = 1/1
```

### Step 6: Build and Sign a Test Model (Public Key Method)

```bash
# Generate test keys and sign the model
make e2e-build-test-model
```
or,
```bash
# Rebuild with --load (buildx requirement)
cd testdata && docker build --load --no-cache -t model-validation-test-model:latest -f docker/test-model.Dockerfile .
cd ..

# Load into Kind
kind load docker-image model-validation-test-model:latest --name kind
```

### Step 7: Setup Test Namespace and Model Data

```bash
# Create test namespace
kubectl create namespace testing

# Create PVC for model storage
kubectl apply -f - <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: models
  namespace: testing
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 100Mi
EOF

# Copy model data to PVC (WITHOUT the public key - keep it separate!)
kubectl apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: model-setup
  namespace: testing
spec:
  restartPolicy: Never
  containers:
    - name: setup
      image: model-validation-test-model:latest
      imagePullPolicy: Never
      command: ["sh", "-c", "cp -r /data/* /model-data/ && echo 'Done'"]
      volumeMounts:
        - name: model-storage
          mountPath: /model-data
  volumes:
    - name: model-storage
      persistentVolumeClaim:
        claimName: models
EOF

# Wait for setup to complete
sleep 15
kubectl logs -n testing model-setup

# Create ConfigMap with public key (kept SEPARATE from model directory)
kubectl create configmap public-key --from-file=test_public_key.pub=testdata/docker/test_public_key.pub -n testing
```

### Step 8: Create ModelValidation CR

```bash
kubectl apply -f - <<EOF
apiVersion: ml.sigstore.dev/v1alpha1
kind: ModelValidation
metadata:
  name: pubkey-test
  namespace: testing
spec:
  config:
    publicKeyConfig:
      keyPath: /keys/test_public_key.pub
  model:
    path: /data
    signaturePath: /data/model.sig
EOF
```

### Step 9: Deploy Test Workload

```bash
kubectl apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: test-workload
  namespace: testing
  labels:
    validation.ml.sigstore.dev/ml: "pubkey-test"
spec:
  containers:
  - name: app
    image: nginx
    ports:
    - containerPort: 80
    volumeMounts:
    - name: model-storage
      mountPath: /data
    - name: public-key
      mountPath: /keys
  volumes:
  - name: model-storage
    persistentVolumeClaim:
      claimName: models
  - name: public-key
    configMap:
      name: public-key
EOF
```

### Step 10: Verify Success

```bash
# Watch the pod status
kubectl get pod test-workload -n testing -w

# Should eventually show: STATUS = Running, READY = 1/1

# Check validation logs
kubectl logs -n testing test-workload -c model-validation
# Should show: "Verification succeeded"
```

---

## Common Errors & Solutions

### Error 1: Webhook Connection Refused

**Symptom:**
```
Error from server (InternalError): failed calling webhook "pods.validation.ml.sigstore.dev": 
failed to call webhook: Post "https://model-validation-webhook.model-validation-operator-test.svc:443/mutate-v1-pod?timeout=10s": 
dial tcp 10.96.76.165:443: connect: connection refused
```

**What it means:**  
The webhook service exists in Kubernetes, but nothing is answering. The operator pod that handles webhook requests isn't running.

**How to diagnose:**
```bash
kubectl get pods -n model-validation-operator-test
kubectl describe pod -n model-validation-operator-test -l control-plane=controller-manager
```

**Root cause:**  
Usually one of these:
1. Operator pod crashed
2. Operator image doesn't exist
3. TLS certificates are missing or invalid

---

### Error 2: ImagePullBackOff

**Symptom:**
```
Events:
  Warning  Failed   kubelet  Failed to pull image "model-validation-operator:testing": 
  failed to resolve reference "docker.io/library/model-validation-operator:testing": 
  pull access denied, repository does not exist or may require authorization
```

**What it means:**  
Kubernetes is trying to pull the operator image from Docker Hub, but it doesn't exist there. This is a local project - you need to build the image yourself.

**Solution:**
```bash
# Build with --load flag (critical for buildx)
docker build --load -t model-validation-operator:testing -f Dockerfile .

# Load into Kind
kind load docker-image model-validation-operator:testing --name kind

# Restart the pod
kubectl delete pod -n model-validation-operator-test -l control-plane=controller-manager
```

**Why `--load` is needed:**  
Docker Buildx with the container driver caches builds but does NOT export to your local Docker daemon by default. Without `--load`, you'll see:
```
WARNING: No output specified with docker-container driver. 
Build result will only remain in the build cache.
```

**Why Kind needs explicit image loading:**  
Kind runs Kubernetes inside Docker containers with its own isolated image registry. Even if an image exists locally, Kind can't see it unless you load it with `kind load docker-image`.

---

### Error 3: CrashLoopBackOff

**Symptom:**
```
State:          Waiting
  Reason:       CrashLoopBackOff
Last State:     Terminated
  Reason:       Error
  Exit Code:    1
```

**What it means:**  
The container starts but crashes immediately. Something in the application is failing during startup.

**How to diagnose:**
```bash
kubectl logs -n model-validation-operator-test -l control-plane=controller-manager --previous
```

---

### Error 4: TLS Certificate Invalid (Failed to Find PEM Data)

**Symptom (in logs):**
```
ERROR   setup   Failed to initialize webhook certificate watcher   
{"error": "tls: failed to find any PEM data in certificate input"}
```

**What it means:**  
The operator expects TLS certificates to secure the webhook, but the certificate data is missing, empty, or in the wrong format.

**How to verify:**
```bash
kubectl get secret example-webhook-tls -n model-validation-operator-test -o yaml
```

If you see empty values like this, that's the problem:
```yaml
data:
  ca.crt: ""
  tls.crt: ""
  tls.key: ""
```

**Solution:** Generate and install proper TLS certificates (see Step 3 in Complete Working Setup above).

**Why this happens:**  
The `testing` overlay creates a placeholder secret with empty values. It expects you to manually populate it with real certificates.

---

### Error 5: x509 Certificate Signed by Unknown Authority

**Symptom:**
```
failed to call webhook: Post "https://model-validation-webhook...": 
tls: failed to verify certificate: x509: certificate signed by unknown authority
```

**What it means:**  
The webhook is running and using its certificate, but Kubernetes doesn't trust it. The webhook configuration is missing the CA bundle.

**Solution:**
```bash
CA_BUNDLE=$(kubectl get secret example-webhook-tls -n model-validation-operator-test -o jsonpath='{.data.tls\.crt}')

kubectl patch mutatingwebhookconfiguration mutating-webhook-configuration \
  --type='json' \
  -p="[{\"op\": \"replace\", \"path\": \"/webhooks/0/clientConfig/caBundle\", \"value\":\"${CA_BUNDLE}\"}]"
```

---

### Error 6: Wrong Container Name When Checking Logs

**Symptom:**
```
error: container model-validation is not valid for pod download-extract-model-gsxh4
```

**What it means:**  
You're trying to view logs of a container that doesn't exist in that pod.

**Explanation:**  
The `model-validation` init container is only injected into pods that have the label `validation.ml.sigstore.dev/ml`. The `download-extract-model` job doesn't have that label.

**Correct usage:**
```bash
kubectl logs -n testing test-workload -c model-validation
```

---

### Error 7: Sigstore Certificate SAN Mismatch

**Symptom:**
```
Verification failed with error: Certificate's SANs do not match 
https://github.com/sigstore/model-validation-operator/...
actual SANs: {'https://github.com/miyunari/model-validation-controller/...'}
```

**What it means:**  
The model was signed by a different identity than what your ModelValidation CR expects. The certificate identity in your config doesn't match the actual signer.

**Solution:**  
Update the `certificateIdentity` in your ModelValidation CR to match the actual signer, or use a model signed by the expected identity.

---

### Error 8: Sigstore Unsupported Key Type

**Symptom:**
```
Verification failed with error: invalid log entry: unsupported key type: 7
```

**What it means:**  
There's a version mismatch between the signing tool and verification tool. The signature was created with a newer format that the verifier doesn't support.

**Solution:**  
Use public key verification instead of Sigstore, or ensure both signing and verification use compatible versions.

---

### Error 9: Signature Mismatch

**Symptom:**
```
Verification failed with error: Signature mismatch
```

**What it means:**  
The files in the model directory don't match what was originally signed. This happens when:
1. Files were added after signing (like putting the public key in the model directory)
2. Files were modified
3. Files are missing

**Solution:**  
Keep extra files (like public keys) in a SEPARATE directory from the model. Mount them using ConfigMaps or Secrets to a different path.

**Example - Wrong:**
```bash
# DON'T put the public key in the model directory
cp /keys/test_public_key.pub /data/  # This breaks verification!
```

**Example - Correct:**
```yaml
# Mount public key to /keys, model to /data
volumeMounts:
- name: model-storage
  mountPath: /data        # Model files only
- name: public-key
  mountPath: /keys        # Public key separate
```

---

### Error 10: No Such Option (CLI Flag Errors)

**Symptom:**
```
Error: No such option: --ignore_unsigned_files
```

**What it means:**  
The CLI flag you're trying to use doesn't exist for that verification method. Different verification methods (sigstore, key, certificate) support different flags.

**Solution:**  
Check the available options for your verification method:
```bash
# For public key verification
model_signing verify key --help
```

---

## Understanding the Architecture

### How the Webhook Works

1. You create a `ModelValidation` custom resource that defines:
   - Where the AI model is located
   - Where the signature file is
   - How to verify the signature (Sigstore, PKI, or public key)

2. When any pod with the label `validation.ml.sigstore.dev/ml: "<name>"` is created, the webhook intercepts it

3. The webhook injects an init container that:
   - Runs before your main application container
   - Verifies the model's signature
   - Blocks the pod from starting if verification fails

### Why TLS is Required

Kubernetes requires all admission webhooks to use HTTPS. The webhook receives sensitive information about pods being created, so the connection must be encrypted. That's why the operator needs valid TLS certificates to start.

### Why Keep Public Keys Separate from Model Directory

When a model is signed, the signature covers ALL files in the directory. If you add any file afterward (even the public key used for verification), the signature won't match anymore. Always mount keys/certificates from ConfigMaps or Secrets to a separate path.

---

## Cleanup

```bash
# Remove test workloads
kubectl delete pod test-workload -n testing
kubectl delete pod model-setup -n testing
kubectl delete modelvalidation pubkey-test -n testing
kubectl delete configmap public-key -n testing
kubectl delete pvc models -n testing
kubectl delete namespace testing

# Remove the operator
kubectl delete -k config/overlays/testing

# Remove local certificate files if any
rm -f tls.crt tls.key
```

---

## Alternative: Development Mode (No Webhook)

If you just want to test the controller logic without webhook complexity:

```bash
kubectl apply -k config/overlays/development
```

This deploys the operator without the webhook, so no TLS certificates are needed. However, pods won't get the validation init container injected automatically.

---

## Quick Reference: Key Commands

| Task | Command |
|------|---------|
| Build operator image | `docker build --load -t model-validation-operator:testing -f Dockerfile .` |
| Load image to Kind | `kind load docker-image <image> --name kind` |
| Check operator status | `kubectl get pods -n model-validation-operator-test` |
| Check operator logs | `kubectl logs -n model-validation-operator-test -l control-plane=controller-manager` |
| Check validation logs | `kubectl logs -n testing <pod-name> -c model-validation` |
| Get webhook name | `kubectl get mutatingwebhookconfiguration` |
| Restart operator pod | `kubectl delete pod -n model-validation-operator-test -l control-plane=controller-manager` |

