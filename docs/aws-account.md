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

## 2. Create your user

The account comes with a root user. Use it once, to create an administrator for yourself.
These are the only two users: GitHub Actions uses a role, so it has no password or key.

| User | Created by | Used for |
| --- | --- | --- |
| root | AWS, at sign-up | Creating `pog.admin`, then never again |
| `pog.admin` | root | You, in the AWS console |

As root:

1. [Turn on MFA](https://docs.aws.amazon.com/IAM/latest/UserGuide/enable-mfa-for-root.html)
   for root. Never create root access keys.
2. Under **Account**, turn on **IAM user and role access to billing information**.
3. In IAM, create the user `pog.admin` with console access and the managed policy
   `AdministratorAccess`.
4. Sign out of root for good.

Then sign in as `pog.admin` and turn on MFA for it. **Don't create access keys.** Nothing
here needs them.

## 3. Pre-bootstrap: create the state bucket and GitHub's access

GitHub Actions can't run OpenTofu until there is a bucket for its state and a role it can
use. One CloudFormation template,
[`infra/bootstrap/foundation.yaml`](../infra/bootstrap/foundation.yaml), describes both. You
deploy it in the browser, and AWS keeps track of what it created. CloudFormation
[adds no charge](https://aws.amazon.com/cloudformation/pricing/) for this.

**Check the zones first.** EKS needs two zones and
[can't use `usw1-az2`](https://docs.aws.amazon.com/eks/latest/userguide/network-reqs.html),
while newer accounts
[get only two zones in us-west-1](https://docs.aws.amazon.com/global-infrastructure/latest/regions/aws-availability-zones.html).
As `pog.admin`, open **AWS Global View**, select us-west-1 on the **Regions** tab, choose
**View details**, and read the **Zone ID** column on the **Zones** tab. It must list both
`usw1-az1` and `usw1-az3`. If it doesn't, stop: this platform can't run in us-west-1 from
this account, so choose another region before creating anything.

Then, in GitHub, set up the [`production` environment](deployments.md#how-access-works)
with its required reviewer and branch limit, but **not its secret yet**. The template's role
is an administrator, and the reviewer is what guards it.

Next, as `pog.admin`:

1. Read the template on `main`, then download it with GitHub's **Download raw file** button.
2. Open [CloudFormation in us-west-1](https://us-west-1.console.aws.amazon.com/cloudformation/home?region=us-west-1).
   Choose **Create stack → With new resources (standard)**, then **Choose an existing
   template → Upload a template file**.
3. Name the stack `pog-foundation` and keep the default parameters.
4. On the stack options page, tick the box that acknowledges IAM resources, and leave the
   rest as it is.
5. On the review page, choose **Create change set**. It should list four additions and
   nothing else: `StateBucket`, `StateBucketPolicy`, `GitHubProvider` and
   `GitHubActionsRole`. If so, execute it.
6. Wait for `CREATE_COMPLETE`. The bucket's name is on the **Outputs** tab.
7. Choose **Stack actions → Edit termination protection** and
   [enable it](https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/using-cfn-protect-stacks.html),
   so that nobody deletes the stack by accident.

If creation fails, CloudFormation removes what it had created. The reason is on the
**Events** tab. Delete the failed stack before trying again.

Finally, add the `AWS_ACCOUNT_ID` secret to the `production` environment.

**Changing the template later:** merging a change doesn't deploy it. Download the new
version and create a [change set](https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/using-cfn-updating-stacks-changesets.html)
for the `pog-foundation` stack, then review and execute it. To check that nobody has changed
the resources by hand, use **Stack actions → Detect drift**.

To remove everything, see [Tearing down](operations.md#tearing-down).

## 4. Check credits and quotas

1. Open **Billing and Cost Management → Credits**. If credits are listed, you can earn up
   to $100 more, $20 at a time, from the **Explore AWS** widget on the console home page.
   Credits last weeks at our costs, so spend no effort beyond the quick ones.
2. If the organization is an eligible startup,
   [apply for Activate](https://aws.amazon.com/startups/credits) now.
3. In the [Service Quotas console](https://us-west-1.console.aws.amazon.com/servicequotas/home/services/ec2/quotas)
   for us-west-1, look up these Amazon EC2 quotas. Each region has its own:

   | Quota | Code | The platform needs |
   | --- | --- | --- |
   | All Standard (A, C, D, H, I, M, R, T, Z) Spot Instance Requests | `L-34B43A08` | 4 |
   | Running On-Demand Standard (A, C, D, H, I, M, R, T, Z) instances | `L-1216C47A` | 2 |

   If either is lower, request an increase and wait for it before provisioning.

4. Request an increase of the Spot quota to 20 either way. The
   [prerequisites](../README.md#prerequisites) explain why.

## 5. Provision

Follow the [bootstrap steps](../README.md#bootstrap-first-time). Charges start when the
cluster is created, at about $0.17 an hour. Set `budget_alert_email` in `platform.tfvars`
so that AWS emails you before spending passes the budget.

To stop the charges after a trial run, use
[Tearing down](operations.md#tearing-down).
