# README-HACKING

# Table of Contents

* [Before You Dive In...](#before-you-dive-in)
* [Building in a Container](#building-in-a-container)
  * [1. Get the source](#1-get-the-source)
  * [2. Start the container](#2-start-the-container)
  * [3. Update the build system](#3-update-the-build-system)
  * [4. Build and test](#4-build-and-test)
  * [5. Run your version](#5-run-your-version)
  * [AWS Credentials](#aws-credentials)
* [Building on Your Own System](#building-on-your-own-system)
* [Contributing](#contributing)
* [Project Structure](#project-structure)
  * [`bin`](#bin)
  * [`docker`](#docker)
  * [`lib/App`](#libapp)
  * [`lib/App/FargateStack`](#libappfargatestack)
  * [`lib/App/FargateStack/Builder`](#libappfargatestackbuilder)
  * [`t`](#t)
  * [`smoke-tests`](#smoke-tests)
* [Rolling the Next Version (primary maintainer only)](#rolling-the-next-version-primary-maintainer-only)

This README will explain what you need to build `App::FargateStack`
from source...and possibly contribute to the project?

# Before You Dive In...

First, thanks for taking a peek at `App::FargateStack`. It was a lot
of fun learning so much about Fargate to build this project.  I love
me some Fargate! If you need a reminder why, check out the tutorials
on the official [`App::FargateStack` website](https://app-fargatestack.tbcdevelopmentgroup.com).

There are two ways to build the project:

* [In a container](#building-in-a-container) - recommended. You need
  `git` and Docker. Everything else is in the image.
* [On your own system](#building-on-your-own-system) - you need Perl, a
  compiler and a few libraries.

[Back to Table of Contents](#table-of-contents)

# Building in a Container

## 1. Get the source

If you plan to contribute, fork the project on GitHub and clone your
fork instead.

```sh
git clone https://github.com/rlauer6/App-FargateStack.git
cd App-FargateStack
```

Use a fresh clone. If you have already built the project on your own
system, remove `local/` first. It contains compiled modules that may
not work in the container.

## 2. Start the container

The `rlauer/app-fargatestack-dev` image has Perl, the build tools and
the Docker client. Your clone is mounted at `/work`, so you can edit
files with your usual editor and commit them from outside of the
container.

The command depends on how Docker runs on your system. To find out:

```sh
docker info --format '{{.SecurityOptions}}'
```

If the output includes `name=rootless`:

```sh
docker run --rm -it -v "$PWD:/work" rlauer/app-fargatestack-dev
```

You are `root` in the container, but that is your own account outside of
it. The files you create belong to you.

Otherwise:

```sh
docker run --rm -it --user "$(id -u):$(id -g)" \
  -e HOME=/tmp -v "$PWD:/work" rlauer/app-fargatestack-dev
```

The prompt will say `I have no name!`. That is harmless: the container
does not know the name of your user ID.

> If you see `Permission denied` in `/work`, you used the wrong one of
> these two commands.

## 3. Update the build system

The project is built with
[CPAN::Maker::Bootstrapper](https://metacpan.org/pod/CPAN::Maker::Bootstrapper)
(CMB). The build stops if the installed CMB is not the version that the
project's build files came from, so start with the latest one.

With rootless Docker, run this in the container:

```sh
make upgrade
```

Otherwise you do not have permission to upgrade CMB in the container.
Before you start it, get the latest image:

```sh
docker pull rlauer/app-fargatestack-dev
```

The container is removed when you leave it, and so is an upgraded CMB.

## 4. Build and test

```sh
make
make test
```

This takes 2-3 minutes the first time, because it installs the modules
that the project requires in `local/`. After that it only does what is
needed. You do not need AWS credentials to build the project or run the
unit tests.

## 5. Run your version

```sh
export PATH="$PWD/bin:$PATH"
export PERL5LIB="$PWD/lib:$PWD/local/lib/perl5"

app-fargatestack version
app-fargatestack help
```

Edit the `.in` files, such as `lib/App/FargateStack.pm.in`. The files
without `.in` are generated and are read-only. Run `make` after each
change.

[Back to Table of Contents](#table-of-contents)

## AWS Credentials

You need credentials for any command that uses AWS, such as `plan` or
`check-vpcs`. The container does not have access to the ones on your
system, so you have to provide them when you start it. Use an account
where it is safe to create and delete resources.

Get temporary credentials on your own system, with the tool you normally
use, and export them in your shell:

```sh
export AWS_ACCESS_KEY_ID=...
export AWS_SECRET_ACCESS_KEY=...
export AWS_SESSION_TOKEN=...
export AWS_DEFAULT_REGION=us-east-1
```

Then add these options to the `docker run` command. They pass the
variables to the container without showing the values:

```
-e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN -e AWS_DEFAULT_REGION
```

App::FargateStack uses them if you do not select a profile:

```sh
app-fargatestack check-vpcs
```

If your configuration file has a `profile`, add `--no-profile` to use the
environment instead.

Do not mount `~/.aws`. Everything that runs in the container could read
all of your profiles. If you need more than one profile, for example
because your DNS is in another account, or to run the smoke tests, use a
[build on your own system](#building-on-your-own-system) instead.

[Back to Table of Contents](#table-of-contents)

# Building on Your Own System

You need `perl` 5.16 or later and GNU Make 4.3 or later, as well as
`git`, `curl` and `unzip`. You only need `docker` to work with images.

Some modules are compiled when they are installed. On a Debian based
distribution, install these first (names may differ on others):

```sh
sudo apt-get install build-essential automake cpanminus git curl unzip \
  libperl-dev libssl-dev libexpat1-dev libxml2-dev libzip-dev zlib1g-dev
```

Then install CMB and the development tools:

```sh
cpanm CPAN::Maker::Bootstrapper App::cpm Markdown::Render Pod::Markdown Perl::Tidy Perl::Critic
```

* [CPAN::Maker::Bootstrapper](https://metacpan.org/pod/CPAN::Maker::Bootstrapper) - project build
* [App::cpm](https://metacpan.org/pod/App::cpm) - local dependency installation
* [Markdown::Render](https://metacpan.org/pod/Markdown::Render) and
  [Pod::Markdown](https://metacpan.org/pod/Pod::Markdown) - documentation
* [Perl::Tidy](https://metacpan.org/pod/Perl::Tidy) and
  [Perl::Critic](https://metacpan.org/pod/Perl::Critic) - formatting and linting

[Get the source](#1-get-the-source), then build and test it:

```sh
make upgrade
make
make test
```

The modules that `App::FargateStack` requires are listed in `requires`.
The build installs them in `local/`, not in your Perl installation. The
AWS CLI is not required.

[Back to Table of Contents](#table-of-contents)

# Contributing

1. Create a branch in your fork.
1. Make your change in the `.in` files. Commands and options are
   documented in `lib/App/FargateStack/Pod.pm.in`.
1. Add a test in `t/` that fails without your change.
1. Format the Perl files you changed with `make tidy-changed`. It uses
   the project's `.perltidyrc`.
1. Run `make` and `make test`.
1. Check `git status`. Leave `Makefile` and the files in `.includes/` out
   of your commit. They belong to CMB, and `make upgrade` may have
   updated them.
1. Open a pull request that describes the problem and how you tested the
   change. Say whether you ran it on AWS.

For a larger change, [open an
issue](https://github.com/rlauer6/App-FargateStack/issues) first so we
can talk about it.

[Back to Table of Contents](#table-of-contents)

# Project Structure

The project is basically laid out to facilitate building a CPAN
distribution.  The sections below explain the purpose of the modules
in each of the subdirectories.

```
.
|-- bin
|-- docker
|-- examples
|-- lib
|   `-- App
|       `-- FargateStack
|           `-- Builder
|-- smoke-tests
`-- t
```

## `bin`

```
app-fargatestack
app-FargateStack-checker-docker
app-FargateStack-docker
```

The files in the `bin` directory are the scripts that invoke the Perl
modules (as
[modulinos](https://perlmaven.com/modulino-both-script-and-module)).

For the most part you should never have to muck with these.

## `docker`

The `docker` directory contains the Makefile and separate build
contexts for the two smoke-test images, the development environment
and the distributable CLI image. See
[docker/README.md](docker/README.md).

## `lib/App`

The `lib/App` directory contains Perl modules that interface
with the AWS API and the module that is essentially the
`app-fargatestack` script.

* These modules use native Amazon::API service classes via App::AWS::Native.
  ```
  lib/App/ACM.pm.in
  lib/App/ApplicationAutoscaling.pm.in
  lib/App/CloudTrail.pm.in
  lib/App/EC2.pm.in
  lib/App/EC2/VPC.pm.in
  lib/App/ECR.pm.in
  lib/App/ECS.pm.in
  lib/App/EFS.pm.in
  lib/App/ElbV2.pm.in
  lib/App/Events.pm.in
  lib/App/IAM.pm.in
  lib/App/Logs.pm.in
  lib/App/Route53.pm.in
  lib/App/SecretsManager.pm.in
  lib/App/SQS.pm.in
  lib/App/STS.pm.in
  lib/App/WafV2.pm.in
  ```
* The S3 adapter uses Amazon::S3::Lite 1.3.4 or later.
  ```
  lib/App/S3Api.pm.in
  ```
* The main driver script is implemented in this module:
  ```
  lib/App/FargateStack.pm.in
  ```
* These modules provide shared request state, logging, credential context,
  and native API calls.
  ```
  lib/App/Command.pm.in
  lib/App/AWS.pm.in
  lib/App/AWS/Native.pm.in
  ```
* This module provides a wrapper for `Benchmark` for timing AWS API
  calls.
  ```
  lib/App/BenchmarkRole.pm.in
  ```

## `lib/App/FargateStack`

* This module executes the sequence of steps to create or destroy
   resources.
   ```
   lib/App/FargateStack/Builder.pm.in
   ```
* These modules implement many of the commands. Methods named
  `cmd_{something}` are called directly from the driver script in
  response to command execution.
  ```
  lib/App/FargateStack/Autoscaling.pm.in
  lib/App/FargateStack/CloudTrail.pm.in
  lib/App/FargateStack/Constants.pm.in
  lib/App/FargateStack/CreateStack.pm.in
  lib/App/FargateStack/Image.pm.in
  lib/App/FargateStack/Logs.pm.in
  lib/App/FargateStack/Pod.pm.in
  lib/App/FargateStack/Route53.pm.in
  ```
* This module implements the checks for `app-fargatestack check-permissions` and delegates the legacy checker entry point to the main CLI
  ```
  lib/App/FargateStack/Checker.pm.in
  ```
* This module contains the `init()` method that reads the
  configuration file and initializes the framework.
  ```
  lib/App/FargateStack/Init.pm.in
  ```
* This module contains helper methods for parsing the configuration
  file and creating the autoscaling
  configuration.
  ```
  lib/App/FargateStack/AutoscalingConfig.pm.in
  ```

* This module tags the resources of a stack, so that teardown only removes
  what the stack created.
  ```
  lib/App/FargateStack/Ownership.pm.in
  ```

## `lib/App/FargateStack/Builder`

* This module provides utilities for the entire project.
  ```
  lib/App/FargateStack/Builder/Utils.pm.in
  ```
* These modules actually build the AWS resources.
  ```
  lib/App/FargateStack/Builder/Autoscaling.pm.in
  lib/App/FargateStack/Builder/Certificate.pm.in
  lib/App/FargateStack/Builder/Cluster.pm.in
  lib/App/FargateStack/Builder/EFS.pm.in
  lib/App/FargateStack/Builder/Events.pm.in
  lib/App/FargateStack/Builder/HTTPService.pm.in
  lib/App/FargateStack/Builder/IAM.pm.in
  lib/App/FargateStack/Builder/LogGroup.pm.in
  lib/App/FargateStack/Builder/S3Bucket.pm.in
  lib/App/FargateStack/Builder/Secrets.pm.in
  lib/App/FargateStack/Builder/SecurityGroup.pm.in
  lib/App/FargateStack/Builder/Service.pm.in
  lib/App/FargateStack/Builder/SQSQueue.pm.in
  lib/App/FargateStack/Builder/TaskDefinition.pm.in
  lib/App/FargateStack/Builder/WafV2.pm.in
  ```

## `t`

This directory contains the unit and regression tests. Run `make test`.

## `smoke-tests`

These tests create and delete resources in your AWS account. See
[smoke-tests/README.md](smoke-tests/README.md).

[Back to Table of Contents](#table-of-contents)

# Rolling the Next Version (primary maintainer only)

To create a new version of `App::FargateStack` follow these steps:

* Update the version number. Run:
  * `make release` for normal bug fix release
  * `make minor` for a feature release
  * `make major` for an epic release
* Update the `ChangeLog`
* Build the tarball
  ```
  make clean && make && make install
  ```
* Commit all files and push to main
  ```
  git commit -m '1.m.n blah blah blah...'
  git push origin main
  git tag 1.m.n
  git push --tags
  ```
* Update CPAN
  ```
  upload2cpan
  ```
* Update the CPAN mirror
  ```
  orepan2-s3 add App-FargateStack-1.m.n.tar.gz
  ```
* Update the website
  ```
  cd git/app-fargatestack-website
  make install
  ```
* Update Dockerhub repo
  ```
  cd ~/git/App-FargateStack
  make -C docker public
  ```
  * Update *News* section of repo notes
