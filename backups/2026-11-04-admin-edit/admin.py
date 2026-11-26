"""مركز بسمه — أدوات الإدارة (لحسابات مجموعة admins فقط)

دالة واحدة تخدم عدة مسارات (حسب routeKey):
  GET    /admin/users                    قائمة المستخدمين في Cognito
  DELETE /admin/users?username=...       حذف مستخدم (&deleteEntries=1 يحذف تسجيلاته وملفاتها أيضًا)
  POST   /admin/entries                  إضافة تسجيل ساعات باسم موظف/ة {email, date, startTime, endTime, school, group, report}
  DELETE /admin/entries/{id}             حذف تسجيل ساعات (مع ملفاته المرفقة في S3)

الأوقات بفارق نصف ساعة فقط (:00 أو :30) — نفس القاعدة في create_entry.py.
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
def _create_entry(me, body):
    email = str(body.get("email") or "").strip().lower()
    date = str(body.get("date") or "").strip()
    start = str(body.get("startTime") or "").strip()
    end = str(body.get("endTime") or "").strip()
    school = str(body.get("school") or "").strip()
    group = str(body.get("group") or "").strip()
    report = str(body.get("report") or "").strip()

    if not email:
        return _resp(400, {"error": "اختاروا الموظف/ة"})
    if not DATE_RE.match(date):
        return _resp(400, {"error": "التاريخ مطلوب"})
    if not TIME_RE.match(start) or not TIME_RE.match(end):
        return _resp(400, {"error": "ساعة البداية والنهاية مطلوبتان (بفارق نصف ساعة: :00 أو :30)"})
    minutes = _to_min(end) - _to_min(start)
    if minutes <= 0:
        return _resp(400, {"error": "ساعة النهاية يجب أن تكون بعد ساعة البداية"})
    if not school or len(school) > MAX_FIELD:
        return _resp(400, {"error": "اسم المدرسة مطلوب"})
    if not group or len(group) > MAX_FIELD:
        return _resp(400, {"error": "اسم الصف / الطالب / المجموعة مطلوب"})
    if len(report) > MAX_REPORT:
        return _resp(400, {"error": f"التقرير أطول من {MAX_REPORT} حرف"})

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
        "start_time": start,
        "end_time": end,
        "hours": Decimal(str(round(minutes / 60, 2))),
        "school": school,
        "group": group,
        "report": report,
        "invoice_key": None,
        "hours_report_key": None,
        "created_at": int(time.time()),
        "created_by": me,
    }
    table.put_item(Item=item)
    return _resp(200, {"id": entry_id, "hours": float(item["hours"])})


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
