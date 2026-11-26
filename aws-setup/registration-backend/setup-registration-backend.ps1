# ============================================================================
# Mona AlQassim Academy - Registration form backend (Lambda + API Gateway)
# Run this in PowerShell (not cmd, not bash) from C:\ma-academy\aws-setup\registration-backend
# Safe to re-run: it skips/updates anything that already exists.
# ============================================================================

$REGION = "il-central-1"
$BUCKET_NAME = "mona-academy-leads"
$FUNCTION_NAME = "mona-academy-register"
$ROLE_NAME = "mona-academy-register-role"
$API_NAME = "mona-academy-register-api"

if (-not (Test-Path "lambda_function.py")) {
    Write-Host "ERROR: lambda_function.py not found in the current folder."
    Write-Host "cd to C:\ma-academy\aws-setup\registration-backend first, then re-run this script."
    exit 1
}

Write-Host "== 1/6 - S3 bucket for leads =========================================="
aws s3api head-bucket --bucket $BUCKET_NAME --region $REGION 2>$null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Bucket $BUCKET_NAME already exists, continuing."
} else {
    aws s3api create-bucket --bucket $BUCKET_NAME --region $REGION --create-bucket-configuration LocationConstraint=$REGION
    Write-Host "Created bucket $BUCKET_NAME"
}

aws s3api put-public-access-block --bucket $BUCKET_NAME --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
Write-Host "Bucket locked to private (only you + the Lambda can read it)."

Write-Host ""
Write-Host "== 2/6 - IAM role for the Lambda ======================================"
$trustPolicy = '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
Set-Content -Path "$env:TEMP\mona-trust-policy.json" -Value $trustPolicy -NoNewline -Encoding ascii

aws iam get-role --role-name $ROLE_NAME 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Role $ROLE_NAME already exists, continuing."
} else {
    aws iam create-role --role-name $ROLE_NAME --assume-role-policy-document "file://$env:TEMP\mona-trust-policy.json"
    Write-Host "Created role $ROLE_NAME"
}

aws iam attach-role-policy --role-name $ROLE_NAME --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

$s3Policy = '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:PutObject","s3:GetObject"],"Resource":"arn:aws:s3:::' + $BUCKET_NAME + '/*"}]}'
Set-Content -Path "$env:TEMP\mona-s3-policy.json" -Value $s3Policy -NoNewline -Encoding ascii
aws iam put-role-policy --role-name $ROLE_NAME --policy-name "mona-academy-leads-s3-access" --policy-document "file://$env:TEMP\mona-s3-policy.json"
Write-Host "Attached S3 write policy (scoped to just this bucket)."

Write-Host "Waiting 10s for the IAM role to finish propagating..."
Start-Sleep -Seconds 10

Write-Host ""
Write-Host "== 3/6 - Package and deploy the Lambda ================================"
$ROLE_ARN = aws iam get-role --role-name $ROLE_NAME --query "Role.Arn" --output text
if (Test-Path "lambda.zip") { Remove-Item "lambda.zip" }
Compress-Archive -Path "lambda_function.py" -DestinationPath "lambda.zip"

aws lambda get-function --function-name $FUNCTION_NAME --region $REGION 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "Function exists, updating code + config..."
    aws lambda update-function-code --function-name $FUNCTION_NAME --zip-file "fileb://lambda.zip" --region $REGION | Out-Null
    aws lambda wait function-updated --function-name $FUNCTION_NAME --region $REGION
    aws lambda update-function-configuration --function-name $FUNCTION_NAME --environment "Variables={BUCKET_NAME=$BUCKET_NAME}" --region $REGION | Out-Null
} else {
    aws lambda create-function --function-name $FUNCTION_NAME --runtime python3.12 --role $ROLE_ARN --handler lambda_function.lambda_handler --zip-file "fileb://lambda.zip" --timeout 10 --environment "Variables={BUCKET_NAME=$BUCKET_NAME}" --region $REGION | Out-Null
    Write-Host "Created Lambda function $FUNCTION_NAME"
}

$LAMBDA_ARN = aws lambda get-function --function-name $FUNCTION_NAME --region $REGION --query "Configuration.FunctionArn" --output text

Write-Host ""
Write-Host "== 4/6 - HTTP API Gateway (with CORS) ================================="
$API_ID = aws apigatewayv2 get-apis --region $REGION --query "Items[?Name=='$API_NAME'].ApiId" --output text

if ([string]::IsNullOrWhiteSpace($API_ID) -or $API_ID -eq "None") {
    $API_ID = aws apigatewayv2 create-api --name $API_NAME --protocol-type HTTP --cors-configuration "AllowOrigins=https://ma-academy.co.il,https://www.ma-academy.co.il,AllowMethods=POST,OPTIONS,AllowHeaders=Content-Type" --region $REGION --query "ApiId" --output text
    Write-Host "Created API $API_ID"
} else {
    Write-Host "API $API_ID already exists, continuing."
}

$INTEGRATION_ID = aws apigatewayv2 get-integrations --api-id $API_ID --region $REGION --query "Items[?IntegrationUri=='$LAMBDA_ARN'].IntegrationId" --output text

if ([string]::IsNullOrWhiteSpace($INTEGRATION_ID) -or $INTEGRATION_ID -eq "None") {
    $INTEGRATION_ID = aws apigatewayv2 create-integration --api-id $API_ID --integration-type AWS_PROXY --integration-uri $LAMBDA_ARN --payload-format-version "2.0" --region $REGION --query "IntegrationId" --output text
    Write-Host "Created integration $INTEGRATION_ID"
}

$ROUTE_EXISTS = aws apigatewayv2 get-routes --api-id $API_ID --region $REGION --query "Items[?RouteKey=='POST /register'].RouteId" --output text
if ([string]::IsNullOrWhiteSpace($ROUTE_EXISTS) -or $ROUTE_EXISTS -eq "None") {
    aws apigatewayv2 create-route --api-id $API_ID --route-key "POST /register" --target "integrations/$INTEGRATION_ID" --region $REGION | Out-Null
    Write-Host "Created route POST /register"
}

aws apigatewayv2 get-stage --api-id $API_ID --stage-name '$default' --region $REGION 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    aws apigatewayv2 create-stage --api-id $API_ID --stage-name '$default' --auto-deploy --region $REGION | Out-Null
}

Write-Host ""
Write-Host "== 5/6 - Let API Gateway invoke the Lambda ============================"
$ACCOUNT_ID = aws sts get-caller-identity --query "Account" --output text
aws lambda add-permission --function-name $FUNCTION_NAME --statement-id "apigateway-register-invoke" --action lambda:InvokeFunction --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:${REGION}:${ACCOUNT_ID}:${API_ID}/*/*/register" --region $REGION 2>$null | Out-Null

$INVOKE_URL = "https://$API_ID.execute-api.$REGION.amazonaws.com/register"

Write-Host ""
Write-Host "== 6/6 - Done =========================================================="
Write-Host ""
Write-Host "Registration endpoint is live:"
Write-Host "  $INVOKE_URL"
Write-Host ""
Write-Host "Leads bucket: s3://$BUCKET_NAME/registrations/"
Write-Host ""
Write-Host "NEXT STEP: send this URL back to Claude so it can update the form on"
Write-Host "the site to POST to this address instead of the old relative /register,"
Write-Host "then re-sync + invalidate CloudFront."
