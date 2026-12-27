# Development policy

Superagentic AI maintains the SuperagentOS macOS app internally. We do not accept external pull requests, patches, documentation or artwork. You can inspect, modify and redistribute the original source under [Apache 2.0](LICENSE). Dependencies retain their respective licenses.

## Internal development

Keep all Mac development in this repository. Use the [local build and tests](README.md#local-verification) on Apple Silicon. Pin dependency revisions in `Package.resolved` and review license changes. Keep OS experiments on disposable disks. Record any proposed OS changes for separate review by the OS team.

Keep generated bundles, OS images, machine directories, SSH material, personal settings and signing credentials out of Git. Use local tests only. Report sensitive findings [privately](SECURITY.md).
