#!/usr/bin/env bash
# أكاديمية منى القاسم — بوابة الإدارة / الأساتذة / الطلاب
# ينشئ (أو يحدّث) كل شيء: Cognito منفصل للأكاديمية + DynamoDB + S3 للملفات + Lambda + API Gateway
# ويكتب site/portal/js/portal-config.js تلقائيًا.
#
# من Git Bash:
#   cd /c/ma-academy/aws-setup/academy-portal && ./setup-academy-portal.sh
# آمن لإعادة التشغيل (يحدّث كود Lambda في كل مرة).
set -euo pipefail
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*" PYTHONUTF8=1 PYTHONIOENCODING=utf-8
# aws.exe على Windows يقرأ ملفات file:// بترميز Windows — النص العربي في ملفات JSON يحتاج UTF-8
export AWS_CLI_FILE_ENCODING=UTF-8

# ====================== عدّل هذا القسم أولًا ======================
# حسابات الإدارة (كل بريد جديد يصله بريد بكلمة مرور مؤقتة). باقي الحسابات تُنشأ من لوحة الإدارة.
# الصيغة: "البريد|الاسم"
ADMINS=("elyatareq@gmail.com|طارق عليان" "child6917@gmail.com|منى القاسم")
AWS_REGION="us-east-1"
PREFIX="ma-portal"
SITE_URL="https://ma-academy.co.il"
SITE_URL_WWW="https://www.ma-academy.co.il"
# التسجيلات من نموذج الموقع (موجودة مسبقًا — قراءة فقط) + جدول متابعتها
LEADS_BUCKET="mona-academy-leads"
LEADS_REGION="il-central-1"
LEAD_STATUS_TABLE="academy-lead-status"
# ====================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="$SCRIPT_DIR/.academy-portal-state"
BUILD="$SCRIPT_DIR/.build"; mkdir -p "$BUILD"
win () { cygpath -m "$1" 2>/dev/null || echo "$1"; }   # aws.exe لا يفهم /c/...
[ -f "$STATE" ] && source "$STATE"

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
TABLE="${PREFIX}"
FILES_BUCKET="${PREFIX}-files-${ACCOUNT_ID}"
FN="${PREFIX}-api"
ROLE="${PREFIX}-lambda-role"
echo "الحساب: $ACCOUNT_ID | المنطقة: $AWS_REGION"

