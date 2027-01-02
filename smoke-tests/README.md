# Smoke Tests

Live integration tests for `App::FargateStack` (1.1.4 or later). The tests
provision real AWS resources, exercise the deployment, repeat `apply` to
check that existing resources can be reused, and optionally destroy the
stack. After the second `apply`, `plan` must show that nothing would be
changed.

## Prerequisites

- `app-fargatestack` installed and available in `PATH`.
- Bash, Perl with `YAML`, `curl`, and `dig`.
- AWS credentials for the `sandbox` profile (ECS, ECR, IAM, EC2, ACM,
  EventBridge Scheduler, CloudWatch, etc.) and the `prod` profile for Route53.
- A VPC with suitable subnets and network access to ECR and CloudWatch.
- The `helloworld:latest` and `http-test:latest` images in sandbox ECR.
  See the App::FargateStack examples and Docker image build instructions.

The supplied configurations use `us-east-1` and leave out everything
App::FargateStack can find or choose for itself, including the VPC,
subnets and hosted zone. Run `app-fargatestack --profile sandbox
check-vpcs` to see which VPCs can run them. Review the profiles, domains,
image references and account before running them in another environment. Use disposable stacks; these tests create and
modify resources and may incur AWS charges.

## Test Configurations

| Configuration | Test |
| --- | --- |
| `lps-smoke-test.yml` | One-shot task; verify container exit status |
| `lps-smoke-scheduled.yml` | Scheduled task; disable, enable, observe a completed task, retrieve logs and disable |
| `lps-smoke-daemon.yml` | Daemon; start, stop, scale to two tasks and verify redeployment |
| `lps-smoke-http.yml` | Private HTTP service; verify HTTP 200 |
| `network-smoke.yml` | Private HTTP service without DNS; verify who can use it, see [below](#network-smoke-test) |
| `role-smoke.yml` | Daemon with a secret; verify its role when `policies` changes, see [below](#role-smoke-test) |
| `lps-smoke-https.yml` | Public HTTPS service; verify TLS, HTTP 200 and HTTP-to-HTTPS redirection |

Each configuration contains one task. `smoke-test` reads the task type,
schedule and domain from the YAML file to select the appropriate workflow.
The scheduled configuration runs `every minute`.

`smoke-test` does not change these files. It copies the configuration to
`*-run.yml` (ignored by git) and runs the copy.

## Running the Tests

Run a single test from this directory:

```bash
./smoke-test lps-smoke-https.yml
```

Services are stopped and scheduled tasks disabled at the end of a
successful test. The stack is retained for inspection, along with its
`*-run.yml` file. To destroy it later:

```bash
app-fargatestack -c lps-smoke-https-run.yml destroy
rm lps-smoke-https-run.yml
```

To include teardown, which also removes the copy:

```bash
./smoke-test lps-smoke-https.yml --destroy
```

`smoke-test` answers yes to the confirmation prompts. It does not use
`--force`, which would also turn off checks that should fail a test.

Run all tests, including teardown, stopping on the first failure:

```bash
for name in lps-smoke-{test,scheduled,daemon,http,https} {network,role}-smoke; do
    ./smoke-test "$name.yml" --destroy || break
done
```

## Network Smoke Test

`network-smoke.yml` tests who can use a service:

```bash
./smoke-test network-smoke.yml --destroy
```

It creates a private load balancer with `route53: false`, so it needs no hosted
zone. Run it on a computer in the VPC of the stack. The VPC needs two private
subnets in different Availability Zones, as for `lps-smoke-http.yml`.

| Step | Expected |
| --- | --- |
| `apply` and start the service | the DNS record is shown, HTTP 200 |
| `alb.security_groups` with a group that allows nobody | no connection |
| open port 80 in that group for the VPC | HTTP 200 without `apply` |
| remove `alb.security_groups` | still restricted |
| `security_groups` and `allow_ports` for the task, `update-service` | the service has the group, port 8080 is open |
| `security_groups: []`, no `allow_ports`, `update-service` | both are removed |
| `destroy` | the group of the test still exists |

`network-probe` creates the security group `lps-smoke-network-test` and deletes
it after `destroy`. AWS may need a few minutes until nothing uses it. Without
`--destroy`, or after a failure, destroy the stack and then delete the group:

```bash
app-fargatestack -c network-smoke-run.yml destroy
./network-probe network-smoke-run.yml delete
rm network-smoke-run.yml
```

This test cannot be used with `--from` and a version before 1.1.3.

## Role Smoke Test

`role-smoke.yml` tests what a service may do while it gets a role of its own,
and when it goes back to the shared role:

```bash
./smoke-test role-smoke.yml --destroy
```

| Step | Expected |
| --- | --- |
| `apply` and start the service | it has the shared role, which can read the secret |
| `policies: [secrets]` | `plan` says that it loses the bucket and needs `update-service`, both roles can read the secret |
| `update-service` | the service has its own role, one change is left |
| `apply` | the shared role can no longer read the secret |
| only an AWS managed policy in `policies` | it is attached, and the role can no longer read the secret |
| no `policies`, `update-service` | the service has the shared role, which can read the secret again |
| `destroy` | both roles are deleted, the secret still exists |

`role-probe` creates the secret `/lps-smoke-role/password` and deletes it after
`destroy`, without a recovery period. It asks the policy simulator of IAM who
can read the secret, so the `sandbox` profile needs
`iam:SimulatePrincipalPolicy`. It waits up to ten minutes for a deployment.
Without `--destroy`, or after a failure, destroy the stack and then delete the
secret:

```bash
app-fargatestack -c role-smoke-run.yml destroy
./role-probe role-smoke-run.yml delete
rm role-smoke-run.yml
```

The bucket is deleted by `destroy`. Its name contains the account, so change
`account` and `bucket.name` to use another one.

## Testing an Upgrade

Someone who upgrades expects that the new version does not change a stack.
To test that, create it with the Docker image of an older version:

```bash
./smoke-test lps-smoke-daemon.yml --from rlauer/app-fargatestack:latest --destroy
```

1. The older version runs `plan` and `apply`.
2. `plan` of the installed version must show no changes.
3. The rest of the test continues with the installed version.

The script prints both versions and stops if they are the same. Once a new
version is published, `latest` is that version. Use the tag of an older one
then. If you build images yourself, run `docker pull` first, because your own
image may have the same name.

This needs Docker, and `app-fargatestack-docker` and `amazon-credentials` in
`PATH`. The container cannot read your profiles, so it gets the credentials of
the profiles in the configuration, only for the first step.

`lps-smoke-scheduled.yml` cannot be used with a version before 1.1.3, which
does not know `every minute`. Copy it and use `rate(1 minute)` instead.

## Test Options

Set these environment variables as needed:

| Variable | Default | Purpose |
| --- | --- | --- |
| `SMOKE_TIMEOUT` | `300` | Timeout in seconds for each polling operation |
| `POLL_INTERVAL` | `10` | Seconds between polling attempts |
| `EXPECTED_EXIT` | `0` (or `1` for `/bin/false`) | Expected one-shot container exit status |
| `PUBLIC_DNS_SERVER` | `1.1.1.1` | Public DNS resolver used by the HTTPS test |

The supplied one-shot configuration deliberately runs `/bin/false` to test
exit status propagation. Remove the `command: /bin/false` override for a
normal successful `helloworld` run.

## DNS Notes

- **HTTP:** `treasurersbriefcase.net` uses a private hosted zone in the
  `prod` account. The zone must be associated with the sandbox VPC, and
  the test must run where the private ALB is reachable.
- **HTTPS:** `treasurersbriefcase.com` uses a public hosted zone in the
  `prod` account. ACM and the internet-facing ALB are provisioned in
  `sandbox`. An overlapping private hosted zone for the same domain may
  mask the public alias within the VPC. The test queries public DNS and
  uses `curl --resolve` to reach the public ALB while preserving normal
  TLS certificate verification.
- An ALB may return HTTP 503 until the service has been deployed and its
  targets are ready. The web tests retry until HTTP 200 is returned.

## Results and Troubleshooting

Each test writes its own log (e.g. `lps-smoke-https-run.log`), replacing the
previous log for that configuration. `PASS` and exit status zero indicate
success. A failure stops the script without automatic teardown, leaving
the resources available for debugging. A failed service or scheduled task
may still be running; stop or disable it before destroying its stack.

App::FargateStack updates the `*-run.yml` copy during provisioning; keep
it for subsequent `status`, `apply` and `destroy` commands. To investigate
an interrupted HTTPS deployment, rerun `apply` using the same `*-run.yml`
file to resume certificate validation rather than requesting a new certificate.

## EFS lifecycle smoke test

This test uses a disposable stack and a newly provisioned filesystem.
It is intentionally separate from the lps-smoke-*.yml batch: it needs
two deployments with a full teardown between them.

Build and publish the updated HelloWorld image from the project root:

```bash
make -C docker helloworld
app-fargatestack --profile sandbox --region us-east-1 deploy-image helloworld:latest
```

The new EFSProbe.pl executable writes a single marker containing an
explicit test token, not the container environment. The second run
checks the marker's contents and verifies that the read-only mount
rejects a write open.

From smoke-tests, copy the configuration so the original remains a
fresh fixture:

```bash
cp efs-smoke.yml efs-smoke-run.yml
./smoke-test efs-smoke-run.yml --destroy
```

The write-mode task must exit zero and log EFS marker written. Destroy
must retain the filesystem, mount targets and EFS security group.
Record the filesystem ID from the updated configuration:

```bash
fs_id=$(perl -MYAML=LoadFile -e 'print LoadFile($ARGV[0])->{efs}->{id}' efs-smoke-run.yml)
test -n "$fs_id"
printf '%s\n' "$fs_id"
```

Edit efs-smoke-run.yml and change only these task values:

```yaml
environment:
  EFS_SMOKE_MODE: read
efs:
  readonly: true
```

These are partial task settings: keep HAS_EFS_MOUNT, EFS_SMOKE_TOKEN,
mount_point and the top-level EFS configuration unchanged. In
particular, retain must still be true.

```bash
./smoke-test efs-smoke-run.yml
test "$fs_id" = "$(perl -MYAML=LoadFile -e 'print LoadFile($ARGV[0])->{efs}->{id}' efs-smoke-run.yml)"
```

The read-mode task must exit zero and log EFS marker recovered;
read-only mount verified. The filesystem ID must be unchanged. This
demonstrates data persistence across destruction and reprovisioning,
not merely the existence of an EFS mount.

Finally, change the **top-level** efs.retain to false. This authorizes
permanent deletion of the disposable filesystem, including its marker.
Review the plan, then destroy:

```bash
app-fargatestack -c efs-smoke-run.yml --dryrun destroy
app-fargatestack -c efs-smoke-run.yml destroy
```

The report should confirm removal of the mount targets, filesystem and
dedicated security group. Verify the filesystem is absent using
App::EFS (no AWS CLI):

```bash
perl -MApp::EFS -e '
  my $efs = App::EFS->new(profile => "sandbox", region => "us-east-1");
  my $filesystems = $efs->describe_file_systems($ARGV[0], "FileSystems");
  my $found = $efs->check_result(
    message => "Could not verify EFS deletion",
    regexp => qr/FileSystemNotFound/xsm,
  );
  die "Filesystem still exists or inventory is invalid\n"
    if $found && (ref $filesystems ne "ARRAY" || @$filesystems);
  print "EFS deletion verified\n";
' "$fs_id"
```

A failed run leaves resources for inspection. The marker is created
exclusively; a second write run cannot overwrite it. If the write
succeeded before a later failure, resume with the read phase after
confirming the retained filesystem ID. Do not use this fixture with an
existing production filesystem.

## S3 and SQS lifecycle smoke test

This test uses the existing HelloWorld image; no image rebuild is needed.
Use only the disposable smoke test resources. The probe uses the same AWS
profile as App::FargateStack, verifies resource ownership and deletes only
its test marker and message. It does not purge a queue or empty a bucket.

From smoke-tests:

```bash
cp resources-smoke.yml resources-smoke-run.yml
./resource-probe resources-smoke-run.yml absent
./smoke-test resources-smoke-run.yml
./resource-probe resources-smoke-run.yml seed
./resource-probe resources-smoke-run.yml check
```

Both queues should exist, with the main queue's redrive policy pointing
to the DLQ. The main queue is empty; the DLQ contains one test message.
Allow at least a minute for approximate SQS message counts to settle.

With both retain flags true, destroy the stack and verify the data survived:

```bash
app-fargatestack -c resources-smoke-run.yml destroy
./resource-probe resources-smoke-run.yml check
./smoke-test resources-smoke-run.yml
./resource-probe resources-smoke-run.yml check
```

Now set **bucket.retain** and **queue.retain** to false in
resources-smoke-run.yml. Keep all other settings, including the DLQ
configuration. Do not add dlq.retain.

```bash
app-fargatestack -c resources-smoke-run.yml --dryrun destroy
app-fargatestack -c resources-smoke-run.yml destroy
./resource-probe resources-smoke-run.yml check
```

The teardown report must show the bucket retained because it contains
an object and both queues retained because the DLQ contains a message.
The remaining stack resources should be removed. Do not purge the
configuration.

After verifying the safeguards, remove only the test data and repeat
destroy using the same configuration:

```bash
./resource-probe resources-smoke-run.yml empty
sleep 60
app-fargatestack -c resources-smoke-run.yml destroy
sleep 60
./resource-probe resources-smoke-run.yml absent
```

Expect the three-minute SQS observation period, then deletion of the
main queue followed by the DLQ. The bucket should also be deleted.
If a probe fails, inspect the disposable resources before repeating
any write or cleanup operation. Never rerun seed after a partial seed.
