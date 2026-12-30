# App::FargateStack 1.1.2 Release Notes

**Released:** December 30, 2026  
**Author:** Rob Lauer

---

## Overview

Version 1.1.2 is the first release on CPAN since 1.0.50. Versions 1.1.0
and 1.1.1 were tagged on GitHub but not published, so these notes describe
everything that has changed since 1.0.50. For the changes to the build
system, see the [1.1.0 release notes](release-notes-1.1.0.md).

App::FargateStack no longer uses the AWS CLI. All AWS access is through
native Perl clients. This release also adds stack-managed EFS filesystems,
resource ownership tags, a safer teardown and a Docker image, so that you
can use it without installing Perl.

**Read [Upgrading](#upgrading) first.** Some defaults and commands have
changed.

---

## What's New

- **Native AWS clients.** `Amazon::API` and `Amazon::S3::Lite` replace
  the AWS CLI.
- **Docker image and launcher.** Run `app-fargatestack` with only Docker
  and Bash. Rootless Docker is supported.
- **Credentials from the environment or a role.** An AWS profile is no
  longer required.
- **`AWS_ROUTE53_*` environment variables** set separate credentials for
  DNS, for companies that manage Route 53 in another account. They are an
  alternative to `--dns-profile`. `plan` and `apply` show which credentials
  are used.
- **Stack-managed EFS.** A root `efs` section provisions an encrypted
  filesystem, its security group and mount targets.
- **`create-stack`** accepts `efs:`, `queue:` and `bucket:`.
- **`deploy-image`** publishes a local Docker image to ECR and prints
  its digest.
- **`check-permissions`** runs the permissions and network checker from
  the main CLI. It shows the AWS error for each failed check and why a
  workload is NO or MAYBE.
- **`check-vpcs`** shows what each VPC in the region can run, based on its
  routes and endpoints.
- **Teardown summary** lists what was removed, retained and why.
- **Tutorials** for each type of workload are on the
  [website](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/).

---

## Changes

### Credentials

- The first of these that is set is used: `--profile`, `profile` in the
  configuration file, `AWS_PROFILE`, exported access keys, the `default`
  profile, the role of the container or EC2 instance. There is a warning
  if the `default` profile is used.
- Only the name of the configuration file is remembered between commands.

### Teardown and retention

- `destroy` removes the entire stack. The `delete-*` commands remove one
  workload and leave shared resources in place.
- New resources, including the cluster, are tagged with the owning stack.
  Ownership is verified before certificates, buckets, queues, managed
  filesystems and load balancers are deleted.
- Certificates, S3 buckets, SQS queues and managed EFS filesystems are
  retained by default. Set `retain: false` to allow deletion.
- Buckets and queues must also be empty before they are deleted.

### Provisioning

- The VPC for a new stack is selected by what it can run, not by whether it
  has an internet gateway. VPCs with endpoints instead of a NAT gateway are
  found.
- A domain that already points to another resource is not taken over.
- Load balancer and target group names are validated before any resources
  are created.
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
- If the configuration file is missing, the message explains where its
  name came from.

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
- Confirmation prompts are shown when the output is piped.

---

## Upgrading

### Installation

- **Perl 5.16** or later is required.
- **Install from two mirrors.** The `Amazon::API::*` classes for each AWS
  service are not on CPAN:

  ```
  cpanm --mirror-only \
    --mirror https://cpan.openbedrock.net/orepan2 \
    --mirror https://cpan.metacpan.org \
    App::FargateStack
  ```

  This needs a C compiler, `make`, `curl` or `wget`, and the development
  libraries for OpenSSL, expat and libzip.
- **`app-FargateStack` was removed.** Use `app-fargatestack`.
- **The Docker launchers were renamed** to `app-fargatestack-docker` and
  `app-fargatestack-checker-docker`. Delete any old copies.
- **The Docker launcher does not mount `~/.aws` or use `AWS_PROFILE`.**
  Export credentials before running it. Set `AFS_DOCKER=1` to use
  `deploy-image` from the container.

### Existing stacks

- **Run `plan` before `apply`** and review the proposed changes,
  particularly to IAM policies.
- **The profile and region are no longer remembered.** If they are not in
  your configuration file, run `plan --profile NAME --region REGION` once to
  save them there.
- **A `command` with spaces is now split into arguments.** If your image's
  entrypoint is `sh -c`, write the command as a list with one item.
- **Services and scheduled tasks require a private subnet.** `run-task`
  also uses a private subnet unless you select a public one with
  `--subnet-id`.
- **`bucket.policy` is no longer supported.** Bucket access is granted
  through the task IAM role. Remove `policy` from the `bucket` section.
- **`update-policy` is deprecated.** Use `plan --no-cache` and
  `apply --no-cache`.
- **Boolean settings** `waf.enabled`, `health_check.enabled`, `retain`
  and the EFS `readonly` setting must be true or false (or 1 or 0).
  Other values are rejected.
- Only `container_port` is saved. `plan` removes `port` and
  `host_port` from existing configurations.
- The first WAF update of a stack created by an earlier version may
  require `--force`. Review the differences shown by `plan` first.

---

## Bug Reports

Please report issues at: [https://github.com/rlauer6/App-FargateStack/issues](https://github.com/rlauer6/App-FargateStack/issues)