# ---------------------------------------------------------------
echo ""; echo "1. Cognito (نظام دخول الأكاديمية — منفصل عن بسمه)"
if [ -z "${POOL_ID:-}" ]; then
  # بريد الدعوة: من info@ma-academy.co.il إن كان SES جاهزًا للإنتاج، وإلا من بريد Cognito الافتراضي
  EMAIL_CFG='"EmailConfiguration": {"EmailSendingAccount": "COGNITO_DEFAULT"},'
  SES_PROD=$(aws sesv2 get-account --region "$AWS_REGION" --query ProductionAccessEnabled --output text 2>/dev/null || echo False)
  SES_OK=$(aws sesv2 get-email-identity --email-identity ma-academy.co.il --region "$AWS_REGION" --query VerifiedForSendingStatus --output text 2>/dev/null || echo False)
  if [ "$SES_PROD" == "True" ] && [ "$SES_OK" == "True" ]; then
    EMAIL_CFG="\"EmailConfiguration\": {\"EmailSendingAccount\": \"DEVELOPER\", \"SourceArn\": \"arn:aws:ses:${AWS_REGION}:${ACCOUNT_ID}:identity/ma-academy.co.il\", \"From\": \"Mona AlQassim Academy <info@ma-academy.co.il>\"},"
    echo "   البريد سيُرسل من info@ma-academy.co.il (SES)"
  else
    echo "   البريد سيُرسل من بريد Cognito الافتراضي (SES ليس في وضع الإنتاج بعد)"
  fi
  cat > "$BUILD/pool.json" <<EOF
{
  "PoolName": "ma-academy-portal",
  "UsernameConfiguration": {"CaseSensitive": false},
  "AutoVerifiedAttributes": ["email"],
  "Policies": {"PasswordPolicy": {"MinimumLength": 8, "RequireNumbers": true, "RequireUppercase": false,
    "RequireLowercase": false, "RequireSymbols": false, "TemporaryPasswordValidityDays": 7}},
  "AccountRecoverySetting": {"RecoveryMechanisms": [{"Priority": 1, "Name": "verified_email"}]},
  ${EMAIL_CFG}
  "AdminCreateUserConfig": {
    "AllowAdminCreateUserOnly": true,
    "InviteMessageTemplate": {
      "EmailSubject": "حسابكم في بوابة أكاديمية منى القاسم",
      "EmailMessage": "<div dir='rtl' style='font-family:Arial,sans-serif;font-size:15px;line-height:1.8'>أهلًا بكم،<br><br>أُنشئ لكم حساب في بوابة <b>أكاديمية منى القاسم</b>.<br><br>البريد الإلكتروني: <b>{username}</b><br>كلمة المرور المؤقتة: <b style='font-size:18px'>{####}</b><br><br>للدخول: <a href='${SITE_URL}/portal/login.html'>${SITE_URL}/portal/login.html</a><br><br>عند الدخول الأول ستختارون كلمة مرور خاصة بكم. كلمة المرور المؤقتة صالحة 7 أيام.<br><br>مع التحية،<br>طاقم أكاديمية منى القاسم</div>"
    }
  },
  "VerificationMessageTemplate": {
    "DefaultEmailOption": "CONFIRM_WITH_CODE",
    "EmailSubject": "رمز استعادة كلمة المرور — أكاديمية منى القاسم",
    "EmailMessage": "<div dir='rtl' style='font-family:Arial,sans-serif;font-size:15px'>رمز استعادة كلمة المرور الخاص بكم: <b style='font-size:20px'>{####}</b><br><br>إذا لم تطلبوا ذلك، تجاهلوا هذه الرسالة.</div>"
  },
  "UserPoolTags": {"project": "ma-academy-portal"}
}
EOF
  POOL_ID=$(aws cognito-idp create-user-pool --region "$AWS_REGION" --cli-input-json "file://$(win "$BUILD/pool.json")" \
    --query UserPool.Id --output text)
  echo "   تم إنشاء User Pool: $POOL_ID"
  echo "POOL_ID=$POOL_ID" > "$STATE"
else
  echo "   (موجود مسبقًا: $POOL_ID)"
fi

for g in admins teachers students; do
  aws cognito-idp get-group --group-name "$g" --user-pool-id "$POOL_ID" --region "$AWS_REGION" >/dev/null 2>&1 || \
    aws cognito-idp create-group --group-name "$g" --user-pool-id "$POOL_ID" --region "$AWS_REGION" >/dev/null
done
echo "   المجموعات: admins / teachers / students"

if [ -z "${CLIENT_ID:-}" ]; then
  CLIENT_ID=$(aws cognito-idp create-user-pool-client --region "$AWS_REGION" --user-pool-id "$POOL_ID" \
    --client-name ma-portal-web --no-generate-secret \
    --explicit-auth-flows ALLOW_USER_PASSWORD_AUTH ALLOW_REFRESH_TOKEN_AUTH \
    --token-validity-units "IdToken=minutes,AccessToken=minutes,RefreshToken=days" \
    --id-token-validity 60 --access-token-validity 60 --refresh-token-validity 30 \
    --prevent-user-existence-errors ENABLED --enable-token-revocation \
    --query UserPoolClient.ClientId --output text)
  echo "CLIENT_ID=$CLIENT_ID" >> "$STATE"
fi
echo "   Client: $CLIENT_ID"

# ---------------------------------------------------------------
echo ""; echo "2. جدول DynamoDB: $TABLE"
if aws dynamodb describe-table --table-name "$TABLE" --region "$AWS_REGION" >/dev/null 2>&1; then
  echo "   (موجود مسبقًا)"
