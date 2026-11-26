#!/usr/bin/env bash
# مركز بسمه — نظام تسجيل ساعات المرشدين: DynamoDB + S3 + Lambda + API Gateway (HTTP API)
# يعتمد على Cognito User Pool الذي أنشأه aws-setup/basma-auth/setup-basma-cognito.sh —
# شغّل ذلك السكريبت أولًا إن لم يكن قد شُغّل بعد.
set -euo pipefail

# Git Bash على ويندوز يحوّل أي قيمة تبدأ بـ / إلى مسار ويندوز (مثلاً /basma/... ← C:/Program Files/Git/basma/...)
# هذا يكسر أسماء SSM ومتغيرات البيئة — نوقفه
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"

# يمنع خطأ 'charmap' codec عند تمرير نص عربي (--description) لـ AWS CLI على ويندوز
export PYTHONUTF8=1
export PYTHONIOENCODING=utf-8

# ====================== عدّل هذا القسم أولًا ======================
AWS_REGION="us-east-1"
TABLE_NAME="basma-time-entries"
FUNCTION_PREFIX="basma"
ROLE_NAME="basma-timesheet-lambda-role"
API_NAME="basma-timesheet-api"
# نفس نطاق الموقع المستخدم في setup-basma-cognito.sh — يُستخدم هنا لإعداد CORS
# (Origin فقط بدون مسار — basma-center مسار فرعي تحت نفس النطاق)
# نسجّل نسختي www وبدون www معًا لأن الزوار يدخلون بالاثنين
SITE_URL="https://ma-academy.co.il"
SITE_URL_WWW="https://www.ma-academy.co.il"
# بادئة اسم bucket الملفات — سيُضاف رقم الحساب تلقائيًا ليبقى فريدًا عالميًا
FILES_BUCKET_PREFIX="basma-timesheet-files"
# (أُزيل تحليل التقارير بالذكاء الاصطناعي — نوفمبر 2026. السكريبت يحذف دالته ومساره إن وُجدا)

AUTH_STATE_FILE="../basma-auth/.basma-auth-state"
STATE_FILE="./.basma-timesheet-state"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAMBDA_DIR="$SCRIPT_DIR/lambda"
# ====================================================================

if [ ! -f "$AUTH_STATE_FILE" ]; then
  echo "لم أجد $AUTH_STATE_FILE — شغّل aws-setup/basma-auth/setup-basma-cognito.sh أولًا."
  exit 1
fi
source "$AUTH_STATE_FILE"   # يوفر POOL_ID و CLIENT_ID

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
FILES_BUCKET="${FILES_BUCKET_PREFIX}-${ACCOUNT_ID}"
echo "الحساب: $ACCOUNT_ID | المنطقة: $AWS_REGION"
echo "User Pool المستخدم: $POOL_ID | Client: $CLIENT_ID"

# ---------------------------------------------------------------
echo ""
echo "1. جدول DynamoDB: $TABLE_NAME"
if aws dynamodb describe-table --table-name "$TABLE_NAME" --region "$AWS_REGION" >/dev/null 2>&1; then
  echo "   (موجود مسبقًا)"
else
  aws dynamodb create-table \
    --table-name "$TABLE_NAME" \
    --attribute-definitions AttributeName=id,AttributeType=S \
    --key-schema AttributeName=id,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST \
    --region "$AWS_REGION" >/dev/null
  aws dynamodb wait table-exists --table-name "$TABLE_NAME" --region "$AWS_REGION"
  echo "   تم الإنشاء"
fi

# ---------------------------------------------------------------
echo "2. S3 bucket للملفات المرفقة: $FILES_BUCKET"
if aws s3api head-bucket --bucket "$FILES_BUCKET" 2>/dev/null; then
  echo "   (موجود مسبقًا)"
else
  if [ "$AWS_REGION" == "us-east-1" ]; then
    aws s3api create-bucket --bucket "$FILES_BUCKET" --region "$AWS_REGION"
  else
    aws s3api create-bucket --bucket "$FILES_BUCKET" --region "$AWS_REGION" \
      --create-bucket-configuration LocationConstraint="$AWS_REGION"
  fi
