# App::FargateStack 1.1.4 Release Notes

**Released:** January 2, 2027  
**Author:** Rob Lauer

---

## Overview

Version 1.1.4 gives you more control over what your tasks may do in AWS. A
task can have a role of its own with only the permissions that it needs, and
you can add managed policies that already exist. `plan` and `apply` now end
with the number of changes instead of reporting that the config file
was updated.

**If your stack has more than one scheduled task, please upgrade.** Until now
only one of them could run, see [Fixes](#fixes).

Stacks created with 1.1.3 continue to work, and nothing new is turned on by
itself.

---

## What's New

- **A role for one task.** All tasks share one role by default. A task with
  `policies` has its own, with exactly what is in the list:

  ```yaml
  tasks:
    backend:
      type: daemon
      image: backend:latest
      policies:
        - queue
        - secrets
        - arn:aws:iam::123456789012:policy/CustomerDataAccess
  ```

  `bucket`, `queue` and `secrets` are those of the stack and the task. An ARN
  is a managed policy that already exists. `policies: []` is a task without
  any permissions. See `app-fargatestack help 'a role for one task'`.
- **Managed policies for the execution role.** `execution_policies` is a list
  of policies that already exist. They are added to the permissions that
  App::FargateStack creates, for example to use a KMS key of your own.
- **The version of the configuration file.** `schema` and `updated_by` are
  saved in the file. From this version on, App::FargateStack stops if a newer
  version has saved something that it does not know.

---

## Changes

- **The last line of `plan` and `apply`** is the number of changes, for
  example `plan: 2 changes will be made` or `plan: no changes`.
- **`plan` shows every change.** The tag of the owner of a cluster, a
  certificate that is not validated yet and the access to a managed EFS were
  not shown before.
- The configuration file is saved only if its content has changed.

---

## Fixes

- **Only one scheduled task of a stack could run.** The role that starts them
  had the permission for one task, and EventBridge could not start the others.
- `plan` and `apply` could replace a policy that had not changed, because its
  actions or resources were in another order. This happened at random for
  stacks with a queue.

---

## Upgrading

- **Run `plan` first.** For most stacks it ends with `plan: no changes`. It
  shows a new policy for the events role if there is more than one scheduled
  task. `apply` corrects it. Jobs that could not run until now will then run on
  their schedule, so check that you still want them.
- **To give a service that runs its own role,** add `policies` and then:

  ```
  app-fargatestack apply
  app-fargatestack update-service backend
  app-fargatestack apply
  ```

  `plan` shows what the task will no longer have. The service keeps the shared
  role and its secrets until `update-service`. The second `apply` removes the
  secrets from the shared role.
- **A changed list takes effect at once,** also for containers that are
  running.
- **Before you go back to 1.1.3,** remove `policies` and `execution_policies`
  with this version, and use `apply` and `update-service`. Version 1.1.3 does
  not know them. It also does not delete the role that a task had of its own,
  so delete that one yourself.

---

## Bug Reports

Please report issues at: [https://github.com/rlauer6/App-FargateStack/issues](https://github.com/rlauer6/App-FargateStack/issues)
