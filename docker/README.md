# Table of Contents

* [Docker Images for App::FargateStack](#docker-images-for-appfargatestack)
  * [Requirements](#requirements)
* [Smoke-test Images](#smoke-test-images)
* [Development Image](#development-image)
* [CLI Image](#cli-image)
  * [Access to Docker](#access-to-docker)
* [Publishing to Docker Hub](#publishing-to-docker-hub)
* [Cleanup](#cleanup)

# Docker Images for App::FargateStack

A single Makefile builds four independent images, each with its own
Dockerfile and build context.

| Image | Directory | Purpose |
|---|---|---|
| helloworld | helloworld/ | One-shot, scheduled and daemon smoke tests |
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

From the root of a separate App-FargateStack checkout:

```sh
docker run --rm -it \
  --user "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -v "$PWD:/work" \
  app-fargatestack-dev
make
```

Use a fresh checkout (or remove a host-built `local/` before building)
to avoid mixing Perl XS modules from different environments. CMB
installs project dependencies into `local/`. The mounted checkout
persists your edits and build artifacts.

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

Run from a directory containing your stack configuration, using a
configured AWS profile:

```sh
docker run --rm -it \
  --user "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -e AWS_PROFILE=sandbox \
  -e AWS_REGION=us-east-1 \
  -v "$HOME/.aws:/tmp/.aws:ro" \
  -v "$PWD:/work" \
  app-fargatestack -c my-stack.yml plan
```

The CLI is the entrypoint, and receives the arguments directly. Stack
files are written into the mounted directory under your user ID. The
credentials mount is read-only; configure and refresh credentials on
the host. Profiles using external credential helpers may require
additional configuration.

## Access to Docker

For `deploy-image`, also pass these options to `docker run` before
the image name:

```sh
-v /var/run/docker.sock:/var/run/docker.sock \
--group-add "$(stat -c %g /var/run/docker.sock)"
```

This assumes a Linux host with the standard Docker socket. Socket
access permits control of the host Docker daemon, so grant it only to
trusted containers. It is not needed for stack provisioning.

[Back to Table of Contents](#table-of-contents)

# Publishing to Docker Hub

```sh
make public-dev  # publish the development image
make public-cli  # publish the CLI image
make public      # publish both
```

The targets use `DOCKERHUB_USER` (default: rlauer) and read the login
token from `$HOME/.ssh/dockerhub.token`. The development image retains
its existing tag (`rlauer/app-fargatestack-dev:app-fargatestack-dev`);
the CLI is published as `rlauer/app-fargatestack:latest`.

[Back to Table of Contents](#table-of-contents)

# Cleanup

`make` regenerates this README. `make clean` removes the generated
README. `make realclean` also removes the cache and the two local
smoke-test image tags; it leaves the CLI and development image tags
alone.

[Back to Table of Contents](#table-of-contents)
