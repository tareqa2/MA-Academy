"""مركز بسمه — رابط رفع مؤقت لملف مرفق (POST /upload-url)
كل ملف يُخزَّن تحت مسار يبدأ ببريد صاحبه (email/...) لضمان الفصل بين المستخدمين.
"""
import json
import os
import re
import uuid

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
BUCKET = os.environ["FILES_BUCKET"]


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    email = claims.get("email")
    if not email:
        return _resp(401, {"error": "unauthorized"})

    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        body = {}

    filename = body.get("filename") or "file"
    safe_name = re.sub(r"[^A-Za-z0-9._\-؀-ۿ]", "_", filename)[:120] or "file"
    file_key = f"{email}/{uuid.uuid4()}-{safe_name}"

    url = s3.generate_presigned_url(
        "put_object",
        Params={"Bucket": BUCKET, "Key": file_key},
        ExpiresIn=300,
    )
    return _resp(200, {"uploadUrl": url, "fileKey": file_key})


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
