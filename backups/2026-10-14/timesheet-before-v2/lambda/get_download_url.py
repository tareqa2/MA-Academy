"""مركز بسمه — رابط تنزيل مؤقت لملف مرفق بتسجيل (GET /entries/{id}/download-url)
المرشد العادي يمكنه تنزيل ملفاته فقط. عضو مجموعة "admins" يمكنه تنزيل أي ملف.
"""
import json
import os

import boto3

s3 = boto3.client("s3")
dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])
BUCKET = os.environ["FILES_BUCKET"]


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    email = claims.get("email")
    if not email:
        return _resp(401, {"error": "unauthorized"})

    groups = claims.get("cognito:groups") or ""
    is_admin = "admins" in groups

    path_params = event.get("pathParameters") or {}
    entry_id = path_params.get("id")
    if not entry_id:
        return _resp(400, {"error": "missing id"})

    resp = table.get_item(Key={"id": entry_id})
    item = resp.get("Item")
    if not item or not item.get("file_key"):
        return _resp(404, {"error": "not found"})
    if not is_admin and item.get("email") != email:
        return _resp(403, {"error": "forbidden"})

    url = s3.generate_presigned_url(
        "get_object",
        Params={"Bucket": BUCKET, "Key": item["file_key"]},
        ExpiresIn=300,
    )
    return _resp(200, {"downloadUrl": url})


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
