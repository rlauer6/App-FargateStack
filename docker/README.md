# Table of Contents

* [Docker Images for App::FargateStack](#docker-images-for-appfargatestack)
  * [Requirements](#requirements)
* [Smoke-test Images](#smoke-test-images)
* [Development Image](#development-image)
* [CLI Image](#cli-image)
  * [Installation and usage](#installation-and-usage)
  * [AWS credentials](#aws-credentials)
  * [Security boundary](#security-boundary)
  * [Optional image publication](#optional-image-publication)
* [Publishing to Docker Hub](#publishing-to-docker-hub)
* [Cleanup](#cleanup)

# Docker Images for App::FargateStack

A single Makefile builds four independent images, each with its own
Dockerfile and build context.

| Image | Directory | Purpose |
|---|---|---|
| helloworld | helloworld/ | One-shot, scheduled, daemon and EFS smoke tests |
| http-test | http-test/ | HTTP and HTTPS smoke tests |
| app-fargatestack-dev | dev/ | Development environment for contributors |
| app-fargatestack | cli/ | Distributable command-line application |

## Requirements

- GNU Make and Docker
- Markdown::Render (to regenerate this README)
- app-fargatestack (to publish the smoke-test images to ECR)

No AWS credentials are needed to build images locally.

[Back to Table of Contents](#table-of-contents)

# Smoke-test Images

```sh
make images
AWS_PROFILE=sandbox make install
```

Use `make helloworld` or `make http-test` to build just one image.
The `install` target invokes `app-fargatestack deploy-image` to create
missing ECR repositories and publish both images. The resulting digests
are recorded in `.cache/`. The AWS CLI is not required.

[Back to Table of Contents](#table-of-contents)

# Development Image

```sh
make app-fargatestack-dev
```

This image contains Perl, CMB, cpm, cpanm, development and linting
tools, and the Docker client. The project checkout is not embedded in
the image, and no Git operations occur on container startup.

It is published as `rlauer/app-fargatestack-dev`, so you only need to
build it to change it. See
[README-HACKING.md](../README-HACKING.md#building-in-a-container) for
how to use it to build and test App::FargateStack. To use the image
that you built:

```sh
AFS_DEV_IMAGE=app-fargatestack-dev docker/dev/run
```

The image provides a shell, not a Docker daemon. To build or push
images from the shell, also mount the host Docker socket and grant
access as described below.

[Back to Table of Contents](#table-of-contents)

# CLI Image

Build the CPAN distribution in the repository root using `make`,
then build the image:

```sh
make -C docker app-fargatestack
docker run --rm app-fargatestack version
```

The Makefile defaults to the distribution matching the root VERSION
file. Override it with `TARBALL=/path/to/App-FargateStack-1.1.1.tar.gz`
if necessary. Both the development and CLI builds accept a
`CPAN_MIRROR` override (the default is the OpenBedrock mirror, with
MetaCPAN as a fallback).

The multi-stage CLI image includes Perl, the installed distribution,
its runtime dependencies and the Docker client. It does not include
the compilers or CMB used to build it.

## Installation and usage

A Bash launcher is supplied in the repository as
`bin/app-fargatestack-docker.in`. It does not require Perl on the host.
Install it under the command name of your choice (do not overwrite an
existing native installation):

```sh
mkdir -p "$HOME/.local/bin"
install -m 755 bin/app-fargatestack-docker.in "$HOME/.local/bin/app-fargatestack"
export PATH="$HOME/.local/bin:$PATH"
app-fargatestack --version
```

The launcher defaults to `rlauer/app-fargatestack:latest`.
Set `AFS_IMAGE` to select a specific tag, digest or locally built image.
For example, to test the local build:

```sh
AFS_IMAGE=app-fargatestack:latest app-fargatestack --version
```

A native installation also provides the launcher under its original
name, `app-fargatestack-docker`.

Run commands from a dedicated stack directory. The launcher mounts that
directory read/write at /work and runs as the invoking user (root in the
container if you use rootless Docker, which is the same user), preserving
file ownership and stack history. Use paths relative to that directory;
other host paths are not automatically available in the container.
Interactive terminals, pipelines and exit statuses are supported.

## AWS credentials

Acquire AWS credentials on the host with a trusted tool, before running
AFS. The recommended approach is to create a role with the permissions
needed for the intended deployment and assume that role to obtain
temporary credentials. Other mechanisms, such as STS GetSessionToken,
are also supported. The developer is responsible for credential
acquisition, permissions and expiry; AFS does not renew externally
supplied sessions.

Export the following variables in your shell (using the values from your
credential provider):

- `AWS_ACCESS_KEY_ID`
- `AWS_SECRET_ACCESS_KEY`
- `AWS_SESSION_TOKEN` (required for temporary credentials)
- `AWS_DEFAULT_REGION` (or select the region with `--region`)

If your hosted zone is in a different account, also export the
credentials for that account:

- `AWS_ROUTE53_ACCESS_KEY_ID`
- `AWS_ROUTE53_SECRET_ACCESS_KEY`
- `AWS_ROUTE53_SESSION_TOKEN` (required for temporary credentials)

The launcher forwards these environment variables, and AWS_REGION if
set, without placing credential values in the command-line arguments.
It uses AFS's `--no-profile` option to select ambient credentials.
It does not mount ~/.aws, forward AWS_PROFILE, or require the AWS CLI.

```sh
app-fargatestack --region us-east-1 check-permissions
app-fargatestack -c my-stack.yml plan
```

Offline commands (create-stack, help and version) do not require AWS
credentials. Run them without exported credentials if you do not want
to expose credentials to the container.

## Security boundary

Only run images you trust, preferably pinned to a verified release or
image digest. The container can read the credentials supplied to it and
can read or modify the working directory. A read-only credential mount
would prevent writes, not disclosure; the launcher therefore does not
mount credential files. Use a dedicated stack directory that contains
no unrelated confidential files.

Temporary credentials limit the duration of the exposure. The launcher
does not persist them to a file, but they are accessible to the process
inside the container and to users with sufficient access to the Docker
daemon. The container is removed after each invocation; unset credentials
from the host shell when they are no longer needed.

## Optional image publication

AFS can deploy applications using images published by any suitable
tool or CI/CD pipeline. Its Docker-specific deploy-image command is a
convenience, not a prerequisite.

To use deploy-image from the CLI image, explicitly grant access to the
host Docker daemon for that invocation:

```sh
AFS_DOCKER=1 app-fargatestack --region us-east-1 deploy-image myapp:latest
```

By default the launcher does not mount the Docker socket. Setting
AFS_DOCKER=1 mounts /var/run/docker.sock and adds the socket group to
the container. This assumes a conventional Linux Docker installation. If
you use rootless Docker, it mounts the socket in DOCKER_HOST or
XDG_RUNTIME_DIR instead.
Do not export this option globally or use it for ordinary AFS commands.
It grants the container control of the host Docker daemon, which can
effectively confer root privileges on a rootful daemon; only opt in for
a trusted image. The container includes the Docker client, not a second
Docker daemon. The local image must exist in the host daemon.

The CLI image rejects actual publication without AFS_DOCKER=1.
A dry run does not require socket access. If invoking Docker directly
rather than through the launcher, specify the opt-in environment
variable and arrange socket access yourself. The development image can
also use a socket explicitly mounted by the developer.

Docker login uses the disposable container's own Docker configuration;
the launcher does not mount the host's Docker configuration directory.

[Back to Table of Contents](#table-of-contents)

# Publishing to Docker Hub

```sh
make public-dev      # publish the development image
make public-cli      # publish the CLI image
make public-samples  # publish the sample images used by the tutorials
make public          # publish all of them
```

The targets use `DOCKERHUB_USER` (default: rlauer) and read the login
token from `$HOME/.ssh/dockerhub.token`. The development image is
published as `rlauer/app-fargatestack-dev:latest`. It also keeps its
earlier tag, `app-fargatestack-dev`. The CLI is published as `rlauer/app-fargatestack:latest` and the samples
as `rlauer/app-fargatestack-helloworld:latest` and
`rlauer/app-fargatestack-http-test:latest`.

[Back to Table of Contents](#table-of-contents)

# Cleanup

`make` regenerates this README. `make clean` removes the generated
README. `make realclean` also removes the cache and the two local
smoke-test image tags; it leaves the CLI and development image tags
alone.

[Back to Table of Contents](#table-of-contents)
