# Model Validation Operator - Architecture Visuals

This document contains visual explanations of how the Model Validation Operator works.

---

## Table of Contents

1. [High-Level Architecture](#high-level-architecture)
2. [The Three Core Components](#the-three-core-components)
3. [Webhook Flow](#webhook-flow)
4. [Pod Modification Process](#pod-modification-process)
5. [Init Container Execution](#init-container-execution)
6. [Namespace Separation](#namespace-separation)
7. [Cluster-Scoped vs Namespaced Resources](#cluster-scoped-vs-namespaced-resources)

---

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              KUBERNETES CLUSTER                             │
│                                                                             │
│  ┌─────────────────────────┐     ┌────────────────────────────────────────┐│
│  │   ModelValidation CR    │     │           Your Pod (before)            ││
│  │                         │     │  ┌──────────────────────────────────┐  ││
│  │ "Verify models signed   │     │  │ Container: my-ml-app             │  ││
│  │  by jane@example.com    │     │  │ - Uses model at /data/model      │  ││
│  │  using Sigstore"        │     │  └──────────────────────────────────┘  ││
│  └─────────────────────────┘     └────────────────────────────────────────┘│
│             │                                      │                        │
│             │    ┌──────────────────┐              │                        │
│             └───▶│   WEBHOOK        │◀─────────────┘                        │
│                  │                  │  (intercepts pod creation)            │
│                  │  "I see this pod │                                       │
│                  │   needs model    │                                       │
│                  │   validation!"   │                                       │
│                  └────────┬─────────┘                                       │
│                           │                                                 │
│                           ▼                                                 │
│  ┌────────────────────────────────────────────────────────────────────────┐│
│  │                     Your Pod (after webhook)                           ││
│  │  ┌─────────────────────────────────────────────────────────────────┐   ││
│  │  │ INIT Container: model-validation (RUNS FIRST!)                  │   ││
│  │  │ - Runs: model_signing verify /data/model --signature /data/sig  │   ││
│  │  │ - If PASS: exits 0, main container starts                       │   ││
│  │  │ - If FAIL: exits non-zero, pod fails to start                   │   ││
│  │  └─────────────────────────────────────────────────────────────────┘   ││
│  │  ┌─────────────────────────────────────────────────────────────────┐   ││
│  │  │ Container: my-ml-app (ONLY runs if init container passes)       │   ││
│  │  │ - Uses model at /data/model                                     │   ││
│  │  └─────────────────────────────────────────────────────────────────┘   ││
│  └────────────────────────────────────────────────────────────────────────┘│
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## The Three Core Components

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│   1. THE MODEL (files on disk)                                              │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │  Just files! Like:                                                  │   │
│   │  - saved_model.pb (the neural network weights)                      │   │
│   │  - variables/variables.data-00000-of-00001                          │   │
│   │  - model.sig (the signature file)                                   │   │
│   │                                                                     │   │
│   │  The model does NOT run. It's just DATA.                            │   │
│   │  Like a recipe book — it doesn't cook, it just contains instructions│   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
│   2. THE APP (your code)                                                    │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │  Your application that USES the model:                              │   │
│   │  - Loads the model files into memory                                │   │
│   │  - Feeds data into the model                                        │   │
│   │  - Gets predictions out                                             │   │
│   │                                                                     │   │
│   │  Example: A Python app using TensorFlow to classify images          │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
│   3. THE POD (the "box" that runs everything)                               │
│   ┌─────────────────────────────────────────────────────────────────────┐   │
│   │  A Pod is just a CONTAINER that runs your app.                      │   │
│   │  Think of it as a mini virtual machine.                             │   │
│   │                                                                     │   │
│   │  The pod:                                                           │   │
│   │  - Runs your app (the container)                                    │   │
│   │  - Has access to storage where the model files live                 │   │
│   │  - Has CPU/memory to execute code                                   │   │
│   └─────────────────────────────────────────────────────────────────────┘   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Simple Analogy

| Thing | Analogy |
|-------|---------|
| **Model** | A recipe book (just information, doesn't do anything by itself) |
| **App** | A chef (reads the recipe and cooks food) |
| **Pod** | The kitchen (the place where the chef works, has access to the recipe book) |

---

## Webhook Flow

### Step-by-Step Process

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│  1. You run: kubectl apply -f my-pod.yaml                                   │
│                           │                                                 │
│                           ▼                                                 │
│  2. Kubernetes API Server receives the request                              │
│     "Someone wants to create a Pod"                                         │
│                           │                                                 │
│                           ▼                                                 │
│  3. API Server checks: "Are there any webhooks that want to see this?"      │
│     YES! The model-validation-operator webhook is registered!               │
│                           │                                                 │
│                           ▼                                                 │
│  4. API Server sends the Pod YAML to the webhook                            │
│     (running in the operator pod)                                           │
│                           │                                                 │
│                           ▼                                                 │
│  ┌─────────────────────────────────────────────────────────────────────┐    │
│  │  WEBHOOK (inside operator pod) thinks:                              │    │
│  │                                                                     │    │
│  │  "Let me check this pod..."                                         │    │
│  │  → Does it have label 'validation.ml.sigstore.dev/ml'? YES!         │    │
│  │  → The value is "my-model-rules"                                    │    │
│  │  → Let me find the ModelValidation CR named "my-model-rules"        │    │
│  │  → Found it! It says verify with Sigstore, identity=jane@gmail.com  │    │
│  │                                                                     │    │
│  │  "I will MODIFY this pod before it gets created!"                   │    │
│  │  → Add an init container that runs model_signing verify             │    │
│  └─────────────────────────────────────────────────────────────────────┘    │
│                           │                                                 │
│                           ▼                                                 │
│  5. Webhook returns the MODIFIED Pod YAML back to API Server               │
│                           │                                                 │
│                           ▼                                                 │
│  6. API Server creates the MODIFIED pod (not your original!)               │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## Pod Modification Process

### Before vs After Webhook

```
WHAT YOU WROTE:                          WHAT ACTUALLY RUNS:

┌──────────────────────┐                ┌──────────────────────────────────┐
│ Pod                  │                │ Pod                              │
│                      │                │                                  │
│ Containers:          │    WEBHOOK     │ Init Containers:                 │
│ ┌──────────────────┐ │   ────────►    │ ┌──────────────────────────────┐ │
│ │ classifier-app   │ │   MODIFIES     │ │ model-validation (INJECTED!) │ │
│ │                  │ │                │ │ Runs verification first      │ │
│ └──────────────────┘ │                │ └──────────────────────────────┘ │
│                      │                │                                  │
│                      │                │ Containers:                      │
│                      │                │ ┌──────────────────────────────┐ │
│                      │                │ │ classifier-app (your app)    │ │
│                      │                │ │ Only runs if init passes     │ │
│                      │                │ └──────────────────────────────┘ │
└──────────────────────┘                └──────────────────────────────────┘
```

---

## Init Container Execution

### Execution Order

```
Pod starts
    │
    ▼
┌─────────────────────────────────────────────────────────┐
│  INIT CONTAINER: model-validation                       │
│                                                         │
│  Runs: model_signing verify sigstore /data ...          │
│                                                         │
│  Checks:                                                │
│  - Is there a signature file at /data/model.sig?        │
│  - Does the signature match the model files?            │
│  - Was it signed by jane@gmail.com?                     │
│                                                         │
│  Result:                                                │
│  ✅ All checks pass → Exit code 0 → Continue            │
│  ❌ Any check fails → Exit code 1 → Pod FAILS           │
└─────────────────────────────────────────────────────────┘
    │
    │ (only if init container succeeded)
    ▼
┌─────────────────────────────────────────────────────────┐
│  YOUR CONTAINER: classifier-app                         │
│                                                         │
│  Now your app starts and uses the model at /data        │
│  You KNOW the model is authentic because it was         │
│  verified before your app could touch it!               │
└─────────────────────────────────────────────────────────┘
```

### With vs Without the Operator

```
WITHOUT the operator:
┌─────────────────────────────────────────────┐
│ Pod starts                                  │
│     ↓                                       │
│ App runs immediately                        │
│     ↓                                       │
│ App loads model from /data/                 │  ← Model could be FAKE!
│     ↓                                       │
│ App makes predictions (possibly wrong!)     │
└─────────────────────────────────────────────┘

WITH the operator:
┌─────────────────────────────────────────────┐
│ Pod starts                                  │
│     ↓                                       │
│ INIT CONTAINER runs FIRST                   │
│     ↓                                       │
│ Verifies model signature at /data/model.sig │  ← Checks if model is real!
│     ↓                                       │
│ ✅ Pass? → App runs, loads verified model   │
│ ❌ Fail? → Pod crashes, app NEVER runs      │
└─────────────────────────────────────────────┘
```

---

## Namespace Separation

### Two Namespaces Setup

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│  NAMESPACE 1: model-validation-operator-system                              │
│  Label: validation.ml.sigstore.dev/ignore: "true"                           │
│  Webhook: IGNORES this namespace                                            │
│                                                                             │
│  Contains:                                                                  │
│  ┌─────────────────────────────────────────────────────────────────────┐    │
│  │ • Operator Pod (controller-manager)                                 │    │
│  │ • Webhook Service                                                   │    │
│  │ • ServiceAccount, RBAC, Certificates                                │    │
│  │                                                                     │    │
│  │ This is the OPERATOR itself - it should NOT be validated            │    │
│  └─────────────────────────────────────────────────────────────────────┘    │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│  NAMESPACE 2: testing (or any other namespace you create)                   │
│  Label: NONE (no ignore label)                                              │
│  Webhook: PROCESSES pods in this namespace                                  │
│                                                                             │
│  Contains:                                                                  │
│  ┌─────────────────────────────────────────────────────────────────────┐    │
│  │ • ModelValidation CR (the validation rules)                         │    │
│  │ • PVC/Storage (where the model files live)                          │    │
│  │ • Your application Pods (with the magic label)                      │    │
│  │ • Any Jobs to download/prepare models                               │    │
│  │                                                                     │    │
│  │ This is YOUR WORKLOAD - pods here CAN be validated                  │    │
│  └─────────────────────────────────────────────────────────────────────┘    │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Visual Summary

```
Operator Namespace (IGNORED):          User Namespace (PROCESSED):
┌────────────────────────────┐        ┌────────────────────────────────────┐
│ model-validation-operator- │        │ testing                            │
│ system                     │        │                                    │
│                            │        │ ┌──────────────────────────────┐   │
│ • controller-manager pod   │        │ │ PVC: models (storage)        │   │
│ • webhook service          │        │ └──────────────────────────────┘   │
│ • RBAC, certs, etc.        │        │                                    │
│                            │        │ ┌──────────────────────────────┐   │
│ Label:                     │        │ │ ModelValidation CR           │   │
│ ignore=true                │        │ │ (verification rules)         │   │
│                            │        │ └──────────────────────────────┘   │
│ Webhook says:              │        │                                    │
│ "Skip this namespace"      │        │ ┌──────────────────────────────┐   │
│                            │        │ │ Pod: whatever-workload       │   │
└────────────────────────────┘        │ │ (YOUR app with magic label)  │   │
                                      │ │ → Gets init container added! │   │
                                      │ └──────────────────────────────┘   │
                                      │                                    │
                                      │ No ignore label                    │
                                      │ Webhook says: "Process this!"      │
                                      └────────────────────────────────────┘
```

---

## Cluster-Scoped vs Namespaced Resources

### Where Resources Live

```
┌─────────────────────────────────────────────────────────────────────────┐
│                         CLUSTER (global)                                │
│                                                                         │
│  ┌─────────────────────────────────────────────────────────────────┐    │
│  │  MutatingWebhookConfiguration: mutating-webhook-configuration   │    │
│  │  (cluster-scoped, no namespace)                                 │    │
│  │                                                                 │    │
│  │  Says: "When pods are created, call this service..."            │    │
│  │          ↓                                                      │    │
│  │          points to                                              │    │
│  │          ↓                                                      │    │
│  └──────────┼──────────────────────────────────────────────────────┘    │
│             │                                                           │
│             ▼                                                           │
│  ┌─────────────────────────────────────────────────────────────────┐    │
│  │  Namespace: model-validation-operator-test                      │    │
│  │                                                                 │    │
│  │  ┌───────────────────────────────────────────────────────────┐  │    │
│  │  │  Service: model-validation-webhook (port 443)             │  │    │
│  │  │           ↓                                               │  │    │
│  │  │  Pod: controller-manager (runs the actual webhook code)   │  │    │
│  │  └───────────────────────────────────────────────────────────┘  │    │
│  └─────────────────────────────────────────────────────────────────┘    │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

### Resource Types

| Type | Examples | Belongs to a namespace? |
|------|----------|------------------------|
| **Cluster-scoped** | MutatingWebhookConfiguration, ClusterRole, Namespace, Node, PersistentVolume | NO — applies to entire cluster |
| **Namespaced** | Pod, Service, Secret, ConfigMap, Deployment | YES — lives inside a namespace |

---

## Model Storage and Access

### How the Pod Accesses the Model

```
OUTSIDE THE POD:                    INSIDE THE POD:
┌──────────────────────┐           ┌──────────────────────────────┐
│ Persistent Volume    │           │ Pod                          │
│ (storage)            │           │                              │
│                      │           │  /data/                      │
│  model files here    │──mount───▶│    saved_model.pb            │
│                      │           │    variables/                │
│                      │           │    model.sig                 │
└──────────────────────┘           │                              │
                                   │  App reads from /data/       │
                                   └──────────────────────────────┘
```

---

## Pod Types in This Project

### Operator Pod vs Your Application Pods

```
┌─────────────────────────────────────────────────┐
│  Namespace: model-validation-operator-system    │
│                                                 │
│  ┌─────────────────────────────────────────┐    │
│  │  Pod: controller-manager-xxxxx          │    │
│  │  (THE OPERATOR - always running)        │    │
│  │                                         │    │
│  │  - Watches for ModelValidation CRs      │    │
│  │  - Runs webhook server on port 9443     │    │
│  │  - Injects init containers into pods    │    │
│  └─────────────────────────────────────────┘    │
└─────────────────────────────────────────────────┘
```

| Pod Type | Who Creates It | How Many | What It Does |
|----------|----------------|----------|--------------|
| **Operator Pod** | The operator deployment | 1-2 (production uses 2 for HA) | Runs continuously, watches everything, injects init containers |
| **Your App Pods** | YOU (the user/developer) | As many as your apps need | Run your actual workload, get modified by the operator |

---

## Complete Flow Summary

```
Step 1: You deploy the operator
        → Creates 1 operator pod (always watching)

Step 2: You create a ModelValidation CR
        → "Validate models signed by jane@example.com"
        → No new pods created, just a rule stored

Step 3: You create YOUR pod with the magic label
        → You want to run your ML app
        → Webhook sees it, injects init container
        → Now your pod has 2 things: init container + your app

Step 4: Your pod starts
        → Init container runs FIRST (verifies model)
        → If OK → your app container starts
        → If FAIL → pod fails, your app never runs
```

---

## Key Concepts Summary

| Concept | Explanation |
|---------|-------------|
| **Magic Label** | `validation.ml.sigstore.dev/ml: "name"` — tells the webhook "please validate this pod" |
| **Webhook** | Code that intercepts pod creation and modifies the pod before it's created |
| **Init Container** | A container that runs BEFORE your main container. If it fails, your container never starts. |
| **model_signing verify** | The actual command that checks if the model signature is valid |
| **ModelValidation CR** | Custom resource that defines HOW to verify models (Sigstore, PKI, or public key) |
| **Operator Pod** | The always-running pod that contains the webhook and controller logic |
