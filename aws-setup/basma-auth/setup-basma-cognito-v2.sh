#!/usr/bin/env bash
# مركز بسمه — نظام الحسابات v2 (AWS Cognito)
# الدخول: البريد أو رقم الهاتف + كلمة المرور، بنماذج داخل الموقع نفسه (بدون Hosted UI).
# التسجيل يطلب: الاسم، العائلة، البريد، رقم الهوية، رقم الهاتف، كلمة المرور.
#
# لماذا User Pool جديد؟ إعداد "بماذا يسجّل المستخدم الدخول" (username attributes) لا يمكن
# تغييره بعد إنشاء الـ Pool. القديم يقبل البريد فقط، لذلك ننشئ v2 ونترك القديم كما هو.
#
# آمن لإعادة التشغيل — يعيد استخدام الموارد الموجودة بدل تكرارها.
set -euo pipefail

# Git Bash على ويندوز يحوّل أي قيمة تبدأ بـ / إلى مسار ويندوز (مثلاً /basma/... ← C:/Program Files/Git/basma/...)
# هذا يكسر أسماء SSM ومتغيرات البيئة — نوقفه
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"

# يمنع خطأ 'charmap' عند تمرير نص عربي لـ AWS CLI على ويندوز
export PYTHONUTF8=1
export PYTHONIOENCODING=utf-8

# ====================== الإعدادات ======================
AWS_REGION="us-east-1"
USER_POOL_NAME="basma-center-users-v2"
APP_CLIENT_NAME="basma-center-web-v2"
ROLE_NAME="basma-auth-trigger-role"
FUNCTION_NAME="basma-auth-triggers"
STATE_FILE="./.basma-auth-state"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAMBDA_DIR="$SCRIPT_DIR/lambda"
BUILD_DIR="$SCRIPT_DIR/.build"
# =======================================================

echo "الهوية المستخدمة حاليًا في AWS:"
aws sts get-caller-identity
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

# ---------------------------------------------------------------
echo ""
echo "1. دور IAM لدالة التحقق: $ROLE_NAME"
TRUST_POLICY='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
  ROLE_ARN=$(aws iam get-role --role-name "$ROLE_NAME" --query "Role.Arn" --output text)
  echo "   (موجود مسبقًا)"
else
  ROLE_ARN=$(aws iam create-role --role-name "$ROLE_NAME" \
    --assume-role-policy-document "$TRUST_POLICY" --query "Role.Arn" --output text)
  aws iam attach-role-policy --role-name "$ROLE_NAME" \
    --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  echo "   تم الإنشاء"
fi
# الدالة تحتاج فقط: البحث عن بريد/هاتف مكرر + تعليم الهاتف كمؤكَّد بعد التسجيل
INLINE_POLICY=$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Action": ["cognito-idp:ListUsers", "cognito-idp:AdminUpdateUserAttributes"],
    "Resource": "arn:aws:cognito-idp:${AWS_REGION}:${ACCOUNT_ID}:userpool/*"
  }]
}
JSON
)
aws iam put-role-policy --role-name "$ROLE_NAME" \
  --policy-name "basma-auth-trigger-access" --policy-document "$INLINE_POLICY"

# ---------------------------------------------------------------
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
    echo "لا توجد أداة zip ولا PowerShell لإنشاء أرشيف Lambda." >&2
    exit 1
  fi
}

echo "2. دالة Lambda: $FUNCTION_NAME"
mkdir -p "$BUILD_DIR"
ZIP_PATH="$BUILD_DIR/${FUNCTION_NAME}.zip"
make_zip "$LAMBDA_DIR" "auth_triggers.py" "$ZIP_PATH"
ZIP_PATH_WIN=$(cygpath -m "$ZIP_PATH" 2>/dev/null || echo "$ZIP_PATH")

