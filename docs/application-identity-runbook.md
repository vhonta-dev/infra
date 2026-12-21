# Uchiva application identity

Shared change [prepare-application-identity](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/prepare-application-identity).

## Provisioning and billing

The approved Firebase project is `vhonta-uchiva-auth`. The maintainer-run `terraform/bootstrap` root creates the project, links the existing billing account and enables Firebase Authentication with Identity Platform. The upgrade is irreversible. The project is covered by the existing account-wide 2,300 CZK monthly budget. Review the [cost estimate](governance-cost-estimate.md) and follow the private saved-plan procedure in the [governance runbook](governance-runbook.md). Verify the plan affects the dedicated identity project. No independent Firebase project is enrolled by this change.

```sh
gcloud projects describe vhonta-uchiva-auth
gcloud billing projects describe vhonta-uchiva-auth
gcloud services list --enabled --project=vhonta-uchiva-auth
```

Check Billing > Reports for the new project under the paid-project billing account. Review Identity Platform usage and keep the total within the account's free social sign-in allowance. Verify email/password, anonymous, phone authentication and MFA are disabled in Firebase Authentication. Only Google and Apple social sign-in are approved. Firebase Hosting is approved for the branded authentication endpoints, within the allocation in the cost estimate. Firestore, Cloud Functions and hosting application assets are outside this allocation.

On December 21, 2026 the live billing account listed only `vhonta-dev-infra` and `vhonta-uchiva-auth` as billed projects, and the 2,300 CZK paid-project budget had no project filter. The platform budget still selected the infrastructure project alone. This verifies the new project's inclusion in account-level billing and alerts; cost reports accumulate usage over time. The bootstrap plans created resources exclusively in `vhonta-uchiva-auth` and did not modify the brother's Spark project or Uchiva's existing production login configuration. The production `/auth/access` and `/api/session/access` endpoints returned HTTP 403 to unauthenticated probes.

## Client configuration and credential ownership

| Setting | Approved value |
| --- | --- |
| Project ID / token audience | `vhonta-uchiva-auth` |
| Token issuer | `https://securetoken.google.com/vhonta-uchiva-auth` |
| Production origin | `https://uchiva.vhonta.dev` |
| Firebase auth domain | `auth.uchiva.vhonta.dev` |
| OAuth return URL | `https://auth.uchiva.vhonta.dev/__/auth/handler` |
| Firebase default domain | `vhonta-uchiva-auth.firebaseapp.com` |
| Android package | `dev.vhonta.uchiva` |
| iPhone bundle ID | `dev.vhonta.uchiva.ios` |
| Apple Developer team | `UA256Y6TB4` |

Confirm the Android SHA-1 and SHA-256 fingerprints of every active Play App Signing certificate in the existing Play Console app record. Also verify the supported local debug and sideloaded release APK certificates. Compare the registered fingerprints with Firebase's app settings. Confirm web and iPhone registrations against the approved origin, bundle ID and Apple team.

