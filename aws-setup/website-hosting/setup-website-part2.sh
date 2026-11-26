#!/usr/bin/env bash
# MA-academy website — Part 2: CloudFront (HTTPS + CDN) + final Route53 records
# Only run this AFTER:
#   1. setup-website-part1.sh has completed
#   2. You've switched nameservers at Star to the Route53 NS values it printed
#   3. The ACM certificate shows status ISSUED (this script waits/checks for you)
set -euo pipefail

STATE_FILE="./.deploy-state"
if [ ! -f "$STATE_FILE" ]; then
  echo "Can't find $STATE_FILE — run setup-website-part1.sh first."
  exit 1
fi
source "$STATE_FILE"

echo "Using saved settings: bucket=$BUCKET_NAME domain=$DOMAIN zone=$ZONE_ID"

echo ""
echo "1. Checking certificate status (will wait up to ~10 minutes if still validating)"
for i in $(seq 1 40); do
  STATUS=$(aws acm describe-certificate --certificate-arn "$CERT_ARN" --region "$AWS_REGION" \
    --query "Certificate.Status" --output text)
  echo "   status: $STATUS"
  if [ "$STATUS" == "ISSUED" ]; then
    break
  fi
  if [ "$STATUS" == "FAILED" ]; then
    echo "Certificate validation FAILED. Check that nameservers were switched at Star and DNS has propagated."
    exit 1
  fi
  sleep 15
done
if [ "$STATUS" != "ISSUED" ]; then
  echo "Certificate still not issued after waiting. Re-run this script later — DNS (especially .il) can take longer to propagate."
  exit 1
fi

echo "2. Creating CloudFront Origin Access Control"
OAC_ID=$(aws cloudfront create-origin-access-control \
  --origin-access-control-config '{
    "Name": "ma-academy-oac",
    "SigningProtocol": "sigv4",
    "SigningBehavior": "always",
    "OriginAccessControlOriginType": "s3"
  }' --query "OriginAccessControl.Id" --output text 2>/dev/null || \
  aws cloudfront list-origin-access-controls --query "OriginAccessControlList.Items[?Name=='ma-academy-oac'].Id" --output text)
echo "   OAC ID: $OAC_ID"

BUCKET_DOMAIN="${BUCKET_NAME}.s3.${AWS_REGION}.amazonaws.com"

echo "3. Creating CloudFront distribution (this takes a few minutes to deploy globally)"
DIST_CONFIG="/tmp/ma-dist-config.json"
cat > "$DIST_CONFIG" <<EOF
{
  "CallerReference": "ma-academy-$(date +%s)",
  "Aliases": {"Quantity": 2, "Items": ["$DOMAIN", "$WWW_DOMAIN"]},
  "DefaultRootObject": "index.html",
  "Origins": {
    "Quantity": 1,
    "Items": [{
      "Id": "ma-academy-s3-origin",
      "DomainName": "$BUCKET_DOMAIN",
      "OriginAccessControlId": "$OAC_ID",
      "S3OriginConfig": {"OriginAccessIdentity": ""}
    }]
  },
  "DefaultCacheBehavior": {
    "TargetOriginId": "ma-academy-s3-origin",
    "ViewerProtocolPolicy": "redirect-to-https",
    "AllowedMethods": {"Quantity": 2, "Items": ["GET", "HEAD"]},
    "CachePolicyId": "658327ea-f89d-4fab-a63d-7e88639e58f6"
  },
  "Comment": "MA-academy static site",
  "Enabled": true,
  "ViewerCertificate": {
    "ACMCertificateArn": "$CERT_ARN",
    "SSLSupportMethod": "sni-only",
    "MinimumProtocolVersion": "TLSv1.2_2021"
  }
}
EOF
DIST_JSON=$(aws cloudfront create-distribution --distribution-config "file://$DIST_CONFIG")
DIST_ID=$(echo "$DIST_JSON" | python3 -c "import sys,json; print(json.load(sys.stdin)['Distribution']['Id'])")
DIST_ARN=$(echo "$DIST_JSON" | python3 -c "import sys,json; print(json.load(sys.stdin)['Distribution']['ARN'])")
DIST_DOMAIN=$(echo "$DIST_JSON" | python3 -c "import sys,json; print(json.load(sys.stdin)['Distribution']['DomainName'])")
echo "   Distribution ID: $DIST_ID"
echo "   Distribution domain: $DIST_DOMAIN"

echo "4. Locking the S3 bucket down to only this CloudFront distribution"
BUCKET_POLICY="/tmp/ma-bucket-policy.json"
cat > "$BUCKET_POLICY" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Sid": "AllowCloudFrontServicePrincipal",
    "Effect": "Allow",
    "Principal": {"Service": "cloudfront.amazonaws.com"},
    "Action": "s3:GetObject",
    "Resource": "arn:aws:s3:::${BUCKET_NAME}/*",
    "Condition": {"StringEquals": {"AWS:SourceArn": "$DIST_ARN"}}
  }]
}
EOF
aws s3api put-bucket-policy --bucket "$BUCKET_NAME" --policy "file://$BUCKET_POLICY"

echo "5. Adding Route53 alias records for $DOMAIN and $WWW_DOMAIN -> CloudFront"
ALIAS_BATCH="/tmp/ma-alias-records.json"
cat > "$ALIAS_BATCH" <<EOF
{
  "Changes": [
    {
      "Action": "UPSERT",
      "ResourceRecordSet": {
        "Name": "$DOMAIN",
        "Type": "A",
        "AliasTarget": {
          "HostedZoneId": "Z2FDTNDATAQYW2",
          "DNSName": "$DIST_DOMAIN",
          "EvaluateTargetHealth": false
        }
      }
    },
    {
      "Action": "UPSERT",
      "ResourceRecordSet": {
        "Name": "$WWW_DOMAIN",
        "Type": "A",
        "AliasTarget": {
          "HostedZoneId": "Z2FDTNDATAQYW2",
          "DNSName": "$DIST_DOMAIN",
          "EvaluateTargetHealth": false
        }
      }
    }
  ]
}
EOF
aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch "file://$ALIAS_BATCH"

echo ""
echo "===================== DONE ====================="
echo "CloudFront is now deploying (takes 5-15 min to reach every edge location)."
echo "Once that finishes and DNS has propagated, https://$DOMAIN and https://$WWW_DOMAIN will serve the site."
echo "Check distribution status any time with:"
echo "  aws cloudfront get-distribution --id $DIST_ID --query 'Distribution.Status'"
echo "=================================================="