if aws lambda get-function --function-name "$FUNCTION_NAME" --region "$AWS_REGION" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$FUNCTION_NAME" --region "$AWS_REGION" \
    --zip-file "fileb://$ZIP_PATH_WIN" >/dev/null
  aws lambda wait function-updated --function-name "$FUNCTION_NAME" --region "$AWS_REGION"
  echo "   (موجودة مسبقًا — تم تحديث الكود)"
else
  create_err=""
  for i in $(seq 1 6); do
    if create_err=$(aws lambda create-function --function-name "$FUNCTION_NAME" --region "$AWS_REGION" \
      --runtime python3.12 --handler auth_triggers.handler --role "$ROLE_ARN" \
      --zip-file "fileb://$ZIP_PATH_WIN" --timeout 5 --memory-size 128 2>&1 >/dev/null); then
      create_err=""; break
    fi
    if echo "$create_err" | grep -qi "cannot be assumed"; then
      echo "   (الدور لم ينتشر بعد، إعادة المحاولة خلال 10 ثوانٍ...)"; sleep 10
    else
      echo "$create_err"; exit 1
    fi
  done
  [ -n "$create_err" ] && { echo "$create_err"; exit 1; }
  aws lambda wait function-active --function-name "$FUNCTION_NAME" --region "$AWS_REGION"
  echo "   تم الإنشاء"
fi
FUNCTION_ARN=$(aws lambda get-function --function-name "$FUNCTION_NAME" --region "$AWS_REGION" \
  --query "Configuration.FunctionArn" --output text)

# ---------------------------------------------------------------
echo "3. Cognito User Pool: $USER_POOL_NAME"
POOL_ID=$(aws cognito-idp list-user-pools --max-results 60 --region "$AWS_REGION" \
  --query "UserPools[?Name=='${USER_POOL_NAME}'].Id" --output text)

if [ -n "$POOL_ID" ] && [ "$POOL_ID" != "None" ]; then
  echo "   (موجود مسبقًا: $POOL_ID)"
  echo "   ملاحظة: لا نعدّل إعدادات Pool موجود هنا لأن update-user-pool يُرجع أي إعداد لم يُمرَّر"
  echo "   إلى قيمته الافتراضية. للتعديل استخدم الـ Console."
else
  SCHEMA='[
    {"Name":"email","AttributeDataType":"String","Required":true,"Mutable":true},
    {"Name":"phone_number","AttributeDataType":"String","Required":true,"Mutable":true},
    {"Name":"given_name","AttributeDataType":"String","Required":true,"Mutable":true},
    {"Name":"family_name","AttributeDataType":"String","Required":true,"Mutable":true},
    {"Name":"id_number","AttributeDataType":"String","Mutable":true,
     "StringAttributeConstraints":{"MinLength":"5","MaxLength":"9"}}
  ]'
  POLICIES='{"PasswordPolicy":{"MinimumLength":8,"RequireUppercase":false,"RequireLowercase":false,"RequireNumbers":true,"RequireSymbols":false}}'
  VERIFY_TEMPLATE='{"DefaultEmailOption":"CONFIRM_WITH_CODE","EmailSubject":"رمز تأكيد الحساب — مركز بسمه","EmailMessage":"رمز التأكيد لحسابكم في مركز بسمه هو: {####}"}'

  POOL_ID=$(aws cognito-idp create-user-pool \
    --pool-name "$USER_POOL_NAME" \
    --region "$AWS_REGION" \
    --username-attributes email phone_number \
    --username-configuration CaseSensitive=false \
    --auto-verified-attributes email \
    --policies "$POLICIES" \
    --schema "$SCHEMA" \
    --verification-message-template "$VERIFY_TEMPLATE" \
    --account-recovery-setting 'RecoveryMechanisms=[{Priority=1,Name=verified_email}]' \
    --lambda-config "PreSignUp=${FUNCTION_ARN},PostConfirmation=${FUNCTION_ARN}" \
    --deletion-protection ACTIVE \
    --query "UserPool.Id" --output text)
  echo "   تم الإنشاء: $POOL_ID"
