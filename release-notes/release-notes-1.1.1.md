# App::FargateStack 1.1.1 Release Notes

**Author:** Rob Lauer <rclauer@gmail.com>

---

## Overview

Version 1.1.1 no longer uses the AWS CLI. All AWS access is through
native Perl clients. This release also adds stack-managed EFS
filesystems, resource ownership tags, a safer teardown and a Docker
launcher that does not require Perl on the host.

**Read [Upgrading](#upgrading) first.** Some defaults and commands have
changed.

---

## What's New

- **Native AWS clients.** `Amazon::API` and `Amazon::S3::Lite` replace
  the AWS CLI.
- **Stack-managed EFS.** A root `efs` section provisions an encrypted
  filesystem, its security group and mount targets.
- **`deploy-image`** publishes a local Docker image to ECR and prints
  its digest.
- **`check-permissions`** runs the permissions and network checker from
  the main CLI.
- **`check-vpcs`** shows what each VPC in the region can run, based on its
  routes and endpoints.
- **`destroy`** removes the entire stack. The `delete-*` commands remove
  one workload and leave shared resources in place.
- **Teardown summary** lists what was removed, retained and why.
- **CLI Docker image** and launcher, `app-FargateStack-docker`.
- **Smoke tests** for live AWS testing in `smoke-tests/`.

---

## Changes

### Teardown and retention

- New resources are tagged with the owning stack. Ownership is verified
  before certificates, buckets, queues, managed filesystems and load
  balancers are deleted.
- Certificates, S3 buckets, SQS queues and managed EFS filesystems are
  retained by default. Set `retain: false` to allow deletion.
- Buckets and queues must also be empty before they are deleted.

### Provisioning

- The VPC for a new stack is selected by what it can run, not by whether it
  has an internet gateway. VPCs with endpoints instead of a NAT gateway are
  found, and an unsuitable default VPC is no longer a second candidate.
- `plan` warns if no AWS profile was selected.
- WAF rules are derived from the YAML file. Changes made outside
  App::FargateStack are detected and require `--force` to overwrite.
- Existing SQS queue attributes are compared with the configuration.
  Updating them requires `--force`.
- HTTPS certificate validation can be resumed after an interruption.
- ECS launches are retried while a new IAM role propagates.
- The configured AWS account is checked against the caller's account.

### Commands

- `run-task` returns the container's exit code when it waits for the task.
- `create-stack` works offline. It does not contact AWS or overwrite an
  existing file unless `--force` is used.
- `--dry-run` is an alias of `--dryrun` and is rejected by commands that
  do not support it.
- `check-permissions` shows the AWS error for each failed check and
  why a workload is NO or MAYBE.

---

## Fixes

- `create-stack` keeps image tags, all `env:` values and values that
  contain colons.
- A task's `command` can have arguments, written as a string or a list.
  Previously the whole string was used as the name of the program.
- `plan` and `apply` no longer treat a task definition as changed because
  its local `taskdef-*.json` file is missing.
- A custom task `family` is honored when running and stopping tasks,
  creating services and authorizing scheduled tasks.
- `waf.enabled: false` disables WAF provisioning.
- Configuration files on another filesystem are saved correctly, and
  failures to save are reported.
- AWS errors are reported when an IAM role cannot be created.
- Requires Amazon::API 2.8.3. ACM requests fail with 2.8.2.

---

## Upgrading

- **Perl 5.16** or later is required.
- **`bucket.policy` is no longer supported.** Bucket access is granted
  through the task IAM role. Remove `policy` from the `bucket` section.
- **`update-policy` is deprecated.** Use `plan --no-cache` and
  `apply --no-cache`.
- **Boolean settings** `waf.enabled`, `health_check.enabled`, `retain`
  and the EFS `readonly` setting must be true or false (or 1 or 0).
  Other values are rejected.
- **The Docker launcher does not mount `~/.aws` or use `AWS_PROFILE`.**
  Export temporary credentials before running it. Set `AFS_DOCKER=1` to
  use `deploy-image` from the container.
- **Run `plan` before `apply`** on existing stacks and review the
  proposed changes, particularly to IAM policies.
- **A `command` with spaces is now split into arguments.** If your image's
  entrypoint is `sh -c`, write the command as a list with one item.
- **Services and scheduled tasks require a private subnet.** `run-task`
  also uses a private subnet unless you select a public one with
  `--subnet-id`.
- Only `container_port` is saved. `plan` removes `port` and
  `host_port` from existing configurations.
- The first WAF update of a stack created by an earlier version may
  require `--force`. Review the differences shown by `plan` first.

---

## Bug Reports

Please report issues at: [https://github.com/rlauer6/App-FargateStack/issues](https://github.com/rlauer6/App-FargateStack/issues)
