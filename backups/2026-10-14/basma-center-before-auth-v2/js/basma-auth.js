// أدوات مساعدة لتسجيل الدخول عبر AWS Cognito Hosted UI — مركز بسمه
// لا يوجد أي كود لكلمات المرور هنا: Cognito يتولى التخزين والتشفير والتحقق بالكامل.
(function () {
  const cfg = window.BASMA_AUTH_CONFIG;

  function buildHostedUiUrl(action) {
    // action: "login" أو "signup"
    const params = new URLSearchParams({
      client_id: cfg.clientId,
      response_type: "token", // implicit flow: مناسب لموقع ثابت بدون سيرفر خلفي
      scope: "openid email profile",
      redirect_uri: cfg.redirectUri
    });
    return `https://${cfg.cognitoDomain}/${action}?${params.toString()}`;
  }

  function goToLogin() {
    window.location.href = buildHostedUiUrl("login");
  }

  function goToSignup() {
    window.location.href = buildHostedUiUrl("signup");
  }

  function logout() {
    sessionStorage.removeItem("basma_id_token");
    sessionStorage.removeItem("basma_user_email");
    const params = new URLSearchParams({
      client_id: cfg.clientId,
      logout_uri: cfg.logoutUri
    });
    window.location.href = `https://${cfg.cognitoDomain}/logout?${params.toString()}`;
  }

  // يقرأ الرمز (id_token) من الرابط بعد تحويل Cognito للمستخدم إلى dashboard.html
  function captureTokenFromUrl() {
    if (!window.location.hash) return null;
    const hash = new URLSearchParams(window.location.hash.substring(1));
    const idToken = hash.get("id_token");
    if (idToken) {
      sessionStorage.setItem("basma_id_token", idToken);
      const payload = decodeJwtPayload(idToken);
      if (payload && payload.email) {
        sessionStorage.setItem("basma_user_email", payload.email);
      }
      // تنظيف الرابط من الرمز حتى لا يبقى ظاهرًا في المتصفح
      history.replaceState(null, "", window.location.pathname);
    }
    return sessionStorage.getItem("basma_id_token");
  }

  function decodeJwtPayload(token) {
    try {
      const base64 = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
      return JSON.parse(decodeURIComponent(escape(atob(base64))));
    } catch (e) {
      return null;
    }
  }

  function requireLogin() {
    const token = captureTokenFromUrl() || sessionStorage.getItem("basma_id_token");
    if (!token) {
      window.location.href = "login.html";
      return null;
    }
    return token;
  }

  window.BasmaAuth = { goToLogin, goToSignup, logout, requireLogin, captureTokenFromUrl };
})();
