"""مركز بسمه — تحويل رقم الهاتف إلى اسم المستخدم الداخلي في Cognito (UUID).

لماذا؟ Cognito يرفض InitiateAuth برقم الهاتف في هذا الـ Pool رغم أن الرقم مؤكَّد،
بينما الدخول باسم المستخدم الداخلي يعمل دائمًا. الصفحة ترسل الرقم هنا، تحصل على المعرّف،
ثم تسجّل الدخول به + كلمة المرور مباشرة عند Cognito. كلمة المرور لا تمر من هنا إطلاقًا.

الرد دائمًا 200 بنفس الشكل {"u": "..."} أو {"u": ""} — لا نكشف البريد ولا أي معلومة أخرى.
"""
import base64
import json
import os
import re

import boto3

cognito = boto3.client("cognito-idp")
POOL_ID = os.environ["POOL_ID"]
PHONE_RE = re.compile(r"^\+9725\d{8}$")


def handler(event, context):
    if event.get("requestContext", {}).get("http", {}).get("method") == "OPTIONS":
        return _resp({})
    try:
        body = event.get("body") or "{}"
        if event.get("isBase64Encoded"):
            body = base64.b64decode(body).decode("utf-8")
        phone = str(json.loads(body).get("phone", "")).strip()
    except Exception:
        return _resp({"u": ""})

    if not PHONE_RE.match(phone):
        return _resp({"u": ""})

    users = cognito.list_users(
        UserPoolId=POOL_ID, Filter=f'phone_number = "{phone}"', Limit=2
    ).get("Users", [])
    if len(users) != 1:
        return _resp({"u": ""})

    user = users[0]
    attrs = {a["Name"]: a["Value"] for a in user.get("Attributes", [])}
    if user.get("UserStatus") != "CONFIRMED" or attrs.get("phone_number_verified") != "true":
        return _resp({"u": ""})
    return _resp({"u": user["Username"]})


def _resp(body):
    # CORS يضبطه Function URL نفسه — لا نضيف هيدرز هنا حتى لا تتكرر
    return {"statusCode": 200, "headers": {"Content-Type": "application/json"}, "body": json.dumps(body)}
