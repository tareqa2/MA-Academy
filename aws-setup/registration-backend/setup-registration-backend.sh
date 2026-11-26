#!/bin/bash
# ============================================================================
# Mona AlQassim Academy — Registration form backend (Lambda + API Gateway)
# ============================================================================
# What this creates:
#   - A private S3 bucket to store registration leads (JSON + CSV)
#   - An IAM role that lets the Lambda write only to that bucket
#   - A Lambda function (from your existing lambda_function.py) that saves
#     each form submission
#   - An HTTP API Gateway in front of it, with CORS enabled for your domain
#
# Run this from the C:\ma-academy\aws-setup\registration-backend folder (where lambda_function.py lives).
# Safe to re-run: it skips/updates anything that already exists.
# ============================================================================
set -e

REGION="il-central-1"
BUCKET_NAME="mona-academy-leads"
FUNCTION_NAME="mona-academy-register"
ROLE_NAME="mona-academy-register-role"
API_NAME="mona-academy-register-api"

if [ ! -f "lambda_function.py" ]; then
  echo "ERROR: lambda_function.py not found in the current folder."
  echo "cd to C:\\ma-academy\\aws-setup\\registration-backend first, then re-run this script."
  exit 1
fi

echo "== 1/6 — S3 bucket for leads =========================================="
if aws s3api head-bucket --bucket "$BUCKET_NAME" --region "$REGION" 2>/dev/null; then
  echo "Bucket $BUCKET_NAME already exists, continuing."
else
  aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$REGION" \
    --create-bucket-configuration LocationConstraint="$REGION"
  echo "Created bucket $BUCKET_NAME"
fi

aws s3api put-public-access-block --bucket "$BUCKET_NAME" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
echo "Bucket locked to private (only you + the Lambda can read it)."

echo ""
echo "== 2/6 — IAM role for the Lambda ======================================"
cat > /tmp/mona-trust-policy.json << 'EOF'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}
EOF

if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
  echo "Role $ROLE_NAME already exists, continuing."
else
  aws iam create-role --role-name "$ROLE_NAME" \
    --assume-role-policy-document file:///tmp/mona-trust-policy.json
  echo "Created role $ROLE_NAME"
fi

aws iam attach-role-policy --role-name "$ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

cat > /tmp/mona-s3-policy.json << EOF
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:PutObject","s3:GetObject"],"Resource":"arn:aws:s3:::${BUCKET_NAME}/*"}]}
EOF
aws iam put-role-policy --role-name "$ROLE_NAME" \
  --policy-name "mona-academy-leads-s3-access" \
  --policy-document file:///tmp/mona-s3-policy.json
echo "Attached S3 write policy (scoped to just this bucket)."

echo "Waiting 10s for the IAM role to finish propagating..."
sleep 10

echo ""
echo "== 3/6 — Package and deploy the Lambda ================================"
ROLE_ARN=$(aws iam get-role --role-name "$ROLE_NAME" --query 'Role.Arn' --output text)
rm -f lambda.zip
zip -q lambda.zip lambda_function.py

if aws lambda get-function --function-name "$FUNCTION_NAME" --region "$REGION" >/dev/null 2>&1; then
  echo "Function exists, updating code + config..."
  aws lambda update-function-code --function-name "$FUNCTION_NAME" \
    --zip-file fileb://lambda.zip --region "$REGION" >/dev/null
  aws lambda wait function-updated --function-name "$FUNCTION_NAME" --region "$REGION"
  aws lambda update-function-configuration --function-name "$FUNCTION_NAME" \
    --environment "Variables={BUCKET_NAME=$BUCKET_NAME}" --region "$REGION" >/dev/null
else
  aws lambda create-function --function-name "$FUNCTION_NAME" \
    --runtime python3.12 \
    --role "$ROLE_ARN" \
    --handler lambda_function.lambda_handler \
    --zip-file fileb://lambda.zip \
    --timeout 10 \
    --environment "Variables={BUCKET_NAME=$BUCKET_NAME}" \
    --region "$REGION" >/dev/null
  echo "Created Lambda function $FUNCTION_NAME"
fi

LAMBDA_ARN=$(aws lambda get-function --function-name "$FUNCTION_NAME" --region "$REGION" --query 'Configuration.FunctionArn' --output text)

echo ""
echo "== 4/6 — HTTP API Gateway (with CORS) ================================="
API_ID=$(aws apigatewayv2 get-apis --region "$REGION" \
  --query "Items[?Name=='${API_NAME}'].ApiId" --output text)

if [ -z "$API_ID" ] || [ "$API_ID" == "None" ]; then
  API_ID=$(aws apigatewayv2 create-api --name "$API_NAME" \
    --protocol-type HTTP \
    --cors-configuration 'AllowOrigins=https://ma-academy.co.il,https://www.ma-academy.co.il,AllowMethods=POST,OPTIONS,AllowHeaders=Content-Type' \
    --region "$REGION" --query 'ApiId' --output text)
  echo "Created API $API_ID"
else
  echo "API $API_ID already exists, continuing."
fi

INTEGRATION_ID=$(aws apigatewayv2 get-integrations --api-id "$API_ID" --region "$REGION" \
  --query "Items[?IntegrationUri=='${LAMBDA_ARN}'].IntegrationId" --output text)

if [ -z "$INTEGRATION_ID" ] || [ "$INTEGRATION_ID" == "None" ]; then
  INTEGRATION_ID=$(aws apigatewayv2 create-integration --api-id "$API_ID" \
    --integration-type AWS_PROXY \
    --integration-uri "$LAMBDA_ARN" \
    --payload-format-version "2.0" \
    --region "$REGION" --query 'IntegrationId' --output text)
  echo "Created integration $INTEGRATION_ID"
fi

ROUTE_EXISTS=$(aws apigatewayv2 get-routes --api-id "$API_ID" --region "$REGION" \
  --query "Items[?RouteKey=='POST /register'].RouteId" --output text)
if [ -z "$ROUTE_EXISTS" ] || [ "$ROUTE_EXISTS" == "None" ]; then
  aws apigatewayv2 create-route --api-id "$API_ID" \
    --route-key "POST /register" \
    --target "integrations/$INTEGRATION_ID" \
    --region "$REGION" >/dev/null
  echo "Created route POST /register"
fi

aws apigatewayv2 get-stage --api-id "$API_ID" --stage-name '$default' --region "$REGION" >/dev/null 2>&1 || \
  aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy --region "$REGION" >/dev/null

echo ""
echo "== 5/6 — Let API Gateway invoke the Lambda ============================"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
aws lambda add-permission --function-name "$FUNCTION_NAME" \
  --statement-id "apigateway-register-invoke" \
  --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com \
  --source-arn "arn:aws:execute-api:${REGION}:${ACCOUNT_ID}:${API_ID}/*/*/register" \
  --region "$REGION" >/dev/null 2>&1 || echo "Permission already set, continuing."

INVOKE_URL="https://${API_ID}.execute-api.${REGION}.amazonaws.com/register"

echo ""
echo "== 6/6 — Done =========================================================="
echo ""
echo "Registration endpoint is live:"
echo "  $INVOKE_URL"
echo ""
echo "Leads bucket: s3://$BUCKET_NAME/registrations/"
echo ""
echo "NEXT STEP: send this URL back to Claude so it can update the form on"
echo "the site to POST to this address instead of the old relative /register,"
echo "then re-sync + invalidate CloudFront."