fi
POOL_ARN="arn:aws:cognito-idp:${AWS_REGION}:${ACCOUNT_ID}:userpool/${POOL_ID}"

# السماح لـ Cognito باستدعاء الدالة (يتجاهل الخطأ إن كانت الصلاحية موجودة)
aws lambda add-permission --function-name "$FUNCTION_NAME" --region "$AWS_REGION" \
  --statement-id "cognito-${POOL_ID//_/-}" --action lambda:InvokeFunction \
  --principal cognito-idp.amazonaws.com --source-arn "$POOL_ARN" >/dev/null 2>&1 || true

# ---------------------------------------------------------------
echo "4. App Client: $APP_CLIENT_NAME (بدون Secret — للمتصفح)"
CLIENT_ARGS=(
  --explicit-auth-flows ALLOW_USER_PASSWORD_AUTH ALLOW_USER_SRP_AUTH ALLOW_REFRESH_TOKEN_AUTH
  --prevent-user-existence-errors ENABLED
  --id-token-validity 12 --access-token-validity 12 --refresh-token-validity 30
  --token-validity-units IdToken=hours,AccessToken=hours,RefreshToken=days
)
CLIENT_ID=$(aws cognito-idp list-user-pool-clients --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
  --query "UserPoolClients[?ClientName=='${APP_CLIENT_NAME}'].ClientId" --output text)
if [ -n "$CLIENT_ID" ] && [ "$CLIENT_ID" != "None" ]; then
  aws cognito-idp update-user-pool-client --user-pool-id "$POOL_ID" --client-id "$CLIENT_ID" \
    --region "$AWS_REGION" --client-name "$APP_CLIENT_NAME" "${CLIENT_ARGS[@]}" >/dev/null
  echo "   (موجود مسبقًا — تم تحديث الإعدادات: $CLIENT_ID)"
else
  CLIENT_ID=$(aws cognito-idp create-user-pool-client --user-pool-id "$POOL_ID" \
    --region "$AWS_REGION" --client-name "$APP_CLIENT_NAME" --no-generate-secret \
    "${CLIENT_ARGS[@]}" --query "UserPoolClient.ClientId" --output text)
  echo "   تم الإنشاء: $CLIENT_ID"
fi

# ---------------------------------------------------------------
echo "5. مجموعة admins"
if aws cognito-idp get-group --group-name admins --user-pool-id "$POOL_ID" --region "$AWS_REGION" >/dev/null 2>&1; then
  echo "   (موجودة مسبقًا)"
else
  aws cognito-idp create-group --group-name admins --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
    --description "حسابات الإدارة — ترى ساعات جميع المرشدين" >/dev/null
  echo "   تم الإنشاء"
fi

# ---------------------------------------------------------------
# 6. دالة تحويل رقم الهاتف → اسم المستخدم الداخلي (Cognito يرفض الدخول بالهاتف مباشرة
#    في هذا الـ Pool رغم أن الرقم مؤكَّد — تم التحقق من ذلك يدويًا في 14/10/2026)
RESOLVE_FN="basma-resolve-login"
echo "6. دالة تحويل الهاتف: $RESOLVE_FN"
make_zip "$LAMBDA_DIR" "resolve_login.py" "$BUILD_DIR/${RESOLVE_FN}.zip"
RESOLVE_ZIP_WIN=$(cygpath -m "$BUILD_DIR/${RESOLVE_FN}.zip" 2>/dev/null || echo "$BUILD_DIR/${RESOLVE_FN}.zip")
if aws lambda get-function --function-name "$RESOLVE_FN" --region "$AWS_REGION" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
    --zip-file "fileb://$RESOLVE_ZIP_WIN" >/dev/null
  aws lambda wait function-updated --function-name "$RESOLVE_FN" --region "$AWS_REGION"
  aws lambda update-function-configuration --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
    --environment "Variables={POOL_ID=$POOL_ID}" >/dev/null
  aws lambda wait function-updated --function-name "$RESOLVE_FN" --region "$AWS_REGION"
  echo "   (موجودة مسبقًا — تم التحديث)"
