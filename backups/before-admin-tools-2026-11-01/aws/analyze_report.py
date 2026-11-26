"""مركز بسمه — تحليل تقرير الجلسة بالذكاء الاصطناعي (POST /analyze)

المرشد يرسل نص التقرير ← نرسله إلى Claude API ← نعيد:
  - summary / recommendations      (تلخيص + توصيات)
  - improved_text                  (صياغة مهنية محسّنة — المرشد يقرر إن كان يعتمدها)
  - goals / achieved / challenges / next_steps   (نقاط منظمة)

مفتاح Anthropic محفوظ في SSM Parameter Store كـ SecureString — لا يظهر في الكود ولا في المتصفح.
لا يتم حفظ أي شيء هنا؛ النتيجة تعود للمتصفح فقط.
"""
import json
import os
import re
import urllib.error
import urllib.request

import boto3

ssm = boto3.client("ssm")
PARAM_NAME = os.environ.get("ANTHROPIC_KEY_PARAM", "/basma/anthropic-api-key")
MODEL = os.environ.get("AI_MODEL", "claude-sonnet-5-5")
MAX_INPUT = 8000
_api_key = None

SYSTEM_PROMPT = """أنت مساعد مهني لمرشدين تربويين في "مركز بسمه" لتطوير الطفل. المرشدون يعملون في
مدارس مع صفوف أو طلاب أو مجموعات، والعمل تربوي وداعم وليس علاجًا سريريًا.

ستستلم تقرير جلسة كتبه مرشد. أعد JSON فقط، بدون أي نص قبله أو بعده، بهذا الشكل بالضبط:
{
  "summary": "ملخص قصير للجلسة في 2-3 جمل",
  "recommendations": ["توصية عملية للجلسة القادمة", "..."],
  "improved_text": "نفس التقرير بصياغة مهنية مرتبة وواضحة",
  "goals": ["..."],
  "achieved": ["..."],
  "challenges": ["..."],
  "next_steps": ["..."]
}

قواعد:
- اكتب بالعربية الفصحى البسيطة، بلغة محايدة جندريًا قدر الإمكان.
- لا تضف معلومات غير موجودة في التقرير. إذا لم يُذكر شيء لبند ما، أعد قائمة فارغة [].
- improved_text يحافظ على كل الحقائق كما هي — تحسين الصياغة والترتيب فقط.
- لا تقدّم تشخيصًا طبيًا أو نفسيًا ولا تستخدم مصطلحات تشخيصية.
- التوصيات عملية وتربوية، 2-4 توصيات."""


def handler(event, context):
    claims = event["requestContext"]["authorizer"]["jwt"]["claims"]
    if not claims.get("email"):
        return _resp(401, {"error": "unauthorized"})

    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _resp(400, {"error": "invalid JSON"})

    text = str(body.get("text") or "").strip()
    if len(text) < 20:
        return _resp(400, {"error": "اكتبوا تقريرًا أطول قليلًا قبل التحليل."})
    if len(text) > MAX_INPUT:
        return _resp(400, {"error": f"التقرير أطول من {MAX_INPUT} حرف."})

    context_line = " | ".join(
        f"{label}: {str(body.get(k) or '').strip()[:200]}"
        for k, label in (("school", "المدرسة"), ("group", "الصف/الطالب/المجموعة"))
        if body.get(k)
    )
    user_msg = (context_line + "\n\n" if context_line else "") + "التقرير:\n" + text

    try:
        raw = _call_claude(user_msg)
    except urllib.error.HTTPError as e:
        print("Anthropic HTTP error", e.code, e.read()[:500])
        return _resp(502, {"error": "خدمة التحليل غير متاحة حاليًا، حاولوا لاحقًا."})
    except Exception as e:  # noqa: BLE001
        print("Analyze error", repr(e))
        return _resp(502, {"error": "تعذّر التحليل، حاولوا مجددًا."})

    result = _parse_json(raw)
    if result is None:
        print("Could not parse model output:", raw[:500])
        return _resp(502, {"error": "تعذّر قراءة نتيجة التحليل، حاولوا مجددًا."})
    return _resp(200, _clean(result))


def _get_key():
    global _api_key
    if _api_key is None:
        _api_key = ssm.get_parameter(Name=PARAM_NAME, WithDecryption=True)["Parameter"]["Value"]
    return _api_key


def _call_claude(user_msg):
    payload = {
        "model": MODEL,
        "max_tokens": 2500,
        "system": SYSTEM_PROMPT,
        "messages": [{"role": "user", "content": user_msg}],
    }
    req = urllib.request.Request(
        "https://api.anthropic.com/v1/messages",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "x-api-key": _get_key(),
            "anthropic-version": "2023-06-01",
            "content-type": "application/json",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=27) as r:
        data = json.loads(r.read().decode("utf-8"))
    return "".join(b.get("text", "") for b in data.get("content", []) if b.get("type") == "text")


def _parse_json(raw):
    raw = raw.strip()
    raw = re.sub(r"^```(?:json)?\s*|\s*```$", "", raw)
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        m = re.search(r"\{.*\}", raw, re.S)
        if m:
            try:
                return json.loads(m.group(0))
            except json.JSONDecodeError:
                return None
    return None


def _clean(r):
    def as_list(v):
        return [str(x).strip() for x in v if str(x).strip()] if isinstance(v, list) else []
    return {
        "summary": str(r.get("summary") or "").strip(),
        "recommendations": as_list(r.get("recommendations")),
        "improved_text": str(r.get("improved_text") or "").strip(),
        "goals": as_list(r.get("goals")),
        "achieved": as_list(r.get("achieved")),
        "challenges": as_list(r.get("challenges")),
        "next_steps": as_list(r.get("next_steps")),
    }


def _resp(code, body):
    return {
        "statusCode": code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, ensure_ascii=False),
    }
