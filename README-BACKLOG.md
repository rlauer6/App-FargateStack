# App::FargateStack Backlog

Work that is planned or being considered. Items move to the `ChangeLog` when
they are done. Nothing here is a promise or a release date.

Checked against 1.1.3 on January 2, 2027.

| Release | Theme |
|---|---|
| 1.1.4 | IAM policies |
| 1.2.0 | EventBridge Scheduler and time zones |
| 1.2.1 | discovery |

# 1.1.4: IAM policies

* [ ] **Policies for the execution role:** `execution_policies` at the top
      level is a list of managed policies that already exist. They are added
      to the permissions that we create, because ECS can't start a container
      without those.
* [ ] **Policies for a task:** a task with `policies` gets a role of its own,
      with exactly what is in the list and nothing else. A task without it
      uses the shared role, as it does now.
  * An entry is the ARN of a managed policy, or `bucket`, `queue` or
    `secrets`.
  * `bucket` and `queue` are the ones of the stack. `secrets` are only the
    secrets of this task, so that it can read them while it runs. We create
    the policy for these.
  * `bucket`, `queue` and `secrets` are an error if the stack or the task has
    none.
  * The shared role no longer has the secrets of a task with its own role.
  * `policies: []` is a role without any permissions.
  * Secrets in environment variables don't need an entry. ECS gets those with
    the execution role.
* [ ] **`plan` shows what a task loses.** If you add `policies` to a task that
      exists, it no longer has the permissions of the shared role.

```yaml
execution_policies:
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
* `destroy` and the `delete-*` commands have to delete them, and detach the
  managed policies first.
* If `policies` is removed from a task, the role stays until then, because a
  service uses it until `update-service`. `plan` says so.
* "Single IAM Task Role" and the limitations in the documentation.

How we know what is ours:

* A role of a task has only our attachments. For the execution role, which may
  have others, we save the list of what we attached in the configuration file.
* AWS limits the number of managed policies for a role. Check it in `plan`.

Not planned: policy documents in the configuration file, or your own roles.

# 1.2.0: EventBridge Scheduler and time zones

Schedules and the windows for autoscaling are in UTC, so a job at 7:00 runs an
hour earlier or later for a part of the year. The EventBridge rules that we use
only have UTC, and AWS calls them a legacy feature.

* [ ] **Use EventBridge Scheduler** for all scheduled tasks, with or without a
      time zone.
  * Needs an `Amazon::API::Scheduler` class.
  * Needs a role that trusts `scheduler.amazonaws.com`.
  * One group of schedules for each stack, with the tag of its owner.
* [ ] **Tasks that still have a rule** are not moved automatically.
  * The rule keeps running.
  * `plan` shows the commands: `disable-scheduled-task`, `delete-schedule` and
    `apply`.
  * `apply` stops before it changes anything, until the rule is gone. So a job
    never runs twice.
  * We only keep the code to find, disable and delete a rule.
* [ ] **Raise `schema`**, so that an older version does not create the rule
      again.
* [ ] **`timezone`** for the stack, such as `America/New_York`. A task can have
      a different one. Without it, times are in UTC as they are now.

```yaml
timezone: America/New_York

tasks:
  report:
    schedule: weekdays at 07:00
```

* [ ] **`plan` warns about the missing hour.** A job at a time that is skipped
      when the clocks change, such as 02:30 in New York, doesn't run that day.
* [ ] **Use the time zone for autoscaling windows.** Check that
      `PutScheduledAction` accepts one.

For the release notes: nothing runs between `delete-schedule` and `apply`, and a
task that was disabled is enabled again. Before going back to an older version,
delete the schedule with the newer one.

# 1.2.1: discovery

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
      `efs:?`, as for `schedule:?`. It lists the choices and stops, or asks
      with `--interactive`.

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
* A small security group for each task that has `allow_ports`, so that a port is
  only open for that task. Now all tasks share one. A company would prefer it,
  but the group can only be deleted when no task uses it.
* Build a configuration file with a form on the website
* A service that builds images and deploys stacks when you push your code
* An example GitHub workflow with temporary credentials (OIDC)
