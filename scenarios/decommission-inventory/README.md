# decommission-inventory

The ep4 scenario: a scanner's findings concentrate on instances nobody has touched in years. Prove they're safe, terminate them, and a huge slice of criticals disappears in one afternoon — no patching required.

> **LIVE-VERIFICATION TODO (check these at AWS bring-up, before filming):**
> 1. `up.sh`'s AMI resolver looks up real, currently-registered old Ubuntu 18.04 / Amazon Linux 2 images by name + date filter. It was written without AWS access — if it comes back empty, loosen the date bound or pass AMI ids directly (`./up.sh <ubuntu-ami> <al2-ami>`).
> 2. `findings-report.sh` needs the EBS direct API permissions `ebs:ListSnapshotBlocks` + `ebs:GetSnapshotBlock` in addition to the usual `ec2:*` — these are easy to miss in a scoped-down demo-account policy and trivy will fail opaquely without them.
> 3. Confirm `trivy vm ebs:<snapshot-id>` actually completes against a snapshot this script creates. It's the documented fallback for the "AMI is public, EBS direct APIs refuse public snapshots" restriction (see `findings-report.sh` for the full explanation) but hasn't been exercised against a real account yet.

## Story beats → commands

| Beat | Command | What you see |
|---|---|---|
| The inventory | `./scripts/inventory.sh` | 7 instances, 6 of them stopped, one with no Name/Project/Owner tag at all |
| The findings | `./scripts/findings-report.sh` | hundreds of real CRITICAL/HIGH CVEs, concentrated on the old-AMI orphans |
| The archaeology | AMI names/dates in the inventory table | "this box runs a two-year-stale Debian build" / EOL Amazon Linux 2 |
| The safety sweep | `./scripts/safety-sweep.sh <id> <id> ...` | 5 checks per instance, PASS/FAIL, nothing hidden |
| The decommission | `./scripts/decommission.sh <id> <id> ...` | snapshot kicked off, instance terminated immediately after |
| The cliff | `./scripts/findings-report.sh` again | the same total from before, minus almost everything |

## What this demonstrates

Terraform manages exactly one instance in this scenario: a small, properly-tagged "current production" anchor (`Project`/`Owner`/`ManagedBy` all set). Everything else — 3 stopped "dev box" instances, 1 completely untagged mystery instance, and 2 "CI runner leftover" instances — is seeded **out-of-band** by `up.sh`, the same way years of manual `aws ec2 run-instances` calls accumulate in a real account. `terraform destroy` cannot see any of them, and does not try to. That gap is the point: you find them with a real inventory sweep, not with `terraform state list`.

The dev-box orphans boot from the oldest still-registered **Debian 12** build (~2 years stale against a fully active security feed) and the CI runners from **Amazon Linux 2** (EOL 2026-06), so a real scanner finds real, current CVEs — nothing here is a synthetic finding. Two traps discovered live (2026-08) and designed around: vendors deregister genuinely old AMI builds (Ubuntu 18.04 is gone from us-east-1 entirely), and an image fully patched at its distro's EOL scans near-clean forever after, because fix-based matching needs advisories the distro no longer publishes — so "old build of a supported OS" beats "EOL OS" for honest findings. Full reasoning in `up.sh`.

## Run it

