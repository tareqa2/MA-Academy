"""مركز بسمه — ملفات عامة غير مرتبطة بتسجيل الساعات، وبدون تحديد نوع الملف.

دالة واحدة تخدم 4 مسارات (حسب routeKey):
  GET    /files                 قائمة الملفات (المرشد: ملفاته فقط، الإدارة: الجميع)
  POST   /files/upload-url      رابط رفع مؤقت  {filename} ← {uploadUrl, fileKey}
  GET    /files/download-url    رابط تنزيل مؤقت ?key=...
  DELETE /files                 حذف ملف ?key=... (صاحبه أو الإدارة)

لا يوجد جدول بيانات: S3 نفسه هو المصدر — كل ملف تحت files/<email>/<uuid>-<اسم الملف>.
هكذا لا يمكن أن يوجد سجل بدون ملف أو ملف بدون سجل، ونعرف صاحب الملف من مساره.
"""
import json
import os
import re
import uuid
from urllib.parse import quote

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
ROOT = "files/"
UUID_PREFIX = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}-")


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    email = (claims.get("email") or "").lower()
    if not email:
        return _resp(401, {"error": "unauthorized"})
    is_admin = "admins" in (claims.get("cognito:groups") or "")

    route = event.get("routeKey", "")
    qs = event.get("queryStringParameters") or {}

    if route == "GET /files":
        return _list(email, is_admin)
    if route == "POST /files/upload-url":
        try:
            body = json.loads(event.get("body") or "{}")
        except json.JSONDecodeError:
            body = {}
        return _upload_url(email, body.get("filename"))
    if route == "GET /files/download-url":
        return _download_url(email, is_admin, qs.get("key"))
    if route == "DELETE /files":
        return _delete(email, is_admin, qs.get("key"))
    return _resp(404, {"error": "not found"})


def _list(email, is_admin):
    prefix = ROOT if is_admin else f"{ROOT}{email}/"
    items = []
    for page in s3.get_paginator("list_objects_v2").paginate(Bucket=BUCKET, Prefix=prefix):
        for obj in page.get("Contents", []):
            parts = obj["Key"][len(ROOT):].split("/", 1)
            if len(parts) != 2:
                continue
            items.append({
                "key": obj["Key"],
                "owner": parts[0],
                "name": _display_name(obj["Key"]),
                "size": obj["Size"],
                "uploaded_at": obj["LastModified"].isoformat(),
            })
    items.sort(key=lambda x: x["uploaded_at"], reverse=True)
    return _resp(200, items)


def _upload_url(email, filename):
    filename = str(filename or "file")
    # نحافظ على الحروف العربية والعبرية والأرقام والامتداد — أي نوع ملف مسموح
    safe = re.sub(r"[^\w.\-()֐-׿؀-ۿ ]", "_", filename).strip()[:150] or "file"
    key = f"{ROOT}{email}/{uuid.uuid4()}-{safe}"
    url = s3.generate_presigned_url("put_object", Params={"Bucket": BUCKET, "Key": key}, ExpiresIn=900)
    return _resp(200, {"uploadUrl": url, "fileKey": key})


def _download_url(email, is_admin, key):
    if not _allowed(email, is_admin, key):
        return _resp(403, {"error": "forbidden"})
    name = _display_name(key)
    # اسم الملف الأصلي عند التنزيل (بما فيه العربي) بدل المعرّف الطويل
    disposition = f"attachment; filename=\"file\"; filename*=UTF-8''{quote(name)}"
    url = s3.generate_presigned_url(
        "get_object",
        Params={"Bucket": BUCKET, "Key": key, "ResponseContentDisposition": disposition},
        ExpiresIn=300,
    )
    return _resp(200, {"downloadUrl": url, "name": name})


def _delete(email, is_admin, key):
    if not _allowed(email, is_admin, key):
        return _resp(403, {"error": "forbidden"})
    s3.delete_object(Bucket=BUCKET, Key=key)
    return _resp(200, {"deleted": key})


def _allowed(email, is_admin, key):
    if not key or not key.startswith(ROOT) or ".." in key.split("/"):
        return False
    return is_admin or key.startswith(f"{ROOT}{email}/")


def _display_name(key):
    return UUID_PREFIX.sub("", key.rsplit("/", 1)[-1])


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
