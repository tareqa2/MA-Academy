#!/usr/bin/env bash
# مركز بسمه — إرسال التقارير بالبريد من info@ma-academy.co.il عبر Amazon SES
# يشغَّل مرة واحدة (آمن للتكرار). من Git Bash:
#   cd /c/ma-academy/aws-setup/basma-timesheet && ./setup-basma-email.sh
#
# ماذا يفعل:
#   1. يسجّل الدومين ma-academy.co.il في SES (إن لم يكن مسجّلًا)
#   2. يضيف سجلات DKIM (3 CNAME) + DMARC إلى Route 53 — أو يطبعها لإضافتها يدويًا عند المسجّل
#   3. يعطي دالة الإدارة صلاحية إرسال البريد
#   4. يعرض حالة التحقق ووضع الحساب (تجربة sandbox / إنتاج)
set -euo pipefail
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*" PYTHONUTF8=1 PYTHONIOENCODING=utf-8

AWS_REGION="us-east-1"
DOMAIN="ma-academy.co.il"
SENDER="info@${DOMAIN}"
ROLE_NAME="basma-timesheet-lambda-role"

echo "1. SES: تسجيل الدومين $DOMAIN"
if aws sesv2 get-email-identity --email-identity "$DOMAIN" --region "$AWS_REGION" >/dev/null 2>&1; then
  echo "   (مسجّل مسبقًا)"
else
  aws sesv2 create-email-identity --email-identity "$DOMAIN" --region "$AWS_REGION" >/dev/null
  echo "   تم التسجيل"
fi
TOKENS=$(aws sesv2 get-email-identity --email-identity "$DOMAIN" --region "$AWS_REGION" \
  --query "DkimAttributes.Tokens" --output text)

echo "2. سجلات DNS (DKIM + DMARC)"
ZONE_ID=$(aws route53 list-hosted-zones-by-name --dns-name "${DOMAIN}." \
  --query "HostedZones[?Name=='${DOMAIN}.'].Id | [0]" --output text 2>/dev/null || echo "None")
HAS_DMARC=""
if [ -n "$ZONE_ID" ] && [ "$ZONE_ID" != "None" ]; then
  ZONE_ID="${ZONE_ID##*/}"
  HAS_DMARC=$(aws route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID" \
    --query "ResourceRecordSets[?Name=='_dmarc.${DOMAIN}.' && Type=='TXT'].Name | [0]" --output text)
fi

CHANGES=""
for t in $TOKENS; do
  CHANGES+="{\"Action\":\"UPSERT\",\"ResourceRecordSet\":{\"Name\":\"${t}._domainkey.${DOMAIN}\",\"Type\":\"CNAME\",\"TTL\":1800,\"ResourceRecords\":[{\"Value\":\"${t}.dkim.amazonses.com\"}]}},"
done
if [ -z "$HAS_DMARC" ] || [ "$HAS_DMARC" == "None" ]; then
  # p=none: مراقبة فقط — لا يرفض أي بريد، لكنه يحسّن الوصول لصندوق الوارد (Gmail/Outlook)
  CHANGES+="{\"Action\":\"UPSERT\",\"ResourceRecordSet\":{\"Name\":\"_dmarc.${DOMAIN}\",\"Type\":\"TXT\",\"TTL\":1800,\"ResourceRecords\":[{\"Value\":\"\\\"v=DMARC1; p=none;\\\"\"}]}},"
fi
CHANGES="${CHANGES%,}"

if [ -n "$ZONE_ID" ] && [ "$ZONE_ID" != "None" ]; then
  aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" \
    --change-batch "{\"Comment\":\"SES DKIM for basma reports\",\"Changes\":[${CHANGES}]}" >/dev/null
  echo "   أُضيفت إلى Route 53 (zone $ZONE_ID)"
else
  echo "   لا توجد Hosted Zone في Route 53 — أضيفوا هذه السجلات يدويًا عند مسجّل الدومين:"
  for t in $TOKENS; do echo "     CNAME  ${t}._domainkey.${DOMAIN}  →  ${t}.dkim.amazonses.com"; done
  echo "     TXT    _dmarc.${DOMAIN}  →  \"v=DMARC1; p=none;\""
fi

echo "3. صلاحية إرسال البريد لدوال Lambda ($ROLE_NAME)"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
aws iam put-role-policy --role-name "$ROLE_NAME" --policy-name basma-ses-send --policy-document "{
  \"Version\": \"2012-10-17\",
  \"Statement\": [{
    \"Effect\": \"Allow\",
    \"Action\": [\"ses:SendEmail\", \"ses:SendRawEmail\"],
    \"Resource\": \"arn:aws:ses:${AWS_REGION}:${ACCOUNT_ID}:identity/*\"
  }]
}"
# ملاحظة: بدون شرط ses:FromAddress — في وضع sandbox يفحص SES الصلاحية على هوية المستلِم أيضًا فيرفض الشرط.
# عنوان المرسل ثابت في الكود (admin.py: SENDER) والصلاحية محصورة بهويات هذا الحساب فقط.
echo "   تم (الإرسال عبر هويات SES في هذا الحساب فقط)"

echo "4. الحالة"
VERIFIED=$(aws sesv2 get-email-identity --email-identity "$DOMAIN" --region "$AWS_REGION" \
  --query "VerifiedForSendingStatus" --output text)
PROD=$(aws sesv2 get-account --region "$AWS_REGION" --query "ProductionAccessEnabled" --output text)
echo "   الدومين جاهز للإرسال: $VERIFIED   (False في البداية — يصبح True خلال دقائق حتى ساعة بعد انتشار DNS)"
echo "   حساب إنتاج (إرسال لأي عنوان): $PROD"
if [ "$PROD" != "True" ]; then
  cat <<MSG

   ⚠ الحساب في وضع التجربة (sandbox): الإرسال يعمل فقط لعناوين تم التحقق منها.
   لتجربة الإرسال الآن لعنوانكم:
     aws sesv2 create-email-identity --email-identity YOUR@EMAIL --region $AWS_REGION
     (يصلكم بريد من AWS فيه رابط تأكيد)
   لطلب الإرسال لأي عنوان (موافقة AWS خلال ~24 ساعة):
     aws sesv2 put-account-details --region $AWS_REGION --production-access-enabled \\
       --mail-type TRANSACTIONAL --website-url https://${DOMAIN} --contact-language EN \\
       --use-case-description "Internal hours reports (PDF/Word) sent by Basma center admins from ${SENDER} to schools and staff on demand. Low volume (under 100 emails/month), no marketing, no mailing lists."
MSG
fi
echo "تم."
