// تسجيل الحساب والدخول — مركز بسمه
// النماذج داخل موقعنا، لكن كلمة المرور تُرسل مباشرة (HTTPS) إلى AWS Cognito فقط:
// موقعنا لا يخزّنها ولا يراها بعد الإرسال. Cognito يتولى التشفير والتحقق.
(function () {
  const cfg = window.BASMA_AUTH_CONFIG;
  const ENDPOINT = `https://cognito-idp.${cfg.region}.amazonaws.com/`;
  const TOKEN_KEY = "basma_id_token";
  const EMAIL_KEY = "basma_user_email";
  const NAME_KEY = "basma_user_name";

  // ---------- استدعاء Cognito مباشرة (بدون مكتبات خارجية) ----------
  async function call(action, body) {
    const res = await fetch(ENDPOINT, {
      method: "POST",
      headers: {
        "Content-Type": "application/x-amz-json-1.1",
        "X-Amz-Target": `AWSCognitoIdentityProviderService.${action}`
      },
      body: JSON.stringify(body)
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) {
      const type = String(data.__type || "").split("#").pop();
      const err = new Error(arabicError(type, data.message || ""));
      err.code = type;
      throw err;
    }
    return data;
  }

  function arabicError(type, msg) {
    switch (type) {
      case "UserLambdaValidationException":
        // رسالة دالة التحقق تأتي بالعربية بعد بادئة إنجليزية من Cognito
        return msg.replace(/^.*?failed with error\s*/i, "").trim() || "تعذّر إنشاء الحساب.";
      case "UsernameExistsException": return "يوجد حساب مسجّل بهذا البريد أو رقم الهاتف.";
      case "NotAuthorizedException": return "البريد/رقم الهاتف أو كلمة المرور غير صحيحة.";
      case "UserNotFoundException": return "البريد/رقم الهاتف أو كلمة المرور غير صحيحة.";
      case "UserNotConfirmedException": return "الحساب غير مؤكَّد بعد — أدخلوا رمز التأكيد الذي وصل إلى بريدكم.";
      case "CodeMismatchException": return "رمز التأكيد غير صحيح.";
      case "ExpiredCodeException": return "انتهت صلاحية الرمز — اطلبوا رمزًا جديدًا.";
      case "InvalidPasswordException": return "كلمة المرور يجب أن تكون 8 أحرف على الأقل وتحتوي على رقم واحد على الأقل.";
      case "LimitExceededException":
      case "TooManyRequestsException":
      case "TooManyFailedAttemptsException": return "محاولات كثيرة — يرجى الانتظار قليلًا ثم المحاولة مجددًا.";
      case "InvalidParameterException": return "بعض المعلومات غير صحيحة، يرجى التأكد منها.";
      case "CodeDeliveryFailureException": return "تعذّر إرسال رمز التأكيد إلى البريد.";
      default: return "حدث خطأ غير متوقع، يرجى المحاولة مجددًا.";
    }
  }

  // ---------- تنسيق والتحقق من المدخلات ----------
  // 050-123-4567 / 0501234567 / +972501234567 / 972501234567 → +972501234567
  function normalizePhone(input) {
    let d = String(input || "").replace(/\D/g, "");
    if (d.startsWith("972")) d = d.slice(3);
    if (d.startsWith("0")) d = d.slice(1);
    return "+972" + d;
  }
  function isValidPhone(e164) { return /^\+9725\d{8}$/.test(e164); }

  function isValidEmail(v) { return /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(v); }

  // خانة التحقق لرقم الهوية الإسرائيلي — نفس الفحص موجود في Lambda (الفحص هنا للراحة فقط)
  function isValidIsraeliId(v) {
    v = String(v || "").trim();
    if (!/^\d{5,9}$/.test(v)) return false;
    v = v.padStart(9, "0");
    let sum = 0;
    for (let i = 0; i < 9; i++) {
      let n = Number(v[i]) * ((i % 2) + 1);
      sum += n > 9 ? n - 9 : n;
    }
    return sum % 10 === 0;
  }

  // المستخدم يكتب بريدًا أو هاتفًا في نفس الخانة
  function toLoginId(input) {
    const v = String(input || "").trim();
    return v.includes("@") ? v.toLowerCase() : normalizePhone(v);
  }

  // ---------- العمليات ----------
  function signUp({ firstName, lastName, email, idNumber, phone, password }) {
    return call("SignUp", {
      ClientId: cfg.clientId,
      Username: email.trim().toLowerCase(),
      Password: password,
      UserAttributes: [
        { Name: "given_name", Value: firstName.trim() },
        { Name: "family_name", Value: lastName.trim() },
        { Name: "email", Value: email.trim().toLowerCase() },
        { Name: "phone_number", Value: normalizePhone(phone) },
        { Name: "custom:id_number", Value: String(idNumber).trim() }
      ]
    });
  }

  function confirmSignUp(email, code) {
    return call("ConfirmSignUp", {
      ClientId: cfg.clientId, Username: email.trim().toLowerCase(), ConfirmationCode: code.trim()
    });
  }

  function resendCode(email) {
    return call("ResendConfirmationCode", { ClientId: cfg.clientId, Username: email.trim().toLowerCase() });
  }

  // Cognito لا يقبل رقم الهاتف كاسم دخول في هذا الـ Pool، فنحوّله أولًا إلى اسم المستخدم
  // الداخلي (UUID) عبر Lambda صغيرة. كلمة المرور لا تُرسل إليها — فقط رقم الهاتف.
  async function resolveUsername(loginId) {
    if (loginId.includes("@") || !cfg.resolveUrl) return loginId;
    try {
      const res = await fetch(cfg.resolveUrl, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ phone: loginId })
      });
      const data = await res.json();
      return (data && data.u) || loginId;
    } catch (e) {
      return loginId;
    }
  }

  async function signIn(loginInput, password) {
    const username = await resolveUsername(toLoginId(loginInput));
    const data = await call("InitiateAuth", {
      ClientId: cfg.clientId,
      AuthFlow: "USER_PASSWORD_AUTH",
      AuthParameters: { USERNAME: username, PASSWORD: password }
    });
    const idToken = data.AuthenticationResult && data.AuthenticationResult.IdToken;
    if (!idToken) throw new Error("تعذّر تسجيل الدخول.");
    saveSession(idToken);
    return decodeJwtPayload(idToken);
  }

  // الرمز يُرسل دائمًا إلى البريد المؤكَّد، حتى لو أدخل المستخدم رقم هاتفه
  async function forgotPassword(loginInput) {
    const username = await resolveUsername(toLoginId(loginInput));
    return call("ForgotPassword", { ClientId: cfg.clientId, Username: username });
  }

  async function confirmForgotPassword(loginInput, code, newPassword) {
    const username = await resolveUsername(toLoginId(loginInput));
    return call("ConfirmForgotPassword", {
      ClientId: cfg.clientId, Username: username,
      ConfirmationCode: code.trim(), Password: newPassword
    });
  }

  // ---------- الجلسة ----------
  function saveSession(idToken) {
    sessionStorage.setItem(TOKEN_KEY, idToken);
    const p = decodeJwtPayload(idToken) || {};
    if (p.email) sessionStorage.setItem(EMAIL_KEY, p.email);
    const name = [p.given_name, p.family_name].filter(Boolean).join(" ");
    if (name) sessionStorage.setItem(NAME_KEY, name);
  }

  function clearSession() {
    [TOKEN_KEY, EMAIL_KEY, NAME_KEY].forEach((k) => sessionStorage.removeItem(k));
  }

  function decodeJwtPayload(token) {
    try {
      const base64 = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
      return JSON.parse(decodeURIComponent(escape(atob(base64))));
    } catch (e) {
      return null;
    }
  }

  function currentToken() {
    const token = sessionStorage.getItem(TOKEN_KEY);
    if (!token) return null;
    const p = decodeJwtPayload(token);
    if (!p || !p.exp || p.exp * 1000 < Date.now() + 30000) { clearSession(); return null; }
    return token;
  }

  function isAdmin() {
    const p = decodeJwtPayload(currentToken() || "") || {};
    const groups = p["cognito:groups"] || [];
    return Array.isArray(groups) ? groups.includes("admins") : String(groups).includes("admins");
  }

  function requireLogin() {
    const token = currentToken();
    if (!token) { window.location.href = "login.html"; return null; }
    return token;
  }

  function logout() {
    clearSession();
    window.location.href = "login.html";
  }

  // للتوافق مع الصفحات الحالية (dashboard.html) — لم يعد هناك رمز في الرابط
  function captureTokenFromUrl() { return currentToken(); }

  window.BasmaAuth = {
    signUp, confirmSignUp, resendCode, signIn, forgotPassword, confirmForgotPassword,
    requireLogin, logout, isAdmin, currentToken, captureTokenFromUrl,
    normalizePhone, isValidPhone, isValidEmail, isValidIsraeliId,
    userName: () => sessionStorage.getItem(NAME_KEY) || "",
    userEmail: () => sessionStorage.getItem(EMAIL_KEY) || ""
  };
})();
