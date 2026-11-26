"""مركز بسمه — Lambda واحدة لمحفّزَين في Cognito:

1. PreSignUp_SignUp  — قبل إنشاء الحساب: تتحقق من رقم الهوية (خانة التحقق)، صيغة رقم
   الهاتف الإسرائيلي، وأن البريد/الهاتف غير مستخدمَين في حساب آخر.
   أي خطأ هنا يُرفض به التسجيل، والرسالة تظهر للمستخدم كما هي (لذلك هي بالعربية).

2. PostConfirmation_ConfirmSignUp — بعد تأكيد البريد بالرمز: نعلّم رقم الهاتف كـ"مؤكَّد"
   حتى يستطيع المستخدم الدخول بالهاتف + كلمة المرور (بدون SMS حاليًا).
"""
import re

import boto3

cognito = boto3.client("cognito-idp")

PHONE_RE = re.compile(r"^\+9725\d{8}$")  # جوال إسرائيلي بصيغة E.164: +9725XXXXXXXX


def handler(event, context):
    source = event.get("triggerSource", "")
    if source == "PreSignUp_SignUp":
        _pre_signup(event)
    elif source == "PostConfirmation_ConfirmSignUp":
        _post_confirmation(event)
    return event


def _pre_signup(event):
    attrs = event["request"]["userAttributes"]
    pool_id = event["userPoolId"]

    if not (attrs.get("given_name") or "").strip():
        raise Exception("الاسم مطلوب.")
    if not (attrs.get("family_name") or "").strip():
        raise Exception("اسم العائلة مطلوب.")

    id_number = (attrs.get("custom:id_number") or "").strip()
    if not is_valid_israeli_id(id_number):
        raise Exception("رقم الهوية غير صحيح.")

    phone = (attrs.get("phone_number") or "").strip()
    if not PHONE_RE.match(phone):
        raise Exception("رقم الهاتف غير صحيح — يجب أن يكون جوالًا إسرائيليًا يبدأ بـ 05.")

    email = (attrs.get("email") or "").strip().lower()
    if _attr_in_use(pool_id, "email", email):
        raise Exception("يوجد حساب مسجّل بهذا البريد الإلكتروني.")
    if _attr_in_use(pool_id, "phone_number", phone):
        raise Exception("يوجد حساب مسجّل بهذا رقم الهاتف.")


def _post_confirmation(event):
    attrs = event["request"]["userAttributes"]
    if attrs.get("phone_number") and attrs.get("phone_number_verified") != "true":
        cognito.admin_update_user_attributes(
            UserPoolId=event["userPoolId"],
            Username=event["userName"],
            UserAttributes=[{"Name": "phone_number_verified", "Value": "true"}],
        )


def _attr_in_use(pool_id, name, value):
    if not value:
        return False
    value = value.replace('"', "")  # يمنع كسر صيغة الفلتر
    resp = cognito.list_users(
        UserPoolId=pool_id,
        Filter=f'{name} = "{value}"',
        Limit=1,
    )
    return len(resp.get("Users", [])) > 0


def is_valid_israeli_id(id_number):
    """خوارزمية خانة التحقق لرقم الهوية الإسرائيلي (9 خانات، تُكمَّل بأصفار من اليسار)."""
    if not id_number.isdigit() or not (5 <= len(id_number) <= 9):
        return False
    digits = id_number.zfill(9)
    total = 0
    for i, ch in enumerate(digits):
        n = int(ch) * (1 if i % 2 == 0 else 2)
        total += n - 9 if n > 9 else n
    return total % 10 == 0
