"""مركز بسمه — أدوات الإدارة (لحسابات مجموعة admins فقط)

دالة واحدة تخدم عدة مسارات (حسب routeKey):
  GET    /admin/users                    قائمة المستخدمين في Cognito
  DELETE /admin/users?username=...       حذف مستخدم (&deleteEntries=1 يحذف تسجيلاته وملفاتها أيضًا)
  POST   /admin/entries                  إضافة تسجيل باسم موظف/ة {email, date, periodFrom, periodTo, school, group, report}
  PUT    /admin/entries/{id}             تعديل تسجيل ساعات (نفس حقول الإضافة + name نص حر — الملفات المرفقة تبقى كما هي)
  DELETE /admin/entries/{id}             حذف تسجيل ساعات (مع ملفاته المرفقة في S3)

نظام الحصص (الحصة = 45 دقيقة): periodFrom/periodTo من 1 حتى MAX_PERIOD، والساعات = الحصص × 0.75.
startTime/endTime (النظام القديم) ما زالت مقبولة للتوافق — نفس القاعدة في create_entry.py.
"""
import json
import os
import re
import time
import uuid
from decimal import Decimal

import boto3
from boto3.dynamodb.conditions import Attr

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])
s3 = boto3.client("s3")
cognito = boto3.client("cognito-idp")
BUCKET = os.environ["FILES_BUCKET"]
POOL_ID = os.environ["POOL_ID"]

