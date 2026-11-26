"""مركز بسمه — عرض تسجيلات الساعات (GET /entries?month=YYYY-MM)
المرشد العادي يرى تسجيلاته فقط. عضو مجموعة "admins" في Cognito يرى الجميع.
"""
import json
import os

import boto3
from boto3.dynamodb.conditions import Attr

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    email = claims.get("email")
    if not email:
        return _resp(401, {"error": "unauthorized"})

    groups = claims.get("cognito:groups") or ""
    is_admin = "admins" in groups

    qs = event.get("queryStringParameters") or {}
    month = (qs.get("month") or "").strip()
    # فترة حرة (للإدارة وللمرشد): from/to بصيغة YYYY-MM-DD — تتقدّم على month إن وُجدت
    date_from = (qs.get("from") or "").strip()
    date_to = (qs.get("to") or "").strip()

    filter_expr = None
    if date_from or date_to:
        if date_from:
            filter_expr = Attr("date").gte(date_from)
        if date_to:
            to_expr = Attr("date").lte(date_to)
            filter_expr = to_expr if filter_expr is None else (filter_expr & to_expr)
    elif month:
        filter_expr = Attr("year_month").eq(month)
    if not is_admin:
        email_filter = Attr("email").eq(email)
        filter_expr = email_filter if filter_expr is None else (filter_expr & email_filter)

    scan_kwargs = {"FilterExpression": filter_expr} if filter_expr is not None else {}

    items = []
    resp = table.scan(**scan_kwargs)
    items.extend(resp.get("Items", []))
    while "LastEvaluatedKey" in resp:
        resp = table.scan(ExclusiveStartKey=resp["LastEvaluatedKey"], **scan_kwargs)
        items.extend(resp.get("Items", []))

    items.sort(key=lambda x: x.get("date", ""), reverse=True)
    return _resp(200, items)


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=str, ensure_ascii=False),
    }