Enable Google in [Firebase Authentication](https://console.firebase.google.com/project/vhonta-uchiva-auth/authentication/providers) with Uchiva's public app name and the owner's approved support email. Confirm the associated Google OAuth web client in [Google Auth Platform](https://console.cloud.google.com/auth/clients?project=vhonta-uchiva-auth) and add the exact branded return URL above to its authorized redirect URIs. Firebase's console manages the required Google sign-in credential. Enable Sign in with Apple on the existing iPhone App ID in the [Apple Developer portal](https://developer.apple.com/account/resources/identifiers/list), associate the approved Services ID with that App ID and use the exact branded auth domain and return URL above. Configure the Apple provider through the restricted Firebase console with that Services ID, Apple team ID, key ID and Sign in with Apple private key. See the [Firebase Apple provider setup](https://firebase.google.com/docs/auth/web/apple).

## Branded authentication domain

The bootstrap root adopts the Firebase-provisioned default Hosting site and enables its API in the dedicated identity project. The custom-domain association serves Firebase's reserved authentication helpers using a managed TLS certificate. The site has no application asset deployment. Apply only the reviewed plan for this association and the authorized-domain update. The association completes Terraform provisioning before external DNS verification, so verify DNS and HTTPS separately before handing off configuration.

```sh
terraform -chdir=terraform/bootstrap output -json uchiva_auth_domain_dns_updates
```

At Cloudflare, inspect the existing records for `auth.uchiva.vhonta.dev`; wildcard records may already resolve that hostname. Create only the exact DNS-only records required by Firebase Hosting, including its ownership and certificate validation records if requested. Preserve the wildcard, existing production hostname, DNS delegation and mail records. Recheck the [Hosting custom domain](https://console.firebase.google.com/project/vhonta-uchiva-auth/hosting) status after DNS propagation, keep the required ownership records for certificate renewal, and verify trusted HTTPS for `/__/auth/handler`, `/__/auth/iframe` and the public Firebase config at `/__/firebase/init.json`. Verify both provider callbacks in the browser. Review the [Firebase custom domain instructions](https://firebase.google.com/docs/hosting/custom-domain) and [browser redirect guidance](https://firebase.google.com/docs/auth/web/redirect-best-practices).

The maintainer owns provider credential renewal and verification. Retain the Google OAuth client reference and Apple Services ID/key ID in private rollout evidence. Store the Apple private key securely in the owner's credential vault and enter it directly in Firebase. Never include a provider client secret or Apple private key in Terraform variables, state, Git or logs. For rotation, create the replacement in the provider console, update the Firebase provider using the protected console, verify sign-in with a test account, and then revoke the superseded credential. The public Firebase SDK settings can be handed to the app team separately.

Retrieve the contract from the bootstrap root and download the latest client configuration from Firebase Project settings > Your apps after the OAuth providers and certificates are configured.

```sh
umask 077
terraform -chdir=terraform/bootstrap output -json uchiva_identity_contract > uchiva-identity.local.json
```

Provide the web SDK configuration, Android `google-services.json` and iPhone `GoogleService-Info.plist` to the corresponding app clients. Set the web configuration's `authDomain` to the verified branded domain in the bootstrap contract, since the downloaded Firebase SDK configuration may retain its default domain. Inspect the project ID, app ID, bundle/package ID, auth domain and OAuth client identifiers against the registered apps. Public Firebase client API keys identify the project and do not authorize administrative API calls. The client configuration contains no provider private credential. Avoid enabling additional APIs on these keys.

Registration and SDK configuration checks were observed on December 21, 2026 for web app `1:112050870401:web:1138fbd1fbd0f8884b9580`, Android app `1:112050870401:android:789c7c2f654328354b9580` and iPhone app `1:112050870401:ios:4684d4a09093f6554b9580`. The owner supplied and confirmed the two active Play App Signing certificates (classical and post-quantum). A reviewed bootstrap plan added their SHA-1 and SHA-256 fingerprints to the Android registration alongside the existing debug and sideloaded release signer fingerprints. The live Firebase API returned exactly the eight expected fingerprints, the registered app identities and approved authorized domains were verified, and the Android SDK configuration was refreshed. The owner enabled Google and Apple. The provider API verified the Google OAuth client and Apple's Services ID, team and key configuration without recording private credentials. Both branded OAuth authorization initiation checks passed and all three public client configurations were refreshed and inspected. End-to-end provider sign-in verification follows managed TLS issuance.

## Backend authentication and administration

The enrolled K3s `uchiva/runtime` service account may impersonate `uchiva-identity-runtime@vhonta-uchiva-auth.iam.gserviceaccount.com` using its projected workload token. The Google service account has a project-specific custom role granting `firebaseauth.users.create`, `firebaseauth.users.get`, `firebaseauth.users.update` and `firebaseauth.users.delete`. It receives no provider configuration, service account key or unrelated project access. The existing direct federation for runtime assets continues to use the original data-services credential path.

Mount the projected token with the audience in `uchiva_identity_contract.workload_audience`. For the identity administration client, use a separate external account credential configuration with the contract's `impersonation_url` as `service_account_impersonation_url`.

```json
{
  "type": "external_account",
  "audience": "WORKLOAD_AUDIENCE_FROM_CONTRACT",
  "subject_token_type": "urn:ietf:params:oauth:token-type:jwt",
  "token_url": "https://sts.googleapis.com/v1/token",
  "service_account_impersonation_url": "IMPERSONATION_URL_FROM_CONTRACT",
  "credential_source": {"file": "/var/run/workload/token"}
}
```

Configure the backend Firebase Admin SDK or Identity Toolkit REST client for the explicit identity project ID. The private Google API path includes STS, IAM Credentials, Identity Toolkit and Google's public Firebase token signing certificates. The backend must verify the Firebase ID token's signature, expiration, issuer and audience against the contract. See [Firebase ID token verification](https://firebase.google.com/docs/auth/admin/verify-id-tokens) and [Identity Platform IAM permissions](https://cloud.google.com/identity-platform/docs/access-control).

## Verification before product migration

Use a disposable pod with the actual Uchiva runtime identity and a projected token. Exchange the token via STS and impersonate the dedicated account through IAM Credentials. Exercise create, lookup, update and delete on a random synthetic UID in the identity project. Confirm a lookup or permission test against an unrelated project is denied and that the identity account lacks provider-configuration permissions. Remove only the synthetic account and disposable workload. Review audit logs without recording tokens or user details.

On December 21, 2026 both STS exchange and runtime impersonation succeeded, and the synthetic user lifecycle operations and public token signing certificate retrieval returned HTTP 200. Resource Manager permission tests returned exactly the four user-lifecycle permissions in `vhonta-uchiva-auth` and an empty set in `vhonta-dev-infra`. The direct lookup against the infrastructure project returned HTTP 400 because it has no Identity Platform configuration. An attempt to read provider configuration returned HTTP 403, as did impersonation by the `runtime-secrets` subject. The probe verified the synthetic UID was absent after deletion. The temporary probe used private API host aliases pending reconciliation of the reviewed CoreDNS configuration. Verify normal private DNS after merging the infrastructure PR.

Use a disposable browser client and dedicated test accounts to complete Google and Apple sign-in. Verify Firebase ID tokens with the configured project boundary and exercise rejection with a mismatched project. Delete the synthetic Firebase users and remove the disposable client and any temporary authorized domain. Record the results, test date and PR reference in private rollout evidence before completing the shared change. The Uchiva local authentication proposal owns production login, existing-player linking, account deletion, watch pairing, and session migration. Verify the current released clients and Cloudflare Access production endpoints continue using their original flow until that separate migration.
