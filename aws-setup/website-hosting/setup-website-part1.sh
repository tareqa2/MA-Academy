#!/usr/bin/env bash
# MA-academy website — Part 1: S3 bucket + upload site + request HTTPS cert + Route53 zone
# Run from a machine with AWS CLI v2 installed and configured (aws configure),
# using an account/role with admin rights (only needed for this one-time setup).
set -euo pipefail

# ====================== EDIT THESE FIRST ======================
BUCKET_NAME="ma-academy-static-site"     # must be globally unique across ALL AWS accounts
AWS_REGION="us-east-1"                   # must stay us-east-1: ACM certs for CloudFront only work in this region
DOMAIN="ma-academy.co.il"
WWW_DOMAIN="www.ma-academy.co.il"
SITE_DIR="../../site/"                   # the site/ folder: index.html, courses/, basma-center/ (relative to this script)
STATE_FILE="./.deploy-state"
# ================================================================

echo "Using AWS identity:"
aws sts get-caller-identity
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo ""
echo "1. Creating bucket: $BUCKET_NAME ($AWS_REGION)"
if aws s3api head-bucket --bucket "$BUCKET_NAME" 2>/dev/null; then
  echo "   (bucket already exists, skipping create)"
else
  aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$AWS_REGION"
fi

echo "2. Blocking all public access (CloudFront will read via Origin Access Control, not public S3)"
aws s3api put-public-access-block --bucket "$BUCKET_NAME" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

echo "3. Uploading site files from $SITE_DIR"
aws s3 sync "$SITE_DIR" "s3://${BUCKET_NAME}/" \
  --exclude "aws-setup/*" \
  --exclude ".git/*" \
  --delete

echo "4. Requesting free HTTPS certificate for $DOMAIN + $WWW_DOMAIN (DNS validation)"
CERT_ARN=$(aws acm request-certificate \
  --domain-name "$DOMAIN" \
  --subject-alternative-names "$WWW_DOMAIN" \
  --validation-method DNS \
  --region "$AWS_REGION" \
  --query CertificateArn --output text)
echo "   Certificate ARN: $CERT_ARN"

echo "5. Creating Route53 hosted zone for $DOMAIN"
EXISTING_ZONE=$(aws route53 list-hosted-zones-by-name --dns-name "$DOMAIN" \
  --query "HostedZones[?Name=='${DOMAIN}.'].Id" --output text)
if [ -n "$EXISTING_ZONE" ]; then
  ZONE_ID="${EXISTING_ZONE#/hostedzone/}"
  echo "   (hosted zone already exists, reusing: $ZONE_ID)"
else
  ZONE_ID=$(aws route53 create-hosted-zone \
    --name "$DOMAIN" \
    --caller-reference "ma-academy-$(date +%s)" \
    --query 'HostedZone.Id' --output text)
  ZONE_ID="${ZONE_ID#/hostedzone/}"
  echo "   Created hosted zone: $ZONE_ID"
fi

echo "6. Waiting for ACM to publish the DNS validation record (usually a few seconds)..."
for i in $(seq 1 15); do
  RECORD_NAME=$(aws acm describe-certificate --certificate-arn "$CERT_ARN" --region "$AWS_REGION" \
    --query "Certificate.DomainValidationOptions[0].ResourceRecord.Name" --output text 2>/dev/null || echo "")
  if [ -n "$RECORD_NAME" ] && [ "$RECORD_NAME" != "None" ]; then
    break
  fi
  sleep 3
done

echo "7. Adding the validation CNAME record(s) into the Route53 zone"
CHANGES="[]"
COUNT=$(aws acm describe-certificate --certificate-arn "$CERT_ARN" --region "$AWS_REGION" \
  --query "length(Certificate.DomainValidationOptions)" --output text)
BATCH_FILE="/tmp/ma-validation-records.json"
echo '{"Changes":[' > "$BATCH_FILE"
for i in $(seq 0 $((COUNT - 1))); do
  RNAME=$(aws acm describe-certificate --certificate-arn "$CERT_ARN" --region "$AWS_REGION" \
    --query "Certificate.DomainValidationOptions[$i].ResourceRecord.Name" --output text)
  RVALUE=$(aws acm describe-certificate --certificate-arn "$CERT_ARN" --region "$AWS_REGION" \
    --query "Certificate.DomainValidationOptions[$i].ResourceRecord.Value" --output text)
  if [ "$i" -gt 0 ]; then echo "," >> "$BATCH_FILE"; fi
  cat >> "$BATCH_FILE" <<EOF
{
  "Action": "UPSERT",
  "ResourceRecordSet": {
    "Name": "$RNAME",
    "Type": "CNAME",
    "TTL": 300,
    "ResourceRecords": [{"Value": "$RVALUE"}]
  }
}
EOF
done
echo ']}' >> "$BATCH_FILE"
aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch "file://$BATCH_FILE"

echo "8. Saving state for part 2"
cat > "$STATE_FILE" <<EOF
BUCKET_NAME=$BUCKET_NAME
AWS_REGION=$AWS_REGION
DOMAIN=$DOMAIN
WWW_DOMAIN=$WWW_DOMAIN
CERT_ARN=$CERT_ARN
ZONE_ID=$ZONE_ID
ACCOUNT_ID=$ACCOUNT_ID
EOF

echo ""
echo "===================== NEXT STEP (do this now) ====================="
echo "Go to your Star Network / PublicDomainRegistry panel for $DOMAIN and change"
echo "the nameservers to these (the Route53 hosted zone's NS records):"
echo ""
aws route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID" \
  --query "ResourceRecordSets[?Type=='NS'].ResourceRecords[].Value" --output text | tr '\t' '\n'
echo ""
echo "After you switch nameservers at Star, DNS propagation + certificate"
echo "validation can take anywhere from a few minutes to ~24h (ccTLD, so be patient)."
echo "Once it's done, run setup-website-part2.sh to finish (CloudFront + final DNS records)."
echo "======================================================================"
