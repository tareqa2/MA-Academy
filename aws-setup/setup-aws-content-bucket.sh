#!/usr/bin/env bash
# MA-acdamy: shared content bucket + team access setup
# Run this from a machine with AWS CLI installed and configured
# (aws configure) using an account/role that has IAM admin rights.
set -euo pipefail

# ====================== EDIT THESE FIRST ======================
BUCKET_NAME="ma-acdamy-content-2026"     # must be globally unique across ALL AWS accounts
AWS_REGION="us-east-1"
ADMIN_USERNAME="tareq-admin"             # you — the only one who can delete
EDITOR_USERNAMES=("developer1" "marketing1" "marketing2")  # the other 3 people
# ================================================================

echo "Using AWS identity:"
aws sts get-caller-identity
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

echo ""
echo "1. Creating bucket: $BUCKET_NAME ($AWS_REGION)"
if [ "$AWS_REGION" == "us-east-1" ]; then
  aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$AWS_REGION"
else
  aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$AWS_REGION" \
    --create-bucket-configuration LocationConstraint="$AWS_REGION"
fi

echo "2. Blocking all public access (private bucket)"
aws s3api put-public-access-block --bucket "$BUCKET_NAME" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

echo "3. Enabling versioning (recovers files if someone accidentally overwrites them)"
aws s3api put-bucket-versioning --bucket "$BUCKET_NAME" \
  --versioning-configuration Status=Enabled

echo "4. Enabling default encryption"
aws s3api put-bucket-encryption --bucket "$BUCKET_NAME" \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

echo "5. Creating IAM policy: editors (upload, download, create folders — no delete)"
cat > /tmp/ma-editor-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ListBucket",
      "Effect": "Allow",
      "Action": ["s3:ListBucket"],
      "Resource": "arn:aws:s3:::${BUCKET_NAME}"
    },
    {
      "Sid": "UploadDownload",
      "Effect": "Allow",
      "Action": [
        "s3:GetObject",
        "s3:PutObject",
        "s3:AbortMultipartUpload",
        "s3:ListMultipartUploadParts"
      ],
      "Resource": "arn:aws:s3:::${BUCKET_NAME}/*"
    }
  ]
}
EOF
aws iam create-policy --policy-name MA-Academy-ContentEditor \
  --policy-document file:///tmp/ma-editor-policy.json 2>/dev/null || echo "   (policy already exists, skipping)"

echo "6. Creating IAM policy: admin (full control, including delete)"
cat > /tmp/ma-admin-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "FullBucketAccess",
      "Effect": "Allow",
      "Action": "s3:*",
      "Resource": [
        "arn:aws:s3:::${BUCKET_NAME}",
        "arn:aws:s3:::${BUCKET_NAME}/*"
      ]
    }
  ]
}
EOF
aws iam create-policy --policy-name MA-Academy-ContentAdmin \
  --policy-document file:///tmp/ma-admin-policy.json 2>/dev/null || echo "   (policy already exists, skipping)"

EDITOR_POLICY_ARN="arn:aws:iam::${ACCOUNT_ID}:policy/MA-Academy-ContentEditor"
ADMIN_POLICY_ARN="arn:aws:iam::${ACCOUNT_ID}:policy/MA-Academy-ContentAdmin"

echo "7. Creating IAM groups and attaching policies"
aws iam create-group --group-name ma-academy-editors 2>/dev/null || true
aws iam create-group --group-name ma-academy-admins 2>/dev/null || true
aws iam attach-group-policy --group-name ma-academy-editors --policy-arn "$EDITOR_POLICY_ARN"
aws iam attach-group-policy --group-name ma-academy-admins --policy-arn "$ADMIN_POLICY_ARN"

gen_password() { echo "$(openssl rand -base64 12 | tr -d '=+/')Aa1!"; }

echo "8. Creating admin user: $ADMIN_USERNAME"
aws iam create-user --user-name "$ADMIN_USERNAME" 2>/dev/null || true
ADMIN_TEMP_PW="$(gen_password)"
aws iam create-login-profile --user-name "$ADMIN_USERNAME" \
  --password "$ADMIN_TEMP_PW" --password-reset-required 2>/dev/null || echo "   (login profile already exists, skipping)"
aws iam add-user-to-group --user-name "$ADMIN_USERNAME" --group-name ma-academy-admins

echo "9. Creating editor users: ${EDITOR_USERNAMES[*]}"
declare -A EDITOR_PASSWORDS
for USER in "${EDITOR_USERNAMES[@]}"; do
  aws iam create-user --user-name "$USER" 2>/dev/null || true
  PW="$(gen_password)"
  aws iam create-login-profile --user-name "$USER" \
    --password "$PW" --password-reset-required 2>/dev/null || echo "   ($USER login profile already exists, skipping)"
  aws iam add-user-to-group --user-name "$USER" --group-name ma-academy-editors
  EDITOR_PASSWORDS["$USER"]="$PW"
done

echo ""
echo "===================== DONE ====================="
echo "Bucket:      $BUCKET_NAME"
echo "Console URL: https://${ACCOUNT_ID}.signin.aws.amazon.com/console"
echo ""
echo "Admin  | $ADMIN_USERNAME | temp password: $ADMIN_TEMP_PW"
for USER in "${EDITOR_USERNAMES[@]}"; do
  echo "Editor | $USER | temp password: ${EDITOR_PASSWORDS[$USER]}"
done
echo ""
echo "Save these passwords now — this is the only time they're shown."
echo "Everyone will be forced to set a new password on first login."
echo "=================================================="
