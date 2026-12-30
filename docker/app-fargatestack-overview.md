# App::FargateStack

**Deploy containers to AWS Fargate from a few lines of YAML.** Websites,
APIs, background services, scheduled jobs and one-off tasks.

You describe your application. `App::FargateStack` finds your VPC and
subnets, then creates what it needs to run: the ECS cluster, task
definitions, services, IAM roles, security groups, load balancer, TLS
certificate, DNS records and logs.

Your application can be written in any language. To use this image you need
Docker, Bash and an AWS account. You do not need Perl or the AWS CLI.

# Install

This image is started by a small script:

```
mkdir -p "$HOME/.local/bin"
curl -fsSL -o "$HOME/.local/bin/app-fargatestack" \
  https://raw.githubusercontent.com/rlauer6/App-FargateStack/main/bin/app-fargatestack-docker.in
chmod +x "$HOME/.local/bin/app-fargatestack"
export PATH="$HOME/.local/bin:$PATH"

app-fargatestack --version
```

Run it from a directory for your stack. That directory is the only one the
container can read or write. Rootless Docker is supported.

# Check Your AWS Account

Export your credentials and region:

```
export AWS_ACCESS_KEY_ID=...
export AWS_SECRET_ACCESS_KEY=...
export AWS_SESSION_TOKEN=...      # only for temporary credentials
export AWS_DEFAULT_REGION=us-east-1
```

Your AWS profiles are not used. If you have the AWS CLI, you can export the
credentials of a profile:

```
eval "$(aws configure export-credentials --profile my-profile --format env)"
```

Then see what you can deploy using those credentials:

```
# this does not change anything in your account
app-fargatestack check-permissions
```

# Run Something

This runs a public Hello World image as a one-off task:

```
app-fargatestack create-stack hello task:hello \
  image:rlauer/app-fargatestack-helloworld:latest env:RUN_ONCE=1

app-fargatestack plan
app-fargatestack apply
app-fargatestack run-task hello
```

`create-stack` writes `hello.yml`. `plan` shows what will be created without
creating it, and `apply` creates it.

AWS charges for the resources that you create, so remove the stack when
you are done:

```
app-fargatestack destroy
```


# Tags

* `latest` - the current release
* `1.1.2` - a specific release. To use it, `export AFS_IMAGE=rlauer/app-fargatestack:1.1.2`

The image is built for `linux/amd64`. On an ARM computer, such as a newer
Mac, Docker runs it with emulation, which is slower.

# More Information

* [Website](https://app-fargatestack.tbcdevelopmentgroup.com)
* [Tutorials](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/index.html)
* [Using the Docker image](https://github.com/rlauer6/App-FargateStack/blob/main/docker/README.md#cli-image)
* [Release notes](https://github.com/rlauer6/App-FargateStack/tree/main/release-notes)
* [GitHub](https://github.com/rlauer6/App-FargateStack)
