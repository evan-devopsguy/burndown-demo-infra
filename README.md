# burndown-demo-infra

> **⚠️ Deliberately vulnerable, and it spends real money.** This repo exists to be broken
> on camera for the [Burndown Security](https://www.youtube.com/@burndownsecurity) YouTube
> channel about large-scale vulnerability remediation with Claude Code. The golden image
> ships a known-vulnerable logging DLL **on purpose**, and the boot chain is rigged to fail
> in a specific way. Do not deploy any of it to an account that matters.
>
> `terraform apply` here creates billable AWS resources in **your** account — Windows EC2
> instances under an Auto Scaling group, an Application Load Balancer, and a Secrets Manager
> secret. Windows instances are the expensive part, and the ASG will keep replacing them
> while the scenario is in its failure state. They charge until you `terraform destroy`.
> Use a throwaway account, and tear it down when you are done.
>
> "Contoso" is a fictional company. Certificates are self-signed and generated at apply time.

Terraform/AWS demo environments for the [Burndown Security](https://www.youtube.com/@burndownsecurity) YouTube channel — reproducible infrastructure the episodes are filmed against. Everything here is fictional (Contoso, demo accounts, self-signed certs); it exists so you can rebuild what you see on camera.

**Current scenario: `load-bearing-vulnerable-bundle`** — a scanner flags an old logging DLL inside a vendor tools bundle on a Windows golden image. The bundle looks like installer cruft. Delete it, roll the fleet, and every new instance fails its health check: the boot chain silently depended on one PowerShell module buried in that bundle. "Unused" is a hypothesis, not a fact.

## Layout

```
bootstrap/                    one-time Terraform state bucket (apply first)
modules/asg-service/          shared skeleton: ASG + launch template (AMI via
                              SSM pointer) + ALB/target group + health checks
images/contoso-golden/        Packer golden image, three modes:
                                full      baseline (bundle + flagged DLL)
                                deleted   the confident delete
                                surgical  the correct fix
scenarios/
  load-bearing-vulnerable-bundle/
                              the ep3 scenario root: VPC, secret-at-boot,
                              SSM AMI pointer, up/down/roll/watch scripts
tests/                        Pester suite proving the boot chain in all three
                              modes with a stubbed AWS CLI (no account needed)
```

## The mechanism

The golden image carries a vendor bundle at `C:\Program Files\Contoso Tools`:

- `diag\legacy-logging\log4net.dll` — a real log4net **1.2.10**, which any modern scanner flags **Critical** (GHSA-2cwj-8chv-9pp9 / CVE-2018-1285) straight from the DLL's PE metadata
- `Modules\Contoso.CertTools\` — the PowerShell module the boot chain imports to fetch the host's TLS certificate from Secrets Manager

Instance boot: `user_data → bootstrap.ps1 → Import-Module (bundle) → Get-ContosoTlsCertificate → health endpoint`. Remove the whole bundle and the chain snaps at `Import-Module` — no cert, no health server, target unhealthy, and the ASG replaces the instance. Forever.

## Run it

Prereqs: AWS credentials for a **sandbox account**, Terraform ≥ 1.10, Packer, [grype](https://github.com/anchore/grype).

```bash
# 0. one-time: state bucket
cd bootstrap && terraform init && terraform apply

# 1. bake the three AMIs (30–60 min each; they persist between runs)
cd images/contoso-golden && ./build.sh all

# 2. stand up the scenario on the good image
cd scenarios/load-bearing-vulnerable-bundle
cp backend.hcl.example backend.hcl   # set bucket from bootstrap output
./up.sh <ami-id-of-full-image>

# 3. the story
./scripts/scan-bundle.sh                      # the finding (Critical)
./scripts/roll-ami.sh <ami-id-of-deleted>     # the confident delete
./scripts/watch-replace-loop.sh               # the replace loop, live
./scripts/roll-ami.sh <ami-id-of-surgical>    # the fix
./scripts/scan-bundle.sh surgical             # clean

# 4. done
./down.sh
```

No AWS account? `tests/boot.Tests.ps1` proves all three boot outcomes locally with a stubbed CLI, and CI runs it on every push — plus the grype checks asserting the full bundle is flagged and the surgical layout is clean.

## Root-causing on camera

The failure is silent from the outside (console: instance running; target group: unhealthy). The trail lives on the instance: Session Manager in, then `type C:\ProgramData\Contoso\bootstrap.log` — the last line names the missing module.

## License

MIT — see [LICENSE](LICENSE). log4net.dll is Apache-2.0, © Apache Software Foundation, vendored deliberately at a vulnerable version for demonstration.
