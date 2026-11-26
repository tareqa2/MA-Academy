// إعدادات المصادقة (Cognito Hosted UI) — مركز بسمه
// عبّئ هذه القيم بعد تشغيل aws-setup/basma-auth/setup-basma-cognito.sh
// السكريبت يطبعها في النهاية تحت "COGNITO CONFIG"
window.BASMA_AUTH_CONFIG = {
  cognitoDomain: "basma-center-auth.auth.us-east-1.amazoncognito.com",
  clientId: "74ve8jtaqrshualu0hal2g44nk",
  region: "us-east-1",
  // basma-center مسار فرعي تحت ma-academy.co.il — يجب أن يطابق CALLBACK_URL/LOGOUT_URL
  // المسجَّلين في setup-basma-cognito.sh تمامًا
  redirectUri: window.location.origin + "/basma-center/dashboard.html",
  logoutUri: window.location.origin + "/basma-center/login.html"
};
