"""مركز بسمه — إنشاء تسجيل يوم عمل (POST /entries)

الحقول: التاريخ، من الحصة، حتى الحصة (الحصة = 45 دقيقة)، المدرسة، الصف/الطالب/المجموعة، تقرير نصي،
فاتورة (ملف)، تقرير ساعات (ملف). عدد الحصص والساعات يُحسب هنا — لا نثق بقيمة محسوبة في المتصفح.
"من الحصة الأولى حتى الثانية" = حصتان = 90 دقيقة = 1.5 ساعة.
startTime/endTime (النظام القديم بالساعات) ما زالت مقبولة للتوافق مع صفحات قديمة في الكاش.
"""
import json
import os
import re
import time
import uuid
from decimal import Decimal

import boto3

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])

# الأوقات بفارق نصف ساعة فقط: الدقائق 00 أو 30
TIME_RE = re.compile(r"^([01]\d|2[0-3]):(00|30)$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
MAX_REPORT = 8000
MAX_FIELD = 200
PERIOD_MIN = 45   # مدة الحصة بالدقائق
MAX_PERIOD = 10   # أعلى رقم حصة في اليوم


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    email = claims.get("email")
    if not email:
        return _resp(401, {"error": "unauthorized"})

    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _resp(400, {"error": "invalid JSON"})

    date = str(body.get("date") or "").strip()
    school = str(body.get("school") or "").strip()
    group = str(body.get("group") or "").strip()
    report = str(body.get("report") or "").strip()
    invoice_key = body.get("invoiceKey") or None
    hours_report_key = body.get("hoursReportKey") or None

    if not DATE_RE.match(date):
        return _resp(400, {"error": "التاريخ مطلوب"})
    span, err = _parse_span(body)
    if err:
        return _resp(400, {"error": err})
    if not school or len(school) > MAX_FIELD:
        return _resp(400, {"error": "اسم المدرسة مطلوب"})
    if not group or len(group) > MAX_FIELD:
        return _resp(400, {"error": "اسم الصف / الطالب / المجموعة مطلوب"})
    if len(report) > MAX_REPORT:
        return _resp(400, {"error": f"التقرير أطول من {MAX_REPORT} حرف"})

    # الملفات يجب أن تكون مرفوعة من نفس المستخدم (المسار يبدأ ببريده)
    for key in (invoice_key, hours_report_key):
        if key and not str(key).startswith(f"{email}/"):
            return _resp(403, {"error": "forbidden file key"})

    entry_id = str(uuid.uuid4())
    item = {
        "id": entry_id,
        "email": email,
        "name": " ".join(filter(None, [claims.get("given_name"), claims.get("family_name")])),
        "date": date,
        "year_month": date[:7],
        **span,
        "school": school,
        "group": group,
        "report": report,
        "invoice_key": invoice_key,
        "hours_report_key": hours_report_key,
        "created_at": int(time.time()),
    }
    table.put_item(Item=item)
    return _resp(200, {"id": entry_id, "hours": float(item["hours"]), "periods": item.get("periods")})


def _parse_span(body):
    """يعيد (حقول المدة, None) أو (None, رسالة خطأ). الحصص أولًا؛ الأوقات للتوافق فقط."""
    if body.get("periodFrom") not in (None, "") or body.get("periodTo") not in (None, ""):
        try:
            pf, pt = int(body.get("periodFrom")), int(body.get("periodTo"))
        except (TypeError, ValueError):
            return None, "اختاروا الحصة الأولى والأخيرة"
        if not (1 <= pf <= MAX_PERIOD and 1 <= pt <= MAX_PERIOD):
            return None, f"رقم الحصة بين 1 و {MAX_PERIOD}"
        if pt < pf:
            return None, "حصة النهاية يجب أن تكون نفس حصة البداية أو بعدها"
        periods = pt - pf + 1
        return {"period_from": pf, "period_to": pt, "periods": periods,
                "start_time": None, "end_time": None,
                "hours": Decimal(str(round(periods * PERIOD_MIN / 60, 2)))}, None
    start = str(body.get("startTime") or "").strip()
    end = str(body.get("endTime") or "").strip()
    if not TIME_RE.match(start) or not TIME_RE.match(end):
        return None, "اختاروا من الحصة وحتى الحصة"
    minutes = _to_min(end) - _to_min(start)
    if minutes <= 0:
        return None, "ساعة النهاية يجب أن تكون بعد ساعة البداية"
    return {"start_time": start, "end_time": end,
            "period_from": None, "period_to": None, "periods": None,
            "hours": Decimal(str(round(minutes / 60, 2)))}, None


def _to_min(hhmm):
    h, m = hhmm.split(":")
    return int(h) * 60 + int(m)


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
