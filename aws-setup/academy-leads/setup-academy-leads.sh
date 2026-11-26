#!/usr/bin/env bash
# أكاديمية منى القاسم — صفحة إدارة التسجيلات (admin/leads.html)
# يعتمد على ما هو موجود مسبقًا:
#   - Cognito User Pool الخاص ببسمه (basma-auth)       ← نفس الحسابات ونفس صفحة الدخول
#   - API Gateway الخاص ببسمه (basma-timesheet)        ← نضيف مسارين فقط /academy/leads
#   - bucket التسجيلات mona-academy-leads (registration-backend) ← قراءة فقط
#
# الاستخدام (من Git Bash داخل C:\ma-academy\aws-setup\academy-leads):
#   ./setup-academy-leads.sh                          إعداد/تحديث كامل (آمن لإعادة التشغيل)
#   ./setup-academy-leads.sh add    someone@mail.com  منح شخص صلاحية رؤية التسجيلات
#   ./setup-academy-leads.sh remove someone@mail.com  سحب الصلاحية
#   ./setup-academy-leads.sh list                     من لديه الصلاحية الآن
set -euo pipefail
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL="*"
export PYTHONUTF8=1
export PYTHONIOENCODING=utf-8

# ====================== عدّل هذا القسم أولًا ======================
# من يرى التسجيلات (يجب أن يكون لكل بريد حساب في نظام بسمه مسبقًا)
STAFF_EMAILS=("elyatareq@gmail.com")
AWS_REGION="us-east-1"
LEADS_TABLE="academy-lead-status"   # (اسم مختلف عن TABLE_NAME الموجود في ملف حالة بسمه)
FUNCTION_NAME="academy-leads"
ROLE_NAME="academy-leads-lambda-role"
STAFF_GROUP="academy-staff"
LEADS_BUCKET="mona-academy-leads"
LEADS_REGION="il-central-1"
LEADS_KEY="registrations/all_leads.json"
# ====================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUTH_STATE="$SCRIPT_DIR/../basma-auth/.basma-auth-state"
TS_STATE="$SCRIPT_DIR/../basma-timesheet/.basma-timesheet-state"
for f in "$AUTH_STATE" "$TS_STATE"; do
  [ -f "$f" ] || { echo "لم أجد $f — يجب أن يكون نظام بسمه منشورًا أولًا."; exit 1; }
done
source "$AUTH_STATE"   # POOL_ID, CLIENT_ID
source "$TS_STATE"     # API_ID, API_BASE

# البريد ← اسم المستخدم الداخلي في Cognito (قد يكون UUID)
username_for () {
  aws cognito-idp list-users --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
    --filter "email = \"$1\"" --query "Users[0].Username" --output text
}

ensure_group () {
  aws cognito-idp get-group --group-name "$STAFF_GROUP" --user-pool-id "$POOL_ID" \
    --region "$AWS_REGION" >/dev/null 2>&1 || \
  aws cognito-idp create-group --group-name "$STAFF_GROUP" --user-pool-id "$POOL_ID" \
    --region "$AWS_REGION" --description "Academy staff - can view registrations" >/dev/null
}

add_staff () {
  local email="${1,,}" u
  u=$(username_for "$email")
  if [ -z "$u" ] || [ "$u" == "None" ]; then
    echo "   ✗ $email — لا يوجد حساب بهذا البريد. يجب التسجيل أولًا عبر:"
    echo "       https://ma-academy.co.il/basma-center/register.html"
    return 0
  fi
  aws cognito-idp admin-add-user-to-group --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
    --username "$u" --group-name "$STAFF_GROUP"
  echo "   ✓ $email أُضيف إلى $STAFF_GROUP (يسجّل خروج ثم دخول ليسري التغيير)"
}

