# App::FargateStack Backlog

Work that is planned or being considered. Items move to the `ChangeLog` when
they are done. Nothing here is a promise or a release date.

Checked against 1.1.2 on January 1, 2027.

| Release | Theme |
|---|---|
| 1.1.3 | fixes, schedules in plain words, work with an existing network |
| 1.1.4 | IAM policies |
| 1.1.5 | time zones |
| 1.1.6 | discovery |

# 1.1.3

In this order. The first two are small, and could be released without the
rest.

## 1. Fixes

* [ ] **`--region` is ignored without a warning** when the configuration file
      already has a region. Use it, or stop with an error.
* [ ] **Use the region of the AWS profile.** Without `--region` or
      `AWS_DEFAULT_REGION`, the region is always `us-east-1`, even if the
      profile has a different one.
* [ ] **`make -C docker public-cli` only pushes `latest`.** `HUB_TAGS` is set
      twice for the CLI image in `docker/Makefile`, and the second one wins.
      Remove it, so that the version is pushed too.
* [ ] **Require `Amazon::Credentials` 2.1.0.** Some options were ignored in
      2.0.x, and the documentation uses `--prefix`, which is new in 2.1.0.

## 2. Schedules in plain words

Scheduled jobs are one of the best reasons to use App::FargateStack, but nobody
remembers how to write `cron(0 2 * * ? *)`.

* [ ] **Accept a small, fixed list of phrases** for `schedule`:

| You write | It becomes |
|---|---|
| `every 15 minutes` | `rate(15 minutes)` |
| `daily at 02:00` | `cron(0 2 * * ? *)` |
| `weekdays at 07:00` | `cron(0 7 ? * MON-FRI *)` |
| `mon,wed at 18:30` | `cron(30 18 ? * MON,WED *)` |
| `monthly on 1 at 06:00` | `cron(0 6 1 * ? *)` |
| `monthly on last at 23:00` | `cron(0 23 L * ? *)` |

* [ ] **Be forgiving.** Accept what can only mean one thing, such as `7am`,
      `Monday`, `every day at 2:00` or `every hour`. Stop if it is ambiguous,
      such as `at 7`.
* [ ] **Keep the phrase in the configuration file.** Now a schedule that we
      correct replaces what you wrote.
* [ ] **Accept a crontab line**, such as `0 7 * * 1-5`. The days have to be
      converted: crontab counts from 0 for Sunday, and AWS from 1.
* [ ] **Show when it will run.** `plan` shows the expression and the next runs,
      in UTC and in local time.
* [ ] **`schedule` command** that does the same for its argument, without a
      stack or an AWS account. Without an argument it lists the phrases.
* [ ] **`schedule:?` in `create-stack`** lists the phrases and stops. This is
      the first use of `key:?`, which means "show me my choices".
* [ ] **One help text** for the error, the `schedule` command, `schedule:?` and
      `help schedule`. It fits on a screen and says that times are in UTC. A
      test runs each of its examples.

AWS's own `cron(...)` and `rate(...)` are still accepted.

## 3. Security groups for a task

* [ ] **`security_groups`** is a list of groups that already exist, by name or
      id, such as `postgres-access`.
  * They are added to the one that we create.
  * We never change or delete them, or the groups of other resources.
  * A name is looked up in the VPC of the stack. Stop if it isn't there.
  * Use them for services, `run-task` and scheduled tasks. Each of these
    passes only our own group today.
* [ ] **`allow_ports`** is a list of TCP ports to open in our group, by name or
      number. The source is all of the IPv4 ranges of the VPC.
  * If a port is removed from the list, its rule is removed. `plan` shows it.
  * Tag the rules, so that we know which ones are ours.

```yaml
tasks:
  backend:
    allow_ports:
      - http
      - 8080
    security_groups:
      - sg-0123456789abcdef0
```

Not planned: IPv6, or rules for outbound traffic.

## 4. Who can use the load balancer

The ports of a load balancer that we create are always open to `0.0.0.0/0`, even
if it is internal. Two real cases that need something else: an application that
is only reachable through Zscaler, and a public one with a list of allowed
addresses.

* [ ] **`security_groups` for the ALB** is a list of groups that already exist,
      as in a task. They decide who can use it.
  * We still create our own group, because the group of the tasks allows
    traffic from it, but without the rules for `0.0.0.0/0`.
  * For a stack that exists, attach the groups first, and then remove our
    rules. `plan` shows both.
  * `plan` warns if none of the groups opens the port of the listener, or port
    80 if it is redirected.
  * Stop if we didn't create the load balancer. Others may use it.
* [ ] **Documentation:** how to create a group for a list of addresses.

```yaml
alb:
  security_groups:
    - sg-0123456789abcdef0
```

Not planned: a list of addresses in the configuration file. The owner of the
group can change it without a deployment.

## 5. DNS that is managed somewhere else

* [ ] **`route53: false`** for an HTTPS service.
  * `certificate.arn`, which exists, is then required. No certificate is
    requested or validated.
  * No DNS records are created or changed.
  * Show the name of the load balancer, so that someone can create the record.
  * `YAML` reads `false` as text, and the code expects `route53` to be a hash,
    so check for it first.

## 6. Documentation

