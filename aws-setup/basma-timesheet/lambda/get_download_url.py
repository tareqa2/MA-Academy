"""مركز بسمه — رابط تنزيل مؤقت لملف مرفق بتسجيل (GET /entries/{id}/download-url)
المرشد العادي يمكنه تنزيل ملفاته فقط. عضو مجموعة "admins" يمكنه تنزيل أي ملف.
"""
import json
import os

import boto3
from botocore.config import Config

# توقيع SigV4 صريح + عنوان إقليمي — بدونه قد تُنتج روابط بتوقيع قديم يرفضها S3 (403)
_REGION = os.environ.get("AWS_REGION", "us-east-1")
s3 = boto3.client(
    "s3",
    region_name=_REGION,
    endpoint_url=f"https://s3.{_REGION}.amazonaws.com",
    config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}),
)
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

    # ?type=invoice | hours_report | file (file = المرفق في التسجيلات القديمة)
    qs = event.get("queryStringParameters") or {}
    field = {"invoice": "invoice_key", "hours_report": "hours_report_key"}.get(qs.get("type"), "file_key")

    resp = table.get_item(Key={"id": entry_id})
    item = resp.get("Item")
    if not item or not item.get(field):
        return _resp(404, {"error": "not found"})
    if not is_admin and item.get("email") != email:
        return _resp(403, {"error": "forbidden"})

    url = s3.generate_presigned_url(
        "get_object",
        Params={"Bucket": BUCKET, "Key": item[field]},
        ExpiresIn=300,
    )
    return _resp(200, {"downloadUrl": url})


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