else
  aws dynamodb create-table --table-name "$TABLE" --region "$AWS_REGION" --billing-mode PAY_PER_REQUEST \
    --attribute-definitions AttributeName=pk,AttributeType=S AttributeName=sk,AttributeType=S \
    --key-schema AttributeName=pk,KeyType=HASH AttributeName=sk,KeyType=RANGE >/dev/null
  aws dynamodb wait table-exists --table-name "$TABLE" --region "$AWS_REGION"
  echo "   تم الإنشاء"
fi
aws dynamodb update-continuous-backups --table-name "$TABLE" --region "$AWS_REGION" \
  --point-in-time-recovery-specification PointInTimeRecoveryEnabled=true >/dev/null
echo "   النسخ الاحتياطي المستمر مفعّل (استرجاع لأي لحظة خلال 35 يومًا)"

# ---------------------------------------------------------------
echo ""; echo "3. S3 للملفات (خاص): $FILES_BUCKET"
if aws s3api head-bucket --bucket "$FILES_BUCKET" 2>/dev/null; then
  echo "   (موجود مسبقًا)"
else
  aws s3api create-bucket --bucket "$FILES_BUCKET" --region "$AWS_REGION" >/dev/null
  echo "   تم الإنشاء"
fi
aws s3api put-public-access-block --bucket "$FILES_BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
cat > "$BUILD/cors.json" <<EOF
{"CORSRules":[{"AllowedOrigins":["${SITE_URL}","${SITE_URL_WWW}"],"AllowedMethods":["PUT","GET"],"AllowedHeaders":["*"],"MaxAgeSeconds":3600}]}
EOF
aws s3api put-bucket-cors --bucket "$FILES_BUCKET" --cors-configuration "file://$(win "$BUILD/cors.json")"
echo "   مغلق للعامة — الرفع والتنزيل فقط عبر روابط مؤقتة من الـ API"

