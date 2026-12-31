# Deploying infrastructure

OpenTofu runs in GitHub Actions (`.github/workflows/infrastructure.yaml`), so nobody needs
AWS credentials or tools on their own computer. Apps don't use this workflow: Flux picks
them up from `main`.

1. Open a pull request that changes `infra/platform/`, and merge it into `main`.
2. Approve the **plan** job. It works out what would change and applies nothing.
3. Read the full plan (see below), then approve the **apply** job, which applies exactly
   that plan. It is skipped when there are no changes.

To run it without a change, use **Actions → infrastructure → Run workflow**. GitHub offers
that only for workflows on the default branch.

The workflow manages only `infra/platform`. The state bucket and the workflow's own access
come from a CloudFormation template that
[you deploy yourself](aws-account.md#3-pre-bootstrap-create-the-state-bucket-and-githubs-access),
so a workflow run can't be the thing that creates its own access.

## Reading a plan

This repository's logs are public, so they show only a summary such as
`Plan: 3 to add, 0 to change, 0 to destroy.` The full output is in the private state
bucket, under `runs/<run id>/`: `plan.txt` and `apply.txt`. Open them in the S3
console.

## How access works

GitHub proves which job is running, and AWS returns
[temporary credentials](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws)
for the `pog-github-actions` role. No AWS key is stored anywhere. AWS accepts only jobs from
this repository's `main` branch that use the `production` environment. The role is an
administrator, so **the `production` environment's approval is what protects the account**.
It must have:

- a required reviewer
- deployment branches limited to `main`: choose **Selected branches and tags** and add a
  rule for the branch `main`. Don't choose **Protected branches only**. It counts only
  branch protection rules, not rulesets, and without any
  [every branch can deploy](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#deployment-branches-and-tags).
- two secrets, which are not credentials but stay out of the public logs this way:
  - `AWS_ACCOUNT_ID`: the 12-digit account ID
  - `CONTACT_EMAIL`: where to send budget alerts and Let's Encrypt notices

GitHub gives a job these secrets
[only after a reviewer approves it](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#environment-secrets).

## Audit trail

[CloudTrail](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/view-cloudtrail-events-console.html)
records who made each change to the account:

| Who | Appears as |
| --- | --- |
| GitHub Actions | role `pog-github-actions`, session `pog.github-<run id>-<job>`. The run ID leads to the run, its commit and who approved it |
| People | their own IAM user, such as `pog.admin` |
| Claude, through the AWS MCP server | whichever user connected it, with `invokedBy` set to `aws-mcp.amazonaws.com` |

Look in **us-west-1** for most changes. Changes to IAM, such as roles and users, are recorded
[only in us-east-1](https://repost.aws/knowledge-center/cloudtrail-logs-iam-user-activity),
because IAM is a global service that AWS runs there. That can't be changed.

GitHub has a role instead of an IAM user because a user would need a stored access key.

## Settings

Settings are in [`infra/platform/terraform.tfvars`](../infra/platform/terraform.tfvars), so
they change by pull request like everything else. `variables.tf` describes them all.

The contact email is the exception, because this repository is public. The workflow passes
the `CONTACT_EMAIL` secret to OpenTofu. After changing it, run the workflow by hand. The
email also ends up in OpenTofu's state and saved plans, which are in the private state
bucket, and in the cluster, which gives it to Let's Encrypt.

## Using another repository

GitHub's role trusts one repository, by name and numeric ID. For a fork or a new repository,
update the `pog-foundation` stack in CloudFormation with a new `GitHubRepository` parameter,
and change the default in `infra/bootstrap/foundation.yaml` to match.
