"""بوابة أكاديمية منى القاسم — API واحد لكل الأدوار

الأدوار (مجموعات Cognito): admins (كل شيء) · teachers (دوراتهم فقط) · students (دوراتهم، بياناتهم فقط)
كل طلب يُفحص هنا: الدور + هل المستخدم عضو في الدورة. لا شيء يُعتمد على ما تخفيه الواجهة.

جدول واحد (pk, sk):
  COURSES            / COURSE#<cid>             فهرس الدورات (للإدارة)
  COURSE#<cid>       / META                     name, diploma, startDate, endDate
  COURSE#<cid>       / MEMBER#<email>           role(teacher|student), name, phone
  USER#<email>       / COURSE#<cid>             فهرس عكسي: دورات المستخدم
  COURSE#<cid>       / SESSION#<sid>            date, title, code, codeUntil
  COURSE#<cid>       / ATT#<sid>#<email>        status(present|late|absent|excused), by, at
  COURSE#<cid>       / GITEM#<gid>              title, max
  COURSE#<cid>       / GRADE#<gid>#<email>      score, note
  COURSE#<cid>       / FILE#<fid>               name, title, key, size, kind(material|submission), owner
  CHECKIN#<email>    / <cid>                    محاولات رمز الحضور الفاشلة (حماية من التخمين)
"""
import json
import os
import re
import secrets
import time
import uuid
from decimal import Decimal
from urllib.parse import unquote

import boto3
from boto3.dynamodb.conditions import Key
from botocore.config import Config

TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
FILES_BUCKET = os.environ["FILES_BUCKET"]
POOL_ID = os.environ["POOL_ID"]
LEADS_BUCKET = os.environ.get("LEADS_BUCKET", "mona-academy-leads")
LEADS_KEY = os.environ.get("LEADS_KEY", "registrations/all_leads.json")
LEADS_IMPORT_KEY = os.environ.get("LEADS_IMPORT_KEY", "registrations/imported_leads.json")
LEADS_REGION = os.environ.get("LEADS_REGION", "il-central-1")
LEAD_STATUS = boto3.resource("dynamodb").Table(os.environ.get("LEAD_STATUS_TABLE", "academy-lead-status"))

s3 = boto3.client("s3", config=Config(signature_version="s3v4"))
leads_s3 = boto3.client("s3", region_name=LEADS_REGION)
cognito = boto3.client("cognito-idp")

