# Authentication

Workflows are using Github/AWS OpenID connect to perform the AWS
authentication ([refs](https://docs.github.com/en/actions/deployment/security-hardening-your-deployments/configuring-openid-connect-in-amazon-web-services)).  
If your repository needs to access AWS you will need to create a dedicated CI profile
in [infra-ci](https://github.com/sencrop/infra-ci).

# Standard workflows

## General purpose

### Version

This workflow will output a version for the current build:

- `sha` will compute the short git sha of the current commit
- `tag` will fetch the tag at the current commit

Typically `sha` versions are used for preproduction/staging while `tag` versions are used for production.

```yaml
jobs:
  version:
    uses: sencrop/github-workflows/.github/workflows/version-v3.yml@master
    with:
      from: sha | tag
```

You can use it in subsequent jobs using `${{ needs.version.outputs.version }}`
and `${{ needs.version.outputs.previous_version }}`.

### Node version

This workflow outputs the major version of `engines.node` in `package.json`
(`24` for `^24.15.0`), the same rule devenv applies, so that the Node.js
version is only written in `package.json`.

```yaml
jobs:
  node-version:
    uses: sencrop/github-workflows/.github/workflows/node-version-v1.yml@master
    # with:
    #   working_directory: packages/api
```

You can use it in subsequent jobs using `${{ needs.node-version.outputs.major }}`.

### Release please

This workflow will trigger [release-please](https://github.com/googleapis/release-please).
Pull requests and commits will be performed by the [sencrop bot](https://github.com/apps/sencrop-bot).

```
jobs:
  release-please:
    uses: sencrop/github-workflows/.github/workflows/release-please-v1.yml@master
    secrets: inherit
```

## Terraform workflows

These workflows are designed for generic terraform application code.
For ECS application managed by terraform you should look into [the dedicated workflows below](# ECS workflows).

### terraform-plan

Perform a terraform plan against `preproduction` and `production` environment and post the result to the pull request.

```yaml
jobs:
  terraform:
    uses: sencrop/github-workflows/.github/workflows/terraform-plan-v2.yml@master
    secrets: inherit
    with:
      working_directory: ./terraform

```

The list of environment can be overrided using the `environment` variable.

```yaml
    with:
      environments: "['preproduction']"
```

If you need to use a private runner set `self_hosted` to `true`.

```yaml
    with:
      self_hosted: true
```

For arguments non supported by default you should use the `extra_args` variable.

```yaml
  with:
    extra_args: -var-file=users.tfvars

```

### terraform-apply

Perform a terraform apply against the given environment.

```yaml
jobs:
  terraform:
    uses: sencrop/github-workflows/.github/workflows/terraform-apply-v2.yml@master
    secrets: inherit
    with:
      environment: "preproduction or production"
      working_directory: ./terraform

```

#### Long running applies

Some operations (an RDS Blue/Green deployment, for instance) run for several hours. Three separate
limits have to be raised, and the job fails if any one of them is left at its default:

```yaml
jobs:
  terraform:
    uses: sencrop/github-workflows/.github/workflows/terraform-apply-v2.yml@master
    secrets: inherit
    with:
      environment: preproduction
      working_directory: ./terraform
      self_hosted: true
      timeout_minutes: 600
      role_duration_seconds: 43200
```

| input | why |
| --- | --- |
| `self_hosted: true` | Github hosted runners kill any job after 6 hours, whatever the timeout is set to. |
| `timeout_minutes` | Defaults to 360 (the Github default). Raise it above the expected duration. |
| `role_duration_seconds` | STS session duration, 3600 by default and 43200 (12h) at most. |

##### Session duration and the IAM role

`role_duration_seconds` **must not exceed the `max_session_duration` of the assumed role**, otherwise
`AssumeRoleWithWebIdentity` is rejected and the job fails while configuring the credentials. The
duration is not inferred from the role: without this input the action always asks for one hour, even
on a role that allows twelve. Check the role with:

```shell
aws iam get-role --role-name github-actions-my-repository --query 'Role.MaxSessionDuration'
```

### terraform-deploy

This workflow wraps the same logic as `terraform-apply` but adds the deployment notification and tracking logic.

```yaml
jobs:
  infra:
    uses: sencrop/github-workflows/.github/workflows/terraform-deploy-v1.yml@master
    secrets: inherit
    with:
      application: my-application
      environment: preproduction or production
      version: new-version
```

## Docker workflows

### docker-push

This workflow build and push a docker image to an elastic container repository.

```yaml
jobs:
  image:
    uses: sencrop/github-workflows/.github/workflows/docker-push-v4.yml@master
    secrets: inherit
    with:
      image_name: your-image-name
      image_tag: your-image-tag
      cpu_architecture: arm64
```

If you build often your docker image you might benefit from the built
in [cache management](https://docs.docker.com/build/ci/github-actions/cache/).

```yaml
    with:
      cache_docker_layers: true
```

Build args are passed with `build_args`, one `KEY=value` per line. For
instance, to build a Node.js image without writing its version in the
Dockerfile, read it with [node-version](#node-version):

```yaml
jobs:
  node-version:
    uses: sencrop/github-workflows/.github/workflows/node-version-v1.yml@master

  image:
    needs: [node-version]
    uses: sencrop/github-workflows/.github/workflows/docker-push-v4.yml@master
    secrets: inherit
    with:
      image_name: your-image-name
      image_tag: your-image-tag
      cpu_architecture: arm64
      build_args: NODE_VERSION=${{ needs.node-version.outputs.major }}
```

```dockerfile
ARG NODE_VERSION
FROM node:${NODE_VERSION}-bookworm
```

### docker-tag

This workflow add a tag to an existing image in our elastic container repository.

```yaml
jobs:
  image:
    uses: sencrop/github-workflows/.github/workflows/docker-tag-v1.yml@master
    secrets: inherit
    with:
      image_name: your-image-name
      image_tag_from: the tag value of an existing image
      image_tag_to: the new tag value
```

### docker-experiment

This workflow build an experimental docker version and send the build ID to the github pull request.

```yaml
jobs:
  image:
    uses: sencrop/github-workflows/.github/workflows/docker-experiment-v2.yml@master
    secrets: inherit
    with:
      image_name: your-image-name
      cpu_architecture: arm64
```

## ECS workflows

### terraform-plan-ecs

This is a more specialized version of the terraform plan workflow dedicated
to [standard ECS fargate service](https://github.com/sencrop/terraform-modules).  
The main difference is that this workflow will fetch the currrently deployed docker image tag version on aws and pass it
to the plan.

```yaml
jobs:
  terraform:
    uses: sencrop/github-workflows/.github/workflows/terraform-plan-ecs-v3.yml@master
    secrets: inherit
```

### ecs-deploy

This workflow will trigger a deployment of the given version of
a [standard ECS fargate application](https://github.com/sencrop/terraform-modules).

The infrastructure code must defined the deployed service in the `ecs_services` output.

```hcl
output "ecs_services" {
  value = ["svc1", "svc2"]
}
```

```yaml
jobs:
  deploy:
    uses: sencrop/github-workflows/.github/workflows/ecs-deploy-v3.yml@master
    secrets: inherit
    with:
      version: new-version
      environment: "preproduction or production"
      application: my-application
```

If your service uses a static docker image tag you may set the flag `use_version_as_docker_image_tag` to `false`.

### ecs-start

This workflow will start an ECS service. If the service is already running it has no effect.

```yaml
  start_service:
    uses: sencrop/github-workflows/.github/workflows/ecs-start-v2.yml@master
    secrets: inherit
    with:
      service: my-service
      environment: preproduction or production
```

### ecs-stop

This workflow will stop an ECS service. If the service is already stopped it has no effect.

```yaml
  stop_service:
    uses: sencrop/github-workflows/.github/workflows/ecs-stop-v2.yml@master
    secrets: inherit
    with:
      service: my-service
      environment: preproduction or production
```

### ecs-restart

This workflow will restart a running ECS service.

```yaml
  restart_service:
    uses: sencrop/github-workflows/.github/workflows/ecs-restart-v2.yml@master
    secrets: inherit
    with:
      service: my-service
      environment: preproduction or production
```

## Netlify workflows

### netlify-deploy

This workflow publishes a site to Netlify (`netlify deploy --prod`) from a GitHub Actions artifact of the same run: the staging and production of a front, or a Storybook. The GitHub deployment of the job, in the environment named after the `environment` input, links to the URL of the site. It deploys with the Netlify CLI, at the version fixed in [netlify-cli](./actions/netlify-cli), and applies the `netlify.toml` of the repository.

The caller writes the Netlify site in its workflow, `netlify_site`: the name of the site, the subdomain of its `netlify.app` URL, so that every change of site goes through a review. The workflow finds the ID of that site with the Netlify API ([netlify-site-lookup](./actions/netlify-site-lookup)) and fails when the token reaches no site of that name.

Two inputs turn on more steps:

- `track_deployment`, with `datadog_application` and `version`: sends the Datadog event of the deployment, from the version deployed before (read from the git tag named after the environment, [lookup-deployed-version](./actions/lookup-deployed-version)) to `version`, moves that tag to the deployed commit once the site is published, and sends the duration of the deployment to Datadog. In production, `version` must be a release version, `vX.Y.Z`.
- `attach_to_release`, with `version`: before publishing, attaches the files to the GitHub release `version`, as `<repository>-<version>.tar.gz`. That archive outlives the artifacts of the run and the retention of Netlify: [release-build-download](./actions/release-build-download) turns it back into an artifact to deploy a release again.

```yaml
# Staging, on every push to master
jobs:
  build:
    # ...build the front and upload ./build as the artifact "build"

  deploy:
    needs: [build]
    uses: sencrop/github-workflows/.github/workflows/netlify-deploy-v2.yml@master
    secrets: inherit
    with:
      artifact_name: build
      netlify_site: <name of the staging site of the front>
      environment: staging
      track_deployment: true
      datadog_application: my-application
      version: <short SHA of the commit>
```

A release passes `environment: production`, the production site, the tag of the release as `version`, and `attach_to_release: true`. A Storybook passes neither `track_deployment` nor `attach_to_release`, and an environment of its own (such as `storybook-production`), so that its deployment leaves the one of the front untouched.

To deploy a release again, a workflow run from its tag uploads the archive of the release as the artifact, then deploys it like the release did, without `attach_to_release`:

```yaml
on:
  workflow_dispatch:

jobs:
  download:
    runs-on: ubuntu-latest-arm64
    steps:
      - uses: sencrop/github-workflows/actions/release-build-download@master
        with:
          version: ${{ github.ref_name }}

  deploy:
    needs: [download]
    uses: sencrop/github-workflows/.github/workflows/netlify-deploy-v2.yml@master
    secrets: inherit
    with:
      artifact_name: build
      netlify_site: <name of the production site of the front>
      environment: production
      track_deployment: true
      datadog_application: my-application
      version: ${{ github.ref_name }}
```

`netlify-deploy-v1.yml` publishes a build stored in S3 instead, given `application`, `version` and `s3_bucket` (published with the [upload-artifact](./actions/upload-artifact/action.yaml) action), on the site named by the `NETLIFY_SITE_ID` variable of the environment, and always tracks the deployment. `netlify-deploy-artifact-v1.yml` publishes an artifact without tracking, given `artifact_name`, `netlify_site` and `environment`.

### netlify-deploy-preview

This workflow deploys a pull request preview to Netlify, from a GitHub Actions artifact of the same run, under the alias `<environment>-<pull request number>`. Each run creates a transient GitHub deployment in the environment `preview-<environment>` that links to the preview, `https://<environment>-<pull request number>.<preview_domain>` when `preview_domain` is given, the Netlify URL of the alias otherwise: the pull request shows it as "View deployment", one per environment. `preview_domain` is the preview domain set on the Netlify staging site of the front (see the [dns README](https://github.com/sencrop/dns#preview-domains-frontpreviewsencropcom)). The caller writes the Netlify site in its workflow, `netlify_site`, like `netlify-deploy`. It deploys with the Netlify CLI, at the version fixed in [netlify-cli](./actions/netlify-cli), and applies the `netlify.toml` of the repository.

```yaml
jobs:
  build:
    runs-on: ubuntu-latest-arm64
    steps:
      # ...build the application into ./build
      - uses: actions/upload-artifact@v7
        with:
          name: build
          path: ./build

  deploy-preview:
    needs: [build]
    uses: sencrop/github-workflows/.github/workflows/netlify-deploy-preview-v2.yml@master
    secrets: inherit
    with:
      artifact_name: build
      environment: staging
      netlify_site: <name of the staging site of the front>
```

It creates the GitHub deployment with [github-preview-deployment-start](./actions/github-preview-deployment-start) and sets its final state with [github-preview-deployment-finish](./actions/github-preview-deployment-finish).

#### Storybook preview

A Storybook preview is a preview of the environment `storybook`: alias `storybook-<pull request number>`, GitHub environment `preview-storybook`. The front builds its Storybook, uploads it as an artifact and passes it to `netlify-deploy-preview-v2.yml` with `environment: storybook` and its Storybook site, and its close workflow calls `netlify-delete-preview` with `environment: storybook` and the same site (below).

#### Ory preview client

A front that signs in through Ory registers the URLs of its previews in its preview client of the staging Ory project (see the Preview clients section of the [ory README](https://github.com/sencrop/ory#preview-clients)): the redirect URI and the post logout redirect URI of `https://<environment>-<pull request number>.<preview_domain>`. It passes these inputs to `netlify-deploy-preview`, which adds both URIs after the deployment:

| Input | Value |
|---|---|
| `ory_preview_client_id` | ID of the preview client of the front. Without it, the workflow does not call Ory |
| `preview_domain` | preview domain of the front, such as `quote.preview.sencrop.com` |
| `ory_redirect_path` | path of the `redirect_uri` of the front, empty for the origin itself |
| `ory_post_logout_redirect_path` | path of the `post_logout_redirect_uri` of the front, empty for the origin itself |

The organization secret `ORY_API_KEY_STAGING` (Ory key `github - preview`) reaches the workflow through `secrets: inherit`: the repository of the front must have access to it.

`netlify-delete-preview` (below) removes both URIs when the pull request closes, given the same inputs.

Both go through [ory-preview-client](./actions/ory-preview-client), which changes the two lists of the client in a single JSON Patch (`add` or `remove`, never a full rewrite), reads the client again to check the result, and retries when a concurrent write erased it or when Ory answers 429. Adding a URI already present, or removing an absent one, does nothing.

### netlify-delete-preview

This workflow deletes a preview when its pull request closes, merged or not: every Netlify deploy of the alias `<environment>-<pull request number>`, on the site the caller writes in its workflow (`netlify_site`, like `netlify-deploy`): when no site of that name is found, nothing is deleted, neither in Netlify nor in Ory. A deploy stuck in the preparing state cannot be deleted: it is left to the retention of Netlify, with a warning. With `ory_preview_client_id`, it also removes the URIs of the preview from the Ory preview client of the front (see [Ory preview client](#ory-preview-client)). It creates no GitHub deployment, and once the Netlify deploys are deleted it marks the `preview-<environment>` deployments of the pull request inactive.

```yaml
on:
  pull_request:
    types: [closed]

jobs:
  delete-preview:
    uses: sencrop/github-workflows/.github/workflows/netlify-delete-preview-v1.yml@master
    secrets: inherit
    with:
      environment: staging
      netlify_site: <name of the staging site of the front, as in its preview workflow>
      # Fronts that sign in through Ory only, with the same values as netlify-deploy-preview:
      ory_preview_client_id: <oauth2_preview_clients entry of the front in ory/terraform/preproduction.tfvars>
      preview_domain: quote.preview.sencrop.com
      ory_redirect_path: /admin/auth-callback
      ory_post_logout_redirect_path: /admin
```

## RDS workflows

### rds-start

This workflow will start a RDS instance. If the database instance is already running it has no effect.

```yaml
jobs:
  start_db:
    uses: sencrop/github-workflows/.github/workflows/rds-start-v2.yml@master
    secrets: inherit
    with:
      db_instance: my-instance-name
```

### rds-stop

This workflow will stop a RDS instance. If the database instance is already stopped it has no effect.

```yaml
jobs:
  db:
    uses: sencrop/github-workflows/.github/workflows/rds-stop-v2.yml@master
    secrets: inherit
    with:
      db_instance: my-instance-name
```

## Reservations workflows

### reserved-instances-check

Compare the RDS and ElastiCache capacity in service with the reservations held (active or
awaiting payment, since a purchase is committed as soon as it is made), in
normalized size units per pool (engine + instance family, the way AWS applies size-flexible
reservations), and post to Slack when some capacity is not covered or when a reservation ends
within `expiry_warning_days`. Nothing is posted when everything is covered, unless
`always_notify` is set.

Resources created less than `grace_days` ago are ignored. A resource that is meant to run
without reservation for a while carries the tag `reservation-exempt-until=YYYY-MM-DD`; it is
listed as exempted until that date, then reported again.

The CI role needs the `common_reservations_read_only` policy from
[infra-ci](https://github.com/sencrop/infra-ci).

ElastiCache capacity is pooled by node family regardless of the engine, since AWS applies
Redis OSS reserved nodes to Valkey clusters of the same family. Aurora instances of an
I/O-Optimized cluster weigh 1.3 times their size, as AWS applies reservations to them at that
rate. SQL Server and Oracle License Included reservations are not size-flexible and are matched on
the exact class.

```yaml
on:
  schedule:
    - cron: "0 7 * * 1"
  workflow_dispatch:

jobs:
  check:
    uses: sencrop/github-workflows/.github/workflows/reserved-instances-check-v1.yml@master
    secrets: inherit
    permissions:
      id-token: write
      contents: read
    with:
      slack_channel: ops
      expiry_warning_days: "60"
      grace_days: "30"
      min_uncovered_units: "1"
```

## IAM policy linter

This action will lint a directory containing IAM policies in JSON format.

```yaml
jobs:
  lint:
    uses: sencrop/github-workflows/.github/workflows/aws-lint-iam-policy-v1.yml@master
    secrets: inherit
    with:
      directory: policies/
      minimum_severity: MEDIUM
```

## Standard actions

Standard actions can be reused in any custom or standard workflows.

### configure-aws-credentials

This action will authenticate the current CI wokrflow with AWS.
The variable `AWS_ACCOUNT_ID` is a global github variable accessible to all private repositories.
This action requires the `id-token: write` permission.

```yaml
jobs:
  my-job:
    permissions:
      id-token: write
    steps:
      - name: Configure aws credentials
        uses: sencrop/github-workflows/actions/configure-aws-credentials@master
        with:
          aws_account_id: ${{ vars.AWS_ACCOUNT_ID }}
```

### notify-deployment-in-progress

This action will notify in datadog that a deployment has been initiated for an application.

```yaml
jobs:
  my-job:
    steps:
      - name: Notify deployment in progress
        uses: sencrop/github-workflows/actions/notify-deployment-in-progress-v2@master
        with:
          application: my-application
          environment: preproduction or production
          dd_api_key: ${{ secrets.DD_API_KEY }}
          former_version: version N-1
          new_version: version N
```

### track-deployment-time

This action will track in datadog the deployment time based on the duration the Github Action workflow.
This action requires the `actions: read` permission.

```yaml
jobs:
  permissions:
    actions: read
  my-job:
    steps:
      - name: Track deployment time
        uses: sencrop/github-workflows/actions/track-deployment-time-v2@master
        with:
          application: my-app
          environment: preproduction or production
          dd_api_key: ${{ secrets.DD_API_KEY }}
```

### setup-terraform

This action setup terraform using the version defined in `main.tf`. The version must be strictly defined.

```yaml
jobs:
  my-job:
    permissions:
      contents: read
    steps:
      - name: Checkout
        uses: actions/checkout@v4
      - name: Terraform setup
        uses: sencrop/github-workflows/actions/setup-terraform@master
        with:
          working_directory: path/to/tf/directory
```

### npm-ci-with-cache

This action installs npm dependencies by checking first at `node_modules` cache (
see [node-module-cache](README.md#node-module-cache)):

```yaml
- name: NPM CI Install
  uses: sencrop/github-workflows/actions/npm-ci-with-cache@master
  with:
    npm_token: ${{ secrets.NPM_TOKEN }}
    use_legacy_peer_deps: false
    use_ignore_scripts: true
```

### node-module-cache

This action handles `node_modules` caching after installing dependencies for javascript projects. This has to be called
while merging a main branch so further GitHub action execution can benefit from this cache later on.

```yaml
---
name: Update node_modules cache

on:
  push:
    branches:
      - master
    paths:
      - package-lock.json
      - package.json
jobs:
  update_cache:
    uses: sencrop/github-workflows/.github/workflows/node_modules_cache-v2.yml@master
    secrets: inherit
    with:
      use_legacy_peer_deps: false
      use_ignore_scripts: true
      cpu_architectures: '["x86_64", "arm64"]'
```

Once the `node_modules` cache is filled in, it can be used later on to prevent unnecessary dependencies install
operations (see [npm-ci-with-cache](README.md#npm-ci-with-cache)).

### pnpm-install

This action installs the pnpm and Node.js versions declared by the project, then the dependencies from the frozen
lockfile. Node.js is installed by `actions/setup-node` with `node-version-file: package.json`, pnpm by
`pnpm/action-setup`: no version is written in the workflow. The install fails when the installed Node.js does not
satisfy the project engines.

```yaml
- name: Install dependencies
  uses: sencrop/github-workflows/actions/pnpm-install@master
  with:
    npm_token: ${{ secrets.NPM_TOKEN }}
```

Inputs, all optional:

- `npm_token`: npm registry token, for private packages. It is only exposed to the install step, through
  `pnpm_config__auth`: no `.npmrc` is written.
- `working_directory`: workspace root (where `package.json`, `pnpm-workspace.yaml` and `pnpm-lock.yaml` live),
  relative to the repository root. Defaults to `.`.
- `filter`: pnpm selectors, one per line, to install only these workspace packages and their dependencies (monorepos).
  Running the install from a sub-package directory is not enough: pnpm installs the whole workspace.
- `trust_lockfile`: skip the supply-chain verification of the lockfile (`minimumReleaseAge`, `trustPolicy`). Set it to
  `true` in every job but one: the verification queries the registry for each lockfile entry, once per pipeline is
  enough.
- `dedupe_check`: fail when the lockfile is not deduplicated (`pnpm dedupe --check`).

The action sets `verifyDepsBeforeRun: error` for the rest of the job: a reinstall triggered by a later `pnpm run`
fails with an explicit message instead of running without the token.

```yaml
jobs:
  checks:
    steps:
      - uses: actions/checkout@v7
      - name: Install dependencies
        uses: sencrop/github-workflows/actions/pnpm-install@master
        with:
          npm_token: ${{ secrets.NPM_TOKEN }}
          dedupe_check: true
  build:
    steps:
      - uses: actions/checkout@v7
      - name: Install dependencies
        uses: sencrop/github-workflows/actions/pnpm-install@master
        with:
          npm_token: ${{ secrets.NPM_TOKEN }}
          trust_lockfile: true
          filter: web...
```

The pnpm store is not cached on purpose: on GitHub-hosted runners, restoring it took longer than downloading the
packages from the registry (measured in sencrop/sencrop-app#7592).