case "${1:-setup}" in
  add)    ensure_group; add_staff "${2:?اكتب البريد}"; exit 0 ;;
  remove)
    u=$(username_for "${2,,}")
    aws cognito-idp admin-remove-user-from-group --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
      --username "$u" --group-name "$STAFF_GROUP"
    echo "   ✓ سُحبت الصلاحية من $2 (تسري عند انتهاء جلسته — خلال ساعة على الأكثر)"; exit 0 ;;
  list)
    aws cognito-idp list-users-in-group --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
      --group-name "$STAFF_GROUP" --query "Users[].Attributes[?Name=='email'].Value[]" --output text
    exit 0 ;;
  setup) ;;
  *) echo "أمر غير معروف: $1"; exit 1 ;;
esac

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
echo "الحساب: $ACCOUNT_ID | API: $API_ID | Pool: $POOL_ID"

echo ""
echo "1. جدول DynamoDB: $LEADS_TABLE"
if aws dynamodb describe-table --table-name "$LEADS_TABLE" --region "$AWS_REGION" >/dev/null 2>&1; then
  echo "   (موجود مسبقًا)"
else
  aws dynamodb create-table --table-name "$LEADS_TABLE" \
    --attribute-definitions AttributeName=id,AttributeType=S \
    --key-schema AttributeName=id,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST --region "$AWS_REGION" >/dev/null
  aws dynamodb wait table-exists --table-name "$LEADS_TABLE" --region "$AWS_REGION"
  echo "   تم الإنشاء"
fi
# نسخ احتياطي مستمر (استرجاع لأي لحظة خلال 35 يومًا) — تكلفته شبه صفر لجدول صغير
aws dynamodb update-continuous-backups --table-name "$LEADS_TABLE" --region "$AWS_REGION" \
  --point-in-time-recovery-specification PointInTimeRecoveryEnabled=true >/dev/null

echo ""
echo "2. صلاحيات Lambda: $ROLE_NAME"
TRUST='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
  ROLE_ARN=$(aws iam get-role --role-name "$ROLE_NAME" --query Role.Arn --output text)
  NEW_ROLE=0
else
  ROLE_ARN=$(aws iam create-role --role-name "$ROLE_NAME" --assume-role-policy-document "$TRUST" \
    --query Role.Arn --output text)
  aws iam attach-role-policy --role-name "$ROLE_NAME" \
    --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  NEW_ROLE=1
fi
# قراءة ملف التسجيلات فقط (لا كتابة) + جدول الحالة فقط
POLICY=$(cat <<EOF
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["s3:GetObject"],"Resource":"arn:aws:s3:::${LEADS_BUCKET}/${LEADS_KEY}"},
 {"Effect":"Allow","Action":["s3:ListBucket"],"Resource":"arn:aws:s3:::${LEADS_BUCKET}"},
 {"Effect":"Allow","Action":["dynamodb:Scan","dynamodb:GetItem","dynamodb:UpdateItem"],
  "Resource":"arn:aws:dynamodb:${AWS_REGION}:${ACCOUNT_ID}:table/${LEADS_TABLE}"}
]}
EOF
)
aws iam put-role-policy --role-name "$ROLE_NAME" --policy-name academy-leads-access --policy-document "$POLICY"
[ "$NEW_ROLE" == "1" ] && { echo "   انتظار انتشار الصلاحيات..."; sleep 10; }
echo "   $ROLE_ARN"

echo ""
echo "3. دالة Lambda: $FUNCTION_NAME"
BUILD_DIR="$SCRIPT_DIR/.build"; mkdir -p "$BUILD_DIR"
ZIP="$BUILD_DIR/$FUNCTION_NAME.zip"; rm -f "$ZIP"
if command -v zip >/dev/null 2>&1; then
  ( cd "$SCRIPT_DIR/lambda" && zip -q "$ZIP" leads.py )
else
  powershell.exe -NoProfile -Command "Compress-Archive -Path '$(cygpath -w "$SCRIPT_DIR/lambda/leads.py")' -DestinationPath '$(cygpath -w "$ZIP")' -Force" >/dev/null