* [ ] **Documentation for `App::FargateStack` on MetaCPAN.** Create
      `lib/App/FargateStack.pod` from `Pod.pm` and add it to `buildspec.yml`,
      with `lib/App` as the destination.
* [ ] **Installation:** add `curl` and `ca-certificates` to the packages in
      `Pod.pm.in`. `cpanm` cannot download anything in a clean container
      without them. Say that both mirrors are needed and why, with the same
      words as Amazon::Lambda::Runtime::Builder.
* [ ] **Help topics** in `Constants.pm.in`: `limitations` is empty, `tbd` has
      no list, and `cli option defaults` describes option saving, which was
      removed in 1.1.2.
* [ ] **Example GitHub workflow** that deploys a stack with the Docker image
      and temporary credentials (OIDC).
* [ ] **Make `secrets` easier to find.** It already gives both roles the
      permissions for a secret, but someone who looked for it didn't find it.
      Mention it in the overview.

## 7. Cleanup

* [ ] Remove the unused `cmd_` in `FargateStack.pm.in`.
* [ ] Check for sensible autoscaling values in `create-stack` (marked `TBD` in
      `CreateStack.pm.in`).

# 1.1.4: IAM policies

* [ ] **Policies for the execution role:** `policies` at the top level is a
      list of managed policies that already exist. They are added to the
      permissions that we create, because ECS can't start a container without
      those.
* [ ] **Policies for a task:** a task with `policies` gets a role of its own,
      with exactly what is in the list and nothing else. A task without it
      uses the shared role, as it does now.
  * An entry is the ARN of a managed policy, or `bucket`, `queue` or
    `secrets`.
  * `bucket` and `queue` are the ones of the stack. `secrets` are only the
    secrets of this task, so that it can read them while it runs. We create
    the policy for these.
  * `policies: []` is a role without any permissions.
  * Secrets in environment variables don't need an entry. ECS gets those with
    the execution role.
* [ ] **`plan` shows what a task loses.** If you add `policies` to a task that
      exists, it no longer has the permissions of the shared role.

```yaml
policies:
  - arn:aws:iam::123456789012:policy/ContainerSecrets

tasks:
  backend:
    policies:
      - queue
      - secrets
      - arn:aws:iam::123456789012:policy/CustomerDataAccess
```

For both:

* We attach and detach managed policies, but never change or delete them.
* Running it again changes nothing.

What else has to change:

* `iam:PassRole` for scheduled tasks has to include the new roles.
* Deleting a stack has to delete them. So does removing `policies` from a
  task, or the task itself.
* "Single IAM Task Role" and the limitations in the documentation.

How we know what is ours:

* A role of a task has only our attachments. For the execution role, which may
  have others, we save the list of what we attached in the configuration file.
* AWS limits the number of managed policies for a role. Check it in `plan`.

Not planned: policy documents in the configuration file, or your own roles.

# 1.1.5: time zones

Schedules and the windows for autoscaling are in UTC, so a job at 7:00 runs an
hour earlier or later for a part of the year.

* [ ] **`timezone`** for the stack, such as `America/New_York`. A task can have
      a different one. Without it, everything stays as it is now.

```yaml
timezone: America/New_York

tasks:
  report:
    schedule: weekdays at 07:00
```

* [ ] **Use EventBridge Scheduler** for a task that has a time zone. The rules
      that we use now only have UTC, and AWS calls them a legacy feature.
  * Needs an `Amazon::API::Scheduler` class.
  * The events role has to trust `scheduler.amazonaws.com` too.
  * `update-target`, enabling, disabling, deleting and `destroy` have to
    support both.
* [ ] **Change from a rule to a schedule** without running the job twice. A
      schedule that is disabled stays disabled.
* [ ] **`plan` warns about the missing hour.** A job at a time that is skipped
      when the clocks change, such as 02:30 in New York, doesn't run that day.
* [ ] **Use the time zone for autoscaling windows.** Check that
      `PutScheduledAction` accepts one.

# 1.1.6: discovery

The design is still open.

* [ ] **List deployed stacks.** There is no way to find your own stacks.
      Clusters are tagged with their stack since 1.1.2. Older stacks could be
      found by their log groups.
* [ ] **`discover`** shows what a type of deployment needs and what is already
      in the account. Each resource is labeled `found`, `auto` (it will be
      created) or `?` (you need to choose).
  * It mentions other resources that could be used, such as EFS filesystems,
    queues and buckets, without listing them all.
  * It ends with a `create-stack` command that has the decisions filled in,
    and `?` for those that are left.
* [ ] **`create-stack --interactive`** asks for the undecided values.
      Answering `?` lists the choices.
* [ ] **`key:?` for the other keys** in `create-stack`, such as `vpc:?` or
      `efs:?`. It lists the choices and stops, or asks with `--interactive`.

# Later

These are in the ROADMAP of the documentation too:

* [ ] Multiple HTTP/HTTPS services in a stack
* [ ] Path-based routing on ALB listeners
* [ ] Multiple containers in a task definition
* [ ] Service discovery for related services in separate tasks

# Ideas

Not decided, for discussion:

* `explain` command, or comments in the YAML file, to describe what was
  created and why
* Keep the YAML file that you wrote unchanged, and save the state separately
* Create individual resources without a stack
* Build a configuration file with a form on the website
* A service that builds images and deploys stacks when you push your code