fi
aws s3api put-public-access-block --bucket "$FILES_BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
CORS_CONFIG=$(cat <<EOF
{
  "CORSRules": [{
    "AllowedOrigins": ["$SITE_URL", "$SITE_URL_WWW"],
    "AllowedMethods": ["PUT", "GET"],
    "AllowedHeaders": ["*"],
    "MaxAgeSeconds": 3000
  }]
}
EOF
)
aws s3api put-bucket-cors --bucket "$FILES_BUCKET" --cors-configuration "$CORS_CONFIG"
echo "   تم ضبط CORS للسماح للموقع بالرفع/التنزيل المباشر"

# ---------------------------------------------------------------
echo "3. دور IAM لدوال Lambda: $ROLE_NAME"
TRUST_POLICY='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
  ROLE_ARN=$(aws iam get-role --role-name "$ROLE_NAME" --query "Role.Arn" --output text)
  echo "   (موجود مسبقًا: $ROLE_ARN)"
else
  ROLE_ARN=$(aws iam create-role --role-name "$ROLE_NAME" \
    --assume-role-policy-document "$TRUST_POLICY" \
    --query "Role.Arn" --output text)
  aws iam attach-role-policy --role-name "$ROLE_NAME" \
    --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  echo "   تم الإنشاء: $ROLE_ARN"
fi

INLINE_POLICY=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["dynamodb:PutItem","dynamodb:GetItem","dynamodb:Scan","dynamodb:Query","dynamodb:DeleteItem"],
      "Resource": "arn:aws:dynamodb:${AWS_REGION}:${ACCOUNT_ID}:table/${TABLE_NAME}"
    },
    {
      "Effect": "Allow",
      "Action": ["s3:PutObject","s3:GetObject","s3:DeleteObject"],
      "Resource": "arn:aws:s3:::${FILES_BUCKET}/*"
    },
    {
      "Effect": "Allow",
      "Action": ["s3:ListBucket"],
      "Resource": "arn:aws:s3:::${FILES_BUCKET}"
    },
    {
      "Effect": "Allow",
      "Action": ["cognito-idp:ListUsers","cognito-idp:ListUsersInGroup","cognito-idp:AdminGetUser","cognito-idp:AdminDeleteUser"],
      "Resource": "arn:aws:cognito-idp:${AWS_REGION}:${ACCOUNT_ID}:userpool/${POOL_ID}"
    }
  ]
}
EOF
)
aws iam put-role-policy --role-name "$ROLE_NAME" \
  --policy-name "basma-timesheet-access" \
  --policy-document "$INLINE_POLICY"

echo "   انتظار انتشار الصلاحيات (~10 ثوانٍ)..."
sleep 10

# ---------------------------------------------------------------
# أداة ضغط محمولة: تستخدم zip إن وُجد، وإلا PowerShell (متوفر دائمًا على Windows)
make_zip () {
  local src_dir="$1" src_file="$2" zip_path="$3"
  rm -f "$zip_path"
  if command -v zip >/dev/null 2>&1; then
    ( cd "$src_dir" && zip -q "$zip_path" "$src_file" )
  elif command -v powershell.exe >/dev/null 2>&1; then
    local win_src win_zip
    win_src=$(cygpath -w "${src_dir}/${src_file}" 2>/dev/null || echo "${src_dir}/${src_file}")
    win_zip=$(cygpath -w "$zip_path" 2>/dev/null || echo "$zip_path")
    powershell.exe -NoProfile -Command "Compress-Archive -Path '$win_src' -DestinationPath '$win_zip' -Force" >/dev/null
  else
    echo "لا توجد أداة zip ولا PowerShell متاحة لإنشاء أرشيف Lambda." >&2
    exit 1
  fi
}

echo "4. نشر دوال Lambda"
declare -A FUNCS=(
  [create-entry]="create_entry.handler"
  [list-entries]="list_entries.handler"
  [get-upload-url]="get_upload_url.handler"
  [get-download-url]="get_download_url.handler"
  [admin]="admin.handler"
  [files]="files.handler"
)
declare -A FUNC_ARNS

BUILD_DIR="$SCRIPT_DIR/.build"
mkdir -p "$BUILD_DIR"

