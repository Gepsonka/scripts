### Scripts

scripts

### Server

`nixos/` holds the NixOS config of the on-prem ERPNext server (k3s + frappe-operator, Cloudflare tunnel,
Tailscale SSH, sops secrets, email alerts). It is deployed by GitOps: the server deploys the newest `release-*` tag on `master` on its own;
untagged commits never reach prod. CI releases its own changes: the image build commits its `build-NNN` to
`nixos/image.json` and tags it, and a weekly job commits and tags the NixOS security update. Release anything
else with Actions > Release.
It is a separate flake: see [nixos/README.md](nixos/README.md).

### Installation

You can install this app using the [bench](https://github.com/frappe/bench) CLI:

```bash
cd $PATH_TO_YOUR_BENCH
bench get-app $URL_OF_THIS_REPO --branch develop
bench install-app scripts
```

### Contributing

This app uses `pre-commit` for code formatting and linting. Please [install pre-commit](https://pre-commit.com/#installation) and enable it for this repository:

```bash
cd apps/scripts
pre-commit install
```

Pre-commit is configured to use the following tools for checking and formatting your code:

- ruff
- eslint
- prettier
- pyupgrade

### CI

This app can use GitHub Actions for CI. The following workflows are configured:

- CI: Installs this app and runs unit tests on every push to `develop` branch.
- Linters: Runs [Frappe Semgrep Rules](https://github.com/frappe/semgrep-rules) and [pip-audit](https://pypi.org/project/pip-audit/) on every pull request.


### License

mit
