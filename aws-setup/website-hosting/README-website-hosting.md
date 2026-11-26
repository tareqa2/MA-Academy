# MA-academy website hosting — S3 + CloudFront + Route53

What this sets up: your static HTML site (`index.html` + the other pages) served over HTTPS
at `ma-academy.co.il` and `www.ma-academy.co.il`, with no server to manage or pay for while idle.
At ~3-5 visits/day this should cost roughly **$0.50-1/month** (the Route53 hosted zone fee is
the only fixed cost — S3 storage and CloudFront requests at this volume are effectively free,
covered by the AWS free tier if your account is under 12 months old, and pennies either way).

Why not the EC2 instance you already had the Elastic IP on: a running EC2 instance costs
money whether anyone visits or not (~$6-9/month for a small instance once free tier lapses,
plus storage), and it's a server you're responsible for patching. For a static HTML page,
S3 + CloudFront is cheaper and there's nothing to maintain.

## 0. Before you start: don't use your AWS root account

Log in to the AWS Console with root only to create an IAM user for yourself (with
`AdministratorAccess` for this one-time setup), turn on MFA on both, then do everything
below with the IAM user. Root should only ever be used for account/billing-level actions.

Then run `aws configure` with that IAM user's access key so the AWS CLI is authenticated.

## 1. Edit and run Part 1

Open `setup-website-part1.sh` and check the top block — `BUCKET_NAME` must be globally
unique across *all* AWS accounts, so if `ma-academy-static-site` is taken, change it to
something like `ma-academy-static-site-<yourname>`.

```bash
chmod +x setup-website-part1.sh
./setup-website-part1.sh
```

This creates the S3 bucket, uploads your site files, requests a free HTTPS certificate,
creates a Route53 hosted zone, and adds the certificate's DNS validation record into it.
At the end it prints **4 nameserver values**.

## 2. Switch nameservers at Star

Log in to your Star Network account (where `ma-academy.co.il` is registered), find the
DNS/nameserver settings for the domain, and replace whatever nameservers are there now
with the 4 values Part 1 printed. This hands DNS control to Route53.

This is the one step that isn't automated — Star doesn't offer an API for this, so it has
to be done by hand in their panel.

⚠️ Until you do this, the certificate can't validate and nothing below will work.

## 3. Wait for propagation

Nameserver changes for `.il` domains can take anywhere from a few minutes to ~24 hours to
propagate. You can check progress with:

```bash
dig NS ma-academy.co.il
```

Once that shows the Route53 nameservers (not Star's), the certificate should validate
within minutes.

## 4. Run Part 2

```bash
chmod +x setup-website-part2.sh
./setup-website-part2.sh
```

This waits for the certificate to be issued (polls for up to ~10 minutes; if DNS hasn't
propagated yet, just re-run it later), then creates the CloudFront distribution, locks the
S3 bucket so only CloudFront can read it, and adds the final DNS records pointing
`ma-academy.co.il` and `www.ma-academy.co.il` at CloudFront.

CloudFront then takes 5-15 minutes to finish deploying to all edge locations. After that,
`https://ma-academy.co.il` and `https://www.ma-academy.co.il` will serve the site.

## Updating the site later

Any time you change the HTML files, re-sync them:

```bash
aws s3 sync ../../site/ s3://ma-academy-static-site/ --delete
```

Then invalidate the CloudFront cache so visitors see the update immediately instead of
waiting for the cache to expire:

```bash
aws cloudfront create-invalidation --distribution-id E3HR5TX2GPKKMC --paths "/*"
```

(`<DIST_ID>` was printed by Part 2 — or find it with `aws cloudfront list-distributions
--query "DistributionList.Items[].{Id:Id,Domain:Aliases.Items}"`.)

## Notes

- Both scripts are safe to re-run — they skip anything that already exists.
- This is a separate setup from `setup-aws-content-bucket.sh` in the parent folder, which is
  for your team's shared photo/video storage bucket, not the website.
- If you ever want to add a contact form or anything server-side, that's a bigger change
  (you'd need a small backend — Lambda is the usual low-cost option) rather than something
  this static setup supports.


**CloudFront Distribution ID:** `E3HR5TX2GPKKMC` (ma-academy.co.il)
