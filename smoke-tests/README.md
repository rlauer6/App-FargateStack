# Smoke Tests

Live integration tests for `App::FargateStack` (1.1.1 or later). The tests
provision real AWS resources, exercise the deployment, repeat `apply` to
check that existing resources can be reused, and optionally destroy the
stack.

## Prerequisites

- `app-fargatestack` installed and available in `PATH`.
- Bash, Perl with `YAML`, `curl`, and `dig`.
- AWS credentials for the `sandbox` profile (ECS, ECR, IAM, EC2, ACM,
  EventBridge, CloudWatch, etc.) and the `prod` profile for Route53.
- A VPC with suitable subnets and network access to ECR and CloudWatch.
- The `helloworld:latest` and `http-test:latest` images in sandbox ECR.
  See the App::FargateStack examples and Docker image build instructions.

The supplied configurations use `us-east-1`. Review the account, VPC,
subnets, image references, DNS zone IDs and profiles before running them
in another environment. Use disposable stacks; these tests create and
modify resources and may incur AWS charges.

## Test Configurations

| Configuration | Test |
| --- | --- |
| `lps-smoke-test.yml` | One-shot task; verify container exit status |
| `lps-smoke-scheduled.yml` | Scheduled task; disable, enable, observe a completed task, retrieve logs and disable |
| `lps-smoke-daemon.yml` | Daemon; start, stop, scale to two tasks and verify redeployment |
| `lps-smoke-http.yml` | Private HTTP service; verify HTTP 200 |
| `lps-smoke-https.yml` | Public HTTPS service; verify TLS, HTTP 200 and HTTP-to-HTTPS redirection |

Each configuration contains one task. `smoke-test` reads the task type,
schedule and domain from the YAML file to select the appropriate workflow.
The scheduled configuration runs once per minute.

## Running the Tests

Run a single test from this directory:

```bash
./smoke-test lps-smoke-https.yml
```

Services are stopped and scheduled tasks disabled at the end of a
successful test. The stack is retained for inspection. To include teardown:

```bash
./smoke-test lps-smoke-https.yml --destroy
```

Answer the normal `app-fargatestack destroy` confirmation prompts when
requested.

Run all tests, including teardown, stopping on the first failure:

```bash
for config in lps-smoke-*.yml; do
    ./smoke-test "$config" --destroy || break
done
```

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

Each test writes its own log (e.g. `lps-smoke-https.log`), replacing the
previous log for that configuration. `PASS` and exit status zero indicate
success. A failure stops the script without automatic teardown, leaving
the resources available for debugging. A failed service or scheduled task
may still be running; stop or disable it before destroying its stack.

App::FargateStack updates the YAML configuration during provisioning; keep
it for subsequent `status`, `apply` and `destroy` commands. To investigate
an interrupted HTTPS deployment, rerun `apply` using the same configuration
to resume certificate validation rather than requesting a new certificate.