# ---------------------------------------------------------------
echo ""; echo "4. صلاحيات Lambda: $ROLE"
if ! aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$ROLE" --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam attach-role-policy --role-name "$ROLE" --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  NEW_ROLE=1
fi
cat > "$BUILD/policy.json" <<EOF
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["dynamodb:GetItem","dynamodb:PutItem","dynamodb:UpdateItem","dynamodb:DeleteItem","dynamodb:Query","dynamodb:BatchWriteItem"],
  "Resource":"arn:aws:dynamodb:${AWS_REGION}:${ACCOUNT_ID}:table/${TABLE}"},
 {"Effect":"Allow","Action":["dynamodb:Scan","dynamodb:UpdateItem"],
  "Resource":"arn:aws:dynamodb:${AWS_REGION}:${ACCOUNT_ID}:table/${LEAD_STATUS_TABLE}"},
 {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject"],"Resource":"arn:aws:s3:::${FILES_BUCKET}/*"},
 {"Effect":"Allow","Action":["s3:ListBucket"],"Resource":"arn:aws:s3:::${FILES_BUCKET}"},
 {"Effect":"Allow","Action":["s3:GetObject"],"Resource":["arn:aws:s3:::${LEADS_BUCKET}/registrations/all_leads.json","arn:aws:s3:::${LEADS_BUCKET}/registrations/imported_leads.json"]},
 {"Effect":"Allow","Action":["s3:ListBucket"],"Resource":"arn:aws:s3:::${LEADS_BUCKET}"},
 {"Effect":"Allow","Action":["cognito-idp:AdminCreateUser","cognito-idp:AdminGetUser","cognito-idp:AdminDeleteUser",
   "cognito-idp:AdminAddUserToGroup","cognito-idp:AdminRemoveUserFromGroup","cognito-idp:ListUsersInGroup"],
  "Resource":"arn:aws:cognito-idp:${AWS_REGION}:${ACCOUNT_ID}:userpool/${POOL_ID}"}
]}
EOF
aws iam put-role-policy --role-name "$ROLE" --policy-name ma-portal-access --policy-document "file://$(win "$BUILD/policy.json")"
ROLE_ARN=$(aws iam get-role --role-name "$ROLE" --query Role.Arn --output text)
[ "${NEW_ROLE:-0}" == "1" ] && { echo "   انتظار انتشار الصلاحيات..."; sleep 12; }
echo "   $ROLE_ARN"

# ---------------------------------------------------------------
echo ""; echo "5. Lambda: $FN"
ZIP="$BUILD/$FN.zip"; rm -f "$ZIP"
if command -v zip >/dev/null 2>&1; then
  ( cd "$SCRIPT_DIR/lambda" && zip -q "$ZIP" portal.py )
else
  powershell.exe -NoProfile -Command "Compress-Archive -Path '$(cygpath -w "$SCRIPT_DIR/lambda/portal.py")' -DestinationPath '$(cygpath -w "$ZIP")' -Force" >/dev/null
fi
ENV="Variables={TABLE_NAME=$TABLE,FILES_BUCKET=$FILES_BUCKET,POOL_ID=$POOL_ID,LEADS_BUCKET=$LEADS_BUCKET,LEADS_REGION=$LEADS_REGION,LEAD_STATUS_TABLE=$LEAD_STATUS_TABLE}"
if aws lambda get-function --function-name "$FN" --region "$AWS_REGION" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$FN" --zip-file "fileb://$(win "$ZIP")" --region "$AWS_REGION" >/dev/null
  aws lambda wait function-updated --function-name "$FN" --region "$AWS_REGION"
  aws lambda update-function-configuration --function-name "$FN" --environment "$ENV" --region "$AWS_REGION" >/dev/null
  echo "   تم تحديث الكود"
else
  aws lambda create-function --function-name "$FN" --runtime python3.12 --role "$ROLE_ARN" \
    --handler portal.handler --zip-file "fileb://$(win "$ZIP")" --timeout 20 --memory-size 256 \
    --environment "$ENV" --region "$AWS_REGION" >/dev/null
  echo "   تم الإنشاء"
fi
aws lambda wait function-active --function-name "$FN" --region "$AWS_REGION"
FN_ARN=$(aws lambda get-function --function-name "$FN" --region "$AWS_REGION" --query Configuration.FunctionArn --output text)

# ---------------------------------------------------------------
echo ""; echo "6. API Gateway"
API_ID=$(aws apigatewayv2 get-apis --region "$AWS_REGION" --query "Items[?Name=='${PREFIX}-api'].ApiId" --output text)
if [ -z "$API_ID" ] || [ "$API_ID" == "None" ]; then
  API_ID=$(aws apigatewayv2 create-api --name "${PREFIX}-api" --protocol-type HTTP --region "$AWS_REGION" --query ApiId --output text)
fi
cat > "$BUILD/api-cors.json" <<EOF
{"AllowOrigins":["${SITE_URL}","${SITE_URL_WWW}"],"AllowMethods":["GET","POST","PUT","DELETE","OPTIONS"],"AllowHeaders":["authorization","content-type"],"MaxAge":3600}
EOF
aws apigatewayv2 update-api --api-id "$API_ID" --region "$AWS_REGION" --cors-configuration "file://$(win "$BUILD/api-cors.json")" >/dev/null
aws apigatewayv2 get-stage --api-id "$API_ID" --stage-name '$default' --region "$AWS_REGION" >/dev/null 2>&1 || \
  aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy --region "$AWS_REGION" >/dev/null

ISSUER="https://cognito-idp.${AWS_REGION}.amazonaws.com/${POOL_ID}"
AUTH_ID=$(aws apigatewayv2 get-authorizers --api-id "$API_ID" --region "$AWS_REGION" --query "Items[?Name=='ma-portal-jwt'].AuthorizerId" --output text)
if [ -z "$AUTH_ID" ] || [ "$AUTH_ID" == "None" ]; then
  AUTH_ID=$(aws apigatewayv2 create-authorizer --api-id "$API_ID" --region "$AWS_REGION" --name ma-portal-jwt \
    --authorizer-type JWT --identity-source '$request.header.Authorization' \
    --jwt-configuration "Issuer=${ISSUER},Audience=${CLIENT_ID}" --query AuthorizerId --output text)
fi
INT_ID=$(aws apigatewayv2 get-integrations --api-id "$API_ID" --region "$AWS_REGION" --query "Items[?IntegrationUri=='${FN_ARN}'].IntegrationId" --output text)
if [ -z "$INT_ID" ] || [ "$INT_ID" == "None" ]; then
  INT_ID=$(aws apigatewayv2 create-integration --api-id "$API_ID" --region "$AWS_REGION" --integration-type AWS_PROXY \
    --integration-uri "$FN_ARN" --payload-format-version 2.0 --query IntegrationId --output text)
fi
# مسار لكل طريقة (وليس ANY) حتى تبقى طلبات OPTIONS لـ CORS بدون تحقق — Lambda تفحص كل مسار بنفسها
for M in GET POST PUT DELETE; do
  RK="$M /{proxy+}"
  R=$(aws apigatewayv2 get-routes --api-id "$API_ID" --region "$AWS_REGION" --query "Items[?RouteKey=='${RK}'].RouteId" --output text)
  if [ -z "$R" ] || [ "$R" == "None" ]; then
    aws apigatewayv2 create-route --api-id "$API_ID" --region "$AWS_REGION" --route-key "$RK" \
      --target "integrations/$INT_ID" --authorization-type JWT --authorizer-id "$AUTH_ID" >/dev/null
  fi
done
aws lambda add-permission --function-name "$FN" --region "$AWS_REGION" --statement-id apigw-ma-portal \
  --action lambda:InvokeFunction --principal apigateway.amazonaws.com \
  --source-arn "arn:aws:execute-api:${AWS_REGION}:${ACCOUNT_ID}:${API_ID}/*/*" >/dev/null 2>&1 || true
API_BASE="https://${API_ID}.execute-api.${AWS_REGION}.amazonaws.com"
echo "   $API_BASE"

# ---------------------------------------------------------------
echo ""; echo "7. حسابات الإدارة"
for entry in "${ADMINS[@]}"; do
  ADMIN_EMAIL="${entry%%|*}"; ADMIN_NAME="${entry#*|}"
  if aws cognito-idp admin-get-user --user-pool-id "$POOL_ID" --username "$ADMIN_EMAIL" --region "$AWS_REGION" >/dev/null 2>&1; then
    echo "   $ADMIN_EMAIL (موجود مسبقًا)"
  else
    aws cognito-idp admin-create-user --user-pool-id "$POOL_ID" --region "$AWS_REGION" --username "$ADMIN_EMAIL" \
      --user-attributes Name=email,Value="$ADMIN_EMAIL" Name=email_verified,Value=true Name=name,Value="$ADMIN_NAME" \
      --desired-delivery-mediums EMAIL >/dev/null
    echo "   $ADMIN_EMAIL أُنشئ — وصله بريد بكلمة مرور مؤقتة (تحقّقوا أيضًا من البريد غير المرغوب فيه)"
  fi
  aws cognito-idp admin-add-user-to-group --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
    --username "$ADMIN_EMAIL" --group-name admins
done

# ---------------------------------------------------------------
echo ""; echo "8. كتابة إعدادات الموقع"
cat > "$SCRIPT_DIR/../../site/portal/js/portal-config.js" <<EOF
// يُكتب تلقائيًا بواسطة aws-setup/academy-portal/setup-academy-portal.sh — لا تعدّله يدويًا
window.PORTAL_CONFIG = {
  region: "${AWS_REGION}",
  clientId: "${CLIENT_ID}",
  apiBase: "${API_BASE}"
};
EOF
cat > "$STATE" <<EOF
POOL_ID=$POOL_ID
CLIENT_ID=$CLIENT_ID
API_ID=$API_ID
API_BASE=$API_BASE
FILES_BUCKET=$FILES_BUCKET
EOF
echo "   site/portal/js/portal-config.js ✓"

echo ""
echo "================================ جاهز ================================"
echo "الخطوة التالية (من PowerShell):  cd C:\\ma-academy ; .\\deploy.ps1"
echo "ثم افتحوا:  ${SITE_URL}/portal/login.html"
echo ""
echo "فحص سريع — يجب أن يرجع 401:"
echo "  curl -s -o /dev/null -w '%{http_code}\n' ${API_BASE}/me"
echo "======================================================================"
