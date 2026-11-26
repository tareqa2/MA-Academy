"""مركز بسمه — إنشاء تسجيل ساعات عمل جديد (POST /entries)"""
import json
import os
import time
import uuid
from decimal import Decimal

import boto3

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    email = claims.get("email")
    if not email:
        return _resp(401, {"error": "unauthorized"})

    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _resp(400, {"error": "invalid JSON"})

    date = (body.get("date") or "").strip()
    school = (body.get("school") or "").strip()
    file_key = body.get("fileKey")

    if not date or len(date) != 10 or date[4] != "-" or date[7] != "-":
        return _resp(400, {"error": "التاريخ مطلوب بصيغة YYYY-MM-DD"})
    if not school:
        return _resp(400, {"error": "اسم المدرسة مطلوب"})

    try:
        hours = float(body.get("hours"))
        if hours <= 0 or hours > 24:
            raise ValueError()
    except (TypeError, ValueError):
        return _resp(400, {"error": "عدد الساعات يجب أن يكون رقمًا بين 0 و24"})

    # تأكد أن الملف (إن وُجد) يعود لهذا المستخدم نفسه — لا يمكن ربط ملف شخص آخر
    if file_key and not str(file_key).startswith(f"{email}/"):
        return _resp(403, {"error": "forbidden file key"})

    entry_id = str(uuid.uuid4())
    item = {
        "id": entry_id,
        "email": email,
        "date": date,
        "year_month": date[:7],
        "hours": Decimal(str(hours)),
        "school": school,
        "file_key": file_key,
        "created_at": int(time.time()),
    }
    table.put_item(Item=item)
    return _resp(200, {"id": entry_id})


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
