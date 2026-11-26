// بوابة أكاديمية منى القاسم — الدخول، الجلسة، واستدعاء الـ API
// كلمة المرور تُرسل مباشرة إلى AWS Cognito فقط (HTTPS)، والموقع لا يخزّنها.
(function () {
  const cfg = window.PORTAL_CONFIG;
  const COGNITO = `https://cognito-idp.${cfg.region}.amazonaws.com/`;
  const K = { id: "ma_id_token", refresh: "ma_refresh_token", user: "ma_username" };
  const ROLE_NAMES = { admin: "الإدارة", teacher: "أستاذ/ة", student: "طالب/ة" };

  async function cognito(action, body) {
    const res = await fetch(COGNITO, {
      method: "POST",
      headers: { "Content-Type": "application/x-amz-json-1.1", "X-Amz-Target": `AWSCognitoIdentityProviderService.${action}` },
      body: JSON.stringify(body)
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) {
      const type = String(data.__type || "").split("#").pop();
      const e = new Error(authError(type)); e.code = type; throw e;
    }
    return data;
  }

  function authError(type) {
    return ({
      NotAuthorizedException: "البريد الإلكتروني أو كلمة المرور غير صحيحة.",
      UserNotFoundException: "البريد الإلكتروني أو كلمة المرور غير صحيحة.",
      PasswordResetRequiredException: "يجب تعيين كلمة مرور جديدة — اضغطوا 'نسيت كلمة المرور'.",
      CodeMismatchException: "الرمز غير صحيح.",
      ExpiredCodeException: "انتهت صلاحية الرمز — اطلبوا رمزًا جديدًا.",
      InvalidPasswordException: "كلمة المرور: 8 أحرف على الأقل، وفيها رقم واحد على الأقل.",
      LimitExceededException: "محاولات كثيرة — انتظروا قليلًا ثم حاولوا مجددًا.",
      TooManyRequestsException: "محاولات كثيرة — انتظروا قليلًا ثم حاولوا مجددًا.",
      TooManyFailedAttemptsException: "محاولات كثيرة — انتظروا قليلًا ثم حاولوا مجددًا.",
      InvalidParameterException: "بعض المعلومات غير صحيحة."
    })[type] || "حدث خطأ غير متوقع، حاولوا مجددًا.";
  }

  function decode(token) {
    try { return JSON.parse(decodeURIComponent(escape(atob(token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))))); }
    catch (e) { return null; }
  }

  function store(result, username) {
    localStorage.setItem(K.id, result.IdToken);
    if (result.RefreshToken) localStorage.setItem(K.refresh, result.RefreshToken);
    if (username) localStorage.setItem(K.user, username);
  }

  // signIn يرجع {ok:true} أو {newPasswordRequired:true, session} عند أول دخول بكلمة مرور مؤقتة
  async function signIn(email, password) {
    email = email.trim().toLowerCase();
    const r = await cognito("InitiateAuth", {
      ClientId: cfg.clientId, AuthFlow: "USER_PASSWORD_AUTH",
      AuthParameters: { USERNAME: email, PASSWORD: password }
    });
    if (r.ChallengeName === "NEW_PASSWORD_REQUIRED") return { newPasswordRequired: true, session: r.Session, email };
    store(r.AuthenticationResult, email);
    return { ok: true };
  }

  async function completeNewPassword(email, session, newPassword) {
    const r = await cognito("RespondToAuthChallenge", {
      ClientId: cfg.clientId, ChallengeName: "NEW_PASSWORD_REQUIRED", Session: session,
      ChallengeResponses: { USERNAME: email, NEW_PASSWORD: newPassword }
    });
    store(r.AuthenticationResult, email);
  }

  const forgotPassword = (email) => cognito("ForgotPassword", { ClientId: cfg.clientId, Username: email.trim().toLowerCase() });
  const confirmForgot = (email, code, pw) => cognito("ConfirmForgotPassword", {
    ClientId: cfg.clientId, Username: email.trim().toLowerCase(), ConfirmationCode: code.trim(), Password: pw
  });

  // رمز صالح لدقيقة على الأقل، وإلا نجدده بصمت بالـ refresh token (صالح 30 يومًا)
  let refreshing = null;
  async function token() {
    const t = localStorage.getItem(K.id);
    const p = t && decode(t);
    if (p && p.exp * 1000 > Date.now() + 60000) return t;
    const rt = localStorage.getItem(K.refresh);
    if (!rt) return null;
    refreshing = refreshing || cognito("InitiateAuth", {
      ClientId: cfg.clientId, AuthFlow: "REFRESH_TOKEN_AUTH", AuthParameters: { REFRESH_TOKEN: rt }
    }).then((r) => { store(r.AuthenticationResult); return r.AuthenticationResult.IdToken; })
      .catch(() => { clear(); return null; })
      .finally(() => { refreshing = null; });
    return refreshing;
  }

  function clear() { Object.values(K).forEach((k) => localStorage.removeItem(k)); }

  function profile() {
    const p = decode(localStorage.getItem(K.id) || "") || {};
    const groups = [].concat(p["cognito:groups"] || []);
    const role = groups.includes("admins") ? "admin" : groups.includes("teachers") ? "teacher" : groups.includes("students") ? "student" : null;
    return { email: p.email || "", name: p.name || p.email || "", role, groups };
  }

  // يتأكد من الجلسة والدور، ويوجّه إلى صفحة الدخول إن لزم
  async function requireRole(...roles) {
    const t = await token();
    if (!t) { location.href = "/portal/login.html?next=" + encodeURIComponent(location.pathname + location.search); return null; }
    const p = profile();
    if (!p.role) { alert("هذا الحساب غير مرتبط بأي دور بعد. تواصلوا مع الإدارة."); logout(); return null; }
    if (roles.length && !roles.includes(p.role)) { location.href = "/portal/index.html"; return null; }
    return p;
  }

  async function logout() {
    const rt = localStorage.getItem(K.refresh);
    clear();
    if (rt) cognito("RevokeToken", { ClientId: cfg.clientId, Token: rt }).catch(() => {});
    location.href = "/portal/login.html";
  }

  async function api(method, path, body) {
    const t = await token();
    if (!t) { location.href = "/portal/login.html"; throw new Error("انتهت الجلسة"); }
    const res = await fetch(cfg.apiBase + path, {
      method, headers: { Authorization: "Bearer " + t, "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body)
    });
    if (res.status === 401) { clear(); location.href = "/portal/login.html"; throw new Error("انتهت الجلسة"); }
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || "خطأ في الخادم (" + res.status + ")");
    return data;
  }

  // رفع ملف مباشرة إلى S3 عبر رابط موقّع، مع شريط تقدّم
  async function upload(cid, file, kind, title, onProgress) {
    const u = await api("POST", `/courses/${cid}/files/upload-url`, { kind, name: file.name, size: file.size });
    await new Promise((resolve, reject) => {
      const x = new XMLHttpRequest();
      x.open("PUT", u.uploadUrl);
      x.upload.onprogress = (e) => e.lengthComputable && onProgress && onProgress(e.loaded / e.total);
      x.onload = () => (x.status < 300 ? resolve() : reject(new Error("فشل الرفع (" + x.status + ")")));
      x.onerror = () => reject(new Error("انقطع الاتصال أثناء الرفع"));
      x.send(file);
    });
    return api("POST", `/courses/${cid}/files`, { kind, fileId: u.fileId, name: file.name, title });
  }

  async function download(cid, fid) {
    const r = await api("GET", `/courses/${cid}/files/${fid}/download-url`);
    location.href = r.url;
  }

  // ---------- أدوات صغيرة مشتركة ----------
  const esc = (v) => String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const fmtSize = (b) => b > 1048576 ? (b / 1048576).toFixed(1) + " MB" : Math.max(1, Math.round(b / 1024)) + " KB";
  const fmtDate = (d) => { if (!d) return ""; const [y, m, day] = d.split("-"); return `${day}/${m}/${y}`; };
  const fmtTs = (s) => new Date(s * 1000).toLocaleString("en-GB", { timeZone: "Asia/Jerusalem", day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit" });

  function toast(msg, isError) {
    let el = document.getElementById("toast");
    if (!el) { el = document.createElement("div"); el.id = "toast"; document.body.appendChild(el); }
    el.textContent = msg; el.className = "show" + (isError ? " err" : "");
    clearTimeout(el._t); el._t = setTimeout(() => (el.className = ""), 3500);
  }

  // الشريط العلوي لكل صفحات البوابة
  function header(p, crumbs) {
    const nav = document.getElementById("topbar");
    if (!nav) return;
    nav.innerHTML = `
      <a class="brand" href="/portal/index.html"><strong>أكاديمية منى القاسم</strong><span>البوابة</span></a>
      <div class="crumbs">${(crumbs || []).map((c) => c.href ? `<a href="${c.href}">${esc(c.text)}</a>` : `<span>${esc(c.text)}</span>`).join(" ‹ ")}</div>
      <div class="who"><span>${esc(p.name)} · <b>${ROLE_NAMES[p.role]}</b></span>
        <a href="/" class="ghost-link">الموقع</a><button id="logoutBtn">خروج</button></div>`;
    document.getElementById("logoutBtn").onclick = logout;
  }

  window.Portal = { signIn, completeNewPassword, forgotPassword, confirmForgot, requireRole, logout, profile, api,
    upload, download, esc, fmtSize, fmtDate, fmtTs, toast, header, ROLE_NAMES };
})();