ROLES = {"admins": "admin", "teachers": "teacher", "students": "student"}
GROUP_OF = {v: k for k, v in ROLES.items()}
ATT_STATUS = {"present", "late", "absent", "excused"}
PAID_VALUES = {"", "none", "partial", "full"}
LEAD_EDITABLE = {"fullName", "phone", "email", "city", "diploma", "role"}
EMAIL_RE = re.compile(r"^[^@\s,;<>]+@[^@\s,;<>]+\.[^@\s,;<>]{2,}$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
MAX_FILE = 500 * 1024 * 1024
MAX_TEXT = 3000
MAX_FIELD = 200
CODE_FAIL_LIMIT = 8          # محاولات خاطئة مسموحة لكل طالب لكل دورة خلال ساعة


class HttpError(Exception):
    def __init__(self, code, msg):
        super().__init__(msg)
        self.code, self.msg = code, msg


# ======================================================================
# الدخول والتوجيه
# ======================================================================
def handler(event, context):
    try:
        user = _user(event)
        method = event["requestContext"]["http"]["method"]
        path = event.get("rawPath") or "/"
        body = {}
        if event.get("body"):
            try:
                body = json.loads(event["body"])
            except json.JSONDecodeError:
                raise HttpError(400, "invalid JSON")
            if not isinstance(body, dict):
                raise HttpError(400, "invalid JSON")
        for m, pattern, fn in ROUTES:
            if m != method:
                continue
            match = re.fullmatch(pattern, path)
            if match:
                args = [unquote(a) for a in match.groups()]
                return _resp(200, fn(user, body, *args))
        raise HttpError(404, "not found")
    except HttpError as e:
        return _resp(e.code, {"error": e.msg})


def _user(event):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    email = (claims.get("email") or "").lower()
    groups = str(claims.get("cognito:groups") or "")
    role = next((ROLES[g] for g in ("admins", "teachers", "students") if g in groups), None)
    if not email or not role:
        raise HttpError(403, "لا توجد صلاحية لهذا الحساب")
    return {"email": email, "role": role, "name": claims.get("name", "")}


def _admin(user):
    if user["role"] != "admin":
        raise HttpError(403, "هذه العملية للإدارة فقط")


def _member(user, cid):
    """يرجع دور المستخدم في الدورة: admin / teacher / student — أو يرفض"""
    if user["role"] == "admin":
        if not TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": "META"}).get("Item"):
            raise HttpError(404, "الدورة غير موجودة")
        return "admin"
    m = TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": f"MEMBER#{user['email']}"}).get("Item")
    if not m:
        raise HttpError(403, "لست مسجّلًا في هذه الدورة")
    return m["role"]


def _staff(user, cid):
    r = _member(user, cid)
    if r not in ("admin", "teacher"):
        raise HttpError(403, "هذه العملية للأستاذ أو الإدارة فقط")
    return r


def _txt(v, limit=MAX_FIELD):
    return str(v or "").strip()[:limit]


def _new_id():
    return uuid.uuid4().hex[:12]


def _query(pk, prefix=""):
    cond = Key("pk").eq(pk) & Key("sk").begins_with(prefix) if prefix else Key("pk").eq(pk)
    items, kw = [], {"KeyConditionExpression": cond}
    while True:
        page = TABLE.query(**kw)
        items += page.get("Items", [])
        if "LastEvaluatedKey" not in page:
            return items
        kw["ExclusiveStartKey"] = page["LastEvaluatedKey"]


# ======================================================================
# المستخدم الحالي
# ======================================================================
def me(user, body):
    return {"email": user["email"], "role": user["role"], "name": user["name"]}


# ======================================================================
# المستخدمون (إدارة فقط)
# ======================================================================
def list_users(user, body):
    _admin(user)
    out = {}
    for group, role in ROLES.items():
        token = None
        while True:
            kw = {"UserPoolId": POOL_ID, "GroupName": group, "Limit": 60}
            if token:
                kw["NextToken"] = token
            page = cognito.list_users_in_group(**kw)
            for u in page["Users"]:
                a = {x["Name"]: x["Value"] for x in u.get("Attributes", [])}
                email = a.get("email", u["Username"])
                out.setdefault(email, {
                    "email": email, "name": a.get("name", ""), "phone": a.get("phone_number", ""),
                    "status": u.get("UserStatus"), "enabled": u.get("Enabled", True),
                    "created": u["UserCreateDate"].isoformat(), "roles": [],
                })["roles"].append(role)
            token = page.get("NextToken")
            if not token:
                break
    return {"users": sorted(out.values(), key=lambda x: x["created"], reverse=True)}


def _create_user(email, name, phone, role):
    email = email.strip().lower()
    if not EMAIL_RE.match(email):
        raise HttpError(400, "بريد إلكتروني غير صالح")
    if role not in GROUP_OF:
        raise HttpError(400, "دور غير صالح")
    attrs = [{"Name": "email", "Value": email}, {"Name": "email_verified", "Value": "true"}]
    if name:
        attrs.append({"Name": "name", "Value": _txt(name)})
    p = _phone(phone)
    if p:
        attrs.append({"Name": "phone_number", "Value": p})
    created = True
    try:
        cognito.admin_create_user(UserPoolId=POOL_ID, Username=email, UserAttributes=attrs,
                                  DesiredDeliveryMediums=["EMAIL"])
    except cognito.exceptions.UsernameExistsException:
        created = False  # الحساب موجود — نضيف الدور فقط
    cognito.admin_add_user_to_group(UserPoolId=POOL_ID, Username=email, GroupName=GROUP_OF[role])
    return email, created


def _phone(v):
    d = re.sub(r"\D", "", str(v or ""))
    if d.startswith("972"):
        d = d[3:]
    d = d.lstrip("0")
    return "+972" + d if len(d) == 9 else ""


def create_user(user, body):
    _admin(user)
    email, created = _create_user(body.get("email", ""), body.get("name"), body.get("phone"), body.get("role"))
    return {"email": email, "created": created}


def delete_user(user, body, email):
    _admin(user)
    email = email.lower()
    if email == user["email"]:
        raise HttpError(400, "لا يمكن حذف حسابك أنت")
    for link in _query(f"USER#{email}", "COURSE#"):
        cid = link["sk"].split("#", 1)[1]
        TABLE.delete_item(Key={"pk": f"COURSE#{cid}", "sk": f"MEMBER#{email}"})
        TABLE.delete_item(Key={"pk": link["pk"], "sk": link["sk"]})
    try:
        cognito.admin_delete_user(UserPoolId=POOL_ID, Username=email)
    except cognito.exceptions.UserNotFoundException:
        pass
    return {"ok": True}


def set_user_role(user, body, email):
    """تغيير الأدوار: {"roles": ["teacher", ...]}"""
    _admin(user)
    email = email.lower()
    roles = set(body.get("roles") or [])
    if not roles or not roles <= set(GROUP_OF):
        raise HttpError(400, "أدوار غير صالحة")
    if email == user["email"] and "admin" not in roles:
        raise HttpError(400, "لا يمكن إزالة صلاحية الإدارة عن حسابك أنت")
    for role, group in GROUP_OF.items():
        fn = cognito.admin_add_user_to_group if role in roles else cognito.admin_remove_user_from_group
        fn(UserPoolId=POOL_ID, Username=email, GroupName=group)
    return {"ok": True}


def resend_invite(user, body, email):
    _admin(user)
    try:
        cognito.admin_create_user(UserPoolId=POOL_ID, Username=email.lower(),
                                  MessageAction="RESEND", DesiredDeliveryMediums=["EMAIL"])
    except cognito.exceptions.UnsupportedUserStateException:
        raise HttpError(400, "هذا المستخدم فعّل حسابه مسبقًا — يمكنه استخدام 'نسيت كلمة المرور'")
    return {"ok": True}


# ======================================================================
# الدورات
# ======================================================================
def list_courses(user, body):
    if user["role"] == "admin":
        ids = [i["sk"].split("#", 1)[1] for i in _query("COURSES", "COURSE#")]
        roles = {}
    else:
        links = _query(f"USER#{user['email']}", "COURSE#")
        ids = [l["sk"].split("#", 1)[1] for l in links]
        roles = {l["sk"].split("#", 1)[1]: l["role"] for l in links}
    out = []
    for cid in ids:
        meta = TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": "META"}).get("Item")
        if meta:
            out.append({**_course_public(cid, meta), "myRole": roles.get(cid, "admin")})
    out.sort(key=lambda c: c.get("startDate") or "", reverse=True)
    return {"courses": out}


def _course_public(cid, meta):
    return {"id": cid, "name": meta.get("name", ""), "diploma": meta.get("diploma", ""),
            "startDate": meta.get("startDate", ""), "endDate": meta.get("endDate", ""),
            "schedule": meta.get("schedule", ""), "students": int(meta.get("students", 0)),
            "teachers": meta.get("teachers", [])}


def _course_fields(body):
    name = _txt(body.get("name"))
    if not name:
        raise HttpError(400, "اسم الدورة مطلوب")
    f = {"name": name, "diploma": _txt(body.get("diploma")), "schedule": _txt(body.get("schedule"))}
    for k in ("startDate", "endDate"):
        v = _txt(body.get(k))
        if v and not DATE_RE.match(v):
            raise HttpError(400, "تاريخ غير صالح")
        f[k] = v
    return f


def create_course(user, body):
    _admin(user)
    cid = _new_id()
    f = _course_fields(body)
    TABLE.put_item(Item={"pk": f"COURSE#{cid}", "sk": "META", **f, "teachers": [], "students": 0,
                         "createdAt": int(time.time())})
    TABLE.put_item(Item={"pk": "COURSES", "sk": f"COURSE#{cid}", "name": f["name"]})
    return {"id": cid}


def update_course(user, body, cid):
    _admin(user)
    _member(user, cid)
    f = _course_fields(body)
    TABLE.update_item(
        Key={"pk": f"COURSE#{cid}", "sk": "META"},
        UpdateExpression="SET " + ", ".join(f"#{k} = :{k}" for k in f),
        ExpressionAttributeNames={f"#{k}": k for k in f},
        ExpressionAttributeValues={f":{k}": v for k, v in f.items()},
    )
    return {"ok": True}


def delete_course(user, body, cid):
    _admin(user)
    _member(user, cid)
    items = _query(f"COURSE#{cid}")
    with TABLE.batch_writer() as bw:
        for it in items:
            if it["sk"].startswith("MEMBER#"):
                bw.delete_item(Key={"pk": f"USER#{it['sk'][7:]}", "sk": f"COURSE#{cid}"})
            if it["sk"].startswith("FILE#"):
                s3.delete_object(Bucket=FILES_BUCKET, Key=it["key"])
            bw.delete_item(Key={"pk": it["pk"], "sk": it["sk"]})
        bw.delete_item(Key={"pk": "COURSES", "sk": f"COURSE#{cid}"})
    return {"ok": True}


def get_course(user, body, cid):
    my = _member(user, cid)
    staff = my in ("admin", "teacher")
    me_ = user["email"]
    items = _query(f"COURSE#{cid}")
    out = {"myRole": my, "members": [], "sessions": [], "attendance": [], "gradeItems": [],
           "grades": [], "files": []}
    now = int(time.time())
    for it in items:
        sk = it["sk"]
        if sk == "META":
            out["course"] = _course_public(cid, it)
        elif sk.startswith("MEMBER#"):
            email = sk[7:]
            if staff or it["role"] == "teacher" or email == me_:
                m = {"email": email, "role": it["role"], "name": it.get("name", "")}
                if staff:
                    m["phone"] = it.get("phone", "")
                out["members"].append(m)
        elif sk.startswith("SESSION#"):
            s = {"id": sk[8:], "date": it.get("date", ""), "title": it.get("title", "")}
            open_ = int(it.get("codeUntil", 0)) > now
            s["codeOpen"] = open_
            if staff and open_:
                s["code"], s["codeUntil"] = it.get("code"), int(it["codeUntil"])
            out["sessions"].append(s)
        elif sk.startswith("ATT#"):
            sid, email = sk[4:].split("#", 1)
            if staff or email == me_:
                out["attendance"].append({"sessionId": sid, "email": email, "status": it["status"],
                                          "by": it.get("by", ""), "at": int(it.get("at", 0))})
        elif sk.startswith("GITEM#"):
            out["gradeItems"].append({"id": sk[6:], "title": it.get("title", ""),
                                      "max": float(it.get("max", 100))})
        elif sk.startswith("GRADE#"):
            gid, email = sk[6:].split("#", 1)
            if staff or email == me_:
                out["grades"].append({"itemId": gid, "email": email,
                                      "score": float(it["score"]) if it.get("score") is not None else None,
                                      "note": it.get("note", "")})
        elif sk.startswith("FILE#"):
            if it["kind"] == "material" or staff or it.get("owner") == me_:
                out["files"].append({"id": sk[5:], "name": it["name"], "title": it.get("title", ""),
                                     "size": int(it.get("size", 0)), "kind": it["kind"],
                                     "owner": it.get("owner", ""), "ownerName": it.get("ownerName", ""),
                                     "uploadedAt": int(it.get("uploadedAt", 0))})
    out["sessions"].sort(key=lambda s: s["date"])
    out["files"].sort(key=lambda f: f["uploadedAt"], reverse=True)
    return out


# ---------- الأعضاء ----------
def add_member(user, body, cid):
    _admin(user)
    _member(user, cid)
    email = _txt(body.get("email")).lower()
    role = body.get("role")
    if role not in ("teacher", "student"):
        raise HttpError(400, "الدور يجب أن يكون أستاذ أو طالب")
    try:
        u = cognito.admin_get_user(UserPoolId=POOL_ID, Username=email)
    except cognito.exceptions.UserNotFoundException:
        raise HttpError(404, "لا يوجد حساب بهذا البريد — أنشئوه أولًا من تبويب المستخدمين")
    a = {x["Name"]: x["Value"] for x in u.get("UserAttributes", [])}
    _enroll(cid, email, role, a.get("name", ""), a.get("phone_number", ""))
    return {"ok": True}


def _enroll(cid, email, role, name, phone):
    meta = TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": "META"})["Item"]
    prev = TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": f"MEMBER#{email}"}).get("Item")
    TABLE.put_item(Item={"pk": f"COURSE#{cid}", "sk": f"MEMBER#{email}", "role": role,
                         "name": name, "phone": phone})
    TABLE.put_item(Item={"pk": f"USER#{email}", "sk": f"COURSE#{cid}", "role": role})
    _recount(cid, meta)
    return prev is None


def _recount(cid, meta=None):
    members = _query(f"COURSE#{cid}", "MEMBER#")
    teachers = [m.get("name") or m["sk"][7:] for m in members if m["role"] == "teacher"]
    students = sum(1 for m in members if m["role"] == "student")
    TABLE.update_item(Key={"pk": f"COURSE#{cid}", "sk": "META"},
                      UpdateExpression="SET teachers = :t, students = :s",
                      ExpressionAttributeValues={":t": teachers, ":s": students})


def remove_member(user, body, cid, email):
    _admin(user)
    _member(user, cid)
    email = email.lower()
    TABLE.delete_item(Key={"pk": f"COURSE#{cid}", "sk": f"MEMBER#{email}"})
    TABLE.delete_item(Key={"pk": f"USER#{email}", "sk": f"COURSE#{cid}"})
    _recount(cid)
    return {"ok": True}


# ---------- اللقاءات والحضور ----------
def create_session(user, body, cid):
    _staff(user, cid)
    date = _txt(body.get("date"))
    if not DATE_RE.match(date):
        raise HttpError(400, "تاريخ اللقاء مطلوب")
    sid = _new_id()
    TABLE.put_item(Item={"pk": f"COURSE#{cid}", "sk": f"SESSION#{sid}", "date": date,
                         "title": _txt(body.get("title")), "codeUntil": 0})
    return {"id": sid}


def update_session(user, body, cid, sid):
    _staff(user, cid)
    key = {"pk": f"COURSE#{cid}", "sk": f"SESSION#{sid}"}
    if not TABLE.get_item(Key=key).get("Item"):
        raise HttpError(404, "اللقاء غير موجود")
    if "openCode" in body:
        minutes = max(1, min(int(body.get("openCode") or 15), 180))
        code = f"{secrets.randbelow(10000):04d}"
        until = int(time.time()) + minutes * 60
        TABLE.update_item(Key=key, UpdateExpression="SET code = :c, codeUntil = :u",
                          ExpressionAttributeValues={":c": code, ":u": until})
        return {"code": code, "codeUntil": until}
    if body.get("closeCode"):
        TABLE.update_item(Key=key, UpdateExpression="SET codeUntil = :z", ExpressionAttributeValues={":z": 0})
        return {"ok": True}
    date = _txt(body.get("date"))
    if not DATE_RE.match(date):
        raise HttpError(400, "تاريخ غير صالح")
    TABLE.update_item(Key=key, UpdateExpression="SET #d = :d, title = :t",
                      ExpressionAttributeNames={"#d": "date"},
                      ExpressionAttributeValues={":d": date, ":t": _txt(body.get("title"))})
    return {"ok": True}


def delete_session(user, body, cid, sid):
    _staff(user, cid)
    with TABLE.batch_writer() as bw:
        for it in _query(f"COURSE#{cid}", f"ATT#{sid}#"):
            bw.delete_item(Key={"pk": it["pk"], "sk": it["sk"]})
        bw.delete_item(Key={"pk": f"COURSE#{cid}", "sk": f"SESSION#{sid}"})
    return {"ok": True}


def set_attendance(user, body, cid):
    """الأستاذ/الإدارة: {"sessionId", "records": [{"email", "status"}]} — status فارغ = حذف"""
    _staff(user, cid)
    sid = _txt(body.get("sessionId"))
    if not TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": f"SESSION#{sid}"}).get("Item"):
        raise HttpError(404, "اللقاء غير موجود")
    students = {m["sk"][7:] for m in _query(f"COURSE#{cid}", "MEMBER#") if m["role"] == "student"}
    now = int(time.time())
    with TABLE.batch_writer() as bw:
        for r in body.get("records") or []:
            email = _txt(r.get("email")).lower()
            if email not in students:
                continue
            key = {"pk": f"COURSE#{cid}", "sk": f"ATT#{sid}#{email}"}
            if not r.get("status"):
                bw.delete_item(Key=key)
            elif r["status"] in ATT_STATUS:
                bw.put_item(Item={**key, "status": r["status"], "by": user["email"], "at": now})
    return {"ok": True}


def checkin(user, body, cid):
    """الطالب يسجّل حضوره برمز اللقاء"""
    if _member(user, cid) != "student":
        raise HttpError(403, "تسجيل الحضور بالرمز للطلاب فقط")
    me_ = user["email"]
    now = int(time.time())
    guard_key = {"pk": f"CHECKIN#{me_}", "sk": cid}
    guard = TABLE.get_item(Key=guard_key).get("Item") or {}
    fails = int(guard.get("fails", 0)) if now - int(guard.get("since", 0)) < 3600 else 0
    if fails >= CODE_FAIL_LIMIT:
        raise HttpError(429, "محاولات خاطئة كثيرة — اطلبوا من الأستاذ تسجيل حضوركم")
    code = re.sub(r"\D", "", str(body.get("code") or ""))
    for s in _query(f"COURSE#{cid}", "SESSION#"):
        if int(s.get("codeUntil", 0)) > now and code and secrets.compare_digest(code, s.get("code", "")):
            sid = s["sk"][8:]
            TABLE.put_item(Item={"pk": f"COURSE#{cid}", "sk": f"ATT#{sid}#{me_}",
                                 "status": "present", "by": "self", "at": now})
            TABLE.delete_item(Key=guard_key)
            return {"ok": True, "sessionId": sid, "date": s.get("date"), "title": s.get("title", "")}
    TABLE.put_item(Item={**guard_key, "fails": fails + 1, "since": guard.get("since", now) if fails else now})
    raise HttpError(400, "الرمز غير صحيح أو انتهت صلاحيته")


# ---------- العلامات ----------
def create_grade_item(user, body, cid):
    _staff(user, cid)
    title = _txt(body.get("title"))
    if not title:
        raise HttpError(400, "اسم البند مطلوب (مثلًا: مهمة 1، امتحان نهائي)")
    try:
        mx = Decimal(str(body.get("max") or 100))
    except Exception:
        raise HttpError(400, "العلامة القصوى غير صالحة")
    if mx <= 0 or mx > 1000:
        raise HttpError(400, "العلامة القصوى غير صالحة")
    gid = _new_id()
    TABLE.put_item(Item={"pk": f"COURSE#{cid}", "sk": f"GITEM#{gid}", "title": title, "max": mx,
                         "createdAt": int(time.time())})
    return {"id": gid}


def delete_grade_item(user, body, cid, gid):
    _staff(user, cid)
    with TABLE.batch_writer() as bw:
        for it in _query(f"COURSE#{cid}", f"GRADE#{gid}#"):
            bw.delete_item(Key={"pk": it["pk"], "sk": it["sk"]})
        bw.delete_item(Key={"pk": f"COURSE#{cid}", "sk": f"GITEM#{gid}"})
    return {"ok": True}


def set_grades(user, body, cid):
    """{"itemId", "records": [{"email", "score", "note"}]} — score فارغ = حذف العلامة"""
    _staff(user, cid)
    gid = _txt(body.get("itemId"))
    item = TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": f"GITEM#{gid}"}).get("Item")
    if not item:
        raise HttpError(404, "بند العلامة غير موجود")
    students = {m["sk"][7:] for m in _query(f"COURSE#{cid}", "MEMBER#") if m["role"] == "student"}
    with TABLE.batch_writer() as bw:
        for r in body.get("records") or []:
            email = _txt(r.get("email")).lower()
            if email not in students:
                continue
            key = {"pk": f"COURSE#{cid}", "sk": f"GRADE#{gid}#{email}"}
            score = r.get("score")
            if score in (None, ""):
                bw.delete_item(Key=key)
                continue
            try:
                sc = Decimal(str(score))
            except Exception:
                raise HttpError(400, f"علامة غير صالحة: {score}")
            if sc < 0 or sc > item["max"]:
                raise HttpError(400, f"العلامة يجب أن تكون بين 0 و {item['max']}")
            bw.put_item(Item={**key, "score": sc, "note": _txt(r.get("note"), 500),
                              "by": user["email"], "at": int(time.time())})
    return {"ok": True}


# ---------- الملفات ----------
def _safe_name(name):
    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", _txt(name, 150)) or "file"
    return name


def upload_url(user, body, cid):
    my = _member(user, cid)
    kind = body.get("kind")
    if kind == "material" and my not in ("admin", "teacher"):
        raise HttpError(403, "رفع المواد للأستاذ والإدارة فقط")
    if kind == "submission" and my != "student":
        raise HttpError(403, "رفع المهام للطلاب فقط")
    if kind not in ("material", "submission"):
        raise HttpError(400, "نوع ملف غير صالح")
    size = int(body.get("size") or 0)
    if size <= 0 or size > MAX_FILE:
        raise HttpError(400, "حجم الملف يجب أن يكون أقل من 500MB")
    fid = _new_id()
    name = _safe_name(body.get("name"))
    key = f"courses/{cid}/{kind}/{fid}/{name}"
    url = s3.generate_presigned_url("put_object", ExpiresIn=3600,
                                    Params={"Bucket": FILES_BUCKET, "Key": key, "ContentLength": size})
    return {"fileId": fid, "uploadUrl": url}


def confirm_file(user, body, cid):
    """بعد نجاح الرفع: نتحقق من وجود الملف فعلًا في S3 ثم نسجّله"""
    my = _member(user, cid)
    kind = body.get("kind")
    if (kind == "material" and my not in ("admin", "teacher")) or (kind == "submission" and my != "student") \
            or kind not in ("material", "submission"):
        raise HttpError(403, "لا توجد صلاحية")
    fid = _txt(body.get("fileId"))
    if not re.fullmatch(r"[0-9a-f]{12}", fid):
        raise HttpError(400, "fileId غير صالح")
    name = _safe_name(body.get("name"))
    key = f"courses/{cid}/{kind}/{fid}/{name}"
    try:
        head = s3.head_object(Bucket=FILES_BUCKET, Key=key)
    except Exception:
        raise HttpError(400, "الملف لم يُرفع بعد")
    TABLE.put_item(Item={"pk": f"COURSE#{cid}", "sk": f"FILE#{fid}", "name": name,
                         "title": _txt(body.get("title")), "key": key, "size": head["ContentLength"],
                         "kind": kind, "owner": user["email"], "ownerName": user["name"],
                         "uploadedAt": int(time.time())})
    return {"ok": True}


def _file(user, cid, fid):
    my = _member(user, cid)
    it = TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": f"FILE#{fid}"}).get("Item")
    if not it:
        raise HttpError(404, "الملف غير موجود")
    return my, it


def download_url(user, body, cid, fid):
    my, it = _file(user, cid, fid)
    if it["kind"] == "submission" and my == "student" and it["owner"] != user["email"]:
        raise HttpError(403, "لا توجد صلاحية")
    url = s3.generate_presigned_url("get_object", ExpiresIn=600, Params={
        "Bucket": FILES_BUCKET, "Key": it["key"],
        "ResponseContentDisposition": "attachment; filename*=UTF-8''" + _rfc5987(it["name"])})
    return {"url": url}


def _rfc5987(s):
    from urllib.parse import quote
    return quote(s, safe="")


def delete_file(user, body, cid, fid):
    my, it = _file(user, cid, fid)
    if my == "student" and it["owner"] != user["email"]:
        raise HttpError(403, "لا توجد صلاحية")
    s3.delete_object(Bucket=FILES_BUCKET, Key=it["key"])
    TABLE.delete_item(Key={"pk": f"COURSE#{cid}", "sk": f"FILE#{fid}"})
    return {"ok": True}


# ======================================================================
# التسجيلات من نموذج الموقع (إدارة فقط)
# ======================================================================
def _read_leads_file(key):
    try:
        return json.loads(leads_s3.get_object(Bucket=LEADS_BUCKET, Key=key)["Body"].read().decode("utf-8"))
    except leads_s3.exceptions.NoSuchKey:
        return []


def _phone_key(v):
    d = re.sub(r"\D", "", str(v or ""))
    if d.startswith("972"):
        d = d[3:]
    d = d.lstrip("0")
    return d if len(d) == 9 else ""


def _norm_diploma(d):
    # التسجيلات القديمة كُتبت "تعليمية-عاطفية" — نوحّدها مع الاسم الحالي في النموذج
    return str(d or "").replace("تعليمية-عاطفية", "تعليمية وعاطفية")


def _email_key(v):
    v = str(v or "").strip().lower().replace("\u200f", "").replace("\u200e", "")
    return v if EMAIL_RE.match(v) else ""


STATUS_FIELDS = ("contacted", "paid", "notes", "edits", "studentEmail", "updatedBy", "updatedAt", "deleted")


def _lead_groups():
    """كل التسجيلات (الموقع + المستورد) مجمّعة: نفس الشخص = نفس الهاتف أو نفس البريد.
    يرجع قائمة مجموعات؛ أول عنصر في كل مجموعة هو "الأساسي" (أقدم تسجيل عبر الموقع)."""
    site = _read_leads_file(LEADS_KEY)
    for l in site:
        l["_src"] = "site"
    imported = _read_leads_file(LEADS_IMPORT_KEY)
    for l in imported:
        l["_src"] = "import"
    allx = site + imported

    parent = list(range(len(allx)))
    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i
    seen = {}
    for i, l in enumerate(allx):
        for key in (("p", _phone_key(l.get("phone"))), ("e", _email_key(l.get("email")))):
            if not key[1]:
                continue
            if key in seen:
                parent[find(i)] = find(seen[key])
            else:
                seen[key] = i
    groups = {}
    for i in range(len(allx)):
        groups.setdefault(find(i), []).append(allx[i])
    out = []
    for g in groups.values():
        # الأساسي: أقدم تسجيل من الموقع (ثابت حتى لو أُضيفت تكرارات لاحقًا)، وإلا أول مستورد
        g.sort(key=lambda l: (l["_src"] != "site", l.get("timestamp") or "9999"))
        out.append(g)
    return out


def _load_status():
    status, kw = {}, {}
    while True:
        page = LEAD_STATUS.scan(**kw)
        for it in page.get("Items", []):
            status[it["id"]] = it
        if "LastEvaluatedKey" not in page:
            break
        kw["ExclusiveStartKey"] = page["LastEvaluatedKey"]
    return status


def list_leads(user, body):
    """سطر واحد لكل شخص. التكرارات (نفس الهاتف أو البريد) تُدمج: الحقول الناقصة تُكمَّل من باقي
    التسجيلات، والدبلومات الأخرى تُذكر، وحالة المتابعة تؤخذ من الأساسي ثم من أي تكرار."""
    _admin(user)
    status = _load_status()
    out = []
    for g in _lead_groups():
        sts = [status.get(str(l.get("id")), {}) for l in g]
        if any(st.get("deleted") for st in sts):
            continue
        main = dict(g[0])
        for l in g[1:]:
            for f in ("fullName", "firstName", "lastName", "phone", "email", "city", "role", "timestamp"):
                if not str(main.get(f) or "").strip("— ") and str(l.get(f) or "").strip("— "):
                    main[f] = l[f]
        imp = next((l for l in g if l["_src"] == "import"), {})
        st = {}
        for s_ in sts:                       # الأساسي أولًا، ثم أي تكرار له قيمة في هذا الحقل
            for f in STATUS_FIELDS:
                if f in s_ and f not in st:
                    st[f] = s_[f]
        diplomas = []
        for l in g:
            d = _norm_diploma(l.get("diploma"))
            if d and d not in diplomas:
                diplomas.append(d)
        for k in ("importNotes", "importPaid", "fromSite", "_src"):
            main.pop(k, None)
        out.append({**main, "diploma": diplomas[0] if diplomas else "",
                    "otherDiplomas": diplomas[1:], "duplicates": len(g),
                    "contacted": bool(st["contacted"]) if "contacted" in st else bool(imp.get("importNotes")),
                    "paid": st["paid"] if "paid" in st else imp.get("importPaid", ""),
                    "notes": st["notes"] if "notes" in st else imp.get("importNotes", ""),
                    "edits": st.get("edits", {}), "studentEmail": st.get("studentEmail", ""),
                    "imported": bool(imp),
                    "updatedBy": st.get("updatedBy", ""),
                    "updatedAt": int(st["updatedAt"]) if st.get("updatedAt") else None})
    out.sort(key=lambda r: r.get("timestamp") or "", reverse=True)
    return {"leads": out}


def _lead_update(lead_id, fields, who):
    fields = {**fields, "updatedBy": who, "updatedAt": int(time.time())}
    LEAD_STATUS.update_item(
        Key={"id": lead_id},
        UpdateExpression="SET " + ", ".join(f"#{k} = :{k}" for k in fields),
        ExpressionAttributeNames={f"#{k}": k for k in fields},
        ExpressionAttributeValues={f":{k}": v for k, v in fields.items()})
    return fields


def update_lead(user, body, lead_id):
    _admin(user)
    f = {}
    if "contacted" in body:
        f["contacted"] = bool(body["contacted"])
    if "archived" in body:
        f["archived"] = bool(body["archived"])
    if "paid" in body:
        if body["paid"] not in PAID_VALUES:
            raise HttpError(400, "قيمة الدفع غير صالحة")
        f["paid"] = body["paid"]
    if "notes" in body:
        f["notes"] = _txt(body["notes"], MAX_TEXT)
    if "edits" in body:
        e = body["edits"] or {}
        if not isinstance(e, dict) or not set(e) <= LEAD_EDITABLE:
            raise HttpError(400, "حقول تعديل غير مسموحة")
        f["edits"] = {k: _txt(v) for k, v in e.items() if _txt(v)}
    if not f:
        raise HttpError(400, "لا يوجد ما يُحفظ")
    r = _lead_update(lead_id, f, user["email"])
    return {"ok": True, "updatedBy": r["updatedBy"], "updatedAt": r["updatedAt"]}


def delete_lead(user, body, lead_id):
    """حذف شخص من لوحة الإدارة (مع كل تكراراته). ملفات التسجيل الأصلية لا تُعدَّل — نسجّل الحذف
    في جدول المتابعة فيختفي من اللوحة ومن ملف Excel."""
    _admin(user)
    ids = [lead_id]
    for g in _lead_groups():
        gids = [str(l.get("id")) for l in g]
        if lead_id in gids:
            ids = gids
            break
    for i in ids:
        _lead_update(i, {"deleted": True}, user["email"])
    return {"ok": True}


def convert_lead(user, body, lead_id):
    """تحويل تسجيل إلى حساب طالب: {email, name, phone, courseId?} — القيم من الواجهة (قد تكون مصحّحة)"""
    _admin(user)
    email, created = _create_user(body.get("email", ""), body.get("name"), body.get("phone"), "student")
    cid = _txt(body.get("courseId"))
    if cid:
        if not TABLE.get_item(Key={"pk": f"COURSE#{cid}", "sk": "META"}).get("Item"):
            raise HttpError(404, "الدورة غير موجودة")
        _enroll(cid, email, "student", _txt(body.get("name")), _phone(body.get("phone")))
    _lead_update(lead_id, {"studentEmail": email, "contacted": True}, user["email"])
    return {"email": email, "created": created}


# ======================================================================
ID = r"([0-9a-f]{12})"
EM = r"([^/]+)"
ROUTES = [
    ("GET", r"/me", me),
    ("GET", r"/users", list_users),
    ("POST", r"/users", create_user),
    ("DELETE", rf"/users/{EM}", delete_user),
    ("PUT", rf"/users/{EM}/roles", set_user_role),
    ("POST", rf"/users/{EM}/resend", resend_invite),
    ("GET", r"/courses", list_courses),
    ("POST", r"/courses", create_course),
    ("GET", rf"/courses/{ID}", get_course),
    ("PUT", rf"/courses/{ID}", update_course),
    ("DELETE", rf"/courses/{ID}", delete_course),
    ("POST", rf"/courses/{ID}/members", add_member),
    ("DELETE", rf"/courses/{ID}/members/{EM}", remove_member),
    ("POST", rf"/courses/{ID}/sessions", create_session),
    ("PUT", rf"/courses/{ID}/sessions/{ID}", update_session),
    ("DELETE", rf"/courses/{ID}/sessions/{ID}", delete_session),
    ("PUT", rf"/courses/{ID}/attendance", set_attendance),
    ("POST", rf"/courses/{ID}/checkin", checkin),
    ("POST", rf"/courses/{ID}/grade-items", create_grade_item),
    ("DELETE", rf"/courses/{ID}/grade-items/{ID}", delete_grade_item),
    ("PUT", rf"/courses/{ID}/grades", set_grades),
    ("POST", rf"/courses/{ID}/files/upload-url", upload_url),
    ("POST", rf"/courses/{ID}/files", confirm_file),
    ("GET", rf"/courses/{ID}/files/{ID}/download-url", download_url),
    ("DELETE", rf"/courses/{ID}/files/{ID}", delete_file),
    ("GET", r"/leads", list_leads),
    ("PUT", r"/leads/([^/]{1,100})", update_lead),
    ("DELETE", r"/leads/([^/]{1,100})", delete_lead),
    ("POST", r"/leads/([^/]{1,100})/convert", convert_lead),
]


def _resp(code, body):
    return {"statusCode": code, "headers": {"Content-Type": "application/json; charset=utf-8"},
            "body": json.dumps(body, ensure_ascii=False, default=_json_default)}


def _json_default(o):
    if isinstance(o, Decimal):
        return int(o) if o == o.to_integral_value() else float(o)
    return str(o)
