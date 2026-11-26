"""أكاديمية منى القاسم — إدارة التسجيلات (لحسابات مجموعة academy-staff فقط)

  GET /academy/leads          كل التسجيلات من S3 + حالة المتابعة من DynamoDB
  PUT /academy/leads/{id}     تحديث حقل أو أكثر: contacted, paid, notes, archived, edits{...}

التسجيلات نفسها (all_leads.json) لا تُعدَّل هنا أبدًا — دالة التسجيل وحدها تكتب فيها.
كل ما يضيفه الطاقم (حالة التواصل، الدفع، الملاحظات، تصحيح الاسم/الهاتف...) يُحفظ في جدول
منفصل مفتاحه id التسجيل، فلا يمكن أن يضيع تسجيل جديد بسبب تعديل متزامن.
"""
import json
import os
import time

import boto3

LEADS_BUCKET = os.environ["LEADS_BUCKET"]
LEADS_KEY = os.environ.get("LEADS_KEY", "registrations/all_leads.json")
LEADS_REGION = os.environ.get("LEADS_REGION", "il-central-1")
STAFF_GROUP = os.environ.get("STAFF_GROUP", "academy-staff")

s3 = boto3.client("s3", region_name=LEADS_REGION)
table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])

PAID_VALUES = {"", "none", "partial", "full"}
EDITABLE = {"fullName", "phone", "email", "city", "diploma", "role"}
MAX_NOTES = 3000
MAX_FIELD = 200


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    me = (claims.get("email") or "").lower()
    if not me:
        return _resp(401, {"error": "unauthorized"})
    if STAFF_GROUP not in (claims.get("cognito:groups") or ""):
        return _resp(403, {"error": "هذا الحساب غير مخوَّل بالاطلاع على التسجيلات"})

    route = event.get("routeKey", "")
    if route == "GET /academy/leads":
        return _list()
    if route == "PUT /academy/leads/{id}":
        lead_id = (event.get("pathParameters") or {}).get("id", "")
        try:
            body = json.loads(event.get("body") or "{}")
        except json.JSONDecodeError:
            return _resp(400, {"error": "invalid JSON"})
        return _update(me, lead_id, body)
    return _resp(404, {"error": "not found"})


def _list():
    try:
        obj = s3.get_object(Bucket=LEADS_BUCKET, Key=LEADS_KEY)
        leads = json.loads(obj["Body"].read().decode("utf-8"))
    except s3.exceptions.NoSuchKey:
        leads = []

    status = {}
    kwargs = {}
    while True:
        page = table.scan(**kwargs)
        for it in page.get("Items", []):
            status[it["id"]] = it
        if "LastEvaluatedKey" not in page:
            break
        kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]

    out = []
    for lead in leads:
        st = status.get(str(lead.get("id")), {})
        out.append({
            **lead,
            "contacted": bool(st.get("contacted", False)),
            "paid": st.get("paid", ""),
            "notes": st.get("notes", ""),
            "archived": bool(st.get("archived", False)),
            "edits": st.get("edits", {}),
            "updatedBy": st.get("updatedBy", ""),
            "updatedAt": int(st["updatedAt"]) if st.get("updatedAt") else None,
        })
    out.sort(key=lambda r: r.get("timestamp", ""), reverse=True)
    return _resp(200, {"leads": out})


def _update(me, lead_id, body):
    if not lead_id or len(lead_id) > 100:
        return _resp(400, {"error": "id غير صالح"})

    sets, names, values = [], {}, {}

    def put(field, value):
        names[f"#{field}"] = field
        values[f":{field}"] = value
        sets.append(f"#{field} = :{field}")

    if "contacted" in body:
        put("contacted", bool(body["contacted"]))
    if "archived" in body:
        put("archived", bool(body["archived"]))
    if "paid" in body:
        if body["paid"] not in PAID_VALUES:
            return _resp(400, {"error": "قيمة الدفع غير صالحة"})
        put("paid", body["paid"])
    if "notes" in body:
        notes = str(body["notes"] or "")
        if len(notes) > MAX_NOTES:
            return _resp(400, {"error": f"الملاحظات أطول من {MAX_NOTES} حرف"})
        put("notes", notes)
    if "edits" in body:
        edits = body["edits"] or {}
        if not isinstance(edits, dict) or not set(edits) <= EDITABLE:
            return _resp(400, {"error": "حقول تعديل غير مسموحة"})
        clean = {k: str(v or "").strip()[:MAX_FIELD] for k, v in edits.items()}
        put("edits", {k: v for k, v in clean.items() if v})

    if not sets:
        return _resp(400, {"error": "لا يوجد ما يُحفظ"})

    put("updatedBy", me)
    put("updatedAt", int(time.time()))

    table.update_item(
        Key={"id": lead_id},
        UpdateExpression="SET " + ", ".join(sets),
        ExpressionAttributeNames=names,
        ExpressionAttributeValues=values,
    )
    return _resp(200, {"ok": True, "updatedBy": me, "updatedAt": values[":updatedAt"]})


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json; charset=utf-8"},
        "body": json.dumps(body, ensure_ascii=False, default=str),
    }