else
  aws lambda create-function --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
    --runtime python3.12 --handler resolve_login.handler --role "$ROLE_ARN" \
    --zip-file "fileb://$RESOLVE_ZIP_WIN" --timeout 5 --memory-size 128 \
    --environment "Variables={POOL_ID=$POOL_ID}" >/dev/null
  aws lambda wait function-active --function-name "$RESOLVE_FN" --region "$AWS_REGION"
  echo "   تم الإنشاء"
fi
# ملاحظة: حد التزامن (reserved concurrency) غير ممكن حاليًا — الحسابات الجديدة حدّها الكلي 10
# و AWS يشترط إبقاء 10 غير محجوزة. يمكن إضافته لاحقًا بعد رفع الحد من Service Quotas.

URL_CORS='{"AllowOrigins":["https://ma-academy.co.il","https://www.ma-academy.co.il"],"AllowMethods":["POST"],"AllowHeaders":["content-type"],"MaxAge":3600}'
if aws lambda get-function-url-config --function-name "$RESOLVE_FN" --region "$AWS_REGION" >/dev/null 2>&1; then
  aws lambda update-function-url-config --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
    --auth-type NONE --cors "$URL_CORS" >/dev/null
else
  aws lambda create-function-url-config --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
    --auth-type NONE --cors "$URL_CORS" >/dev/null
fi
# رابط عام بدون تسجيل دخول — يحتاج صلاحيتين (الثانية مطلوبة في الحسابات الجديدة منذ 2025)
aws lambda add-permission --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
  --statement-id public-url --action lambda:InvokeFunctionUrl --principal "*" \
  --function-url-auth-type NONE >/dev/null 2>&1 || true
aws lambda add-permission --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
  --statement-id public-url-invoke --action lambda:InvokeFunction --principal "*" \
  --invoked-via-function-url >/dev/null 2>&1 || true
RESOLVE_URL=$(aws lambda get-function-url-config --function-name "$RESOLVE_FN" --region "$AWS_REGION" \
  --query "FunctionUrl" --output text)
echo "   الرابط: $RESOLVE_URL"
echo "   فحص سريع (يجب أن يظهر {\"u\": ...}):"
sleep 3
curl -s -X POST "$RESOLVE_URL" -H "Content-Type: application/json" -H "Origin: https://ma-academy.co.il" \
  -d '{"phone":"+972500000000"}' || true
echo ""

# ---------------------------------------------------------------
# نحفظ ملف الحالة القديم مرة واحدة قبل الكتابة فوقه
if [ -f "$STATE_FILE" ] && ! grep -q "POOL_ID=${POOL_ID}" "$STATE_FILE" && [ ! -f "${STATE_FILE}.v1" ]; then
  cp "$STATE_FILE" "${STATE_FILE}.v1"
fi
cat > "$STATE_FILE" <<STATE
POOL_ID=$POOL_ID
CLIENT_ID=$CLIENT_ID
AWS_REGION=$AWS_REGION
AUTH_VERSION=v2
RESOLVE_URL=$RESOLVE_URL
STATE

echo ""
echo "===================== COGNITO CONFIG ====================="
echo "انسخ هذه القيم إلى site/basma-center/js/auth-config.js:"
echo ""
echo "  region:   \"${AWS_REGION}\""
echo "  clientId: \"${CLIENT_ID}\""
echo "  resolveUrl: \"${RESOLVE_URL}\""
echo ""
echo "الخطوة التالية: أعد تشغيل aws-setup/basma-timesheet/setup-basma-timesheet.sh"
echo "حتى يقبل API تسجيل الساعات رموز الدخول من الـ Pool الجديد."
echo ""
echo "لجعل حساب إدارة (بعد أن يسجّل صاحبه من الموقع):"
echo "  aws cognito-idp admin-add-user-to-group --user-pool-id $POOL_ID \\"
echo "    --username <البريد> --group-name admins --region $AWS_REGION"
echo "============================================================"
