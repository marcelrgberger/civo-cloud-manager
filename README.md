# Civo Cloud Manager

[![Download on the App Store](https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg)](https://apps.apple.com/de/app/civocloudmanager/id6760776010)

A native macOS app for managing Civo Cloud infrastructure from the menu bar and a full dashboard. Published by **DigitalFreedom Global LLC**, trading as DigitalFreedom.

The shipped app requires **macOS 15 or later**, matching the native Xcode target, and a Civo account with an API key. The app connects directly to Civo, Kubernetes and S3-compatible endpoints, asks public IP lookup services for your address and shows the publisher's support portal in the Support tab. SwiftUI, Foundation, Security, CryptoKit, StoreKit and other Apple frameworks provide the implementation; no third-party runtime dependencies or cloud CLI are required.

Pause and restore currently support individual objects up to 64 MiB. Larger objects are rejected before copying or recreating a store; existing backups remain intact and can be recovered with an external S3 client. This limit also applies to backups created by older app versions. New backups record object ACLs and tags privately and verify their restoration before deleting backup data. Older nonempty backups without this security metadata require recovery with an external S3 client and explicit permission setup.

## Features

| Area | Capabilities |
| --- | --- |
| Menu bar | Open/close access for the current public IP, per-firewall ports, bulk actions, named IP presets, timed access, refresh every 60 seconds |
| Dashboard | Quotas, dashboard link for quota increase requests, resource navigation, quick search (⌘K), JSON export with secret redaction |
| Compute | Create/delete instances (with count, public IP, initial user, reverse DNS and startup script; several at once only after a cost confirmation), start/stop, soft and hard reboot (each confirmed first), upward resize with estimated cost change (confirmed first), firewall change within the instance network (confirmed first), attaching and detaching volumes of the instance network (detaching confirmed first, with a reminder to unmount), recovery mode (entering and exiting confirmed first, with a persistent reboot reminder and the console as the only access path), reverse DNS, tag editing (removing all tags is confirmed first) and a tag filter on the instance list, in-app instance console, per-instance credential vault (username and password, this Mac only), SSH key management and local activity history |
| Kubernetes | Cluster creation (with a version from Civo's list or Civo's default and marketplace applications chosen from Civo's searchable catalog with a review before creating), version upgrades of existing clusters (newer versions only, confirmed with the current and target version), replacing a single defective worker node, node pools (change node counts, add and remove pools with a change summary, an hourly cost estimate and a separate confirmation for deleting nodes), kubeconfig export, direct API access, metrics/history, events, workloads, namespaces, services, ingresses, volumes, pod logs and command execution |
| Networking | Networks, firewall rules (create, edit protocol, ports, CIDR, direction and label with a before and after comparison, delete), load balancers (create with network, algorithm, optional traffic policy and a backend table after a cost notice; edit name, algorithm, a reported traffic policy and add backends with a before and after comparison; delete), reserved IPs (reserve, rename, assign to an instance, unassign and release, the last two confirmed by typing the name), domains and DNS records |
| Storage | Volumes, databases, object stores, object store credential management, S3 file browsing, object store pause/resume |
| Account | Billing estimates over single and multi-month periods with a per-account cache of completed months, editable rates, region selection, API health checks, legal documents |

Deletion dialogs require the resource name. Sensitive database and object store credentials, initial instance passwords and saved instance credentials use LocalAuthentication. Menu bar ownership matching and bulk closure target rules the app created, labeled `civo-cloud-<hostname>-<firewall-name>`; Kubernetes API rules use `k8s-api-<connection-id>` for exact ownership during overlapping requests. The rule editor leaves these rules and rules with a pending timer untouched, keeps the action of every rule, loads the rule again before saving and asks again when it changed elsewhere; a removed rule is never recreated. Civo treats the `pools` of a cluster update as the complete desired state, so node pool changes and pool label edits load the cluster again, apply only the user's changes to every pool as Civo reports it, never send an empty pool list and send nothing when a changed pool or its labels differ from what was shown, or while pool IDs, sizes, counts or explicitly reported metadata differ from Civo's `required_pools`. Civo may omit applied labels, taints and public-IP settings from `pools`; missing fields are preserved from the matching `required_pools` declaration, while explicit empty values remain meaningful. The label editor starts from that same declaration. This preserves requested metadata without claiming that every declared value has already reached the nodes.

Load balancer create and edit follow https://www.civo.com/api/vpc ("VPC Load Balancers"); backends are sent as part of the load balancer, there are no backend endpoints. A create form and an edit are bound to the account and region they were opened with, and Full Access, account and region are checked again when Create or Save is pressed. Create sends one request per confirmation and never repeats it; an unclear answer is shown as "may have been created" until dismissed. An edit loads the load balancer again before saving, refuses a removed one instead of recreating it, asks again when it changed elsewhere, and reads it back afterwards: only a matching answer counts as saved, a difference is reported and never corrected or sent again. Editing is offered only when Civo reports `cluster_id` empty in the documented answer form. Civo's Kubernetes cloud controller sets `cluster_id` on every load balancer it creates and finds its own load balancers by it (civo/civo-cloud-controller-manager), so a load balancer with a `cluster_id` is shown read-only with a pointer to its Kubernetes Service, and one whose answer lacks the field or uses the older `Backends` string form is shown read-only too. Civo documents the update's `backends` only as "an array of backend objects to update", which does not settle whether an omitted backend is removed, so an edit sends every existing backend unchanged plus the added ones and does not offer removing or changing existing backends. A concurrent change between the reload and the update is not detected before the read back. TLS certificates are not managed.

API Health displays all 28 Civo read checks immediately, with stable endpoint names and paths, live progress, and elapsed milliseconds for each request plus response validation. Failed, skipped and regionally unsupported checks remain distinct; checks without a request show no duration. Stop cancels the run, and changing account or region starts a fresh scoped run. Detail checks sample one available resource. This overview does not run writes, S3 operations or direct Kubernetes connections; direct cluster access remains in the Kubernetes detail view.

## Build and first launch

The native Xcode project is authoritative for the app bundle, resources and target membership.

```bash
git clone https://github.com/marcelrgberger/civo-cloud-manager.git
cd civo-cloud-manager
open CivoCloudManager.xcodeproj
# Select the CivoCloudManager scheme and run.
```

For a Release build without signing:

```bash
xcodebuild -project CivoCloudManager.xcodeproj \
  -scheme CivoCloudManager -configuration Release \
  -derivedDataPath /tmp/civo-readme-build CODE_SIGNING_ALLOWED=NO build
```

`Package.swift` supports Swift build/test checks but does not validate Xcode resource or source membership. Both the native Xcode project and the Swift package declare macOS 15 as their minimum. `project.yml` and `scripts/post_xcodegen.sh` are legacy artifacts: do not regenerate the Xcode project from them.

On first launch, use the menu bar shield to complete onboarding: enter the API key, choose a region, select managed firewalls and their ports, and optionally enable Launch at Login. The main window exposes the full resource dashboard; Help and Legal are separate windows.

The app uses standard SwiftUI/AppKit components so presentation follows the running macOS version. Newer system styling does not require raising the minimum OS; any future use of newer APIs must have availability checks and a macOS 15 fallback. A successful deployment-target build verifies API availability, but does not replace a runtime smoke test on macOS 15.

## Access and the seven-day trial

All functionality is available free for **seven elapsed days from the first initialization of StoreManager**. This is a continuous period, including time while the app is closed, rather than seven separate days of active use. The start date is stored locally in UserDefaults as `fullAccessTrialStartedAt`.

After expiry, menu bar firewall management remains free. Dashboard access requires the non-consumable Full Access purchase. The paywall waits for purchase-status loading to finish; verified owners retain access. Prices are supplied by StoreKit for the user's storefront. Purchase restoration is available. Debug builds use the same access decision.

```mermaid
flowchart TD
    A[Initialize StoreManager] --> B{Saved trial start?}
    B -->|No| C[Save current date in UserDefaults]
    B -->|Yes| D[Read saved date]
    C --> E[Trial end = start plus seven days]
    D --> E
    E --> F{Trial active or purchase owned?}
    F -->|Yes| G[Show full dashboard]
    F -->|No| H{Purchase status loaded?}
    H -->|No| I[Show loading indicator]
    I --> F
    H -->|Yes| J[Show PaywallView]
    J -->|Verified purchase or restore| F
    K[Trial clock and transaction updates] --> F
```

## Architecture

Views use observable state and view models on the main actor. Resource services call `CivoAPIClient`; Kubernetes and S3 have separate clients with different authentication. The diagram groups resource-specific types for readability; it does not imply that all dependencies are injected.

```mermaid
flowchart TB
    subgraph App[CivoCloudManagerApp]
        Menu[MenuBarView]
        Setup[OnboardingView]
        Main[MainWindowView]
        Help[HelpView]
        Legal[LegalView]
    end
    Menu --> State[AppState]
    Setup --> State
    State --> Queue[FirewallClosureQueue]
    Queue --> Disk[Atomic closure-job JSON]
    State --> Firewall[CivoFirewallService]
    State --> IP[IPDetector]
    Main --> Store[StoreManager]
    Store --> StoreKit[StoreKit 2]
    Main --> VMs[Resource view models]
    VMs --> Services[Civo resource services]
    VMs --> Kube[KubernetesAPIClient]
    VMs --> Pause[ObjectStorePauseService]
    VMs --> S3[S3Client]
    Pause --> S3
    Pause --> Services
    Firewall --> API[CivoAPIClient]
    Services --> API
    API --> Config[CivoConfig]
    API --> Cloud[Civo REST API]
    Kube --> Cluster[Kubernetes API - mTLS]
    S3 --> Objects[Object store - Signature V4]
    Main --> SSHViews[SSH key views]
    SSHViews --> SSH[SSHKeychain]
    SSH --> Keychain[macOS Keychain]
    SSH --> Backups[AES-GCM backup files]
    Legal --> Documents[LegalDocument]
    Documents --> Markdown[Localized bundled Markdown]
```

### Classes: timed firewall access

The queue and its jobs currently live in `Views/AppState.swift`. `AppState` supplies the asynchronous deletion closure to the queue; the queue itself does not own an API client.

```mermaid
classDiagram
    class AppState {
        +FirewallClosureQueue firewallClosures
        +openFirewallWithTimer(managed, minutes)
        +startAutoCloseTimer()
        +remainingMinutes(status)
        +closeAll()
    }
    class FirewallClosureQueue {
        +FirewallClosureJob[] jobs
        +String lastError
        +prepare()
        +schedule(firewallId, ruleId, region, closeAt)
        +closeDue(now, close)
        +retryFailures()
        -persist(jobs)
    }
    class FirewallClosureJob {
        <<Codable>>
        +UUID id
        +String firewallId
        +String ruleId
        +String region
        +Date closeAt
        +Int failures
        +Date nextAttempt
        +String failureMessage
    }
    class CivoFirewallService {
        +createRule(arguments) CivoRule
        +openAccess(firewallId, port, ip, label, region) CivoRule
        +closeAccess(firewallId, ruleId, region)
        +closeAllManagedRules(managedFirewalls)
    }
    class CivoAPIClient {
        +resolvedQueryItems(queryItems, defaultRegion, regionRequired)
        +get(path)
        +getArray(path)
        +getPaginatedList(path) PaginatedList
        +collectPages(filters, maxPages, fetchPage) PaginatedList
        +post(path, body)
        +put(path, body)
        +delete(path)
    }
    AppState *-- FirewallClosureQueue : supplies deletion callback
    FirewallClosureQueue *-- FirewallClosureJob
    AppState --> CivoFirewallService : calls service
    CivoFirewallService --> CivoAPIClient
```

`lastError`, `failures`, `nextAttempt` and `failureMessage` are optional in Swift; the simplified class notation omits optional markers. Throughout the class diagrams, signatures are abbreviated: static dispatch, throwing/async annotations and Swift access levels are not represented exhaustively.

### Flow: persistent firewall deadlines

Timed access supports 15 minutes, 30 minutes, one hour and two hours; unlimited access has no closure job. The create response supplies the exact rule ID, avoiding a second label-based lookup.

```mermaid
sequenceDiagram
    actor User
    participant State as AppState
    participant Queue as FirewallClosureQueue
    participant File as Application Support JSON
    participant API as CivoFirewallService
    User->>State: Open with duration
    State->>Queue: prepare()
    Queue->>File: Check storage by persisting current jobs
    Note over State,API: Abort before opening if preflight fails
    State->>API: openAccess with managed region and detected IP
    API-->>State: Created CivoRule including ID
    State->>Queue: schedule exact ID, region and deadline
    Queue->>File: Atomic write
    alt Scheduling write fails
        State->>API: Attempt immediate rollback deletion
        Note over Queue: Retain memory job for later closure if needed
    else Persisted
        State->>State: Start ten-second timer
    end
    Note over State,Queue: Startup reloads saved jobs and starts timer without opening popover
    State->>Queue: closeDue()
    Queue->>API: Invoke deletion callback for due job and saved region
    alt Deleted or HTTP 404
        Queue->>Queue: Remove job from memory
        Queue->>File: Persist remaining jobs
        Note over Queue,File: Failed writes retry locally without repeating confirmed deletion in this run
    else Deletion failed
        Queue->>Queue: Retain job, record error and next attempt
        Queue->>File: Persist retry state
    end
```

Retries wait 30, 60, 120 seconds and so on, capped at one hour. After eight failures, the job remains saved and requires **Retry** in the menu bar status area. Retry resets the failure state. Corrupt storage is not overwritten; the error includes its path, and Retry can reload a repaired file. Bulk Close All continues after individual failures and reports rule-deletion and rule-listing failures separately.

The app must be running and able to reach Civo to close a rule. Overdue jobs resume after launch; quitting or sleeping does not schedule server-side deletion. The persistent queue covers menu bar timed access, not the separate Kubernetes connection lifecycle.

### Flow: explicit request regions

All three region-aware Civo request paths (decoded, raw text and discarded response) use the same query resolver. A supplied region takes precedence over the selected default. This is request-level routing; it does not freeze every multi-request workflow's configuration.

```mermaid
flowchart TD
    A[Query items and selected default region] --> B{Explicit region supplied?}
    B -->|Yes| C{Nonempty and all supplied values agree?}
    C -->|No| X[Throw before sending request]
    C -->|Yes| D[Use explicit region]
    B -->|No| E{Region required?}
    E -->|No| F[Keep query without region]
    E -->|Yes| G{Default nonempty?}
    G -->|No| X
    G -->|Yes| H[Use default region]
    D --> I[Remove duplicate region items and append one]
    H --> I
    I --> J[Send request]
    F --> J
```

### Classes: Kubernetes trust and SSH backup storage

These are independent authentication/storage paths. Kubernetes imports PEM certificates and keys through Security.framework and creates a client identity; it does not shell out to OpenSSL. SSH key generation uses CryptoKit Ed25519 in `CreateSSHKeyView`, which formats the OpenSSH export. `SSHKeychain` stores encrypted backups rather than generating SSH key pairs.

```mermaid
classDiagram
    class KubeconfigParser {
        +parse(yaml) KubeconfigCredentials
    }
    class KubeconfigCredentials {
        +String server
        +Data caCertPEM
        +Data clientCertPEM
        +Data clientKeyPEM
    }
    class KubernetesAPIClient {
        -SecIdentity identity
        -SecCertificate caCert
        -URLSession session
        +handleServerTrust(trust, host, caCertificate, completionHandler)
        +validateServerTrust(trust, host, caCertificate) Bool
        +invalidate()
        +listNodes()
        +listPods(nodeName)
        +readPodResource(path, accept)
    }
    class K8sSessionDelegate {
        -KubernetesAPIClient client
        +urlSession(session, challenge, completionHandler)
    }
    class SSHKeychain {
        <<enumeration>>
        -NSLock keyLock
        +resolveKey(allowCreation, read, add) SymmetricKey
        +hasBackups(directory) Bool
        +save(name, privateKey) Bool
        +load(name) Data
        +listKeys() String[]
    }
    KubeconfigParser ..> KubeconfigCredentials : produces
    KubernetesAPIClient ..> KubeconfigCredentials : imports
    KubernetesAPIClient --> K8sSessionDelegate : session delegate proxy
    K8sSessionDelegate ..> KubernetesAPIClient : weak reference
```

### Flow: Kubernetes TLS validation

```mermaid
flowchart TD
    A[URLSession authentication challenge] --> B{Challenge type}
    B -->|Server trust| C{Trust object present?}
    C -->|No| X[Cancel authentication]
    C -->|Yes| D[Set SSL policy for requested host]
    D --> E[Use kubeconfig CA as the only trust anchor]
    E --> F{Policy and anchor setup succeeded?}
    F -->|No| X
    F -->|Yes| G{SecTrustEvaluateWithError succeeds?}
    G -->|No| X
    G -->|Yes| H[Accept evaluated server trust]
    B -->|Client certificate| I[Supply imported client identity]
    B -->|Other| J[Default handling]
```

The trust evaluation checks the server certificate chain, host and validity period. Missing trust, a wrong host, an unrelated CA or an expired leaf certificate cannot take the accept path. A weak delegate proxy avoids a session/client retain cycle; invalidation cancels outstanding requests.

In **Kubernetes → cluster → Networking → Services**, expand a Service to see Pods in its namespace matching every selector label. These matches do not establish EndpointSlice membership or readiness. ExternalName and selectorless Services explain why they have no Pod list. Selecting a Pod here or from its Node opens the same detail view with container state, previous termination, conditions, labels, annotation keys and Pod UID-scoped events. Annotation values can contain applied manifests and are omitted.

The embedded **Container Logs** pane and **Open Logs in Window** each read one selected ordinary or init container. Choose 100, 500 or 1000 lines, timestamps or the previous container instance when available. Polling replaces the bounded snapshot every three seconds after a read completes. The pane retains the newest 256 KiB and marks truncated snapshots. Pause and resume polling, refresh manually, search the current buffer, select text or turn off auto-scroll. Each window stays bound to its original cluster connection and Pod UID. A disconnect or account/region change ends that session. The view needs read permission on Pods, Pod logs and, for related events, namespace Events. Kubernetes documents the [Pod log parameters](https://kubernetes.io/docs/reference/kubernetes-api/core/pod-v1/) and [Event field selectors](https://kubernetes.io/docs/concepts/overview/working-with-objects/field-selectors/).

For an offline walkthrough, use the Debug demo launch argument `-CCMDemoData`, open a cluster, expand **Services → checkout** and select a Pod. Its `web`, `proxy` and `prepare` containers have distinct fixture logs.

The command-execution feature creates a temporary Kubernetes Job and reads its logs; it is not an interactive exec session in an existing pod.

Kubernetes auto-connect retains the selected account and region for cluster reads, kubeconfig access and automatic firewall rules. A context change invalidates the connection and cleans up owned rules through the original account. Unique labels recover rules whose creation receipt could not be decoded; failed cleanup remains tracked for another disconnect. Empty rule lists returned as JSON `null` are accepted. Tracking is in memory and does not inherit the timed queue's persistence across app restarts.

Cluster upgrades read `GET /v2/kubernetes/versions`, which Civo answers with capitalised keys (`Version`, `Type`, ...); the lower case documented keys are accepted too, from a fixed list. Only the version string is required, and it is sent back unchanged exactly as listed, with no substitution from other fields. An entry that is unreadable, has a blank version or contradicts itself on version or type is skipped; if no entry is readable the load fails with the usual parse error, and a valid list without an eligible version shows no newer version. The [endpoint audit](https://github.com/marcelrgberger/civo-cloud-manager/issues/196) exercised creation and upgrades using Civo's listed versions and records the live results and scope limits. Upgrades send `PUT /v2/kubernetes/clusters/:id` with only `kubernetes_version` and `region`, so pools and applications stay untouched. Only listed, not deprecated versions of the cluster's distribution that are strictly newer are offered; Civo documents that downgrades are not supported, and its `upgrade_available_to` hint is preselected. Civo publishes no further path rules, so it stays the authority and may still refuse a listed version. The upgrade is bound to cluster, region and account from the moment the detail was loaded; on confirm, Full Access, region and account are checked again, and the cluster and the version list are loaded again. A changed version, a cluster that is not active or not yet on its desired version (`ClusterVersionSync`), or a version no longer offered sends nothing. An accepted request is shown as requested, not finished, until the cluster reports the new version; the app never upgrades on its own.

Create Cluster reads the marketplace catalog from `GET /v2/kubernetes/applications`, documented without parameters, and sends the chosen applications in `POST /v2/kubernetes/clusters` as the documented comma separated string `Name` or `Name:Plan`, as Civo's Go client `civogo` types it, with no spaces around the commas; the earlier array of objects did not match that contract. Nothing chosen leaves the field out. Each catalog entry is read on its own, so a missing or wrongly typed field drops only that field or entry and the rest stays usable; skipped, unselectable and incomplete entries are counted in a notice. A name or plan containing `,` or `:`, or starting with `-`, which would split the list, name a plan or remove a default application, cannot be chosen, and an application with plans needs one. Entries with the same name, ignoring case and diacritics, collapse when version, description and plans match; otherwise the application is shown once, marked as listed more than once, and cannot be chosen. The live catalog in LON1 on 2026-11-22 listed `bitwarden-passwordless-dev` twice with different descriptions. Every choice is listed for review directly above Create with plan, version, Civo's untranslated description, the dependencies Civo lists and a note that applications may create resources that incur additional Civo charges, which the app does not calculate; nothing claims compatibility with the cluster. A choice records the account and region of the catalog it came from; when a reload no longer offers the application or its plan, changes its version or description, or comes from another account or region, Create stays disabled until the choice is removed or taken with the current details, and Create refuses a choice made under another account or region. Create reads the API key and region once, checks the choices against them and sends the request to exactly that account and region, even if Settings change meanwhile. A failed reload keeps the catalog and choices that were reviewed; after a change of account or region the choices stay marked and the catalog cannot be chosen from until a reload for the new account or region succeeds. Reload stays available whenever no load is running, also after a complete or partial load. Each Create form starts with an empty catalog and no choices, and answers still arriving for an earlier form are dropped. Installed applications show Civo's `installed` status as installed, installing or listed without status and the plan when Civo reports one; `configuration` and `post_install`, which can hold generated passwords, are never read. Errors of these requests and of creating a cluster show a fixed text per status class, or Civo's `reason` only when it is one short line without markup or credential-like words, never the rest of the response body. Installing applications on an existing cluster (`PUT /v2/kubernetes/clusters/:id`) and removing applications are not part of the app.

Replacing a worker node sends `POST /v2/kubernetes/clusters/:id/recycle` with the node's `hostname` and the cluster's `region`, as Civo's Go client `civogo` does. "Replace node..." is offered only next to a hostname that Civo's cluster detail lists exactly once across all node pools, since the request names the node by hostname alone. The confirmation shows cluster, region, hostname and pool and warns that workloads on the node are interrupted and its local data is lost; the node is not drained, Pod Disruption Budgets are not guaranteed, and Civo does not state how a replacement is billed. The replacement is bound to cluster, region, account and pool from the moment the detail was loaded; on confirm, Full Access, region and account are checked again and the cluster is loaded again with the same key. A node that is gone, listed twice or moved to another pool, a cluster answer without the node names of every pool, or a cluster that is not active or not yet on its desired version (an upgrade still running) sends nothing; a removed cluster (404) sends nothing either. A 4xx refusal, including 403, keeps the dialog open with Civo's reason; a 408 counts as a timeout, not a refusal. An accepted request is shown as requested, not finished, until a cluster answer with the node names of every pool no longer lists the hostname; a timeout or server error is reported as an unknown result and is never retried on its own. There is no bulk replacement.

### Flow: preserving SSH encryption keys

```mermaid
flowchart TD
    A[Save encrypted SSH backup under process lock] --> B[Inspect backup directory]
    B --> C[Read master key from Keychain]
    C -->|Read error or malformed key| X[Fail backup without replacing key]
    C -->|Valid 32-byte key| K[Use existing master key]
    C -->|Item not found| D{Backup files already exist?}
    D -->|Yes| X
    D -->|No| E[Generate 256-bit master key]
    E --> F[SecItemAdd without deleting old item]
    F -->|Success| K
    F -->|Duplicate item| G[Read and validate winning key]
    G -->|Valid| K
    G -->|Missing, malformed or read error| X
    F -->|Other failure| X
    K --> H[AES-GCM seal private key]
    H --> I[Atomically write encrypted backup]
    I -->|Write failed| X
    I -->|Written| J[Backup saved]
```

Only recognized Finder `.DS_Store` metadata is ignored when checking for existing backups; hidden or unknown files still block replacement. Loading a backup never creates a master key. Save/load operations use an in-process lock, and a concurrent Keychain creator is handled by reading the winning entry.

The user chooses the plaintext export location in a save dialog. If export succeeds but the encrypted backup fails, the app displays a warning in the selected app language to retain the exported file. Existing encrypted backup format and Keychain identifiers are preserved.

### Classes: access and localized legal documents

```mermaid
classDiagram
    class StoreManager {
        +Date trialEndsAt
        +Bool isTrialActive
        +Bool hasLoadedPurchaseStatus
        +Bool isFullAccessUnlocked
        +refreshTrialStatus(now)
        +startListening()
        +purchase(product) Bool
        +restorePurchases()
    }
    class MainWindowView
    class PaywallView
    class LegalNavigation {
        +LegalDocument requestedDocument
    }
    class LegalView
    class LegalDocument {
        <<enumeration>>
        +preferredLanguage(preferences) String
        +load(bundle, preferredLanguages) String
        +documentForFilename(filename) LegalDocument
    }
    MainWindowView --> StoreManager : access decision
    MainWindowView --> PaywallView : expired and not purchased
    PaywallView --> StoreManager : purchase and restore
    LegalView --> LegalNavigation
    LegalView --> LegalDocument
```

## Create instance

`POST /v2/instances` requires `hostname`, `size`, `network_id` and `template_id` ([Civo API](https://www.civo.com/api/instances)). `InstanceCreationForm` builds the request body and returns none while one of them is missing, so Create stays disabled and no request is sent. The hostname is trimmed and must not contain whitespace; a fully qualified domain name is not enforced.

The network picker preselects the network that `GET /v2/networks` flags as `default` and always sends its ID as `network_id`, as the official Go client does (`civogo` `NewInstanceConfig` via `GetDefaultNetwork`). If no network is flagged as default, the user has to pick one. The firewall picker lists only firewalls whose `network_id` matches the selected network, and changing the network clears the chosen firewall. Leaving the firewall on Default omits `firewall_id`; in the default network Civo then uses the default firewall. API errors such as an exceeded quota are shown in the form.

Tags are split at commas, trimmed and deduplicated, then sent space-separated; a tag containing a space disables Create, because Civo would split it. The collapsible **Advanced** section adds the remaining documented options. Enterprise-only parameters (`allowed_ips`, `network_bandwidth_limit`, `private_ipv4`) are not offered.

| Option | Parameter | Sent |
|---|---|---|
| Number of instances | `count` | Only above 1 |
| Public IP address (on by default) | `public_ip` | Always, `create` or `none` |
| Initial user | `initial_user` | Trimmed, left out when empty (Civo then uses the disk image's default user) |
| Reverse DNS | `reverse_dns` | Follows the hostname until edited, left out when cleared (Civo then uses the hostname) |
| Startup script | `script` | As written, in a monospaced editor without smart quotes or dashes; left out when blank |

The region is still taken from Settings. The stepper's upper bound comes from `GET /v2/quota`, loaded with the form data: `InstanceBulkCreation.maximumCount` takes the smallest of the free instances, free CPU cores, RAM and disk divided by the size's needs, and free public IPs when one is created, but at least 1: a used-up quota shows a hint, and Civo refuses the request itself. If the quota cannot be loaded, only one instance can be created at a time. The view model checks the count and Full Access again right before sending. A count above 1 opens a confirmation, and confirming sends exactly the form it was opened for, with the estimated total cost per hour, the count times the size's rate from the editable hourly rates (`instance-<size>`). Public IP pricing is not documented, so the estimate leaves it out and says so; an unknown rate is stated instead of a cost.

The create answer is decoded into `InstanceCreationResponse`, which accepts one instance or a list (the docs show no answer for `count` above 1) and keeps only whether Civo set an `initial_password`, never the password. In that case the instance list shows a notice that the password is on the instance's detail page under Security, behind Touch ID or the system password. If Civo answers with success but the answer cannot be read, the sheet closes, the list is reloaded and the user is told to check it before creating again. A script that is too large or otherwise refused shows Civo's error in the form. Without a public IP address the detail view shows no SSH command, as for an instance still waiting for its IP.

## Instance action targets

Every instance action (stop, start, soft reboot, hard reboot, resize, reverse DNS, delete, console and credentials) starts from a `ConsoleTarget` captured by `InstanceViewModel.consoleTarget(for:)`: the instance ID with the region the instance list was fetched from. Requests send that region explicitly, so a later Settings region never redirects them. Right before each request, `targetError(for:)` checks the target again and refuses it without sending anything when Full Access has ended, the region is unknown, the Settings region or the loaded list region no longer matches, or the instance is missing from the reloaded list. The reason is shown in the error banner.

Actions that need a confirmation (start, stop, soft reboot, hard reboot, resize, delete) are held as `pendingAction`. A Settings region change (`civoRegionDidChange`) or a reload that invalidates the target closes the confirmation and shows why. A selection from another region, or one missing from the reloaded list, is cleared. Later instance actions reuse the same capture, confirmation and check.

```mermaid
flowchart TD
    A[User starts action] --> B[Capture instance ID and list region]
    B --> C{Needs confirmation?}
    C -->|Yes| D[pendingAction]
    D -->|Region change or reload invalidates target| E[Close confirmation, show reason]
    D -->|User confirms| F{targetError}
    C -->|No| F
    F -->|Full Access, region or instance no longer valid| G[Refuse, show reason, send nothing]
    F -->|Valid| H[Send request with captured region]
```

## Reserved IPs

The Networking section "Reserved IPs" follows https://www.civo.com/api/vpc ("VPC Reserved IPs") with `/v2/ips`. The region is always in the query. Two details of the request contract were verified against the live API on an App Store Review test account, and the reference does not state either: an assignment must send `assign_to_type: "instance"` next to `assign_to_id`, and the answer to a create carries only `id` and `name`; the address follows on a later `GET /v2/ips/:id`. Release is accepted by Civo while an IP is still assigned.

Every action starts from a request captured when its sheet opens: account, region, IP id, IP name and the assignment the user saw. Full Access, account and Settings region are checked again after every awaited step and immediately before the request. Account and region changes close an open action, including one whose request Civo refused, and a change during the follow-up reload keeps its result from being shown for the new context. Late answers of loads started under the old account or region are discarded. Reserve and rename send one request. Assign, unassign and release load the IP again first with the captured key and compare it with what the user saw; assign also loads the instances again and requires the chosen one in a complete list. An IP that was renamed or assigned differently, or an incomplete list, sends nothing.

The assignment is one of four states and is verified only by the detail request of the opened IP, not by the list:

| State | Meaning |
| --- | --- |
| `unknown` | `assigned_to` is missing or not loaded. Shown as "Assignment unknown", never as not assigned; actions that depend on the assignment stay disabled |
| `unassigned` | `assigned_to` is an empty object |
| `assigned` | `assigned_to` holds `id`, `type: "instance"` or `type: "loadbalancer"`, and a string `name`. A populated object missing any of them, or with a null or non-string `name`, is `unrecognized` |
| `unrecognized` | `assigned_to` holds anything else. Targets of this state are never told apart, so they never count as the one the user confirmed: when the captured or the reloaded assignment is `unrecognized`, unassign and release send nothing and ask to open the action again, even when both look identical. Shown as "Assigned (target not recognized)"; unassign is refused |

Unassign needs `assigned`; both instances and load balancers are supported. A target identity includes its type and ID, so a change between target types invalidates a confirmation. Release is offered from every loaded state, but a confirmed release of an `unrecognized` assignment is cancelled before anything is sent; its confirmation says that the reserved IP itself is deleted, also while it is assigned. Both ask for the exact name. The public address is never used to infer a target. No price is estimated, and "Not assigned" is never described as free: the screens only say that a reserved IP can incur running costs.

| Outcome | When | What the user sees |
| --- | --- | --- |
| `done` | Civo accepted the change and the list was reloaded | Success mark |
| `doneRefreshFailed` | Civo accepted the change, the reload failed | Notice with Reload; the sheet is closed and the submitted input is not offered again |
| `uncertain` | Timeout, 408, 5xx, transport failure, an unreadable answer or an acknowledgment that is not `{"result":"success"}` or the expected `id` | The list is reloaded and a notice says to check it; nothing is sent again |
| `failed` | Civo refused the request with a 4xx other than 408 | The sheet stays open with Civo's message; the user may correct it and send it again on purpose |
| `cancelled` | Closed before anything was sent | Notice with the reason |

A 404 counts as "already gone" only when the complete reloaded list no longer shows the IP; otherwise the result is reported as unclear.

## Instance resize

`PUT /v2/instances/:id/resize` resizes an instance "upwards, providing it's within their quota" ([Civo API](https://www.civo.com/api/instances)); the official CLI states that downgrades are not possible. Neither says how CPU, RAM and disk are weighed. `InstanceResize.options` therefore offers a size only when it is selectable (`selectable` is not `false`), is an instance size, differs from the current size, is not smaller in CPU, RAM or disk than the instance and is larger in at least one of them. The current values come from the instance, or from its listed size when the instance omits them. Unless all three are known, nothing is offered and the result is `ResizeOptions.comparisonUnavailable`, which the sheet shows as its own message with Reload instead of claiming that no larger size exists. A size missing one of them is not offered either. The same response also lists Kubernetes and database sizes. The documented `GET /v2/sizes` payload has no `type` ([Civo API](https://www.civo.com/api/sizes)); a live LON1 response on 2026-11-22 typed sizes `Instance`, `Kubernetes` or `Database` and named the other products `g4s.kube.small`, `g3.k3s.small` or `g3.db.small`. Only sizes typed `Kubernetes` or `Database`, or named with `.kube.`, `.k3s.` or `.db.`, are left out; any other or missing `type` counts as an instance size, so the picker is never emptied by a type the app does not know. Quota, region availability and any other refusal are checked by Civo, and its error is shown.

Offering Resize only for `ACTIVE` instances is the product policy recorded on ticket #89 on 2026-11-22: the app's own conservative choice, not a Civo rule. Neither the [Civo API](https://www.civo.com/api/instances), the official CLI (`civo instance upgrade`) nor the Terraform provider states which statuses allow a resize; none of them checks the status before sending it. The Go client [civogo](https://github.com/civo/civogo/blob/master/errors.go) maps an API error `instance_state_must_be_active_or_shutoff`, but neither it nor the API documentation says which instance actions return it. This does not mean Civo forbids resizing a `SHUTOFF` instance; it is not established either way, so the app does not offer it until a Civo source or a new product decision says otherwise.

The resize sheet loads `GET /v2/sizes` itself when it opens, for the region captured with the instance (Civo lists different sizes per region), and does not use the sizes loaded for Create Instance. Version 2.2.0 showed only those, filtered to the type `Instance`, so it could stay empty. It shows a spinner while loading, a load error with Retry, a message with Reload when the sizes cannot be compared, and a message when the comparison found no larger instance size, never an empty grid. Each opening of the sheet starts with no sizes, and only the newest load of the open sheet is shown: a load that finishes after the sheet was closed or reopened, or after Retry started a newer one, is discarded whether it succeeded or failed. Below the grid it shows the current and the new hourly rate with the estimated difference per hour and per 730-hour month. Rates come from `CivoCharge.hourlyRate(forSize:)`, the same lookup the size cards use, over the rates editable in the cost view. If either rate is unknown or zero, the row is hidden. Resizing asks for confirmation. When the user confirms, the target is checked as above, then the instance status and the selected size are checked again on the current list, and nothing is sent if one of them no longer qualifies.

## Power actions

Start, stop, soft reboot and hard reboot are `InstancePowerAction` values. `request(instanceId:region:)` builds the request with the captured region ([Civo API](https://www.civo.com/api/instances)):

| Action | Request | Activity log |
|---|---|---|
| Start | `PUT /v2/instances/:id/start` | Started |
| Stop | `PUT /v2/instances/:id/stop` | Stopped |
| Soft reboot | `POST /v2/instances/:id/soft_reboots` | Soft rebooted |
| Hard reboot | `POST /v2/instances/:id/reboots` | Hard rebooted |

The detail view shows Reboot as a menu button: a click asks for a soft reboot, the menu also offers Hard Reboot. The list context menu offers both entries. Every power action opens a confirmation first; the hard reboot button uses the destructive style and warns that unsaved work and data not yet written to disk may be lost. Confirming runs the checks above again, including Full Access. A 404 for a deleted instance, a 4xx for an instance in a state that does not allow the action, `noRegion` and network errors are shown in the error banner.

## Deleting an instance

**Delete...** in the detail view's Actions & Metadata box and **Delete** in the list's context menu open the same `DeleteConfirmationSheet`, which asks for the instance name. Delete is kept apart from the power actions: it is permanent and leaves the detail page. Confirming runs the target checks above again, including Full Access, then sends `DELETE /v2/instances/:id?region=` with the captured region. `InstanceViewModel.removeInstance(_:)` returns an `InstanceDeletionOutcome`:

| Outcome | When | Result |
|---|---|---|
| `deleted` | Civo answered with success | Saved credentials removed, activity "Deleted" logged, success shown, back to the list |
| `alreadyGone` | Civo answered 404 and the complete list of the target region, loaded again, no longer shows the instance | Saved credentials removed, nothing logged, a notice says this request deleted nothing, back to the list |
| `failed` | Refused before sending, any other error, or a 404 while the instance is still listed or the reload failed or was incomplete | Nothing logged, the error is shown, the detail page stays open |

## Instance console

Active instances offer **Open Console** in the detail view and the list's context menu. The console opens in its own window and requires Full Access; the window checks access itself and detaches the console if access ends while it is open.

The app uses the API-key path only: `PUT /v2/instances/{id}/vnc?region={r}&duration=1h` starts the session or returns the active one, `POST /v2/auth/exchange` returns a short-lived JWT, and the Civo-hosted noVNC page from the returned `uri` is loaded with the JWT as `token` in a `WKWebView`. No VNC protocol code runs in the app.

| Action | Effect |
| --- | --- |
| Close the window | Disconnects locally only. The web view unloads the noVNC page, which closes its WebSocket. The Civo session stays active until it expires (requested for 1 hour). No DELETE, because the API cannot prove who owns a session. |
| End session | First unloads the noVNC page and waits until WebKit reports the empty replacement page loaded, so the page's WebSocket is closed by the app (at most 2 seconds; a hung web content process does not block the end). Then `DELETE .../vnc` ends the session on Civo for everyone, including a dashboard console. Closing the window during that wait does not cancel the confirmed end. A 404 counts as already ended. A failed DELETE is reported as such and is not logged as ended. |
| Reconnect | Repeats the PUT, fetches a fresh JWT and waits again. It does not only refresh the JWT, so an expired session is restarted. |

Every start requests `duration=1h`. When a session is already active, Civo returns it; Civo does not document whether that resets the remaining time, so the app does not promise a fresh hour on reuse.

Console and JWT calls use `CivoConsoleService`, a separate ephemeral `URLSession` without cache, cookies or credential storage. API redirects are refused; readiness probes follow redirects only on the console origin. Errors are mapped to `ConsoleError`, which carries no response bodies, URLs or underlying error text. The JWT and the tokenized URL exist only in memory; they are never written to `Log`, the activity log, UserDefaults or window restoration state (the console scene disables restoration). The region is the one the instance list was fetched from, captured when the console opens. If the API key changes while the window is open, the window stops instead of acting on another account.

The web view uses a non-persistent website data store, has no inspector, back/forward gestures or popups, and only allows navigation to `https://vnc.<region>.civo.com` under the instance's path, port 443, without user info or foreign `token` parameters. Blocked navigations are cancelled, never opened in the system browser. The only external fallback is the token-free dashboard link. A loaded page does not prove a working VNC connection, so Reconnect stays available. Logging in requires a password of a user on the instance; copy and paste are not available.

The app adds `resize=scale` to the API-returned `uri` (replacing any `resize` value it carries) before the token. Civo's console URL points to a `vnc.html` page ([Civo API docs](https://www.civo.com/api/console-access)). Upstream noVNC's `vnc.html` reads `resize` from the query since noVNC 1.0 and maps `scale` to `RFB.scaleViewport`, which fits the remote screen to the window, keeps its aspect ratio and rescales when the window is resized. Civo does not document which noVNC version or settings it hosts, and its console assets are only served during an active session, so the behaviour depends on Civo's hosted page (a deployment can override query settings) rather than on code in this repository. Fit to window and rescaling on resize were part of the manual 2.2.0 TestFlight acceptance of build 326, which was accepted; this README records no further detail of that test. The app adds no JavaScript to the page.

Logging in requires a password of a user on the instance. The console window shows the instance's `initial_user` and `initial_password` from the Civo API, or states that Civo reports none. The password is masked in the detail view and the console window alike; showing or copying it needs Touch ID or the system password (`.deviceOwnerAuthentication`). If the Mac offers neither, the password stays hidden and a hint says so. It hides itself again after 30 seconds, when the view or window closes, when the app becomes inactive, when the screen locks or sleeps, when the Mac sleeps, when the API key changes and when Full Access ends; an authentication still running at that moment is discarded. Both views share `PasswordAccess`. A copied password is marked as concealed for clipboard managers and cleared from the pasteboard after 90 seconds or when the app quits, unless something else was copied. The password itself is not selectable in either view, so the copy button is the only copy path. A password changed later on the instance is not shown. The login travels from the main window to the console window through `ConsoleLoginStore` in memory only: it is not part of `ConsoleTarget` (the window value), is redacted in descriptions, is never logged or stored, and is dropped when the window closes or the API key changes.

```mermaid
sequenceDiagram
    participant U as User
    participant W as Console window
    participant A as api.civo.com
    participant V as vnc.region.civo.com
    U->>W: Open Console (Full Access)
    W->>A: PUT /instances/{id}/vnc?region&duration=1h
    A-->>W: uri
    W->>A: POST /auth/exchange
    A-->>W: JWT (memory only)
    loop up to 5 probes, 7 s apart
        W->>V: GET uri + token
        V-->>W: 200 ready / 401 renew JWT once / other: retry
    end
    W->>V: WKWebView loads noVNC page
    alt Window closed
        W-->>W: Unload page (closes WebSocket), keep server session
    else End session
        W->>V: Unload page, WebSocket closed
        W-->>W: Wait for unload (max 2 s)
        W->>A: DELETE /instances/{id}/vnc?region
        A-->>W: 200 ended / 404 already ended / error reported
    end
```

## Instance credential vault

`Credentials` in the instance detail view (every instance state) and in the instance list's context menu opens a sheet that saves one username and one password per instance. The vault stores only that pair. SSH keys and certificates are not part of it; SSH keys keep their separate generation, upload and encrypted-backup workflow.

- **Local only.** `InstanceCredentialStore` writes a generic-password item to the data-protection keychain of this Mac under the service `de.berger-rosenstock.CivoCloudManager.instance-credentials`, with `kSecAttrSynchronizable` off (no iCloud Keychain) and `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`. Username and password are both inside the protected item data, not in item attributes. The app's own keychain access group is declared in `CivoCloudManager.entitlements`; a missing entitlement is reported, not hidden.
- **Key.** `InstanceCredentialKey` is the normalized region plus the instance ID, so renaming an instance keeps its entry and equal names in different regions never share one.
- **Authentication.** Items are created with `.userPresence`. Creating an entry does not prompt: `InstanceCredentialVault` only checks that this Mac can authenticate its owner (`DeviceOwner.canAuthenticate`) and refuses to save otherwise, because nobody could read the entry again. Revealing a value, copying a hidden value and starting an edit each need Touch ID or the system password; the vault reuses that authenticated context for the read and the save of one edit. Copying a value that is already revealed uses the visible value without another prompt. Deleting reveals nothing, so it needs only a confirmation, no authentication. Revealed values and open edits are dropped after 30 seconds and on the same kind of events as the initial password (timeout, closing the sheet or window, app deactivation, screen lock, sleep, API key change). Results of an authentication that finishes after such an invalidation are discarded.
- **Clipboard.** Copies go through the same concealed, auto-clearing pasteboard as the initial password. The edit fields route copy and cut through it as well and block other export paths.
- **Existence check.** Without authentication the app only asks whether an item exists. A signed build can answer "interaction not allowed" for an existing protected item; that answer counts as "may exist" and never reveals a value.
- **Console.** The console window shows saved credentials next to the initial login for manual entry, because copy and paste do not reach the remote screen.
- **Deletion.** Deleting an instance removes its saved credentials only after Civo confirmed the instance deletion. A failed instance deletion keeps them; a failed credential cleanup is reported. Credentials are not removed automatically when an instance disappears from a list refresh.

```mermaid
flowchart TD
    A[Credentials in detail view or list menu] --> B{Entry exists?}
    B -->|No| C[Enter username and password]
    C --> D{Mac can authenticate its owner?}
    D -->|Yes| E[Save to this Mac's keychain, no iCloud sync]
    D -->|No| X[Not saved, error shown]
    B -->|Yes| F{Action}
    F -->|Copy hidden value| GC[Touch ID or system password]
    GC --> PC[Concealed clipboard, field stays hidden, next copy prompts again]
    F -->|Show| GS[Touch ID or system password]
    GS --> H[Value visible for at most 30 seconds]
    H -->|Copy revealed value| P[Concealed clipboard, no new prompt]
    F -->|Edit| GE[Touch ID or system password]
    GE --> E2[Edit open for at most 30 seconds]
    H --> I[Hidden or closed again on timeout, close, deactivation, lock, sleep, key change]
    E2 --> I
    F -->|Delete| Q[Confirmation only, no authentication]
    Q --> R[Entry removed from the keychain]
    J[Instance deleted on Civo] --> K[Saved credentials removed, error reported if that fails]
```

## Cost estimates

The cost dashboard offers This Month, Last Month, Last Quarter and This Year. Civo bills in UTC, so `ChargePeriod` computes every period on UTC calendar boundaries. A calendar boundary can therefore fall a few hours before or after midnight in the local time zone. This Month, Last Quarter and This Year end at the current moment; only Last Month ends on a UTC month boundary. The app deliberately keeps UTC and does not convert period boundaries to local time (product decision of 22 November 2026, #98). Last Quarter keeps its existing meaning: the start of the month three months ago until now, that is three full months plus the current month so far.

Civo rejects over-long `/charges` ranges with HTTP 400 `parameter_date_range_too_long`, so `ChargeWindowPlanner` splits a period into one request per calendar month. Internally every window is half-open; `ChargeWindow.lastIncludedSecond` sends the last whole second before the next window as the inclusive `to`, so adjacent requests never count the same boundary. `CivoChargesService` concatenates the windows and the dashboard sums them into one total.

Completed months are cached as `CivoCloudManager/ChargesCache/<scope>/<yyyy-MM>.json` under Application Support. The scope is a SHA-256 hash of the API key, so the key itself is never written to disk and another account never reads these files. `ChargeCachePolicy` decides when a cached completed month is reused (product decision of 22 November 2026, #99): an automatic load re-fetches the last completed month until 7 days after it ends, older completed months stay fixed, and the Refresh button re-fetches every month of the selected period, including completed months. Every fetched completed month replaces its cache file. The open month and every month without a readable cache file are always fetched. A failed re-fetch fails the load and leaves the cache file untouched. A failed cache write only costs a later re-fetch. Older, unscoped cache entries in UserDefaults are removed.

`ChargeAccount` pins the API key for a whole load, so a key change during the load can neither send later requests with the new key nor file charges under the old account. `CostChargesViewModel` publishes only the latest load and clears the displayed charges on an account change. Load errors are shown as fixed localized messages, not as raw API responses.

```mermaid
flowchart TD
    A[Selected period] --> B[UTC date range]
    B --> C[Split into calendar-month windows]
    C --> D{Completed month cached for this account, ended at least 7 days ago and no manual Refresh?}
    D -->|Yes| E[Use cached charges]
    D -->|No| F[GET /charges with inclusive last second]
    F --> G{Completed month?}
    G -->|Yes| H[Write account-scoped cache file]
    G -->|No| I[Keep in memory only]
    E --> J[Concatenate all windows]
    H --> J
    I --> J
    J --> K[Dashboard total and breakdowns]
```

## Languages and legal identity

The app supports **16 languages: English, German, Spanish, French, Italian, Dutch, Polish, Portuguese, Simplified Chinese, Japanese, Korean, Arabic, Hindi, Indonesian, Turkish and Russian**. Seven legal documents ship in each language: Privacy Policy, Terms of Service, EULA, Acceptable Use Policy, Push Notification Consent, Trademark Disclaimer and Imprint (112 bundled Markdown files).

```mermaid
flowchart TD
    A[System preferred languages] --> B[Resolve supported language including regional variants]
    B --> C[Read selected document from language.lproj]
    C --> D[Remove maintenance comments and trim whitespace]
    D --> E{Readable and nonempty?}
    E -->|Yes| F[Render Markdown in LegalView]
    E -->|No| G[Try English document]
    G --> H{Readable and nonempty after cleanup?}
    H -->|Yes| F
    H -->|No| I[Localized document-unavailable message]
```

Unsupported language preferences resolve to **English**. Missing, unreadable or empty translated documents also fall back to English. Internal document links select the corresponding legal tab.

The provider is **DigitalFreedom Global LLC**, 30 N Gould St, Ste N, Sheridan, WY 82801, United States. Source provenance and localization maintenance are documented in [docs/legal-documents.md](docs/legal-documents.md). Existing bundle, purchase and Keychain identifiers are retained for App Store and credential continuity; they do not identify the current legal provider.

## Changing an object store credential

Choose the credential when creating an object store. Reassigning an existing store is currently unavailable: live verification on 8 December 2026 showed that PATCH without `max_size_gb` fails with HTTP 400, while PATCH and PUT with the existing capacity return HTTP 200 but retain the original owner. The [public documentation](https://www.civo.com/api/object-stores) and the provider's actual behavior disagree; the current Go SDK also leaves owner changes disabled.

The app explains this limitation and refuses reassignment without sending a mutation. It never deletes or recreates a store to change its credential. Existing credentials and capacity remain unchanged.

## Object store pause/resume

Pause copies objects into the central `civo-cloud-manager` vault, resizing it when needed. Resume recreates the store, restores objects and cleans up the vault. Transfers run with up to four concurrent whole-object `Data` buffers.

```mermaid
flowchart TD
    A[Pause populated store] --> B[Prepare vault and list source objects]
    B --> C[Download and upload objects to vault prefix]
    C --> D[Compare copied keys and sizes]
    D -->|Mismatch or failure| X[Stop with error]
    D -->|Match| E[Build metadata entry and save local manifest fallback]
    E --> F[Delete original Civo store]
    F --> G[Update remote manifest]
    G --> H[Paused store]
    H --> I[Resume: validate vault and recreate target]
    I --> J[Copy objects back and verify keys and sizes]
    J --> K[Mark restored and clean vault data and manifest]
```

This summarizes the populated-store path; empty stores use a shorter path. Verification is based on names and sizes, not a cryptographic content comparison. Remote manifest persistence follows source deletion; recovery uses the local manifest and vault contents. Streaming transfers, stronger integrity checks and recovery hardening remain architectural work, not guarantees of the current implementation.

## Persistence and current limits

| Data | Storage |
| --- | --- |
| Civo API key | macOS Keychain |
| Saved instance credentials | Data-protection keychain of this Mac, not synchronized, user presence required to read |
| SSH backup master key | macOS Keychain, existing service/account identifiers |
| Encrypted SSH backups | `CivoCloudManager/ssh-keys` under the app's Application Support directory |
| Timed firewall closures | Atomic `CivoCloudManager/firewall-closures.json` under Application Support |
| Charges of completed months | `CivoCloudManager/ChargesCache/<account hash>/<yyyy-MM>.json` under Application Support |
| Region, managed firewalls, IP presets, onboarding, login preference | UserDefaults |
| Activity log (resource type, name, id, action, short detail; no keys, headers or raw answers). Reserved IP actions are recorded here too | UserDefaults key `CivoActivityLog`, newest 200 entries |
| Trial start | UserDefaults key `fullAccessTrialStartedAt` |
| Pause/resume metadata | Local UserDefaults manifest plus vault metadata |
| Legal documents | Bundled language-specific Markdown resources |

Application Support paths resolve inside the app's sandbox when sandboxed. The network-client entitlement permits API access; user exports use user-selected locations. Launch at Login uses `SMAppService`.

Remaining architecture limitations include mutable shared API configuration across multi-request workflows and services coupled to shared clients. A failed firewall status lookup still produces a closed/unknown model state, so that display is not proof of server-side closure. The local trial timestamp is not tamper-resistant. These limitations are distinct from the four completed TLS, query-region, timed-closure and SSH-preservation fixes.

## Privacy and data flows

- The app contains no analytics, crash reporting, advertising or attribution code and uses no third-party runtime dependency. It registers no push token; notifications are local.
- The publisher operates no backend that receives the data managed with the cloud-management features. This does not cover the Support tab, which loads the support portal at `https://support.apps.digitalfreedom.co.za` (see [PRIVACY.md](PRIVACY.md) for what that portal collects).
- Requests go directly from the Mac to `api.civo.com` and the Civo console host, to the Kubernetes API server and S3 endpoints you configure, to `api.ipify.org`, `ifconfig.me` and `icanhazip.com` (public IP lookup for firewall rules) and, for the purchase, to Apple through StoreKit.
- Credentials, settings, the activity log (newest 200 entries) and caches stay on the Mac, see "Persistence and current limits". Files you export (SSH private keys, kubeconfig, object store downloads) are user-managed and outside the app's protection.
- [PRIVACY.md](PRIVACY.md) is the public privacy policy, [docs/privacy-applicability.md](docs/privacy-applicability.md) records every data flow with its evidence, legal basis and source revision.

## Paginated lists

Instances, Kubernetes clusters, databases, object stores, object store credentials and reserved IPs come from paginated Civo endpoints. `getPaginatedList` fixes region and API key once, then requests `page=1, 2, ...` with `per_page=100` and the same filters until the page count reported in `pages`. Without `pages`, only an empty page ends the list. Page size and the cap of 100 pages follow Civo's Go client `civogo`.

| Situation | Result |
| --- | --- |
| A page after the first fails | `CivoAPIError.incompleteList` with the reason; the view keeps its previous list and shows the error |
| A page reports another page number or repeats only known items | Paging stops; the list is marked incomplete |
| 100 pages reached before the end | The list is marked incomplete |
| The task is cancelled | `CivoAPIError.cancelled`; no partial list is applied |

Incomplete lists show an orange notice in the instance, cluster, database and object store lists, and an orange mark next to the region counts. The Dashboard counts and the object store pause/resume workflow use `completeItems()`, which refuses an incomplete list instead of counting or acting on part of it.

## Validation

The Swift Testing suites in `CivoCloudManagerTests/APIDecodingTests.swift` cover response decoding, free-trial access, localized legal documents, Kubernetes TLS trust, request-region routing, persistent firewall closures, SSH encryption key preservation, console URLs and sensitive requests, the console initial login and its password protection, the console session lifecycle, cost estimate periods, windows and caching, the instance credential vault, the concealed text field, the Create Instance required fields, default network and firewall filter, the advanced create options, quota limit, bulk cost confirmation and create answer, Kubernetes version comparison and cluster upgrades, the marketplace catalog, application choices and their serialization, the Create form lifecycle and the account and region Create is sent to, safe error messages, unique node identification and node replacement, complete pagination, object store credential eligibility, captured request context, pause/transfer exclusion, uncertain-result recovery, stale-read rejection, secret reveal identity and rejection of unsupported credential reassignment. Counts are intentionally not listed here because they change with every feature. Manual firewall Retry saves the reset immediately; regression coverage includes an immediate restart and a failed reset write followed by recovery.

```bash
swift test --scratch-path /tmp/civo-tests
xcodebuild -project CivoCloudManager.xcodeproj -scheme CivoCloudManager \
  -destination 'platform=macOS' -derivedDataPath /tmp/civo-xcode-tests \
  CODE_SIGNING_ALLOWED=NO test
python3 scripts/check_legal_localizations.py
python3 scripts/test_legal_localizations.py
python3 scripts/check_app_localizations.py
```

For changes limited to object store credential assignment, run the affected suites instead of the full suite:

```bash
swift test --filter 'ObjectStoreCredential(Change|Request)Tests|PaginationTests|RegionRoutingTests'
```

`scripts/check_app_localizations.py` needs Python 3.10 or later. The commands above check catalog translations and runtime help/sidebar keys. Complete coverage of Swift-extracted keys and packaged resources additionally requires a fresh native build:

```bash
xcodebuild -project CivoCloudManager.xcodeproj -scheme CivoCloudManager \
  -configuration Release -derivedDataPath /tmp/civo-localization-build \
  CODE_SIGNING_ALLOWED=NO build
python3 scripts/check_app_localizations.py \
  --derived-data /tmp/civo-localization-build \
  --app '/tmp/civo-localization-build/Build/Products/Release/Civo Cloud Manager.app'
python3 scripts/check_legal_localizations.py \
  --app '/tmp/civo-localization-build/Build/Products/Release/Civo Cloud Manager.app'
```

The regression tests cover certificate rejection and callback decisions; duplicate/conflicting regions; saved deadlines, restart, retry limits, reentrant timer ticks and disk-write failures; and Keychain errors, duplicate creation, backup-file detection and encryption round trips. Tests use fixtures, temporary storage and an injected in-memory keychain rather than altering cloud resources, the real SSH Keychain or saved instance credentials.

A native Xcode Release build additionally verifies target membership and resources. The four architecture fixes were each reviewed through the Claude CLI before their separate commits; all 40 tests and the Release build passed for that code revision. This is not a claim of live cloud integration coverage.

## Source map

| Location | Responsibility |
| --- | --- |
| `CivoCloudManager/App/CivoCloudManagerApp.swift` | Menu bar scene and onboarding, main, help, legal and instance console windows |
| `CivoCloudManager/Services/CivoConsoleService.swift` | Sensitive-request path for console sessions and JWT exchange |
| `CivoCloudManager/ViewModels/ConsoleViewModel.swift` | Console lifecycle: start, readiness wait, local close, End session, Reconnect |
| `CivoCloudManager/Services/InstanceCredentialStore.swift` | Keychain storage of saved instance credentials |
| `CivoCloudManager/ViewModels/InstanceCredentialVault.swift` | Authenticated show, copy, edit and delete of one instance's saved credentials |
| `CivoCloudManager/Views/MainWindow/Compute/InstanceCredentialsView.swift` | Credentials sheet and concealed edit fields |
| `CivoCloudManager/Views/MainWindow/Compute/PasswordAccess.swift` | Shared owner authentication, relocking and concealed clipboard |
| `CivoCloudManager/Models/CivoReservedIP.swift`, `ReservedIPRules.swift` | Reserved IP model, assignment states, acknowledgments, eligibility and type-the-name rules |
| `CivoCloudManager/Services/CivoReservedIPService.swift` | Reserved IP requests, each with the captured region and API key |
| `CivoCloudManager/ViewModels/ReservedIPController.swift` | Capture-and-confirm state machine for reserve, rename, assign, unassign and release |
| `CivoCloudManager/ViewModels/ReservedIPViewModel.swift` | Latest-load-only list and per-IP detail for the account and region in Settings |
| `CivoCloudManager/Views/MainWindow/Networking/ReservedIP*View.swift`, `ReserveIPView.swift`, `AssignReservedIPView.swift` | Reserved IP list, detail, name form, instance picker and typed-name confirmation |
| `CivoCloudManager/Services/CivoChargesService.swift` | UTC periods, monthly charge windows and the account-scoped month cache |
| `CivoCloudManager/ViewModels/CostChargesViewModel.swift` | Latest-load-only charges for the cost dashboard |
| `CivoCloudManager/Models/InstanceCreationForm.swift` | Create Instance required fields, default network and firewall filter |
| `CivoCloudManager/Views/AppState.swift` | Menu bar state and persistent firewall closure queue/jobs |
| `CivoCloudManager/Views/MenuBarView.swift` | Menu controls, closure errors and Retry |
| `CivoCloudManager/Views/MainWindow/` | Resource screens and creation forms |
| `CivoCloudManager/Views/Shared/` | Paywall, Markdown rendering, search, export and reusable controls |
| `CivoCloudManager/ViewModels/` | Resource loading and workflows |
| `CivoCloudManager/Models/` | Civo, Kubernetes, S3 and app data models |
| `CivoCloudManager/Services/` | API clients, resource services, SSH backups, StoreKit and pause/resume |
| `CivoCloudManager/Localizable.xcstrings` | App string catalog for 16 languages |
| `CivoCloudManager/*.lproj/` | Localized app metadata and legal documents |
| `CivoCloudManagerTests/APIDecodingTests.swift` | Swift Testing suites |
| `docs/legal-documents.md` | Legal source provenance and maintenance |
| `scripts/check_legal_localizations.py` | Legal document consistency and optional built-bundle checks |
| `scripts/test_legal_localizations.py` | Regression tests for translated and swapped legal dates |
| `scripts/check_app_localizations.py` | Complete catalog coverage, format arguments and optional built-bundle checks |

## License

Proprietary. Copyright (c) 2025–2026 DigitalFreedom Global LLC. All rights reserved. Distributed exclusively via the Apple App Store. See [LICENSE](LICENSE), [EULA.md](EULA.md) and [PRIVACY.md](PRIVACY.md).
