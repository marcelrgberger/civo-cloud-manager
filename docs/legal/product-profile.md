# CivoCloudManager: product facts for legal generation

Internal project documentation. Migrated on 2026-12-15 from [the shared legal repository](https://github.com/digitalfreedom-co-za/legal/tree/59e17cf). Tracking: [migration and verification ticket](https://github.com/marcelrgberger/civo-cloud-manager/issues/247).

The records below retain their original dates. They were not reverified against live services, store settings or current code during this documentation move. Reconcile them before the next legal generation; unresolved items remain in the tracking ticket. Later verified project records take precedence over this historical snapshot. Shared templates and canonical company details remain in `digitalfreedom-co-za/legal`. Signed contracts and AVV PDFs belong in Paperless Business, not Git.

References to numbered profile sections in the preserved text refer to the [original product profile](https://github.com/digitalfreedom-co-za/legal/blob/59e17cf/internal/PRODUCT_PROFILE.en.md), not to a current portfolio-wide assumption.

### CivoCloudManager (Civo cloud management, macOS)

macOS 15+ `de.berger-rosenstock.CivoCloudManager` (bundle id kept as published; it identifies the App
Store listing and is not a domain). Recorded 2026-11-24 from the app repo `civo-cloud-manager`, branch
`development` at `207af23` (project settings, `PrivacyInfo.xcprivacy`, entitlements, `Services/`, the
StoreKit configuration and the privacy texts reconciled under app issue #68). Follow-up of that issue.

| § 2 row | Exception for CivoCloudManager | Consequence |
|---|---|---|
| — (§ 1 sales channel) | **Mac App Store only. Not on Google Play.** One-time StoreKit purchase of the non-consumable *Full Access* (product id `de.berger_rosenstock.CivoCloudManager.fullaccess`). The **seven-day trial is computed locally**: the app stores its start date in user defaults and compares it with the clock; Apple does not handle the trial. No subscription. Marketing site: `https://civo-cloud-manager.app`. | No Play Console entries. Subscription Terms, Fair Use and Refund Policy do not apply to a one-time purchase (wiki, template integration checklist, point 4). The trial is not an Apple offer; the app's Privacy Policy § 3.3 says so. |
| User accounts | **None — the app has no account with the Provider.** The user's Civo API key is an account of the user with Civo, kept in the macOS keychain on the Mac. | Row of § 2 holds. No deletion path to publish. |
| AI features sending user content to a third party | **None.** | No AI consent dialog; `AI_TRANSPARENCY_NOTICE` is not shipped. |
| Analytics SDK · Crash reporting SDK · Advertising SDK · Install attribution | **None.** No analytics, crash reporting, telemetry, advertising or attribution; `PrivacyInfo.xcprivacy` declares `NSPrivacyTracking` false, no tracking domains, no collected data types, and one required-reason API (user defaults, reason `CA92.1`). | No consent dialog, no analytics, crash or attribution recipient. |
| Subscription / revenue SDK | **No RevenueCat.** Purchase state comes from StoreKit on the device. | RevenueCat (US) does not enter the transfer assessment for this app. |
| Push notifications | **Local notifications only** (`UNUserNotificationCenter`, alert and sound). The app registers **no APNs token** and receives no remote notification. | Row of § 2 holds. No push recipient entry; `PUSH_NOTIFICATION_CONSENT` reduces to the macOS permission prompt. |
| Server-side hosting | **The Provider operates no backend that receives the data managed in the app.** The Civo API key, the settings and the managed resources stay on the Mac or go to the recipients the user chooses by using the app, contacted directly from the Mac and only at the user's direction: the Civo API (`api.civo.com`) and the Civo instance-console host; the Kubernetes API server named in the user's own kubeconfig; the user's own S3-compatible object-store endpoints; and, for the firewall features, a public IP lookup (`api.ipify.org`, `ifconfig.me/ip`, `icanhazip.com`, in this order of fallback). Links to websites open in the browser. The app holds the Mac's data in the keychain, user defaults and the application-support folder only. | Each of those recipients is responsible for its own processing; none is a processor of the Provider, and none is added to the Provider's recipient list as a sub-processor. The Provider-side processing for the entry below is not restated here. |
| — (Support tab) | **The one exception to "no backend".** The Support tab loads the Provider's helpdesk at the published alias `https://support.apps.digitalfreedom.co.za` (`supportPortalURL` in `CivoConfig.swift`) inside the app. What the user enters there reaches the Provider's support portal. | Processing, legal bases and providers for the helpdesk are those stated in the app's Privacy Policy (§§ 3.1, 3.2, 4, 6.1.1, 8) and are **not** restated or extended in this profile. A change to the helpdesk's hosting or providers is made in the `legal` repo first and re-synced. |
| Health data | **None.** | `HEALTH_DISCLAIMER` and `CONSUMER_HEALTH_DATA_POLICY` are not shipped. |

Rows of § 2 that hold unchanged: no advertising, no user accounts with the Provider, no
user-generated content visible to others, local notifications only.

**Open items (CivoCloudManager).**

- **Legal bases for the helpdesk** are recorded in the app's Privacy Policy § 4 (contract, legitimate
  interests, legal obligation). They are not independently derived here; confirm them against
  `LAWFUL_BASIS_REGISTER` when the helpdesk entry there is next reviewed.
- **Marketing website** — the site `civo-cloud-manager.app` is named by the owner (issue #17); its
  tags, cookies and policy texts have not been checked and § 3a is not confirmed for it.

## Additional website evidence

The DNS check of 2026-11-25 recorded `civo-cloud-manager.app` on GitHub Pages (`www` CNAME `marcelrgberger.github.io`, apex A records in `185.199.108–111.153`). The historical CRA checklist recorded `security.txt` with host-matching `Canonical`, `Policy: https://digitalfreedom.co.za/security` and `Expires: 2027-08-20`. Sources: the generator note in `shared/PRIVACY_POLICY.en.md` and `internal/CRA_REPORTING_PROCEDURE.en.md` at the source commit above. Verify the live hosting and disclosure, and renew `security.txt` before expiry in the website repository.
