# App::FargateStack 1.1.3 Release Notes

**Released:** January 2, 2027  
**Author:** Rob Lauer

---

## Overview

Version 1.1.3 makes it easier to work in a network that someone else
manages. You can decide who can use a load balancer, give tasks security
groups that already exist, and use a domain that is not in Route 53.
Schedules can be written in plain words.

Stacks created with 1.1.2 continue to work, and nothing new is turned on by
itself. **Read [Upgrading](#upgrading) if your configuration file has a
setting that is `false`**, because four of them had no effect until now.

---

## What's New

- **Schedules in plain words.** `weekdays at 07:00`, `every 15 minutes` or
  `monthly on last at 06:00`, and lines from a crontab. Expressions of AWS
  work as before. All times are in UTC.
- **`schedule`** shows the expression for a schedule and its next runs,
  without a stack or AWS:

  ```
  app-fargatestack schedule 'weekdays at 07:00'
  ```

- **Who can use the load balancer.** `alb.security_groups` is a list of
  security groups that already exist. Only they decide who can use a load
  balancer that the stack created. Without it, nothing changes.
- **Security groups for a task.** `security_groups` in a task adds groups
  that already exist, for example to reach a database.
- **Open ports for the VPC.** `allow_ports` in a task opens ports to
  everything in the VPC.
- **DNS that is managed somewhere else.** With `route53: false`, nothing in
  Route 53 is used. `plan` and `apply` show the record that your DNS needs.

---

## Changes

### Region

- `AWS_REGION` and the region of the AWS profile are used for all commands,
  if the configuration file has no region.
- There is a warning if no region was selected and `us-east-1` is used.

### Commands

- `help` finds the same page each time, and lists the pages if there is
  more than one. There are new topics, such as `secrets`, `load balancer`,
  `external dns` and `autoscaling`.
- `help` returns 0 if it shows a page.
- `plan` shows the expression and the next run of a scheduled task.
- `update-service` changes the security groups of a service, if its task has
  `security_groups`.
- `create-stack` checks the schedule and the values for autoscaling.

### Docker

- The image is also published with its version as the tag.
- `TZ` is passed to the container, to show times in your time zone.

---

## Fixes

- **`false` now turns a setting off** for `alb.redirect_80`, `alb.create`,
  `bucket.readonly` and `efs.authorize_ingress`. It was read as true.
- `help` showed a random page if several matched, and nothing at all for
  some topics, such as `version`.
- A schedule in the configuration file is no longer changed by `plan` and
  `apply`.

---

## Upgrading

- **Amazon::Credentials 2.1.0** or later is required.
- **Run `plan` first.** It should not show any changes, except for the
  settings below.
- **Settings that are `false`:**
  - `alb.redirect_80`: a redirect that already exists is not removed. Delete
    the listener for port 80, and the rule for port 80 in the security group
    of the load balancer. Until then, `destroy` keeps the load balancer.
  - `bucket.readonly`: the task can now write to the bucket. `plan` shows the
    new policy.
  - `efs.authorize_ingress`: rules that were added before are not removed,
    not even by `destroy`.
- **These four settings must be true or false** (or 1 or 0). Other values are
  rejected.
- **`--region` must match the configuration file.** The command stops if it
  has another region. To use another region, create a new stack.
- **A stack without a region** in its configuration file may now use the
  region of your environment or profile. Check the region that `plan` shows.

---

## Bug Reports

Please report issues at: [https://github.com/rlauer6/App-FargateStack/issues](https://github.com/rlauer6/App-FargateStack/issues)
