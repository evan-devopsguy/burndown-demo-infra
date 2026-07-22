# load-bearing-vulnerable-bundle

The ep3 scenario: delete the "unused" vulnerable bundle from the golden image, and new servers stop booting.

## Story beats → commands

| Beat | Command | What you see |
|---|---|---|
| The finding | `./scripts/scan-bundle.sh` | grype flags `log4net.dll` **Critical**, three folders deep in the bundle |
| The baseline | `./up.sh <full-ami>` | ALB healthy, 2/2 targets green |
| The confident delete | `./scripts/roll-ami.sh <deleted-ami>` | pointer flip + instance refresh, no Terraform |
| The replace loop | `./scripts/watch-replace-loop.sh` | unhealthy → terminate → launch → unhealthy, forever |
| The root cause | SSM session → `type C:\ProgramData\Contoso\bootstrap.log` | `boot FAILED: … Contoso.CertTools … not loaded` |
| The surgical fix | `./scripts/roll-ami.sh <surgical-ami>` | targets go green and stay |
| The proof | `./scripts/scan-bundle.sh surgical` | no High/Critical findings |

## Timing (for shot planning)

- `up.sh` from clean: ALB ~2–3 min + Windows boot ~4–7 min + grace period 420 s. Budget ~15 min to first green.
- A roll (`roll-ami.sh`): first replacement instance visible in ~1 min, unhealthy verdict after boot + grace — the loop is unambiguous on camera ~10 min in. Start the watch script early and time-lapse.
- The broken roll never converges; reset is `./scripts/roll-ami.sh <full-ami>` (or `down.sh`/`up.sh`, ~15 min).

## Resets

Everything Terraform-managed dies with `./down.sh`; there are no out-of-band resources in this scenario. AMIs persist by design. The SSM pointer is `ignore_changes` on value, so re-applying never fights the roll scripts.
