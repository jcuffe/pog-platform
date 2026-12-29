# Setting up the AWS account

How to create the organization's AWS account, before the
[bootstrap steps](../README.md#bootstrap-first-time). AWS facts here were checked against
the linked pages on 25 December 2026.

## What is free

| Offer | Applies to us? | Worth |
| --- | --- | --- |
| [New-customer credits](https://aws.amazon.com/free/free-tier-faqs/): $100, plus up to $100 for activities | **Probably not.** AWS excludes anyone who "has an existing AWS account or has previously had one", and gives credits for [one account only](https://aws.amazon.com/free/terms/). | Up to $200, once |
| [`t4g.small` free trial](https://aws.amazon.com/ec2/faqs/): 750 hours a month until 31 December 2027 | Yes, for new and existing customers. It covers **On-Demand** hours, not Spot, and is shared across an AWS Organization. | One node: $12.26/month. The platform's On-Demand node uses it |
| [AWS Activate Founders](https://aws.amazon.com/startups/credits) credits | Only if the organization is a self-funded startup under 10 years old that hasn't had Activate credits. Needs a Paid plan account; the answer takes 5–10 business days. | $1,000 to start |

AWS's pages don't say whether a separate legal entity counts as a new customer when its
owner has a personal account. Ask AWS Support if it matters, and budget as if the answer is
no. Don't open extra accounts to collect credits: the terms then withdraw every offer.

Nothing we found makes the control plane, load balancer or public IP addresses free. They
are most of the bill: see [costs](architecture.md#costs).

## 1. Create the account

Have ready: an email address the organization controls (a group address such as
`aws@your-domain`, not one used for another AWS account), a phone number and a payment card.

1. Open the [advanced sign-up page](https://signin.aws.amazon.com/signup?request_type=register).
   AWS also has a [simpler sign-up](https://docs.aws.amazon.com/accounts/latest/reference/sign-up-for-aws.html).
   Avoid it here: it picks the region for you and isn't meant for accounts that need their
   own IAM roles, which this platform creates.
2. Name the account by purpose, for example `yourorg-platform-prod`.
3. Choose the **Paid plan**. The [Free plan](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html)
   closes the account when its credits run out, which this platform would do in weeks.
   Any credits you do qualify for apply on either plan.
4. Enter the organization's legal name, address and payment details.
5. Choose the free Basic support plan.

Activation usually takes minutes but
[can take up to 24 hours](https://docs.aws.amazon.com/accounts/latest/reference/manage-acct-creating.html).

**Don't create an AWS Organization or enable IAM Identity Center yet.** One account needs
neither, and either one
[ends free credits](https://docs.aws.amazon.com/singlesignon/latest/userguide/get-set-up-for-idc.html).
Add them when you need a second account or more people.

## 2. Secure it

1. Sign in as the root user and
   [turn on MFA](https://docs.aws.amazon.com/IAM/latest/UserGuide/enable-mfa-for-root.html).
   Never create root access keys.
2. Under **Account**, turn on **IAM user and role access to billing information**.
3. In IAM, create a user for yourself with console access and these managed policies:
   `AdministratorAccess` and `SignInLocalDevelopmentAccess`. Turn on MFA for it, and
   **don't create access keys**.
4. Sign out of root, and use the IAM user from now on.

## 3. Optional: use the AWS CLI on your computer

Infrastructure changes [run in GitHub Actions](deployments.md), so you only need this for
hands-on work.

[`aws login`](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html)
needs AWS CLI 2.32.0 or later. It signs in through the browser, lasts up to 12 hours and
stores no long-lived keys. The named profile keeps this account apart from any other.

```bash
aws login --profile pog
```

Choose `us-east-1`, then select the profile in each new terminal:

```bash
export AWS_PROFILE=pog
```

Check that this shows the **new** account's ID before creating anything:

```bash
aws sts get-caller-identity
```

## 4. Check credits and quotas

1. Open **Billing and Cost Management → Credits**. If credits are listed, you can earn up
   to $100 more, $20 at a time, from the **Explore AWS** widget on the console home page.
   Credits last weeks at our costs, so spend no effort beyond the quick ones.
2. If the organization is an eligible startup,
   [apply for Activate](https://aws.amazon.com/startups/credits) now.
3. Look up the vCPU quotas, Spot first and then On-Demand:

   ```bash
   aws service-quotas get-service-quota --service-code ec2 --quota-code L-34B43A08 --query Quota.Value
   ```

   ```bash
   aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A --query Quota.Value
   ```

   The platform needs at least 4 Spot and 2 On-Demand. If either is lower, request an
   increase and wait for it before provisioning.

4. Request the Spot increase in the [prerequisites](../README.md#prerequisites) either way.

## 5. Provision

Follow the [bootstrap steps](../README.md#bootstrap-first-time). Charges start when the
cluster is created, at about $0.17 an hour. Set `budget_alert_email` in `terraform.tfvars`
so that AWS emails you before spending passes the budget.

To stop the charges after a trial run, use
[Tearing down](operations.md#tearing-down).