for name in "${!FUNCS[@]}"; do
  handler="${FUNCS[$name]}"
  py_file="${handler%%.*}.py"
  fn_name="${FUNCTION_PREFIX}-${name}"
  zip_path="${BUILD_DIR}/${fn_name}.zip"

  echo "   - $fn_name"
  make_zip "$LAMBDA_DIR" "$py_file" "$zip_path"

  # AWS CLI على ويندوز لا يفهم مسارات MSYS مثل /c/... — نحوّلها لصيغة ويندوز
  zip_path_win=$(cygpath -m "$zip_path" 2>/dev/null || echo "$zip_path")

  if aws lambda get-function --function-name "$fn_name" --region "$AWS_REGION" >/dev/null 2>&1; then
    aws lambda update-function-code --function-name "$fn_name" --region "$AWS_REGION" \
      --zip-file "fileb://$zip_path_win" >/dev/null
    aws lambda wait function-updated --function-name "$fn_name" --region "$AWS_REGION"
    aws lambda update-function-configuration --function-name "$fn_name" --region "$AWS_REGION" \
      --environment "Variables={TABLE_NAME=$TABLE_NAME,FILES_BUCKET=$FILES_BUCKET}" >/dev/null
  else
    echo "     (حجم الأرشيف: $(ls -la "$zip_path" 2>/dev/null || echo 'غير موجود!'))"
    create_err=""
    for i in $(seq 1 6); do
      if create_err=$(aws lambda create-function --function-name "$fn_name" --region "$AWS_REGION" \
        --runtime python3.12 --handler "$handler" --role "$ROLE_ARN" \
        --zip-file "fileb://$zip_path_win" --timeout 10 --memory-size 128 \
        --environment "Variables={TABLE_NAME=$TABLE_NAME,FILES_BUCKET=$FILES_BUCKET}" 2>&1 >/dev/null); then
        create_err=""
        break
      fi
      if echo "$create_err" | grep -qi "role defined for the function cannot be assumed"; then
        echo "     (الدور لم ينتشر بعد، إعادة محاولة خلال 10 ثوانٍ...)"
        sleep 10
      else
        echo "   فشل إنشاء $fn_name — الخطأ الفعلي:"
        echo "$create_err"
        exit 1
      fi
    done
    if [ -n "$create_err" ]; then
      echo "   فشل نهائي بعد عدة محاولات:"
      echo "$create_err"
      exit 1
    fi
  fi
  FUNC_ARNS[$name]=$(aws lambda get-function --function-name "$fn_name" --region "$AWS_REGION" \
    --query "Configuration.FunctionArn" --output text)
done

# دالة الإدارة تحتاج رقم الـ User Pool (لإدارة المستخدمين) ووقتًا أطول (حذف مستخدم مع تسجيلاته)
aws lambda wait function-updated --function-name "${FUNCTION_PREFIX}-admin" --region "$AWS_REGION" 2>/dev/null || true
aws lambda update-function-configuration --function-name "${FUNCTION_PREFIX}-admin" --region "$AWS_REGION" \
  --timeout 29 \
  --environment "Variables={TABLE_NAME=$TABLE_NAME,FILES_BUCKET=$FILES_BUCKET,POOL_ID=$POOL_ID}" >/dev/null

# ---------------------------------------------------------------
echo "5. مجموعة \"admins\" في Cognito (لتمييز حسابات الإدارة)"
if aws cognito-idp get-group --group-name admins --user-pool-id "$POOL_ID" --region "$AWS_REGION" >/dev/null 2>&1; then
  echo "   (موجودة مسبقًا)"
else
  aws cognito-idp create-group --group-name admins --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
    --description "حسابات الإدارة — ترى ساعات جميع المرشدين" >/dev/null
  echo "   تم الإنشاء"
fi

# ---------------------------------------------------------------
echo "6. HTTP API: $API_NAME"
EXISTING_API_ID=$(aws apigatewayv2 get-apis --region "$AWS_REGION" \
  --query "Items[?Name=='${API_NAME}'].ApiId" --output text)

if [ -n "$EXISTING_API_ID" ] && [ "$EXISTING_API_ID" != "None" ]; then
  API_ID="$EXISTING_API_ID"
  echo "   (موجود مسبقًا: $API_ID)"
else
  API_ID=$(aws apigatewayv2 create-api --name "$API_NAME" --protocol-type HTTP \
    --region "$AWS_REGION" --query "ApiId" --output text)
  echo "   تم الإنشاء: $API_ID"
fi

