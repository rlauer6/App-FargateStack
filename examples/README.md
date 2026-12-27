# App::FargateStack Examples

These configuration files accompany the [App::FargateStack tutorials](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/index.html). The tutorials are the authoritative reference for prerequisites, deployment, verification and teardown.

| Configuration | Tutorial |
| --- | --- |
| `hello.yml` | [One-Shot Task](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/one-shot-task.html) |
| `nightly.yml` | [Scheduled Task](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/scheduled-task.html) |
| `background.yml` | [Daemons](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/daemons.html) |
| `backend.yml` | [HTTP Service](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/http-service.html) |
| `website.yml` | [Websites](https://app-fargatestack.tbcdevelopmentgroup.com/tutorial/websites.html) |

`backend.yml` and `website.yml` include the additions described before planning in their respective tutorials. Configure the appropriate hosted zone and domain as described there.

`multi-task.yml` is an additional configuration example combining an HTTP service, a scheduled task and a daemon. Its images must be available in your ECR registry. See the [configuration reference](https://metacpan.org/pod/App::FargateStack::Pod) for details.

Copy the desired configuration into a separate working directory before using it. Review the configuration and deployment plan in a non-production AWS account. AWS resources may incur charges; follow the tutorial teardown instructions when finished.
