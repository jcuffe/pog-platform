# Working in this repository

## First-party sources are required

Facts about vendors and their products (pricing, quotas, limits, supported
features, version support dates, API behaviour) must come from the vendor's own
documentation, pricing data or source code.

If a first-party source you need can't be reached or doesn't answer the
question:

1. **Stop.** Don't substitute third-party articles, price trackers, forum posts
   or memory, even with a caveat.
2. **Tell the user** which source failed, the exact error, and the likely cause:
   permissions on our side (such as the session's network allowlist), an outage,
   or a problem on the vendor's side.
3. **Work out the fix with the user** before continuing anything that depends on
   that fact. Unrelated work can carry on.

Link the first-party source next to each such fact in documentation and
summaries.

### AWS sources

- Documentation: `https://docs.aws.amazon.com`
- Prices (public, no credentials):
  `https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<service>/current/<region>/index.json`,
  where `<service>` is for example `AmazonEKS`, `AmazonEC2`, `AWSELB` or
  `AmazonVPC`. The `AmazonEC2` file is very large, so stream `index.csv` and
  filter it.
  The `us-east-1` in the host name is where AWS hosts the price files for every
  region, so keep it. `<region>` is ours: `us-west-1`.
- Live Spot prices, as loaded by AWS's Spot pricing page:
  `https://website.spot.ec2.aws.a2z.com/spot.json`
  (`spot-price.s3.amazonaws.com/spot.js` is stale: last updated May 2024.)