# نضبط/نحدّث إعدادات CORS في كل تشغيل (يشمل النسختين www وبدون www)
CORS_JSON=$(cat <<EOF
{
  "AllowOrigins": ["${SITE_URL}", "${SITE_URL_WWW}"],
  "AllowMethods": ["GET", "POST", "PUT", "DELETE", "OPTIONS"],
  "AllowHeaders": ["authorization", "content-type"]
}
EOF
)
aws apigatewayv2 update-api --api-id "$API_ID" --region "$AWS_REGION" \
  --cors-configuration "$CORS_JSON" >/dev/null

# لازم وجود $default stage وإلا كل المسارات ترجع 404 حتى لو أُنشئت بنجاح
if aws apigatewayv2 get-stage --api-id "$API_ID" --stage-name '$default' --region "$AWS_REGION" >/dev/null 2>&1; then
  echo '   ($default stage موجود مسبقًا)'
else
  aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' \
    --auto-deploy --region "$AWS_REGION" >/dev/null
  echo '   تم إنشاء $default stage'
fi
echo "   تم ضبط CORS (www وبدون www)"

ISSUER="https://cognito-idp.${AWS_REGION}.amazonaws.com/${POOL_ID}"
EXISTING_AUTH_ID=$(aws apigatewayv2 get-authorizers --api-id "$API_ID" --region "$AWS_REGION" \
  --query "Items[?Name=='basma-cognito-authorizer'].AuthorizerId" --output text)
if [ -n "$EXISTING_AUTH_ID" ] && [ "$EXISTING_AUTH_ID" != "None" ]; then
  AUTHORIZER_ID="$EXISTING_AUTH_ID"
  # نحدّث Issuer/Audience في كل تشغيل — ضروري عند الانتقال إلى User Pool جديد
  aws apigatewayv2 update-authorizer --api-id "$API_ID" --region "$AWS_REGION" \
    --authorizer-id "$AUTHORIZER_ID" \
    --jwt-configuration "Issuer=${ISSUER},Audience=${CLIENT_ID}" >/dev/null
else
  AUTHORIZER_ID=$(aws apigatewayv2 create-authorizer --api-id "$API_ID" --region "$AWS_REGION" \
    --authorizer-type JWT --identity-source '$request.header.Authorization' \
    --name basma-cognito-authorizer \
    --jwt-configuration "Issuer=${ISSUER},Audience=${CLIENT_ID}" \
    --query "AuthorizerId" --output text)
fi
echo "   Authorizer: $AUTHORIZER_ID"

add_route () {
  local route_key="$1" fn_name="$2" fn_arn="$3"
  local perm_sid="apigw-${fn_name}"

  local existing_int
  existing_int=$(aws apigatewayv2 get-integrations --api-id "$API_ID" --region "$AWS_REGION" \
    --query "Items[?IntegrationUri=='${fn_arn}'].IntegrationId" --output text)
  local int_id
  if [ -n "$existing_int" ] && [ "$existing_int" != "None" ]; then
    int_id="$existing_int"
  else
    int_id=$(aws apigatewayv2 create-integration --api-id "$API_ID" --region "$AWS_REGION" \
      --integration-type AWS_PROXY --integration-uri "$fn_arn" \
      --payload-format-version 2.0 --query "IntegrationId" --output text)
  fi

  local existing_route
  existing_route=$(aws apigatewayv2 get-routes --api-id "$API_ID" --region "$AWS_REGION" \
    --query "Items[?RouteKey=='${route_key}'].RouteId" --output text)
  if [ -z "$existing_route" ] || [ "$existing_route" == "None" ]; then
    aws apigatewayv2 create-route --api-id "$API_ID" --region "$AWS_REGION" \
      --route-key "$route_key" --target "integrations/${int_id}" \
      --authorization-type JWT --authorizer-id "$AUTHORIZER_ID" >/dev/null
  fi

  aws lambda add-permission --function-name "$fn_name" --region "$AWS_REGION" \
    --statement-id "$perm_sid" --action lambda:InvokeFunction \
    --principal apigateway.amazonaws.com \
    --source-arn "arn:aws:execute-api:${AWS_REGION}:${ACCOUNT_ID}:${API_ID}/*/*" >/dev/null 2>&1 || true
}

