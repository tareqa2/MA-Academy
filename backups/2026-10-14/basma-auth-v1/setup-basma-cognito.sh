#!/usr/bin/env bash
# مركز بسمه — إنشاء نظام تسجيل دخول حقيقي (AWS Cognito User Pool + Hosted UI)
# لا يُنشئ أي سيرفر: نفس فلسفة الموقع الثابت (S3 + CloudFront) — Cognito يستضيف
# صفحة الدخول والتسجيل بنفسه ويتولى تشفير وتخزين كلمات المرور بالكامل.
# يعمل من أي مكان لديه AWS CLI مُهيأ (aws configure).
set -euo pipefail

# ====================== عدّل هذا القسم أولًا ======================
USER_POOL_NAME="basma-center-users"
APP_CLIENT_NAME="basma-center-web"
AWS_REGION="us-east-1"
# بادئة نطاق تسجيل الدخول — يجب أن تكون فريدة عالميًا داخل amazoncognito.com
COGNITO_DOMAIN_PREFIX="basma-center-auth"
# basma-center يُستضاف كمسار فرعي تحت نفس نطاق الأكاديمية (نفس S3+CloudFront الحاليين)
# نسجّل نسختي www وبدون www معًا لأن الزوار يدخلون بالاثنين
SITE_URL="https://ma-academy.co.il"
SITE_URL_WWW="https://www.ma-academy.co.il"
CALLBACK_URL="${SITE_URL}/basma-center/dashboard.html"
CALLBACK_URL_WWW="${SITE_URL_WWW}/basma-center/dashboard.html"
LOGOUT_URL="${SITE_URL}/basma-center/login.html"
LOGOUT_URL_WWW="${SITE_URL_WWW}/basma-center/login.html"
STATE_FILE="./.basma-auth-state"
# ====================================================================

echo "الهوية المستخدمة حاليًا في AWS:"
aws sts get-caller-identity

echo ""
echo "1. إنشاء Cognito User Pool: $USER_POOL_NAME"
EXISTING_POOL_ID=$(aws cognito-idp list-user-pools --max-results 60 --region "$AWS_REGION" \
  --query "UserPools[?Name=='${USER_POOL_NAME}'].Id" --output text)

if [ -n "$EXISTING_POOL_ID" ] && [ "$EXISTING_POOL_ID" != "None" ]; then
  POOL_ID="$EXISTING_POOL_ID"
  echo "   (موجود مسبقًا، إعادة استخدام: $POOL_ID)"
else
  POOL_ID=$(aws cognito-idp create-user-pool \
    --pool-name "$USER_POOL_NAME" \
    --region "$AWS_REGION" \
    --auto-verified-attributes email \
    --username-attributes email \
    --policies '{"PasswordPolicy":{"MinimumLength":8,"RequireUppercase":true,"RequireLowercase":true,"RequireNumbers":true,"RequireSymbols":false}}' \
    --schema '[{"Name":"email","Required":true,"Mutable":true}]' \
    --query "UserPool.Id" --output text)
  echo "   تم الإنشاء: $POOL_ID"
fi

echo "2. إنشاء App Client (بدون Secret — مناسب لموقع ثابت في المتصفح)"
EXISTING_CLIENT_ID=$(aws cognito-idp list-user-pool-clients --user-pool-id "$POOL_ID" --region "$AWS_REGION" \
  --query "UserPoolClients[?ClientName=='${APP_CLIENT_NAME}'].ClientId" --output text)

if [ -n "$EXISTING_CLIENT_ID" ] && [ "$EXISTING_CLIENT_ID" != "None" ]; then
  CLIENT_ID="$EXISTING_CLIENT_ID"
  echo "   (موجود مسبقًا، إعادة استخدام: $CLIENT_ID)"
  aws cognito-idp update-user-pool-client \
    --user-pool-id "$POOL_ID" --client-id "$CLIENT_ID" --region "$AWS_REGION" \
    --allowed-o-auth-flows implicit \
    --allowed-o-auth-scopes openid email profile \
    --allowed-o-auth-flows-user-pool-client \
    --supported-identity-providers COGNITO \
    --callback-urls "$CALLBACK_URL" "$CALLBACK_URL_WWW" \
    --logout-urls "$LOGOUT_URL" "$LOGOUT_URL_WWW" > /dev/null
else
  CLIENT_ID=$(aws cognito-idp create-user-pool-client \
    --user-pool-id "$POOL_ID" \
    --client-name "$APP_CLIENT_NAME" \
    --region "$AWS_REGION" \
    --no-generate-secret \
    --allowed-o-auth-flows implicit \
    --allowed-o-auth-scopes openid email profile \
    --allowed-o-auth-flows-user-pool-client \
    --supported-identity-providers COGNITO \
    --callback-urls "$CALLBACK_URL" "$CALLBACK_URL_WWW" \
    --logout-urls "$LOGOUT_URL" "$LOGOUT_URL_WWW" \
    --query "UserPoolClient.ClientId" --output text)
  echo "   تم الإنشاء: $CLIENT_ID"
fi

echo "3. إنشاء نطاق تسجيل الدخول (Hosted UI): ${COGNITO_DOMAIN_PREFIX}.auth.${AWS_REGION}.amazoncognito.com"
if aws cognito-idp describe-user-pool-domain --domain "$COGNITO_DOMAIN_PREFIX" --region "$AWS_REGION" \
    --query "DomainDescription.UserPool" --output text 2>/dev/null | grep -q "$POOL_ID"; then
  echo "   (النطاق موجود مسبقًا)"
else
  aws cognito-idp create-user-pool-domain \
    --domain "$COGNITO_DOMAIN_PREFIX" \
    --user-pool-id "$POOL_ID" \
    --region "$AWS_REGION" > /dev/null || echo "   (تنبيه: البادئة قد تكون محجوزة — غيّر COGNITO_DOMAIN_PREFIX أعلاه وأعد التشغيل)"
fi

cat > "$STATE_FILE" <<EOF
POOL_ID=$POOL_ID
CLIENT_ID=$CLIENT_ID
AWS_REGION=$AWS_REGION
COGNITO_DOMAIN_PREFIX=$COGNITO_DOMAIN_PREFIX
CALLBACK_URL=$CALLBACK_URL
LOGOUT_URL=$LOGOUT_URL
EOF

echo ""
echo "===================== COGNITO CONFIG ====================="
echo "انسخ هذه القيم إلى basma-center/js/auth-config.js:"
echo ""
echo "  cognitoDomain: \"${COGNITO_DOMAIN_PREFIX}.auth.${AWS_REGION}.amazoncognito.com\""
echo "  clientId:      \"${CLIENT_ID}\""
echo "  region:        \"${AWS_REGION}\""
echo ""
echo "روابط التحويل المسجّلة حاليًا في Cognito (www وبدون www معًا):"
echo "  بعد الدخول:  $CALLBACK_URL"
echo "               $CALLBACK_URL_WWW"
echo "  بعد الخروج:  $LOGOUT_URL"
echo "               $LOGOUT_URL_WWW"
echo ""
echo "إن تغيّر نطاق الموقع لاحقًا، عدّل SITE_URL أعلاه وأعد تشغيل هذا السكريبت —"
echo "هو آمن لإعادة التشغيل، يحدّث الإعدادات الموجودة بدل تكرارها."
echo "============================================================"