Prereqs: AWS credentials for a **sandbox account**, Terraform ≥ 1.10, [trivy](https://trivy.dev/) (written against 0.72.0 — `trivy vm` is still EXPERIMENTAL upstream), `jq`, `aws` CLI v2.

```bash
# 0. one-time: state bucket (skip if already done for another scenario)
cd ../../bootstrap && terraform init && terraform apply

# 1. stand up: production anchor + 6 seeded orphans
cd ../scenarios/decommission-inventory
cp backend.hcl.example backend.hcl   # set bucket from bootstrap output
./up.sh                              # or ./up.sh <ubuntu-ami> <al2-ami> to pin AMIs

# 2. the story
./scripts/inventory.sh                          # the identification pass
./scripts/findings-report.sh                    # the baseline: real CVE counts, before
./scripts/safety-sweep.sh <id1> <id2> <id3> ...  # prove each orphan is safe to remove
./scripts/decommission.sh <id1> <id2> <id3> ...  # snapshot, then terminate
./scripts/findings-report.sh                    # the cliff: same command, after

# 3. done
./down.sh
```

## Timing (for shot planning)

- `up.sh`: Terraform's half (VPC + one instance) finishes in under a minute. The 6 orphans have to pass through `running` before EC2 will let you stop them — budget **~2–3 min** for that plus **~1 min** more for all 6 to settle into `stopped`. Total: under 5 minutes to a fully seeded account.
- `inventory.sh`: seconds — it's read-only `describe-*` calls plus one batched AMI lookup.
- `findings-report.sh`: dominated by snapshot creation, not the scan. All 7 snapshots are kicked off in parallel up front (not one at a time) specifically so this isn't dead air on camera; budget a few minutes for `wait snapshot-completed` across the batch, then trivy runs against each in turn.
- `safety-sweep.sh` / `decommission.sh`: seconds per instance — these are read/tag/terminate calls, no boot or health-check wait involved.
- **Every orphan's own `LaunchTime` is today's date**, not years ago — `up.sh` only just launched them. The "old" signal in this scenario is the **stale OS** on the disk (AMI name column: `debian-12-amd64-2024…` / `amzn2…`, plus the missing tags on the mystery instance), not the instance's launch time. Say this on camera before the inventory table comes up, or the launch-time column reads as a contradiction of the premise.

## The mechanism

- **Tagging.** Every seeded orphan carries `DemoScenario=decommission-inventory` — that's the tag `down.sh`'s sweep keys off, and it's the *only* tag the mystery instance carries. `inventory.sh` and `safety-sweep.sh` never rely on it; they treat "untagged" as "no `Name`/`Project`/`Owner` tag," which is what makes an instance genuinely hard to attribute in a real account.
- **Scanning a public AMI.** `trivy vm ami:<id>` reads an AMI's *backing snapshot* via the EBS direct APIs, which refuse public/marketplace snapshots outright. Every orphan here boots from a public Canonical/Amazon image, so that path is a dead end — see the comment block at the top of `findings-report.sh` for the fallback (snapshot the account-owned *volume* instead, then scan that snapshot).
- **The decommission race.** `decommission.sh` kicks off `create-image` and terminates the instance immediately after, without waiting for the snapshot to finish — that's the spec, so the demo doesn't sit there for the AMI to go `available`. To make that safe, it first disables `DeleteOnTermination` on the root volume, so the terminate that follows can't delete the volume out from under the in-progress snapshot. The volume outlives the instance on purpose; `down.sh`'s sweep is what finally deletes it, once the AMI is confirmed done.

## Resets

`down.sh` terminates every tagged orphan (and anything `decommission.sh` created — AMIs, their snapshots, and any leaked volumes) **before** running `terraform destroy`, since the orphans sit in the VPC/subnet/security-group Terraform owns; destroying the network first would fail with a dependency error. The sweep is tag-based, not log-based, so it works even if `decommission.sh` was only run on some of the orphans, or wasn't run at all — safe to run `down.sh` at any point mid-shoot as a hard reset.

## Cost note

Everything here is cheap: `t3.micro`, 8 GiB `gp3` root volumes, and 6 of the 7 instances spend nearly all their life `stopped`. The only meaningfully billable resource is the one running "production" anchor. Snapshots and archival AMIs from a full run-through of the story are single-digit MB of vulnerable Linux — cents, not dollars — but `down.sh` removes them anyway so nothing lingers between shoots.

## License

MIT — see [../../LICENSE](../../LICENSE). The seeded orphans boot from unmodified public Canonical (Ubuntu) and Amazon (Amazon Linux 2) images; neither is redistributed here, only referenced by AMI id at bring-up time.