add_route "POST /entries"                     "${FUNCTION_PREFIX}-create-entry"      "${FUNC_ARNS[create-entry]}"
add_route "GET /entries"                       "${FUNCTION_PREFIX}-list-entries"      "${FUNC_ARNS[list-entries]}"
add_route "GET /schools"                       "${FUNCTION_PREFIX}-list-entries"      "${FUNC_ARNS[list-entries]}"
add_route "POST /upload-url"                   "${FUNCTION_PREFIX}-get-upload-url"    "${FUNC_ARNS[get-upload-url]}"
add_route "GET /entries/{id}/download-url"     "${FUNCTION_PREFIX}-get-download-url"  "${FUNC_ARNS[get-download-url]}"
# أدوات الإدارة — الدالة نفسها ترفض أي حساب ليس في مجموعة admins
add_route "GET /admin/users"                   "${FUNCTION_PREFIX}-admin"             "${FUNC_ARNS[admin]}"
add_route "DELETE /admin/users"                "${FUNCTION_PREFIX}-admin"             "${FUNC_ARNS[admin]}"
add_route "POST /admin/entries"                "${FUNCTION_PREFIX}-admin"             "${FUNC_ARNS[admin]}"
add_route "PUT /admin/entries/{id}"            "${FUNCTION_PREFIX}-admin"             "${FUNC_ARNS[admin]}"
add_route "DELETE /admin/entries/{id}"         "${FUNCTION_PREFIX}-admin"             "${FUNC_ARNS[admin]}"
add_route "POST /admin/send-report"            "${FUNCTION_PREFIX}-admin"             "${FUNC_ARNS[admin]}"
# ملفات عامة (غير مرتبطة بتسجيل الساعات) — دالة واحدة لكل المسارات
add_route "GET /files"                         "${FUNCTION_PREFIX}-files"             "${FUNC_ARNS[files]}"
add_route "POST /files/upload-url"             "${FUNCTION_PREFIX}-files"             "${FUNC_ARNS[files]}"
add_route "GET /files/download-url"            "${FUNCTION_PREFIX}-files"             "${FUNC_ARNS[files]}"
add_route "DELETE /files"                      "${FUNCTION_PREFIX}-files"             "${FUNC_ARNS[files]}"

# إزالة تحليل AI (إن كان منشورًا من نسخة سابقة): المسار ثم الدالة
OLD_AI_ROUTE=$(aws apigatewayv2 get-routes --api-id "$API_ID" --region "$AWS_REGION" \
  --query "Items[?RouteKey=='POST /analyze'].RouteId" --output text)
if [ -n "$OLD_AI_ROUTE" ] && [ "$OLD_AI_ROUTE" != "None" ]; then
  aws apigatewayv2 delete-route --api-id "$API_ID" --route-id "$OLD_AI_ROUTE" --region "$AWS_REGION"
  echo "   أُزيل مسار POST /analyze"
fi
if aws lambda get-function --function-name "${FUNCTION_PREFIX}-analyze-report" --region "$AWS_REGION" >/dev/null 2>&1; then
  OLD_AI_INT=$(aws apigatewayv2 get-integrations --api-id "$API_ID" --region "$AWS_REGION" \
    --query "Items[?contains(IntegrationUri, '${FUNCTION_PREFIX}-analyze-report')].IntegrationId" --output text)
  for i in $OLD_AI_INT; do
    [ "$i" != "None" ] && aws apigatewayv2 delete-integration --api-id "$API_ID" --integration-id "$i" --region "$AWS_REGION" || true
  done
  aws lambda delete-function --function-name "${FUNCTION_PREFIX}-analyze-report" --region "$AWS_REGION"
  echo "   أُزيلت دالة ${FUNCTION_PREFIX}-analyze-report"
fi

echo "   المسارات جاهزة (النشر تلقائي عبر \$default stage)"

API_BASE="https://${API_ID}.execute-api.${AWS_REGION}.amazonaws.com"

cat > "$STATE_FILE" <<EOF
API_ID=$API_ID
API_BASE=$API_BASE
TABLE_NAME=$TABLE_NAME
FILES_BUCKET=$FILES_BUCKET
EOF

echo ""
echo "===================== API CONFIG ====================="
echo "انسخ هذه القيمة إلى basma-center/js/api-config.js:"
echo ""
echo "  baseUrl: \"${API_BASE}\""
echo ""
echo "لترقية مستخدم إلى حساب إدارة (يرى تقارير الجميع)، شغّل:"
echo "  aws cognito-idp admin-add-user-to-group --user-pool-id $POOL_ID \\"
echo "    --username <بريد المستخدم> --group-name admins --region $AWS_REGION"
echo "========================================================"
