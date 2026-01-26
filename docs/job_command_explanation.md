Command Flow Explained
These commands run inside the Alpine Linux container, one after another:
┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│   command:                                                                  │
│   - /bin/sh        ← Run the shell (like opening Terminal)                  │
│   - -c             ← "Execute the following string as commands"             │
│   - |              ← Multi-line string follows (YAML syntax)                │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘

Step-by-Step Flow
┌─────────────────────────────────────────────────────────────────────────────┐
│  STEP 1: wget (download)                                                    │
│  ───────────────────────────────────────────────────────────────────────────│
│                                                                             │
│  wget -O /data/tensorflow_saved_model.tar.gz \                              │
│       https://github.com/.../signed_model.tar.gz                            │
│                                                                             │
│  ┌─────────────┐                              ┌─────────────────────┐       │
│  │  GitHub     │  ─────download─────────────▶ │ /data/              │       │
│  │  Releases   │                              │ tensorflow_saved_   │       │
│  │             │                              │ model.tar.gz        │       │
│  └─────────────┘                              └─────────────────────┘       │
│                                                                             │
│  -O = "Output to this filename" (save as)                                   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘

  

┌─────────────────────────────────────────────────────────────────────────────┐
│  STEP 2: tar (extract)                                                      │
│  ───────────────────────────────────────────────────────────────────────────│
│                                                                             │
│  tar -xzvf /data/tensorflow_saved_model.tar.gz -C /data                     │
│                                                                             │
│  ┌─────────────────────────┐         ┌─────────────────────────────┐        │
│  │ tensorflow_saved_       │         │ /data/                      │        │
│  │ model.tar.gz            │ ──────▶ │ ├── model.sig               │        │
│  │ (compressed archive)    │ extract │ ├── saved_model.pb          │        │
│  │                         │         │ ├── fingerprint.pb          │        │
│  └─────────────────────────┘         │ └── variables/              │        │
│                                      │     ├── variables.data-...  │        │
│                                      │     └── variables.index     │        │
│                                      └─────────────────────────────┘        │
│                                                                             │
│  Flags:                                                                     │
│  -x = eXtract                                                               │
│  -z = gunZip (decompress .gz)                                               │
│  -v = Verbose (show verbose files being extracted)                          |
│  -f = File (the archive to extract)                                         │
│  -C = Change to directory (extract INTO /data)                              |
└─────────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────────┐
│  STEP 3: rm (cleanup)                                                       │
│  ───────────────────────────────────────────────────────────────────────────│
│                                                                             │
│  rm /data/tensorflow_saved_model.tar.gz                                     │
│  ┌─────────────────────────────┐         ┌─────────────────────────────┐    │
│  │ /data/                      │         │ /data/                      │    │
│  │ ├── tensorflow_saved_       │         │ ├── model.sig          ✅   │    │
│  │ │   model.tar.gz       🗑️   │ ──────▶ │ ├── saved_model.pb     ✅   │    │
│  │ ├── model.sig               │ delete  │ ├── fingerprint.pb     ✅   │    │
│  │ ├── saved_model.pb          │ archive │ └── variables/         ✅   │    │
│  │ └── ...                     │         │                             │    │
│  └─────────────────────────────┘         └─────────────────────────────┘    │
│                                                                             │
│  Why? Save disk space - we don't need the archive anymore                   │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘


Complete Timeline

┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│   Container starts                                                          │
│        │                                                                    │
│        ▼                                                                    │
│   /bin/sh -c "..."         ← Shell executes the commands                    │
│        │                                                                    │
│        ├─▶ wget ...        ← Download ~50MB archive                         │
│        │   (takes ~5-10s depending on network)                              │
│        │                                                                    │
│        ├─▶ tar -xzvf ...   ← Extract files                                  │
│        │   (prints: model.sig, saved_model.pb, etc.)                        │
│        │                                                                    │
│        ├─▶ rm ...          ← Delete archive                                 │
│        │                                                                    │
│        ▼                                                                    │
│   Container exits (exit code 0 = success)                                   │
│        │                                                                    │
│        ▼                                                                    │
│   Job marked as "Completed"                                                 │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘






