TIME_RE = re.compile(r"^([01]\d|2[0-3]):(00|30)$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
MAX_REPORT = 8000
MAX_FIELD = 200
PERIOD_MIN = 45   # مدة الحصة بالدقائق
MAX_PERIOD = 10   # أعلى رقم حصة في اليوم


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    me = (claims.get("email") or "").lower()
    if not me:
        return _resp(401, {"error": "unauthorized"})
    if "admins" not in (claims.get("cognito:groups") or ""):
        return _resp(403, {"error": "هذه العملية لحسابات الإدارة فقط"})

    route = event.get("routeKey", "")
    qs = event.get("queryStringParameters") or {}
    path = event.get("pathParameters") or {}

    if route == "GET /admin/users":
        return _list_users()
    if route == "DELETE /admin/users":
        return _delete_user(me, qs.get("username"), qs.get("deleteEntries") == "1")
    if route == "POST /admin/entries":
        try:
            body = json.loads(event.get("body") or "{}")
        except json.JSONDecodeError:
            return _resp(400, {"error": "invalid JSON"})
        return _create_entry(me, body)
    if route == "PUT /admin/entries/{id}":
        try:
            body = json.loads(event.get("body") or "{}")
        except json.JSONDecodeError:
            return _resp(400, {"error": "invalid JSON"})
        return _update_entry(me, path.get("id"), body)
    if route == "DELETE /admin/entries/{id}":
        return _delete_entry(path.get("id"))
    return _resp(404, {"error": "not found"})


# ---------------- المستخدمون ----------------
def _all_users():
    users, token = [], None
    while True:
        kw = {"UserPoolId": POOL_ID, "Limit": 60}
        if token:
            kw["PaginationToken"] = token
        r = cognito.list_users(**kw)
        users.extend(r.get("Users", []))
        token = r.get("PaginationToken")
        if not token:
            return users


def _admin_usernames():
    names, token = set(), None
    while True:
        kw = {"UserPoolId": POOL_ID, "GroupName": "admins", "Limit": 60}
        if token:
            kw["NextToken"] = token
        r = cognito.list_users_in_group(**kw)
        names.update(u["Username"] for u in r.get("Users", []))
        token = r.get("NextToken")
        if not token:
            return names


def _attrs(u):
    return {a["Name"]: a["Value"] for a in u.get("Attributes", [])}


def _list_users():
    admins = _admin_usernames()
    out = []
    for u in _all_users():
        a = _attrs(u)
        out.append({
            "username": u["Username"],
            "email": (a.get("email") or "").lower(),
            "name": " ".join(filter(None, [a.get("given_name"), a.get("family_name")])),
            "phone": a.get("phone_number", ""),
            "status": u.get("UserStatus", ""),
            "enabled": u.get("Enabled", True),
            "created": u.get("UserCreateDate"),
            "is_admin": u["Username"] in admins,
        })
    out.sort(key=lambda x: (x["name"] or x["email"]))
    return _resp(200, out)


def _find_user_by_email(email):
    r = cognito.list_users(UserPoolId=POOL_ID, Filter=f'email = "{email}"', Limit=1)
    users = r.get("Users", [])
    return users[0] if users else None


def _delete_user(me, username, delete_entries):
    if not username:
        return _resp(400, {"error": "missing username"})
    try:
        u = cognito.admin_get_user(UserPoolId=POOL_ID, Username=username)
    except cognito.exceptions.UserNotFoundException:
        return _resp(404, {"error": "المستخدم غير موجود"})
    email = ({a["Name"]: a["Value"] for a in u.get("UserAttributes", [])}.get("email") or "").lower()
    if email == me:
        return _resp(400, {"error": "لا يمكن حذف حسابك الشخصي"})
    if username in _admin_usernames():
        return _resp(400, {"error": "لا يمكن حذف حساب إدارة من هنا — أزيلوه من مجموعة admins أولًا"})

    removed = 0
    if delete_entries and email:
        for item in _scan(Attr("email").eq(email)):
            _remove_entry(item)
            removed += 1
    cognito.admin_delete_user(UserPoolId=POOL_ID, Username=username)
    return _resp(200, {"deleted": True, "entriesDeleted": removed})


# ---------------- التسجيلات ----------------
def _validate(body, keep_times=()):
    """يعيد (fields, None) أو (None, response). fields["span"] = حقول المدة الجاهزة للحفظ.
    keep_times: أوقات قديمة مسموح إبقاؤها (تسجيلات النظام القديم) — عند التعديل فقط."""
    f = {k: str(body.get(k) or "").strip() for k in ("email", "date", "school", "group", "report")}
    f["email"] = f["email"].lower()

    if not f["email"]:
        return None, _resp(400, {"error": "اختاروا الموظف/ة"})
    if not DATE_RE.match(f["date"]):
        return None, _resp(400, {"error": "التاريخ مطلوب"})
    span, err = _parse_span(body, keep_times)
    if err:
        return None, _resp(400, {"error": err})
    f["span"] = span
    if not f["school"] or len(f["school"]) > MAX_FIELD:
        return None, _resp(400, {"error": "اسم المدرسة مطلوب"})
    if not f["group"] or len(f["group"]) > MAX_FIELD:
        return None, _resp(400, {"error": "اسم الصف / الطالب / المجموعة مطلوب"})
    if len(f["report"]) > MAX_REPORT:
        return None, _resp(400, {"error": f"التقرير أطول من {MAX_REPORT} حرف"})
    return f, None


def _parse_span(body, keep_times=()):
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

    def time_ok(t):
        return bool(TIME_RE.match(t)) or (t and t in keep_times)

    if not time_ok(start) or not time_ok(end):
        return None, "اختاروا من الحصة وحتى الحصة"
    minutes = _to_min(end) - _to_min(start)
    if minutes <= 0:
        return None, "ساعة النهاية يجب أن تكون بعد ساعة البداية"
    return {"start_time": start, "end_time": end,
            "period_from": None, "period_to": None, "periods": None,
            "hours": Decimal(str(round(minutes / 60, 2)))}, None


def _create_entry(me, body):
    f, err = _validate(body)
    if err:
        return err
    email, date = f["email"], f["date"]
    school, group, report = f["school"], f["group"], f["report"]

    user = _find_user_by_email(email)
    if not user:
        return _resp(404, {"error": "لا يوجد مستخدم بهذا البريد"})
    a = _attrs(user)

    entry_id = str(uuid.uuid4())
    item = {
        "id": entry_id,
        "email": a.get("email") or email,
        "name": " ".join(filter(None, [a.get("given_name"), a.get("family_name")])),
        "date": date,
        "year_month": date[:7],
        **f["span"],
        "school": school,
        "group": group,
        "report": report,
        "invoice_key": None,
        "hours_report_key": None,
        "created_at": int(time.time()),
        "created_by": me,
    }
    table.put_item(Item=item)
    return _resp(200, {"id": entry_id, "hours": float(item["hours"]), "periods": item.get("periods")})


def _update_entry(me, entry_id, body):
    if not entry_id:
        return _resp(400, {"error": "missing id"})
    item = table.get_item(Key={"id": entry_id}).get("Item")
    if not item:
        return _resp(404, {"error": "التسجيل غير موجود"})

    keep = tuple(t for t in (item.get("start_time"), item.get("end_time")) if t)
    f, err = _validate(body, keep_times=keep)
    if err:
        return err

    # تغيير الموظف/ة: نتحقق أنه موجود ونحدّث الاسم. نفس الموظف/ة: لا حاجة لـ Cognito
    # (يسمح بتعديل تسجيلات موظف/ة حُذف حسابه)
    if f["email"] != (item.get("email") or "").lower():
        user = _find_user_by_email(f["email"])
        if not user:
            return _resp(404, {"error": "لا يوجد مستخدم بهذا البريد"})
        a = _attrs(user)
        item["email"] = a.get("email") or f["email"]
        item["name"] = " ".join(filter(None, [a.get("given_name"), a.get("family_name")]))

    # الاسم المعروض نص حر (الحساب/البريد يبقى نفسه — التقارير حسب الموظف/ة تعتمد البريد)
    if "name" in body:
        name = str(body.get("name") or "").strip()
        if not name or len(name) > MAX_FIELD:
            return _resp(400, {"error": "الاسم مطلوب"})
        item["name"] = name

    item.update({
        "date": f["date"],
        "year_month": f["date"][:7],
        **f["span"],
        "school": f["school"],
        "group": f["group"],
        "report": f["report"],
        "updated_at": int(time.time()),
        "updated_by": me,
    })
    table.put_item(Item=item)  # الملفات المرفقة (invoice_key...) تبقى كما هي
    return _resp(200, {"id": entry_id, "hours": float(item["hours"]), "periods": item.get("periods")})


def _delete_entry(entry_id):
    if not entry_id:
        return _resp(400, {"error": "missing id"})
    item = table.get_item(Key={"id": entry_id}).get("Item")
    if not item:
        return _resp(404, {"error": "التسجيل غير موجود"})
    _remove_entry(item)
    return _resp(200, {"deleted": True})


def _remove_entry(item):
    for field in ("invoice_key", "hours_report_key", "file_key"):
        if item.get(field):
            try:
                s3.delete_object(Bucket=BUCKET, Key=item[field])
            except Exception:
                pass  # ملف مفقود لا يمنع حذف التسجيل
    table.delete_item(Key={"id": item["id"]})


def _scan(filter_expr):
    items, kw = [], {"FilterExpression": filter_expr}
    while True:
        r = table.scan(**kw)
        items.extend(r.get("Items", []))
        if "LastEvaluatedKey" not in r:
            return items
        kw["ExclusiveStartKey"] = r["LastEvaluatedKey"]


def _to_min(hhmm):
    h, m = hhmm.split(":")
    return int(h) * 60 + int(m)


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
