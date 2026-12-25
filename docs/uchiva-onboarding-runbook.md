# Uchiva Kubernetes onboarding

The shared [onboard-uchiva](https://github.com/vhonta-dev/specs/tree/main/openspec/changes/onboard-uchiva) change coordinated the archived [Uchiva migration](https://github.com/vhonta-dev/uchiva/tree/main/openspec/changes/archive/2026-12-23-migrate-to-gcp). The infrastructure PR prepares a disabled runtime and push proxy. The reviewed publishing workflow must first produce an immutable image, the client migration must pass verification, and the private configuration must be enrolled. Keep the existing Cloudflare production route authoritative throughout rehearsal.

## Review and enroll publishing

The registry, `uchiva` namespace, AppProject, `uchiva-operations` namespace, Cloud SQL roles, GCS buckets and separate Firebase identity project already exist. Review actual node and database headroom, current backup status, the budget and the enrolled data contract before activation. The candidate requests 220m CPU and 240 MiB memory and limits 450m CPU and 480 MiB memory across both pods. The namespace quota is 250m/500m CPU and 256/512 MiB memory. Use one replica for each deployment with `Recreate`, keeping the runtime's four pooled PostgreSQL connections and one dedicated listener within its five-connection limit.

Confirm the numeric repository ID directly and keep the enrollment input in the ignored bootstrap configuration. The reviewed app workflow is `.github/workflows/publish-image.yml` on protected `main`, triggered on `push` to `main` (when web/backend/container files change) or `workflow_dispatch` with the `uchiva-publish` environment. In GitHub create that environment with deployment restricted to `main`. Configure its secrets after the bootstrap resources exist.

```sh
umask 077
gh api repos/vhonta-dev/uchiva --jq '{uchiva_publisher: {repository_id: (.id|tostring), workflow_ref: "vhonta-dev/uchiva/.github/workflows/publish-image.yml@refs/heads/main"}}' > terraform/bootstrap/uchiva-publisher.auto.tfvars.json
terraform -chdir=terraform/bootstrap plan -lock-timeout=5m -out=bootstrap.tfplan
```

Follow the [governance runbook](governance-runbook.md) to review the saved plan and apply exactly that plan. Confirm the publisher identity is scoped only to the Uchiva repository, the OIDC condition includes the exact repo/workflow/main/push-or-dispatch/environment and no kubeconfig or cloud service-account key enters CI. The same plan creates metadata and grants for the named application secrets and the receipt-prefix lifecycle/permissions below. Review the [cost estimate](governance-cost-estimate.md#uchiva-production-onboarding) and current actual forecast before applying.

Retrieve the publisher contract and configure the Uchiva environment through a protected channel:

```sh
terraform -chdir=terraform/bootstrap output -json registry_publisher_contract > publisher.local.json
jq -r '.provider' publisher.local.json | gh secret set --repo vhonta-dev/uchiva --env uchiva-publish GCP_WORKLOAD_IDENTITY_PROVIDER
jq -r '.accounts.uchiva' publisher.local.json | gh secret set --repo vhonta-dev/uchiva --env uchiva-publish GCP_SERVICE_ACCOUNT
# GCP_PROJECT_ID is the actual shared infrastructure project ID from the private inventory.
printf '%s' "$GCP_PROJECT_ID" | gh secret set --repo vhonta-dev/uchiva --env uchiva-publish GCP_PROJECT_ID
```

After the application release source is reviewed and merged, **Publish Uchiva image** runs automatically on `push` to protected `main` when web, backend, or container files change (or can be dispatched manually). Its check builds and exercises the production container before pushing; it reports the source revision, immutable digest and the result of the unrelated-repository denial probe. When `INFRA_PR_TOKEN` (a fine-grained token scoped solely to `vhonta-dev/infra` with `Contents: Read and write` and `Pull requests: Read and write`) is configured in the `uchiva-publish` environment, the workflow also opens or updates a PR in `vhonta-dev/infra` bumping the pinned Uchiva image digest and source revision. Investigate any unexpected successful forbidden push and remove only the synthetic denial package through the reviewed maintainer path. Review the exact release and protect active/rollback digests using the [GitOps delivery runbook](gitops-delivery-runbook.md).

## Configure the application secrets and storage

Check for enabled versions of the three named Secret Manager secrets before any initial enrollment. Create new session signing and recovery values once, through the protected maintainer CLI. Keep the original VAPID pair when securely available, or coordinate replacement and re-subscription with the Uchiva team. The VAPID secret is a JSON object with `VAPID_PUBLIC_KEY` and `VAPID_PRIVATE_KEY` string fields. Import it from a protected file via `--data-file` or generate a new pair after agreeing on replacement. Session signing contains both `APPLICATION_SESSION_KEY_ID` and the JSON-encoded `APPLICATION_SESSION_KEYS` string in one version. Run the initial generation commands only for secrets with no enabled version.

```sh
node --input-type=module -e 'import { randomBytes } from "node:crypto"; process.stdout.write(JSON.stringify({APPLICATION_SESSION_KEY_ID:"gcp-v1",APPLICATION_SESSION_KEYS:JSON.stringify({"gcp-v1":randomBytes(32).toString("base64url")})}))' | gcloud secrets versions add uchiva-session-signing --project="$GCP_PROJECT_ID" --data-file=-
node --input-type=module -e 'import { randomBytes } from "node:crypto"; process.stdout.write(randomBytes(32).toString("base64url"))' | gcloud secrets versions add uchiva-session-recovery --project="$GCP_PROJECT_ID" --data-file=-
gcloud secrets versions add uchiva-vapid-key-pair --project="$GCP_PROJECT_ID" --data-file=/path/to/protected/vapid.json
```

For a replacement VAPID pair, generate it directly into a protected file using the Node Web Crypto ECDSA P-256 key pair and export the public raw and private JWK `d` as base64url strings. Exclude incompatible push subscriptions from the source snapshot. Keep the secret payloads outside Git and command output, delete protected temporary material after successful enrollment, and do not regenerate keys on ordinary reconciliation. Plan rotation with overlapping session signing keys; update the active key ID and key set atomically, restart pods after External Secrets has refreshed, verify refresh/recovery and revoke retired material after the required lifetime. Recovery-key rotation requires the application's session recovery policy. VAPID rotation requires browser re-subscription.

Reconcile the platform root and its privately rendered data-services Application through the established path. Verify the `uchiva-runtime-app` ExternalSecret is Ready and its expected key names exist without reading or printing values. Check the existing database CA and role limits; the runtime gets `runtime-db`, the named application Secret and projected `runtime` token. GCS uses direct federation and Firebase uses its project-specific impersonation configuration. The proxy uses the same pinned Node runtime image and mounts only the reviewed proxy code. Its policy permits DNS, public IPv4 HTTPS and incoming CONNECT only from Uchiva; it has no projected token or database/identity secret. Ordinary runtime egress retains the existing private DNS/database/Google API allowances.

The proposed deletion-receipt lifecycle retains `deletion-receipts/` objects for 14 days, matching the independent export recovery period, with the existing seven-day bucket soft-delete retention afterward. The application can create and read receipts and cannot delete or replace them. Authorized storage maintainers can retrieve receipts for an isolated restore. Normal avatar cleanup remains outside the receipt prefix. Validate these conditions with synthetic objects, including rejected runtime receipt delete, unauthorized export/other bucket access, no anonymous read, and a recovery rehearsal; confirm actual lifecycle retention and record the results before enabling production.

## Prepare certificate and desired state

On December 21, 2026 both authoritative Cloudflare nameservers returned the Firebase auth CNAME `vhonta-uchiva-auth.web.app.`. Public production DNS returned Cloudflare addresses; neither authoritative server returned a CNAME or TXT for `_acme-challenge.uchiva.vhonta.dev`. The existing `gitops-test.vhonta.dev` validation zone has Google Cloud DNS nameservers. Recheck the DNS console's exact/wildcard records and DNSSEC immediately before changing DNS.

After review, add **only** a DNS-only CNAME from `_acme-challenge.uchiva.vhonta.dev` to `_acme-challenge.uchiva.gitops-test.vhonta.dev.` in the parent Cloudflare zone. Confirm the target belongs to the existing delegated Google DNS zone, both authoritative nameservers return the planned CNAME and the Traefik workload can create/delete only the challenge record within the validation zone. Preserve Firebase Hosting DNS and the current production routing. The reserved provider certificate uses the existing DNS-01 `letsencrypt` resolver. No application DNS A record change is needed for certificate issuance.

Capture the private non-secret contracts from the applied roots and save the independently verified real owner Firebase UID in the ignored `scripts/rollout-local/owner-uid.local` mode-0600 file. Verify the intended owner in the dedicated Firebase project using a supported sign-in flow and retain that Firebase user. Render the private Application when all inputs have been approved:

```sh
umask 077
terraform -chdir=terraform output -json delivery_contract > delivery.local.json
terraform -chdir=terraform/bootstrap output -json data_workload_contract > workload.local.json
terraform -chdir=terraform/bootstrap output -json uchiva_identity_contract > uchiva-identity.local.json
python3 scripts/gitops/render-application.py delivery.local.json uchiva uchiva \
  --workload-contract workload.local.json \
  --identity-contract uchiva-identity.local.json \
  --owner-uid-file scripts/rollout-local/owner-uid.local > uchiva-app.local.json
```

Keep the rendered private file out of Git. The public desired state has both Deployments at zero replicas with disabled digest/source placeholders. After the checked app publication, submit a reviewed infra PR replacing both `uchiva` and `push-proxy` image digest/source fields with the exact same published release (keep both at zero until data and configuration are ready). The renderer changes only the private registry prefix and Firebase/projected-token configuration. Verify the rendered image digest and source revision. Apply the Application from the private IAP/Kubernetes operator context after platform reconciliation and delegation. Confirm the production certificate using the reserved ingress IP with an exact Host/SNI request, for example:

```sh
curl --resolve "uchiva.vhonta.dev:443:$INGRESS_IP" -I https://uchiva.vhonta.dev/api/health
```

An HTTP 503 can be expected while replicas are zero. Verify trusted TLS without bypassing certificate checks. After rehearsal data is prepared and both Deployments are enabled by reviewed PR, check health/readiness and real image IDs, authorized Firebase sign-in, approval, data isolation, live revision streams, Web Push through CONNECT and namespace/network denial. Test proxy denial of non-approved host, port, public/private mixed DNS results and cross-namespace connections. Review actual resource use and backup status before changing production DNS.

## Migrate and rehearse in the private operations namespace

Run database operations only against the approved isolated rehearsal or frozen cutover destination. Confirm the ordinary application is stopped and daily export will not overlap the temporary operation. Use the same reviewed source revision and image digest as the intended compatible deployment. The private renderer validates the registry and rejects placeholder releases. The one-off jobs have a 30-minute deadline and no automatic retry.

```sh
python3 scripts/gitops/render-uchiva-operation.py delivery.local.json migrate "$SOURCE_REVISION" "$IMAGE_DIGEST" > migration-job.local.json
kubectl create -f migration-job.local.json
kubectl -n uchiva-operations wait --for=condition=complete --timeout=10m "job/uchiva-migrate-${SOURCE_REVISION:0:12}"
```

The one-time Cloudflare D1/R2 import operation (`import`) was retired after the completed GCP cutover (`vhonta-dev/uchiva#162`).

For receipt reconciliation on an isolated database restore, use the same renderer with `receipts`. Create `/transfer/receipts` with mode 0700 in the running job, stream only the verified private journal JSON files with mode 0600, then atomically create `/transfer/receipts-ready`. The reconciler checks exact restored identities and queues matching deletions. The operator verifies all jobs and reconciled data before allowing restored traffic. Stop on any conflict or failed integrity check and inspect only authorized private diagnostics. Job TTL and ephemeral volume cleanup remove staged data. Remove temporary transfer access afterward; resume exports and record the recovery and rollback checks.

## Daily housekeeping CronJob

Uchiva runs account deletion draining, expired session/grant/tombstone pruning, and retired avatar cleanup via the `uchiva-housekeeping` `CronJob` (`gitops/apps/uchiva/housekeeping-cronjob.yaml`) scheduled once daily at `04:30 UTC` (`30 4 * * *`), staggered after the Cloud SQL backup (`02:00 UTC`), VM disk snapshot (`03:00 UTC`), and `database-export` `CronJob` (`04:00 UTC`). It reuses `serviceAccountName: runtime`, the pinned Uchiva image digest/source revision, and Workload Identity for GCS and Firebase while omitting `uchiva-runtime-app` session/VAPID secrets and `WEB_PUSH_PROXY_URL`, and connects with `PGPOOL_MAX=1`.

Rollout order before setting `suspend: false` on `uchiva-housekeeping`:

1. Apply Terraform (`uchiva.connections.runtime = 7` and SSD PostgreSQL flags) and run `scripts/data-services/provision.sh uchiva` via IAP so PostgreSQL applies `ALTER ROLE uchiva_runtime CONNECTION LIMIT 7`.
2. Re-render and apply the private `Application` using `scripts/gitops/render-application.py` so both `Deployment/uchiva` and `CronJob/uchiva-housekeeping` receive the Workload Identity `workload-token` audience patch.
3. After publishing a Uchiva release image containing `apps/backend/dist/account-deletion/run-housekeeping.js`, pin the matching digest and source revision across `deployment.yaml`, `push-proxy.yaml`, and `housekeeping-cronjob.yaml`, and set `suspend: false`.
4. Verify with one manual smoke run (and confirm exit `0` and automatic `ttlSecondsAfterFinished: 3600` cleanup while the web pod stays healthy):

```sh
kubectl -n uchiva create job --from=cronjob/uchiva-housekeeping manual-smoke
kubectl -n uchiva wait --for=condition=complete --timeout=5m job/manual-smoke
```

## Production coordination

Use the remaining shared OpenSpec tasks for actual provider, storage, backup, rollback and paired-device verification. Agree on the maintenance window, freeze old writes and scheduled jobs, export the final snapshot and R2 inventory, run the reviewed schema/import/asset transfer and validate data before opening new writes. Change only the approved production DNS record to the reserved ingress address after pre-write checks. Keep the existing source recoverable for the reviewed retention period and coordinate any later Cloudflare removal separately.
