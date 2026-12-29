# Deploying infrastructure

OpenTofu runs in GitHub Actions (`.github/workflows/infrastructure.yaml`), so nobody needs
AWS credentials or tools on their own computer. Apps don't use this workflow: Flux picks
them up from `main`.

1. Open a pull request that changes `infra/`, and merge it into `main`.
2. Approve the **plan** job. It works out what would change and applies nothing.
3. Read the full plan (see below), then approve the **apply** job, which applies exactly
   that plan. It is skipped when there are no changes.

To run it without a change, use **Actions → infrastructure → Run workflow**. GitHub offers
that only for workflows on the default branch.

One run handles one stack. If a push changes both, `bootstrap` runs, and you start
`platform` by hand afterwards.

## Reading a plan

This repository's logs are public, so they show only a summary such as
`Plan: 3 to add, 0 to change, 0 to destroy.` The full output is in the private state
bucket, under `runs/<stack>/<run id>/`: `plan.txt` and `apply.txt`. Open them in the S3
console.

## How access works

GitHub proves which job is running, and AWS returns
[temporary credentials](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws)
for the `pog-github-actions` role. No AWS key is stored anywhere. The role is an
administrator, so **the `production` environment's approval is what protects the account**.
It must have:

- a required reviewer
- deployment branches limited to `main`
- a secret named `AWS_ACCOUNT_ID` with the 12-digit account ID. It isn't a credential, but
  as a secret it stays out of the public logs.

## Audit trail

[CloudTrail](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/view-cloudtrail-events-console.html)
records who made each change to the account:

| Who | Appears as |
| --- | --- |
| GitHub Actions | role `pog-github-actions`, session `pog.github-<run id>-<job>`. The run ID leads to the run, its commit and who approved it |
| Claude, through the AWS MCP server | user `pog.claude`, with `invokedBy` set to `aws-mcp.amazonaws.com` |
| People | their own IAM user, such as `pog.admin` |

GitHub has a role instead of an IAM user because a user would need a stored access key.

## Settings

The platform's settings include an email address, so they live in the state bucket at
`config/platform.tfvars`, in the format of `infra/platform/terraform.tfvars.example`. The
bucket keeps old versions. After changing the file, run the workflow by hand for
`platform`.

## Setting up another account

The state bucket, GitHub's identity provider and the role have to exist before the
workflow can run. `infra/bootstrap` describes them. Create them once with an administrator's
credentials, then let the workflow adopt them with `import` blocks for each resource in
that stack. `github_repository` in `infra/bootstrap/variables.tf` must match the repository.