fi
ZIP_WIN=$(cygpath -m "$ZIP" 2>/dev/null || echo "$ZIP")   # aws.exe لا يفهم /c/...
ENV="Variables={TABLE_NAME=$LEADS_TABLE,LEADS_BUCKET=$LEADS_BUCKET,LEADS_REGION=$LEADS_REGION,LEADS_KEY=$LEADS_KEY,STAFF_GROUP=$STAFF_GROUP}"
if aws lambda get-function --function-name "$FUNCTION_NAME" --region "$AWS_REGION" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$FUNCTION_NAME" --zip-file "fileb://$ZIP_WIN" \
    --region "$AWS_REGION" >/dev/null
  aws lambda wait function-updated --function-name "$FUNCTION_NAME" --region "$AWS_REGION"
  aws lambda update-function-configuration --function-name "$FUNCTION_NAME" --environment "$ENV" \
    --region "$AWS_REGION" >/dev/null
  echo "   تم التحديث"
else
  aws lambda create-function --function-name "$FUNCTION_NAME" --runtime python3.12 \
    --role "$ROLE_ARN" --handler leads.handler --zip-file "fileb://$ZIP_WIN" \
    --timeout 15 --memory-size 256 --environment "$ENV" --region "$AWS_REGION" >/dev/null
  echo "   تم الإنشاء"
fi
aws lambda wait function-active --function-name "$FUNCTION_NAME" --region "$AWS_REGION"
FN_ARN=$(aws lambda get-function --function-name "$FUNCTION_NAME" --region "$AWS_REGION" \
  --query Configuration.FunctionArn --output text)

echo ""
echo "4. مسارات API (على $API_ID — نفس الـ authorizer الخاص ببسمه)"
AUTHORIZER_ID=$(aws apigatewayv2 get-authorizers --api-id "$API_ID" --region "$AWS_REGION" \
  --query "Items[?Name=='basma-cognito-authorizer'].AuthorizerId" --output text)
[ -n "$AUTHORIZER_ID" ] && [ "$AUTHORIZER_ID" != "None" ] || { echo "لم أجد basma-cognito-authorizer"; exit 1; }

INT_ID=$(aws apigatewayv2 get-integrations --api-id "$API_ID" --region "$AWS_REGION" \
  --query "Items[?IntegrationUri=='${FN_ARN}'].IntegrationId" --output text)
if [ -z "$INT_ID" ] || [ "$INT_ID" == "None" ]; then
  INT_ID=$(aws apigatewayv2 create-integration --api-id "$API_ID" --region "$AWS_REGION" \
    --integration-type AWS_PROXY --integration-uri "$FN_ARN" --payload-format-version 2.0 \
    --query IntegrationId --output text)
fi
for RK in "GET /academy/leads" "PUT /academy/leads/{id}"; do
  R=$(aws apigatewayv2 get-routes --api-id "$API_ID" --region "$AWS_REGION" \
    --query "Items[?RouteKey=='${RK}'].RouteId" --output text)
  if [ -z "$R" ] || [ "$R" == "None" ]; then
    aws apigatewayv2 create-route --api-id "$API_ID" --region "$AWS_REGION" --route-key "$RK" \
      --target "integrations/$INT_ID" --authorization-type JWT --authorizer-id "$AUTHORIZER_ID" >/dev/null
    echo "   + $RK"
  else
    echo "   ($RK موجود)"
  fi
done
aws lambda add-permission --function-name "$FUNCTION_NAME" --region "$AWS_REGION" \
  --statement-id apigw-academy-leads --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com \
  --source-arn "arn:aws:execute-api:${AWS_REGION}:${ACCOUNT_ID}:${API_ID}/*/*" >/dev/null 2>&1 || true

echo ""
echo "5. مجموعة $STAFF_GROUP وأعضاؤها"
ensure_group
for e in "${STAFF_EMAILS[@]}"; do add_staff "$e"; done

echo ""
echo "================================ جاهز ================================"
echo "الصفحة (بعد .\\deploy.ps1):  https://ma-academy.co.il/admin/leads.html"
echo "فحص سريع — يجب أن يرجع 401 (لأنه بدون تسجيل دخول):"
echo "  curl -s -o /dev/null -w '%{http_code}\n' ${API_BASE}/academy/leads"
echo "======================================================================"
